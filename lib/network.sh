#!/usr/bin/bash
# Todas as leituras do perfil e do resolved são feitas antes de decidir uma troca.
DNS_FIELDS=(ipv4.dns ipv4.ignore-auto-dns ipv4.dns-priority ipv4.dns-search
            ipv6.dns ipv6.ignore-auto-dns ipv6.dns-priority ipv6.dns-search connection.dns-over-tls)
declare -A PROFILE RISK
nm() { nmcli --wait 12 --terse --escape no "$@"; }
profile_get() {
    local fields
    fields=$(IFS=,; echo "${DNS_FIELDS[*]}")
    nm -f "$fields,connection.zone,connection.permissions,802-1x.eap,802-11-wireless-security.key-mgmt,ipv4.method,ipv6.method" \
        connection show uuid "$UUID"
}
valid_uuid() { [[ $1 =~ ^[a-f0-9]{8}-([a-f0-9]{4}-){3}[a-f0-9]{12}$ ]]; }
select_link() {
    local id type dev state flags active count=0
    active=$(nm -f UUID,TYPE,DEVICE,STATE connection show --active) || return 1
    while IFS=: read -r id type dev state; do
        case $type in
            vpn|wireguard|tun|ip-tunnel|ppp|*vpn*) RISK[vpn]=1; continue ;;
            802-3-ethernet|802-11-wireless|wifi|ethernet) ;;
            *) continue ;;
        esac
        [[ $state == activated && $dev =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,14}$ ]] && valid_uuid "$id" || continue
        flags=$(nm -g GENERAL.DEFAULT,GENERAL.DEFAULT6 connection show uuid "$id") || return 1
        [[ $flags == *yes* ]] || continue
        (( ++count == 1 )) || { RISK[multiple]=1; continue; }
        UUID=$id DEVICE=$dev KIND=Ethernet
        [[ $type != *wireless && $type != wifi ]] || KIND=Wi-Fi
        V4=${flags%%$'\n'*} V6=${flags##*$'\n'}
    done <<<"$active"
    [[ -n $UUID ]] || return 2
    local links
    links=$(ip -brief link show up) || return 1
    if grep -Eqi '^(tun|tap|wg|tailscale|zt[a-z0-9]{6}|nordlynx|proton|mullvad|vpn)' <<<"$links"; then
        RISK[vpn]=1
    fi
}

# Evitar exibir SNI, URLs, SSID e identificadores do perfil.
plain_ips() { sed -E 's/#[^, ]+//g' <<<"$1"; }
usable_ips() {
    local addr result="" list
    IFS=, read -ra list <<<"$1"
    for addr in "${list[@]}"; do
        [[ $addr != - && -n $addr ]] || continue
        if [[ $addr == *:* ]]; then
            [[ $V6 == yes && ${CFG[IPV6_ENABLED]} == true ]] || continue
        else
            [[ $V4 == yes && ${CFG[IPV4_ENABLED]} == true ]] || continue
        fi
        result+=${result:+,}$addr
    done
    echo "$result"
}
is_nextdns() {
    local item entries sni=""
    IFS=, read -ra entries <<<"$1"
    for item in "${entries[@]}"; do
        [[ $item =~ ^(45\.90\.(28|30)\.0|2a07:a8c[01]::)#([a-z0-9-]+\.dns\.nextdns\.io)$ ]] || return 1
        [[ -z $sni || $sni == "${BASH_REMATCH[3]}" ]] || return 1
        sni=${BASH_REMATCH[3]}
    done
    [[ -n $sni ]] || return 1
    NEXT_HOST=$sni
}
read_resolved() {
    local kind proto servers current
    resolvectl -j status | records resolved "$DEVICE" >"$WORK/resolved" || return 1
    GLOBAL_ROOT=no GLOBAL=- GLOBAL_PROTO=unknown GLOBAL_CURRENT=- LINK=- LINK_PROTO=unknown LINK_CURRENT=-
    while IFS='|' read -r kind proto servers current; do
        case $kind in
            route) GLOBAL_ROOT=yes ;;
            risk) RISK[$proto]=1 ;;
            link) LINK=$servers LINK_PROTO=$proto LINK_CURRENT=$current ;;
            global) GLOBAL=$servers GLOBAL_PROTO=$proto GLOBAL_CURRENT=$current ;;
        esac
    done <"$WORK/resolved"
    [[ $LINK != - ]] || RISK[empty]=1
    return 0
}
detect_network() {
    local key val field method dhcp name current_meta mode
    UUID="" PROFILE=() RISK=() NEXT_HOST="" OWN="" OWN_IPS=""
    select_link || return $?
    CONNECTION=$BASE/private/$UUID
    SERVICE=dns-auto-changer-doh@$UUID.service
    profile_get >"$WORK/profile" || return 1
    while IFS=: read -r key val; do
        [[ -n $key ]] || continue
        PROFILE[$key]=$val
    done <"$WORK/profile"
    for field in "${DNS_FIELDS[@]}"; do [[ -v PROFILE[$field] ]] || return 1; done
    if [[ -n ${PROFILE[802-1x.eap]:-} || ${PROFILE[802-11-wireless-security.key-mgmt]:-} =~ (eap|8021x) ||
          ${PROFILE[connection.zone]:-} =~ ^(work|corp|internal) || -n ${PROFILE[connection.permissions]:-} ]]; then
        RISK[corporate]=1
    fi
    for method in ipv4 ipv6; do
        [[ ${PROFILE[$method.dns-priority]} == 0 ]] || RISK[priority]=1
        [[ -z ${PROFILE[$method.dns-search]} || ${PROFILE[$method.dns-search]} == '~.' ]] || RISK[split]=1
    done
    nm -f DHCP4.OPTION,DHCP6.OPTION,IP4.DNS,IP6.DNS device show "$DEVICE" >"$WORK/device" || return 1
    dhcp=$(records dhcp <"$WORK/device") || return 1
    # Inclui RDNSS do IPv6 somente quando não há servidores manuais nessa família.
    while IFS=: read -r key val; do
        [[ $key == IP[46].DNS* && $val =~ ^[a-fA-F0-9.:]+$ ]] || continue
        method=ipv${key:2:1}
        if [[ -z ${PROFILE[$method.dns]} && ${PROFILE[$method.ignore-auto-dns]} == no &&
              ,$dhcp, != *",$val,"* ]]; then dhcp+=${dhcp:+,}$val; fi
    done <"$WORK/device"
    IPS[dhcp]=$dhcp
    read_resolved || return 1
    mode=$(busctl get-property org.freedesktop.NetworkManager /org/freedesktop/NetworkManager/DnsManager \
        org.freedesktop.NetworkManager.DnsManager Mode 2>/dev/null) || mode=""
    [[ $mode == 's "systemd-resolved"' ]] || RISK[stub]=1
    if [[ $GLOBAL_PROTO == dot && $GLOBAL != - ]]; then is_nextdns "$GLOBAL" || NEXT_HOST=""; fi

    if [[ $GLOBAL_ROOT == yes && -z $NEXT_HOST ]]; then RISK[split]=1; fi
    current_meta=$BASE/$UUID.managed
    if [[ -r $current_meta ]]; then
        IFS='|' read -r name method val key <"$current_meta" || return 1
        if [[ $name =~ ^[a-z][a-z0-9_]{0,30}$ && -v IPS[$name] && $val =~ ^[a-f0-9:.,]+$ &&
              $key == "$(sha256sum <"$WORK/profile" | cut -d' ' -f1)" ]]; then
            if [[ $method == doh && ($LINK == 127.0.0.58 || $LINK == ::1) && $LINK_PROTO == classic ]] &&
                systemctl is-active --quiet "$SERVICE"; then
                LINK_PROTO=doh OWN=$name OWN_IPS=$val
            elif [[ $method == "$LINK_PROTO" && $(plain_ips "$LINK") == "$val" ]]; then
                OWN=$name OWN_IPS=$val
            fi
        fi
    fi
    if [[ $GLOBAL != - ]]; then RISK[global]=1; fi
    if [[ -z $OWN && ( $LINK_PROTO != classic || $LINK == *'#'* ||
          -n ${PROFILE[ipv4.dns]} || -n ${PROFILE[ipv6.dns]} || $LINK == 127.* || $LINK == ::1 ) ]]; then
        RISK[private]=1
    fi
    # Exceção específica ao NextDNS global. O enlace pode herdar DoT do
    # resolved sem que o usuário tenha definido DNS privado neste perfil.
    if [[ -n $NEXT_HOST && $GLOBAL != - && ${CFG[ALLOW_GLOBAL_NEXTDNS]} == true ]]; then
        unset 'RISK[global]'
        if [[ $LINK != *'#'* && $LINK != *127.* && $LINK != *::1 && -z ${PROFILE[ipv4.dns]} && -z ${PROFILE[ipv6.dns]} &&
              ${PROFILE[connection.dns-over-tls]} == -1 ]]; then
            unset 'RISK[private]'
        fi
    fi
    return 0
}

nextdns_status() {
    if [[ ! -v RISK[split] && ! -v RISK[root-route] && ! -v RISK[multiple] &&
          ! -v RISK[stub] && ! -v RISK[vpn] && $LINK != - ]]; then
        if [[ $GLOBAL_ROOT == yes ]]; then
            echo 'NextDNS prioritário • rota global ~. para consultas comuns do sistema.'
            return
        fi
        echo 'Consultas sem rota específica podem seguir em paralelo pelo enlace e pelo NextDNS.'
    fi
    echo 'O DNS do enlace pode responder fora dos filtros do NextDNS global.'
}

show_status() {
    local auto=desativada
    [[ ${CFG[AUTO_APPLY]} != true ]] || auto=ativada
    printf 'Conexão %s • %s • %s\n' "$KIND" "$DEVICE" "$UUID"
    printf 'DNS do enlace (%s) %s • em uso %s\n' "$LINK_PROTO" "$(plain_ips "$LINK")" "$LINK_CURRENT"
    if [[ -n $OWN ]]; then printf 'Gerenciado por DNS Auto Changer • %s • %s\n' "${NAMES[$OWN]}" "$OWN_IPS"; fi
    if [[ $GLOBAL != - ]]; then
        printf 'DNS global (%s) %s • em uso %s\n' "$GLOBAL_PROTO" "$(plain_ips "$GLOBAL")" "$GLOBAL_CURRENT"
    fi
    if [[ -n $NEXT_HOST ]]; then echo 'NextDNS detectado • perfil oculto • DoT'; fi
    if [[ $GLOBAL != - && -n $NEXT_HOST ]]; then
        nextdns_status
    fi
    printf 'Benchmark %s • aplicação automática %s • intervalo %s min\n' \
        "$PROTO" "$auto" "${CFG[BENCHMARK_INTERVAL]}"
    if ! check_policy auto; then echo 'Troca automática bloqueada para esta conexão.'; fi
}

check_policy() {
    local action=$1
    if [[ -v RISK[vpn] && ${CFG[PROTECT_VPN]} == true ]]; then echo "VPN ativa."; return 1; fi
    if [[ -v RISK[corporate] || -v RISK[split] || -v RISK[priority] || -v RISK[multiple] ||
          -v RISK[special] || -v RISK[root-route] ]]; then
        echo "Rede corporativa, DNS dividido, prioridade especial ou múltiplas rotas DNS."; return 1
    fi
    if [[ -v RISK[stub] || -v RISK[mixed] ]]; then
        echo "Não foi possível garantir o protocolo com o systemd-resolved."; return 1
    fi
    if [[ $action == dhcp ]]; then return 0; fi
    if [[ $action == auto && -v RISK[empty] ]]; then echo "O enlace não tem DNS mensurável."; return 1; fi
    if [[ -v RISK[global] ]]; then echo "DNS global protegido."; return 1; fi
    if [[ $action == auto && -v RISK[private] && ${CFG[PROTECT_PRIVATE_DNS]} == true ]]; then
        echo "DNS privado ou manual protegido."; return 1
    fi
    return 0
}

# Estado persistente separado por UUID. O original é criado uma única vez.
save_snapshot() {
    local name=$1 tmp field
    tmp=$(mktemp -d "$CONNECTION/.backup.XXXXXXXX") || return 1
    for field in "${DNS_FIELDS[@]}"; do
        printf '%s\n' "${PROFILE[$field]}" >>"$tmp/data" || return 1
    done
    if [[ -f $CONNECTION/proxy.toml ]]; then cp "$CONNECTION/proxy.toml" "$tmp/" || return 1; fi
    if [[ -f $BASE/$UUID.managed ]]; then cp "$BASE/$UUID.managed" "$tmp/managed" || return 1; fi
    if [[ $name == rollback ]]; then rm -rf -- "$CONNECTION/rollback" || return 1; fi
    mv -T -- "$tmp" "$CONNECTION/$name"
}
on_same_link() {
    [[ $(nm -g GENERAL.CON-UUID device show "$DEVICE") == "$UUID" ]]
}
modify_profile() {
    nm connection modify uuid "$UUID" "$@" >/dev/null 2>&1
}
reapply() {
    on_same_link && nm device reapply "$DEVICE" >/dev/null 2>&1
}
stop_proxy() {
    if [[ -e $CONNECTION/proxy.toml ]]; then
        systemctl disable --now "$SERVICE" >/dev/null 2>&1 || return 1
        rm -f -- "$CONNECTION/proxy.toml" || return 1
    fi
}
start_proxy() {
    local src=$1
    install -m 0600 -- "$src" "$CONNECTION/proxy.toml" &&
        systemctl enable "$SERVICE" >/dev/null 2>&1 &&
        systemctl restart "$SERVICE" >/dev/null 2>&1
}
load_snapshot() {
    local source=$1 dir=$CONNECTION/$1 i data=() args=()
    mapfile -t data <"$dir/data" || return 1
    (( ${#data[@]} == ${#DNS_FIELDS[@]} )) || return 1
    for i in "${!DNS_FIELDS[@]}"; do args+=("${DNS_FIELDS[i]}" "${data[i]}"); done
    if [[ -e $dir/proxy.toml ]]; then start_proxy "$dir/proxy.toml" || return 1; fi
    modify_profile "${args[@]}" || return 1
    if on_same_link; then reapply || return 1
    elif [[ $source == original ]]; then return 1; fi
    if [[ ! -e $dir/proxy.toml ]]; then stop_proxy || return 1; fi
    if [[ -e $dir/managed ]]; then install -m 0644 "$dir/managed" "$BASE/$UUID.managed"
    else rm -f -- "$BASE/$UUID.managed"; fi
}
rollback() {
    PENDING=no
    if load_snapshot rollback; then
        log_event "Rollback executado. Perfil DNS anterior restaurado."
        echo "Alteração cancelada. Perfil DNS anterior restaurado." >&2
    else
        fail "Falha no rollback. Confira o perfil $UUID e o backup em $CONNECTION/rollback."
    fi
}
prepare_change() {
    local old_uuid=$UUID old_dev=$DEVICE old_profile old_root=$GLOBAL_ROOT old_global=$GLOBAL old_proto=$GLOBAL_PROTO old_link=$LINK
    local old_current=$LINK_CURRENT old_v4=$V4 old_v6=$V6 old_dhcp=${IPS[dhcp]} old_protocol=$LINK_PROTO
    old_profile=$(<"$WORK/profile")
    detect_network || { fail "Conexão indisponível."; return 1; }
    if [[ ( $1 == auto && $LINK_CURRENT != "$old_current" ) ||
          $V4 != "$old_v4" || $V6 != "$old_v6" || ${IPS[dhcp]} != "$old_dhcp" ||
          $LINK_PROTO != "$old_protocol" || $UUID != "$old_uuid" || $DEVICE != "$old_dev" || $GLOBAL != "$old_global" ||
          $GLOBAL_ROOT != "$old_root" || $GLOBAL_PROTO != "$old_proto" || $LINK != "$old_link" || $(<"$WORK/profile") != "$old_profile" ]]; then
        fail "A conexão mudou durante a operação. Execute novamente."; return 1
    fi
    if [[ $1 != restore ]]; then
        local reason
        if ! reason=$(check_policy "$1"); then fail "$reason"; return 1; fi
    fi
    mkdir -p -m 0700 "$CONNECTION" || return 1
    [[ -f $CONNECTION/original/data ]] || save_snapshot original || return 1
    save_snapshot rollback || return 1
    PRE_ROOT=$GLOBAL_ROOT PRE_GLOBAL=$GLOBAL PRE_GLOBAL_PROTO=$GLOBAL_PROTO
    log_event "DNS anterior $(plain_ips "$LINK") ($LINK_PROTO). Operação $1." || return 1
}
validate_change() {
    local mode=$1 expected=$2 expected_tls=$3 i target=()
    # Uma resposta pelo NextDNS global não deve mascarar falha do novo enlace.
    if [[ $mode != restore && $mode != dhcp ]]; then target=(-i "$DEVICE"); fi
    for i in 1 2 3 4; do
        sleep 1
        on_same_link && read_resolved || continue
        [[ $GLOBAL_ROOT == "$PRE_ROOT" && $GLOBAL == "$PRE_GLOBAL" && $GLOBAL_PROTO == "$PRE_GLOBAL_PROTO" ]] || return 1
        if [[ $mode == dhcp ]]; then
            [[ $LINK != - ]] || continue
        elif [[ $mode != restore ]]; then
            [[ $LINK == "$expected" ]] || continue
            [[ $LINK_PROTO == "$expected_tls" ]] || continue
            if [[ $mode == doh ]]; then systemctl is-active --quiet "$SERVICE" || continue; fi
        fi
        timeout 6 resolvectl --cache=no --stale-data=no --protocol=dns -t A "${target[@]}" query \
            www.google.com. >/dev/null 2>&1 || continue
        timeout 6 getent ahostsv4 www.google.com >/dev/null 2>&1 || continue
        if [[ $mode == dot || $mode == classic ]]; then
            local primary=${expected%%,*}
            read_resolved || continue
            [[ $GLOBAL_ROOT == "$PRE_ROOT" && $GLOBAL == "$PRE_GLOBAL" && $GLOBAL_PROTO == "$PRE_GLOBAL_PROTO" ]] || return 1
            [[ $LINK == "$expected" && $LINK_PROTO == "$expected_tls" &&
               ( $LINK_CURRENT == - || $LINK_CURRENT == "${primary%%#*}" ) ]] || continue
        fi
        return 0
    done
    return 1
}
restore_original() {
    [[ -f $CONNECTION/original/data ]] || { fail "Não há backup original para $UUID."; return 1; }
    prepare_change restore || return 1
    PENDING=yes
    if load_snapshot original && validate_change restore "" ""; then
        PENDING=no
        log_event "Restaurado o DNS original $(plain_ips "$LINK")."
        echo "DNS original restaurado."
    else
        fail "Não foi possível validar a restauração."; rollback; return 1
    fi
}

prepare_proxy() {
    local key=$1 ips=$2 other
    command -v dnscrypt-proxy >/dev/null && [[ -f /etc/systemd/system/dns-auto-changer-doh@.service ]] ||
        { fail "Para DoH instale dnscrypt-proxy e a unidade do aplicativo."; return 1; }
    for other in "$BASE"/private/*/proxy.toml; do
        if [[ -f $other && $other != "$CONNECTION/proxy.toml" ]]; then
            fail "Outra conexão usa o proxy DoH. Restaure-a antes de trocar."; return 1
        fi
    done
    LISTEN=127.0.0.58
    if [[ ${PROFILE[ipv4.method]} == disabled ]]; then LISTEN=::1; fi
    records proxy "$LISTEN" "$ips" <<<"${HTTPS[$key]}" >"$WORK/proxy.toml" &&
        dnscrypt-proxy -config "$WORK/proxy.toml" -check >/dev/null 2>&1
}
commit_dns() {
    local mode=$1 key=$2 ips=$3 ipv4=$4 ipv6=$5 ignore=$6 tls=$7 expected=$8 proto=$9 hash
    if [[ $mode == doh ]]; then start_proxy "$WORK/proxy.toml" || return 1; fi
    on_same_link && modify_profile ipv4.dns "$ipv4" ipv6.dns "$ipv6" \
        ipv4.ignore-auto-dns "$ignore" ipv6.ignore-auto-dns "$ignore" connection.dns-over-tls "$tls" &&
        reapply && validate_change "$mode" "$expected" "$proto" || return 1
    if [[ $mode != doh ]]; then stop_proxy || return 1; fi
    if [[ $mode == dhcp ]]; then
        rm -f -- "$BASE/$UUID.managed" || return 1
    else
        hash=$(profile_get | sha256sum | cut -d' ' -f1) || return 1
        printf '%s|%s|%s|%s\n' "$key" "$mode" "$ips" "$hash" >"$WORK/meta" &&
            install -m 0644 "$WORK/meta" "$BASE/$UUID.managed" || return 1
    fi
}
change_dns() {
    local mode=$1 key=${2:-dhcp} ips=${3:-} addr v4="" v6="" tls=0 protocol=classic ignore=yes servers
    local expected="" action=${4:-manual}
    if [[ $mode == dhcp ]]; then action=dhcp; fi
    prepare_change "$action" || return 1
    case $mode in
        doh) prepare_proxy "$key" "$ips" || return 1; servers=$LISTEN ;;
        dhcp) tls=-1 ignore=no servers="" ;;
        dot) tls=2 protocol=dot servers=$ips ;;
        classic) servers=$ips ;;
        *) return 1 ;;
    esac
    local entries
    IFS=, read -ra entries <<<"$servers"
    for addr in "${entries[@]}"; do
        if [[ $mode == dot ]]; then addr+="#${TLS[$key]}"; fi
        expected+=${expected:+,}$addr
        if [[ $addr == *:* ]]; then v6+=${v6:+,}$addr; else v4+=${v4:+,}$addr; fi
    done
    PENDING=yes
    if ! commit_dns "$mode" "$key" "$ips" "$v4" "$v6" "$ignore" "$tls" "$expected" "$protocol"; then
        fail "Falha ao aplicar ou validar $key. Iniciando rollback."; rollback; return 1
    fi
    PENDING=no
    log_event "Aplicado $key ($mode) ${ips:-$(plain_ips "$LINK")}. Perfil global preservado."
    if [[ $mode == dhcp ]]; then
        echo "DNS automático validado para $DEVICE."
    else
        echo "DNS aplicado e validado para $DEVICE ($key, $mode) • $ips"
    fi
    if [[ -n $NEXT_HOST ]]; then nextdns_status; fi
}
apply_provider() {
    local key=$1 action=$2 ips=$3
    [[ -n $ips ]] || { fail "Sem endereços utilizáveis."; return 1; }
    case $PROTO in
        dot) [[ ${TLS[$key]} != - ]] || { fail "DoT indisponível."; return 1; } ;;
        doh) [[ ${HTTPS[$key]} != - ]] || { fail "DoH indisponível."; return 1; } ;;
        classic)
            [[ ${TLS[$key]} != *.dns.nextdns.io && ${HTTPS[$key]} != https://dns.nextdns.io/?* ]] ||
                { fail "O perfil individual exige DoT ou DoH."; return 1; } ;;
    esac
    change_dns "$PROTO" "$key" "$ips" "$action"
}

