#!/usr/bin/bash
# O root gerencia somente a própria entrada, identificada por marcador ou comando exato.
update_setting() {
    local key=$1 val=$2 tmp
    tmp=$(mktemp "$CONF/.config.XXXXXXXX") || return 1
    sed "s/^$key=.*/$key=$val/" "$CONF/config.conf" >"$tmp" &&
        chmod 0644 "$tmp" && mv -fT "$tmp" "$CONF/config.conf"
}
set_automatic() {
    local value
    case $1 in on) value=true ;; off) value=false ;; *) return 2 ;; esac
    update_setting AUTO_APPLY "$value" || return 1
    log_event "Aplicação automática $1."
    if [[ $value == true ]]; then echo "Aplicação automática ativada."
    else echo "Aplicação automática desativada."; fi
}
schedule() {
    local interval=$1 expr old=${CFG[BENCHMARK_INTERVAL]}
    [[ $interval == off ]] || valid_interval "$interval" || { fail "Intervalo inválido."; return 2; }
    if ! crontab -l >"$WORK/before" 2>"$WORK/cronerr"; then
        grep -q '^no crontab for ' "$WORK/cronerr" || { fail "Falha ao ler o Crontab."; return 1; }
        : >"$WORK/before"
    fi
    awk -v app="$APP" '!($1 !~ /^#/ && $6==app && $7=="--auto" &&
        (NF==7 || (NF==9 && $8=="#" && $9=="dns-auto-changer")))' \
        "$WORK/before" >"$WORK/after" || return 1
    if [[ $interval != off ]]; then
        expr="*/$interval"
        [[ $interval != 60 ]] || expr=0
        printf '%s * * * * %s --auto # dns-auto-changer\n' "$expr" "$APP" >>"$WORK/after"
        update_setting BENCHMARK_INTERVAL "$interval" || return 1
    fi
    if ! cmp -s "$WORK/before" "$WORK/after" && ! crontab "$WORK/after"; then
        if [[ $interval != off ]]; then update_setting BENCHMARK_INTERVAL "$old"; fi
        fail "Falha ao gravar o Crontab."; return 1
    fi
    log_event "Crontab $interval."
    if [[ $interval == off ]]; then echo "Agendamento removido."
    else
        echo "Agendado a cada $interval minutos."
        systemctl is-active --quiet crond || echo "Atenção! O serviço crond está inativo."
    fi
}

DIALOG_REF=()
dialog() { LC_ALL=pt_BR.UTF-8 kdialog --title 'DNS Auto Changer' "$@"; }
progress() {
    (( ${#DIALOG_REF[@]} )) || return 0
    local canceled
    canceled=$(qdbus-qt6 "${DIALOG_REF[@]}" wasCancelled 2>/dev/null) || return 1
    [[ $canceled != true ]] || return 1
    qdbus-qt6 "${DIALOG_REF[@]}" org.freedesktop.DBus.Properties.Set \
        org.kde.kdialog.ProgressDialog value "$1" >/dev/null
}
gui_benchmark() {
    local ref rc
    take_lock || { dialog --error 'Outra operação está em andamento.'; return; }
    if ! ref=$(dialog --progressbar "Medindo os servidores ($PROTO)…" 100); then
        unlock; return 1
    fi
    read -ra DIALOG_REF <<<"$ref"
    qdbus-qt6 "${DIALOG_REF[@]}" showCancelButton true >/dev/null
    benchmark 2>"$WORK/error"
    rc=$?
    qdbus-qt6 "${DIALOG_REF[@]}" close >/dev/null 2>&1 || :
    DIALOG_REF=()
    unlock
    if (( rc == 0 )); then
        dialog --geometry 1170x650 --textbox "$WORK/report"
    else
        dialog --error "Medição cancelada ou interrompida. $(<"$WORK/error")"
    fi
}
admin() {
    local msg
    [[ $SELF == "$APP" ]] || { dialog --error 'Instale o aplicativo primeiro.'; return; }
    if msg=$(pkexec "$APP" "$@" 2>&1); then dialog --msgbox "$msg"
    else dialog --error "Operação cancelada ou não concluída. $msg"; fi
}
gui_manual() {
    local key item options=()
    local -A labels=([none]="sem filtro" [privacy]="privacidade" [security]="segurança"
                     [content]="conteúdo" [custom]="personalizado" [isp]="operadora")
    for key in "${!IPS[@]}"; do
        [[ -n $(usable_ips "${IPS[$key]}") ]] || continue
        [[ $PROTO != dot || ${TLS[$key]} != - ]] || continue
        [[ $PROTO != doh || ${HTTPS[$key]} != - ]] || continue
        options+=("$key" "${NAMES[$key]} (${labels[${CATS[$key]}]})")
    done
    (( ${#options[@]} )) || { dialog --sorry 'Sem provedores compatíveis.'; return; }
    item=$(dialog --menu "Escolha o provedor ($PROTO)" "${options[@]}") || return
    dialog --warningyesno "Aplicar ${NAMES[$item]} no enlace? Pode contornar os filtros globais." &&
        admin --apply "$item"
}
gui_schedule() {
    local interval
    interval=$(dialog --inputbox "Intervalo em minutos (1, 2, 3, 4, 5, 6, 10, 12, 15, 20, 30 ou 60)." \
        "${CFG[BENCHMARK_INTERVAL]}") || return
    valid_interval "$interval" || { dialog --sorry 'Escolha um dos intervalos disponíveis.'; return; }
    admin --schedule "$interval"
}
gui() {
    (( EUID != 0 )) || { echo 'Abra a interface como usuário comum.' >&2; return 1; }
    local action summary last toggle button
    while true; do
        load_settings || { dialog --error 'Configuração inválida.'; return 1; }
        if detect_network; then
            summary=$(show_status)
            last=$(last_report | sed -n '3p')
            summary+=$'\n'"Último teste • ${last:-sem registro}"
        else
            summary="Sem conexão Wi-Fi ou Ethernet disponível para medição."
            UUID=""
        fi
        toggle=on button='Ativar aplicação automática'
        if [[ ${CFG[AUTO_APPLY]} == true ]]; then toggle=off button='Desativar aplicação automática'; fi
        action=$(dialog --cancel-label 'Fechar' --menu "$summary" \
            test 'Iniciar benchmark' best 'Aplicar o mais rápido' manual 'Escolher provedor' \
            restore 'Restaurar DNS original' dhcp 'Voltar ao DNS automático (DHCP/RA)' \
            cron 'Configurar intervalo do Crontab' remove 'Remover agendamento' toggle "$button" \
            last 'Ver último ranking' history 'Consultar histórico') || return 0
        case $action in
            cron) gui_schedule; continue ;;
            remove) admin --schedule off; continue ;;
            toggle) admin --automatic "$toggle"; continue ;;
            history)
                : >"$WORK/history"
                if [[ -n $UUID && -r $BASE/$UUID.history ]]; then
                    echo 'Medições administrativas desta conexão' >>"$WORK/history"
                    cat "$BASE/$UUID.history" >>"$WORK/history"
                fi
                if [[ -s $LOG ]]; then
                    echo 'Medições locais' >>"$WORK/history"
                    tail -n 1500 "$LOG" >>"$WORK/history"
                fi
                if [[ -s $WORK/history ]]; then dialog --geometry 1170x650 --textbox "$WORK/history"
                else dialog --msgbox 'Sem medições registradas.'; fi
                continue ;;
        esac
        [[ -n $UUID ]] || { dialog --sorry 'Sem conexão ativa.'; continue; }
        case $action in
            test) gui_benchmark ;;
            best) dialog --warningyesno 'Medir novamente e aplicar o vencedor? Pode contornar os filtros globais.' &&
                      admin --apply fastest ;;
            manual) gui_manual ;;
            restore) admin --restore ;;
            dhcp) admin --dhcp ;;
            last) last_report >"$WORK/last"; dialog --geometry 1170x650 --textbox "$WORK/last" ;;
        esac
    done
}

