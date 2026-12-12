#!/usr/bin/bash -p
set -euo pipefail
export PATH=/usr/bin:/usr/sbin:/bin:/sbin LC_ALL=C
umask 022
cd -- "$(dirname -- "$(readlink -f -- "$0")")"
root=""
if (( $# )); then
    [[ $# == 2 && $1 == --destdir && $2 == /* && $2 != / ]] || exit 2
    root=$(realpath -m "$2")
    [[ $root != / ]] || exit 2
elif (( EUID != 0 )); then
    echo 'Execute sudo ./install.sh' >&2; exit 1
fi
confirm() {
    local response
    [[ -t 0 ]] && read -r -p "$1 [s/N] " response && [[ $response =~ ^[sS]([iI][mM])?$ ]]
}
if [[ -z $root ]]; then
    packages=()
    for pair in bash:bash nmcli:NetworkManager resolvectl:systemd-resolved busctl:systemd \
        dig:bind-utils ip:iproute awk:gawk flock:util-linux-core pkexec:polkit \
        kdialog:kdialog qdbus-qt6:qt6-qttools crontab:cronie logrotate:logrotate \
        python3:python3 curl:curl shuf:coreutils cmp:diffutils; do
        command -v "${pair%:*}" >/dev/null || packages+=("${pair#*:}")
    done
    if (( ${#packages[@]} )); then
        confirm "Instalar dependências ausentes (${packages[*]})?" || exit 1
        dnf install -y "${packages[@]}"
    fi
    dig -h 2>&1 | grep 'keepopen' >/dev/null || { echo 'dig sem suporte a +keepopen.' >&2; exit 1; }
    dig -h 2>&1 | grep 'tls-hostname' >/dev/null || { echo 'dig sem suporte a DoT.' >&2; exit 1; }
    extra=()
    python3 -I -c 'import dns.message' 2>/dev/null || extra+=(python3-dns)
    command -v dnscrypt-proxy >/dev/null || extra+=(dnscrypt-proxy)
    if (( ${#extra[@]} )); then
        if confirm "Instalar suporte opcional a DoH (${extra[*]})?"; then dnf install -y "${extra[@]}"
        else echo 'DoH parcial ou indisponível. Consulte o README.'; fi
    fi
fi

config=$root/etc/dns-auto-changer
lib=$root/usr/local/lib/dns-auto-changer
base=$root/var/lib/dns-auto-changer
app=$root/usr/local/bin/dns-auto-changer
install -d -m 0755 "$config" "$lib" "$base"
install -d -m 0700 "$base/private"
for file in config.conf providers.conf; do
    if [[ ! -e $config/$file ]]; then install -m 0644 "$file" "$config/$file"; fi
done
install -m 0644 lib/*.sh lib/*.py "$lib/"
install -Dm 0755 dns-auto-changer "$app"
install -Dm 0644 dns-auto-changer.desktop "$root/usr/local/share/applications/dns-auto-changer.desktop"
install -Dm 0644 dns-auto-changer-doh@.service "$root/etc/systemd/system/dns-auto-changer-doh@.service"
install -Dm 0644 dns-auto-changer.logrotate "$root/etc/logrotate.d/dns-auto-changer"
log=$root/var/log/dns-auto-changer.log
if [[ ! -e $log ]]; then install -Dm 0600 /dev/null "$log"; fi
if [[ -n $root ]]; then echo "Instalação de teste em $root."; exit 0; fi
chown -R root:root "$base" "$lib" "$config"
chmod go-w "$config/config.conf" "$config/providers.conf"
chmod 0600 "$log"
if command -v restorecon >/dev/null; then
    restorecon -R "$app" "$base" "$lib" "$config" "$log" /etc/systemd/system/dns-auto-changer-doh@.service
fi
systemctl daemon-reload
echo "Instalado em $app. O DNS global do NextDNS não será alterado."
echo 'O DNS da conexão poderá responder fora dos filtros globais.'
interval=$(awk -F= '$1=="BENCHMARK_INTERVAL"{print $2}' "$config/config.conf")
if confirm "Agendar --auto no Crontab do root a cada $interval min, respeitando AUTO_APPLY?"; then
    "$app" --schedule "$interval"
    if ! systemctl is-active --quiet crond && confirm 'Habilitar e iniciar crond?'; then
        systemctl enable --now crond
    fi
fi

