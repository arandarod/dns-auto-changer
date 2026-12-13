#!/usr/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if (( EUID != 0 )); then exec unshare --user --map-root-user -- bash tests/run.sh; fi
export FIX
FIX=$(mktemp -d /tmp/dac-test.XXXXXXXX)
trap 'rm -rf -- "$FIX"' EXIT
trap 'echo "Erro na linha $LINENO" >&2; tail -n 5 "$FIX/root/var/log/dns-auto-changer.log" >&2 || :' ERR
root=$FIX/root
mkdir -p "$FIX/bin"
for cmd in nmcli resolvectl getent ip busctl crontab dig curl sleep systemctl dnscrypt-proxy; do
    ln -s "$PWD/tests/mock" "$FIX/bin/$cmd"
done
cp tests/doh_fixture.py "$FIX/"
runtime=$(dirname "$(command -v python3)")
pass() { printf 'OK • %s\n' "$*"; }
reject() {
    if "$@" >/dev/null 2>&1; then echo "Sucesso inesperado em $1" >&2; exit 1; fi
}
./install.sh --destdir "$root"
config=$root/etc/dns-auto-changer/config.conf
providers=$root/etc/dns-auto-changer/providers.conf
echo '# conservar' >>"$config"
./install.sh --destdir "$root"
grep -q conservar "$config"
app=$root/usr/local/bin/dns-auto-changer
lib=$root/usr/local/lib/dns-auto-changer
log=$root/var/log/dns-auto-changer.log
base=$root/var/lib/dns-auto-changer
uuid=11111111-2222-3333-4444-555555555555
back=$base/private/$uuid
# Redirecionamento limitado à cópia instalada em diretório descartável.
sed -i -e "s|PATH=/usr/bin|PATH=$FIX/bin:$runtime:/usr/bin|" \
    -e "s|=/usr/local/|=$root/usr/local/|g;s|=/etc/dns-|=$root/etc/dns-|g;s|=/var/|=$root/var/|g" "$app"
sed -i "s|/etc/systemd/|$root/etc/systemd/|g" "$lib/network.sh"
grep -Fq "APP=$app" "$app"
grep -Fq "PATH=$FIX/bin:" "$app"
[[ $(stat -c %a "$base/private") == 700 && $(stat -c %a "$log") == 600 ]]
pass 'Instalação idempotente e permissões'
# Estatística em microssegundos. Um pico não deve distorcer a mediana.
printf '%s\n' '1|dot|demo|192.0.2.1|dns.example.org' >"$FIX/plan"
for value in 10000 1000 8000 2000000 3000; do echo "1 hot $value"; done >"$FIX/query"
for value in 4000 12000 14000 16000 20000; do echo "1 cold $value"; done >>"$FIX/query"
python3 -I lib/records.py score "$FIX/plan" "$FIX/query" 10 0 >"$FIX/stats"
grep -Fq 'demo|192.0.2.1|8.000|14.000|11.000|0|0.0|1' "$FIX/stats"
(
    # shellcheck source=lib/benchmark.sh
    source lib/benchmark.sh
    declare -A CFG=([MIN_IMPROVEMENT_PERCENT]=15 [MIN_IMPROVEMENT_MS]=5
                    [PROVIDER_CATEGORY]=all [ALLOW_FILTER_DOWNGRADE]=false)
    improved 40 34
    improved 20 15
    reject improved 20 16
    reject improved 100 94
    reject improved 100 85.001
    declare -A IPS=([secure]=9.9.9.9 [free]=1.1.1.1)
    declare -A CATS=([secure]=security [free]=none)
    LINK='9.9.9.9#dns.quad9.net'
    reject category_ok free
    CFG[ALLOW_FILTER_DOWNGRADE]=true
    category_ok free
    CFG[PROVIDER_CATEGORY]=security
    reject category_ok free
)
pass 'Mediana com pico, média, limites simultâneos e proteção de categorias'
cat >"$FIX/original" <<'PROFILE'
ipv4.dns:
ipv4.ignore-auto-dns:no
ipv4.dns-priority:0
ipv4.dns-search:
ipv6.dns:
ipv6.ignore-auto-dns:no
ipv6.dns-priority:0
ipv6.dns-search:
connection.dns-over-tls:-1
ipv4.method:auto
ipv6.method:auto
connection.zone:
connection.permissions:
PROFILE
cp "$FIX/original" "$FIX/profile"
echo 'a1b2c3.dns.nextdns.io' >"$FIX/sni"
echo 802-11-wireless >"$FIX/type"
echo 40000 >"$FIX/latency"
sed -i 's/QUERIES_PER_SERVER=10/QUERIES_PER_SERVER=2/' "$config"
head -n 4 "$providers" >"$FIX/p"
cp "$FIX/p" "$providers"
"$app" --status >"$FIX/out"
grep -q 'Wi-Fi' "$FIX/out"
grep -q 'NextDNS detectado' "$FIX/out"
echo 802-3-ethernet >"$FIX/type"
"$app" --status >"$FIX/out"
grep -q Ethernet "$FIX/out"
pass 'Wi-Fi e Ethernet, UUID, DNS global e enlace'
cp "$config" "$FIX/good"
echo "TEST=\$(touch $FIX/bad)" >>"$config"
reject "$app" --status
[[ ! -e $FIX/bad ]]
cp "$FIX/good" "$config"
echo 'bad|Teste|security|999.1.1.1|-|-|-' >>"$providers"
reject "$app" --status
[[ ! -e $FIX/bad ]]
cp "$FIX/p" "$providers"
reject "$app" --apply "\$(exit 1)"
reject "$app" --benchmark other
reject "$app" --schedule 0
pass 'Configuração, IPs e argumentos inválidos'
grep -q 'em paralelo' "$FIX/out"
touch "$FIX/globalroot"
"$app" --status >"$FIX/out"
grep -q 'NextDNS prioritário' "$FIX/out"
for protection in offline vpn split linkroot; do
    touch "$FIX/$protection"
    "$app" --auto
    rm "$FIX/$protection"
done
echo 'privado.exemplo.net' >"$FIX/sni"
"$app" --auto
echo 'a1b2c3.dns.nextdns.io' >"$FIX/sni"
sed -i 's/^ipv4.dns:$/ipv4.dns:9.9.9.9/' "$FIX/profile"
"$app" --auto
cp "$FIX/original" "$FIX/profile"
echo '802-1x.eap:tls' >>"$FIX/profile"
"$app" --auto
cp "$FIX/original" "$FIX/profile"
[[ ! -e $FIX/diglog && ! -e $FIX/changes ]]
pass 'Sem conexão, VPN, split DNS, DNS privado, rede corporativa'
exec {lock}<"$app"
flock -n "$lock"
reject "$app" --auto
exec {lock}<&-
pass 'Concorrência com flock'
echo '1 2 * * * /usr/bin/true' >"$FIX/cron"
"$app" --schedule 30
"$app" --schedule 30
"$app" --schedule 15
[[ $(wc -l <"$FIX/cron") == 2 ]]
grep -Fq '*/15 ' "$FIX/cron"
"$app" --schedule off
"$app" --schedule off
[[ $(cat "$FIX/cron") == '1 2 * * * /usr/bin/true' ]]
pass 'Crontab sem duplicações, alteração e remoção'
"$app" --benchmark >"$FIX/results"
grep -Fq 'Vencedor (dot) Cloudflare • 11.000 ms • IP 1.1.1.1' "$FIX/results"
[[ $(wc -l <"$FIX/batches") == 6 && $(wc -l <"$FIX/diglog") == 18 ]]
grep -Fq '+keepopen' "$FIX/batches"
pass 'Um processo dig por destino, TLS persistente, aquecimento descartado e CNAME válido'
[[ ! -e $FIX/changes ]]
reject grep -q ':' "$FIX/diglog"
touch "$FIX/v6"
"$app" --benchmark >/dev/null
grep -q '@2606:' "$FIX/diglog"
rm "$FIX/v6"
pass 'Ranking, leitura sem aplicação e detecção IPv6'
touch "$FIX/slow_backup"
"$app" --benchmark >"$FIX/results"
grep -Fq 'Vencedor (dot) Cloudflare • 11.000 ms • IP 1.1.1.1' "$FIX/results"
grep -q "NextDNS prioritário" "$FIX/results"
grep -Fq '301.000' "$FIX/results"
rm "$FIX/slow_backup"
pass 'O IP lento não altera a nota do primário'
touch "$FIX/timeout" "$FIX/unreachable" "$FIX/junk"
"$app" --benchmark >"$FIX/results"
grep -Fq 'Vencedor (dot) Google Public DNS • 21.000 ms • IP 8.8.8.8' "$FIX/results"
grep -q 'Sem segundo IP' "$FIX/results"
grep -Fq '2/0/0' "$FIX/results"
grep -Fq '0/0/2' "$FIX/results"
rm "$FIX/timeout" "$FIX/unreachable"
"$app" --benchmark >"$FIX/results"
grep -q 'Vencedor (dot) Cloudflare' "$FIX/results"
grep -q 'Sem segundo IP' "$FIX/results"
rm "$FIX/junk"
pass 'Timeout, resposta inválida, indisponibilidade e exclusão'
echo 13000 >"$FIX/latency"
"$app" --auto
[[ ! -e $FIX/changes ]]
"$app" --automatic off
echo 40000 >"$FIX/latency"
"$app" --auto
[[ ! -e $FIX/changes ]]
"$app" --automatic on
env -i FIX="$FIX" PATH=/usr/bin "$app" --auto >"$FIX/quiet" 2>&1
[[ ! -s $FIX/quiet && -f $back/original/data ]]
grep -Fq '1.1.1.1#one.one.one.one,1.0.0.1#one.one.one.one' "$FIX/profile"
grep -q 'connection.dns-over-tls:2' "$FIX/profile"
[[ ! -e $FIX/forbidden ]]
reject grep -R -q a1b2c3 "$base" "$log" "$FIX/out" "$FIX/results"
cp "$back/original/data" "$FIX/first"
rm "$FIX/globalroot"
pass 'Troca automática no ambiente reduzido do Cron, sem modificar o NextDNS global'
touch "$FIX/slow_backup"
: >"$FIX/diglog"
"$app" --auto
[[ $(grep -c '^@1.1.1.1$' "$FIX/diglog") == 3 ]]
[[ $(grep -c '^reapply' "$FIX/changes") == 1 ]]
echo 1.0.0.1 >"$FIX/active"
"$app" --auto
grep -q 'Vencedor já configurado' "$log"
rm "$FIX/active" "$FIX/slow_backup"
pass 'Referência do resolved por IP ativo e reutilização de amostras'
touch "$FIX/slow"
"$app" --auto
grep -Fq 'ipv4.dns:1.0.0.1#one.one.one.one,1.1.1.1#one.one.one.one' "$FIX/profile"
rm "$FIX/slow"
pass 'Reordenação quando o IP de reserva é o mais rápido'
touch "$FIX/timeout"
"$app" --apply fastest
grep -Fxq 'ipv4.dns:1.0.0.1#one.one.one.one' "$FIX/profile"
touch "$FIX/junk" "$FIX/unreachable"
"$app" --apply fastest
grep -Fxq 'ipv4.dns:8.8.8.8#dns.google' "$FIX/profile"
rm "$FIX/timeout" "$FIX/junk" "$FIX/unreachable"
pass 'Reserva instável omitida e escolha do próximo provedor elegível'
"$app" --apply google
cmp "$back/original/data" "$FIX/first"
cp "$FIX/profile" "$FIX/google"
echo '1.0.0.1' >"$FIX/active"
reject "$app" --apply cloudflare
rm "$FIX/active"
cmp "$FIX/google" "$FIX/profile"
pass 'Rollback quando o resolved não confirma o primário medido'
touch "$FIX/invalid"
reject "$app" --apply cloudflare
cmp "$FIX/google" "$FIX/profile"
grep -q 'Rollback executado' "$log"
rm "$FIX/invalid"
"$app" --restore
cmp "$FIX/original" "$FIX/profile"
pass 'Backup por UUID, rollback e restauração'
echo 11000 >"$FIX/latency"
touch "$FIX/fail_current"
"$app" --auto
grep -Fq '1.1.1.1#one.one.one.one' "$FIX/profile"
rm "$FIX/fail_current"
"$app" --dhcp
cmp "$FIX/original" "$FIX/profile"
pass 'Substituição por falha do atual e retorno ao DHCP'
if python3 -I -c 'import dns.message' 2>/dev/null; then
    sed -i s/DNS_PROTOCOL=dot/DNS_PROTOCOL=doh/ "$config"
    "$app" --apply google
    grep -q '127.0.0.58' "$FIX/profile"
    grep -q 'sdns://' "$back/proxy.toml"
    grep -Fq "lb_strategy = 'first'" "$back/proxy.toml"
    grep -Fq '8.8.4.4,8.8.8.8' "$base/$uuid.managed"
    [[ $(wc -l <"$FIX/curl_batches") == 2 && -e $FIX/proxy ]]
    "$app" --restore
    [[ ! -e $FIX/proxy && ! -e $back/proxy.toml ]]
    cmp "$FIX/original" "$FIX/profile"
    pass 'DoH em lote, uma chamada curl por IP, ordem medida e proxy simulado'
else
    echo 'Teste opcional de DoH requer python3-dns.'
fi
sed -i 's/DNS_PROTOCOL=.*/DNS_PROTOCOL=classic/' "$config"
"$app" --apply google
grep -q 'ipv4.dns:8.8.8.8,8.8.4.4' "$FIX/profile"
grep -q 'connection.dns-over-tls:0' "$FIX/profile"
"$app" --restore
cmp "$FIX/original" "$FIX/profile"
pass 'DNS convencional sem modificar DoT global'
./uninstall.sh --destdir "$root"
./uninstall.sh --destdir "$root"
[[ ! -e $app && -e $config && -e $back/original/data ]]
pass 'Desinstalação idempotente'

