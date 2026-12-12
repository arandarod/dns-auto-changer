#!/usr/bin/bash
# O arquivo de plano e as respostas brutas são privados e temporários.
plan_set() {
    local proto=$1 key=$2 listing=$3 endpoint=$4 item ip sni items identity
    [[ $proto =~ ^(dot|doh|classic)$ ]] || return 0
    listing=$(usable_ips "$listing")
    IFS=, read -ra items <<<"$listing"
    for item in "${items[@]}"; do
        ip=${item%%#*} sni=$endpoint
        if [[ $proto == dot && $item == *'#'* ]]; then sni=${item#*#}; fi
        identity="$proto|$ip|$sni"
        if [[ ! -v IDs[$identity] ]]; then
            (( ++SEQ ))
            IDs[$identity]=$SEQ
        fi
        printf '%s|%s|%s|%s|%s\n' "${IDs[$identity]}" "$proto" "$key" "$ip" "$sni" >>"$WORK/plan" || return 1
    done
}
make_plan() {
    local key endpoint requested=${1:-}
    local -A IDs=()
    SEQ=0
    : >"$WORK/plan"
    for key in "${!IPS[@]}"; do
        [[ -z $requested || $key == "$requested" ]] || continue
        case $PROTO in
            classic)
                # Um perfil NextDNS particular usa SNI ou caminho HTTPS, não um IP compartilhado.
                [[ ${TLS[$key]} != *.dns.nextdns.io && ${HTTPS[$key]} != https://dns.nextdns.io/?* ]] || continue
                endpoint=- ;;
            dot) endpoint=${TLS[$key]}; [[ $endpoint != - ]] || continue ;;
            doh) endpoint=${HTTPS[$key]}; [[ $endpoint != - ]] || continue ;;
        esac
        plan_set "$PROTO" "$key" "${IPS[$key]}" "$endpoint" || return 1
    done
    if [[ -n $requested ]]; then
        (( SEQ > 0 )) || fail "Provedor indisponível em $PROTO."
        return
    fi
    if [[ $LINK_PROTO == doh ]]; then
        plan_set doh current "$OWN_IPS" "${HTTPS[$OWN]}" || return 1
    else
        plan_set "$LINK_PROTO" current "$LINK" - || return 1
    fi
    plan_set "$GLOBAL_PROTO" global "$GLOBAL" - || return 1
    (( SEQ > 0 )) || fail "Sem endereços utilizáveis para as famílias habilitadas."
}

run_plan() {
    local entry id pid done_count=0 batch=() failed=0
    awk -F'|' '!seen[$1]++' "$WORK/plan" | shuf >"$WORK/order" || return 1
    : >"$WORK/results" || return 1
    # Um mesmo IP, transporte e endpoint só são consultados uma vez.
    while IFS= read -r entry; do
        id=${entry%%|*}
        python3 -I "$LIB/measure.py" "${CFG[QUERIES_PER_SERVER]}" "${CFG[QUERY_TIMEOUT]}" \
            <<<"$entry" >"$WORK/q.$id" &
        batch+=("$!")
        if (( ${#batch[@]} == 8 || done_count + ${#batch[@]} == SEQ )); then
            for pid in "${batch[@]}"; do
                wait "$pid" || failed=1
                (( ++done_count ))
                if (( !failed )); then progress "$((100*done_count/SEQ))" || failed=1; fi
            done
            (( !failed )) || return 1
            batch=()
        fi
    done <"$WORK/order"
    (( done_count == SEQ )) || return 1
    for ((id=1; id<=SEQ; ++id)); do cat "$WORK/q.$id" >>"$WORK/results" || return 1; done
}

category_ok() {
    local candidate=$1 key address list current_filter=no
    [[ ${CFG[PROVIDER_CATEGORY]} == all || ${CATS[$candidate]} == "${CFG[PROVIDER_CATEGORY]}" ]] || return 1
    [[ ${CATS[$candidate]} == none || ${CATS[$candidate]} == isp || ${CATS[$candidate]} == custom ]] || return 0
    [[ ${CFG[ALLOW_FILTER_DOWNGRADE]} == false ]] || return 0
    IFS=, read -ra list <<<"${OWN_IPS:-$LINK}"
    for key in "${!IPS[@]}"; do
        [[ ${CATS[$key]} =~ ^(security|privacy|content)$ ]] || continue
        for address in "${list[@]}"; do
            if [[ ,${IPS[$key]}, == *",${address%%#*},"* ]]; then current_filter=yes; fi
        done
    done
    [[ $current_filter == no ]]
}
pick_winner() {
    local mode=$1 requested=${2:-} proto key ip hot cold avg fails pct stable details
    WINNER="" WIN_SCORE="" WIN_IPS=""
    while IFS='|' read -r proto key ip hot cold avg fails pct stable details; do
        [[ $proto == "$PROTO" && $stable == 1 && $key != current && $key != global ]] || continue
        [[ -z $requested || $key == "$requested" ]] || continue
        if [[ $mode == auto ]]; then
            [[ $fails == 0 ]] || continue
            category_ok "$key" || continue
        fi
        if [[ -z $WINNER ]]; then
            WINNER=$key WIN_SCORE=$avg WIN_IPS=$ip
        elif [[ $key == "$WINNER" && $ip != "$WIN_IPS" && $fails == 0 ]]; then
            # O NetworkManager separa IPv4 e IPv6 e não garante a ordem entre famílias.
            if [[ $PROTO == doh || ( $ip == *:* && $WIN_IPS == *:* ) ||
                                  ( $ip != *:* && $WIN_IPS != *:* ) ]]; then
                WIN_IPS+=",$ip"
                break
            fi
        fi
    done <"$WORK/scores"
    [[ -n $WINNER ]]
}
current_score() {
    local active=$LINK_CURRENT
    if [[ $LINK_PROTO == doh ]]; then
        # O proxy "first" escolhe o mais rápido pelo seu próprio estimador.
        # Usar a melhor referência saudável é a comparação conservadora.
        awk -F'|' '$2=="current" {if (!seen++) first=$6" "$7; if (!$7) {print $6, $7; ok=1; exit}}
                   END {if (!ok && seen) print first}' "$WORK/scores"
    else
        if [[ $active == - ]]; then active=${LINK%%,*}; active=${active%%#*}; fi
        awk -F'|' -v ip="$active" '$2=="current" && $3==ip {print $6, $7; exit}' "$WORK/scores"
    fi
}

make_report() {
    local proto key ip hot cold avg fails pct stable timeouts invalid errors previous="" note number=0
    printf '%s • %s • %s • protocolo selecionado %s\n' "$(now)" "$DEVICE" "$UUID" "$PROTO"
    printf 'DNS do enlace %s (%s) • global %s (%s)\n' "$(plain_ips "$LINK")" "$LINK_PROTO" \
        "$(plain_ips "$GLOBAL")" "$GLOBAL_PROTO"
    if [[ $GLOBAL != - && -n $NEXT_HOST ]]; then
        echo "O enlace pode responder fora dos filtros do NextDNS global."
    fi
    if pick_winner manual; then
        printf 'Vencedor (%s) %s • %s ms • IP %s\n' "$PROTO" "${NAMES[$WINNER]}" "$WIN_SCORE" "${WIN_IPS%%,*}"
        if [[ $WIN_IPS == *,* ]]; then printf 'Reserva do mesmo provedor • %s\n' "${WIN_IPS#*,}"
        else echo 'Sem segundo IP estável e compatível para reserva.'; fi
    else
        echo "Sem vencedor estável para $PROTO."
    fi
    if pick_winner auto; then
        printf 'Candidato automático • %s • %s\n' "${NAMES[$WINNER]}" "$WIN_IPS"
    fi
    while IFS='|' read -r proto key ip hot cold avg fails pct stable timeouts invalid errors; do
        if [[ $previous != "$proto" ]]; then
            previous=$proto number=0
            printf '\n%s • medianas e média em ms • T/I/E = timeout/inválida/erro\n' "$proto"
            printf '%-3s %-25s %-23s %8s %9s %9s %8s  %s\n' '#' 'Provedor' 'Endereço' 'Cache' 'Reduzido' 'Média' 'Falhas' 'T/I/E'
        fi
        if [[ $stable != 1 ]]; then note='×'
        elif [[ $key == current || $key == global ]]; then note='•'
        else (( ++number )); note=$number; fi
        if [[ ( $key == current && $ip == "$LINK_CURRENT" ) || ( $key == global && $ip == "$GLOBAL_CURRENT" ) ]]; then
            note+='*'
        fi
        printf '%-3s %-25s %-23s %8s %9s %9s %7s%%  %s/%s/%s  [%s]\n' "$note" "${NAMES[$key]}" \
            "$ip" "$hot" "$cold" "$avg" "$pct" "$timeouts" "$invalid" "$errors" "$key"
    done <"$WORK/scores"
    echo '× instável, excluído   • referência   * em uso pelo resolved'
}

publish_report() {
    local tmp dest=$STATE/$UUID.last
    tmp=$(mktemp "$STATE/.report.XXXXXXXX") || return 1
    cat "$WORK/report" >"$tmp" || return 1
    if (( EUID == 0 )); then chmod 0644 "$tmp" || return 1; fi
    mv -f -- "$tmp" "$dest" && cat "$WORK/report" >>"$LOG" || return 1
    if (( EUID == 0 )); then
        local history=$STATE/$UUID.history
        tmp=$(mktemp "$STATE/.history.XXXXXXXX") || return 1
        if [[ -r $history ]]; then tail -n 1000 "$history" >"$tmp" || return 1; fi
        cat "$WORK/report" >>"$tmp" && chmod 0644 "$tmp" && mv -f -- "$tmp" "$history" || return 1
    fi
}
last_report() {
    local report=$STATE/$UUID.last
    if [[ $BASE/$UUID.last -nt $report ]]; then report=$BASE/$UUID.last; fi
    if [[ -r $report ]]; then printf '\nÚltimo benchmark\n'; cat "$report"
    else echo 'Nenhum benchmark registrado para esta conexão.'; fi
}
benchmark() {
    local requested=${1:-}
    if [[ $PROTO == doh || ( -z $requested && $LINK_PROTO == doh ) ]] && ! python3 -I -c 'import dns.message' 2>/dev/null; then
        fail "Para medir DoH instale o pacote python3-dns."; return 1
    fi
    make_plan "$requested" || return 1
    run_plan || return 1
    records score "$WORK/plan" "$WORK/results" "${CFG[QUERIES_PER_SERVER]}" "${CFG[MAX_FAILURE_PERCENT]}" |
        sort -s -t'|' -k1,1 -k9,9nr -k6,6n -k2,2 >"$WORK/scores" || return 1
    [[ -z $requested ]] || return 0
    make_report >"$WORK/report" && publish_report || return 1
    return 0
}

improved() {
    awk -v old="$1" -v new="$2" -v percent="${CFG[MIN_IMPROVEMENT_PERCENT]}" \
        -v ms="${CFG[MIN_IMPROVEMENT_MS]}" 'BEGIN {
        a=int(old*1000+0.5); b=int(new*1000+0.5)
        exit !(a>b && (a-b)>=ms*1000 && (a-b)*100>=a*percent)
    }'
}
automatic() {
    local reason baseline old fails
    if ! reason=$(check_policy auto); then log_event "Mantido. $reason"; return 0; fi
    benchmark || { fail "Benchmark interrompido."; return 1; }
    if [[ ${CFG[AUTO_APPLY]} != true ]]; then log_event 'Mantido. Aplicação desativada.'; return 0; fi
    if ! pick_winner auto; then log_event 'Mantido. Nenhum candidato autorizado sem falhas.'; return 0; fi
    baseline=$(current_score) || return 1
    if [[ -z $baseline ]]; then log_event 'Mantido. DNS atual não mensurável.'; return 0; fi
    read -r old fails <<<"$baseline"
    if (( fails > 0 )); then reason="falhas no DNS do enlace"
    elif [[ $LINK_PROTO != "$PROTO" ]]; then log_event 'Mantido. Protocolos diferentes, sem comparação direta.'; return 0
    elif improved "$old" "$WIN_SCORE"; then reason="melhora de $old para $WIN_SCORE ms"
    else log_event "Mantido. Melhora insuficiente ($old para $WIN_SCORE ms)."; return 0; fi
    if [[ $WINNER == "$OWN" && $PROTO == "$LINK_PROTO" && $WIN_IPS == "$OWN_IPS" ]] ||
       [[ $PROTO == classic && $LINK_PROTO == classic && $WIN_IPS == "$LINK" ]]; then
        log_event 'Mantido. Vencedor já configurado.'; return 0
    fi
    log_event "Selecionado $WINNER ($WIN_IPS) por $reason."
    apply_provider "$WINNER" auto "$WIN_IPS"
}

