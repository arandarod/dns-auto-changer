#!/usr/bin/bash -p
set -euo pipefail
export PATH=/usr/bin:/usr/sbin:/bin:/sbin LC_ALL=C
umask 077
root=""
if (( $# )); then
    [[ $# == 2 && $1 == --destdir && $2 == /* && $2 != / ]] || exit 2
    root=$(realpath -m "$2")
    [[ $root != / ]] || exit 2
elif (( EUID != 0 )); then
    echo 'Execute sudo ./uninstall.sh' >&2; exit 1
fi

app=$root/usr/local/bin/dns-auto-changer
lib=$root/usr/local/lib/dns-auto-changer
base=$root/var/lib/dns-auto-changer
if [[ -z $root && -x $app ]]; then
    "$app" --schedule off
    # shellcheck source=lib/network.sh
    source "$lib/network.sh"
    active=$(nm -f UUID connection show --active)
    for backup in "$base"/private/*/original/data; do
        [[ -f $backup ]] || continue
        dir=${backup%/original/data}
        UUID=${dir##*/}
        valid_uuid "$UUID" || exit 1
        answer=""
        if [[ -t 0 ]]; then read -r -p "Restaurar o DNS original de $UUID? [s/N] " answer || :; fi
        if [[ $answer =~ ^[sS]([iI][mM])?$ ]]; then
            if grep -Fxq "$UUID" <<<"$active"; then
                "$app" --restore "$UUID"
            else
                mapfile -t data <"$backup"
                (( ${#data[@]} == ${#DNS_FIELDS[@]} )) || exit 1
                args=()
                for i in "${!DNS_FIELDS[@]}"; do args+=("${DNS_FIELDS[i]}" "${data[i]}"); done
                modify_profile "${args[@]}"
                CONNECTION=$dir SERVICE=dns-auto-changer-doh@$UUID.service
                stop_proxy
                rm -f -- "$base/$UUID.managed"
            fi
        fi
        if [[ -e $dir/proxy.toml ]]; then
            echo 'A conexão ainda depende do proxy DoH. Restaure-a antes da remoção.' >&2
            exit 1
        fi
    done
fi
rm -f -- "$app" "$root/usr/local/share/applications/dns-auto-changer.desktop" \
    "$root/etc/logrotate.d/dns-auto-changer" "$root/etc/systemd/system/dns-auto-changer-doh@.service" \
    "$lib"/{interface.sh,network.sh,benchmark.sh,records.py,measure.py,doh.py}
rmdir "$lib" 2>/dev/null || :
if [[ -z $root ]]; then systemctl daemon-reload; fi
echo 'Aplicativo removido. Configurações, logs e backups preservados.'

