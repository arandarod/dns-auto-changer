"""Dados estruturados do resolved, endereços, DNS stamps e estatística. Só stdlib."""
import base64
import ipaddress
import json
import re
import statistics
import sys
from collections import Counter, defaultdict
from pathlib import Path
from urllib.parse import urlsplit


def check(ok):
    if not ok:
        raise ValueError


def host(name):
    return (len(name) <= 253 and "." in name and
            all(re.fullmatch(r"[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?", label)
                for label in name.split(".")))


def address(value, version=None):
    check("%" not in value)
    ip = ipaddress.ip_address(value)
    check(not (ip.is_unspecified or ip.is_multicast))
    check(version is None or ip.version == version)
    return str(ip)


def providers(*paths):
    ids = {"current", "dhcp", "global", "link"}
    for path in paths:
        for n, line in enumerate(Path(path).read_text().splitlines(), 1):
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            try:
                key, title, category, v4, v6, tls, https = line.split("|")
                check(re.fullmatch("[a-z][a-z0-9_]{0,30}", key) and key not in ids
                      and key != "fastest")
                check(re.fullmatch(r"[\w][\w .()+-]{0,44}", title))
                check(category in {"none", "privacy", "security", "content", "custom"})
                ids.add(key)
                ips = []
                for version, listing in ((4, v4), (6, v6)):
                    if listing != "-":
                        ips.extend(address(a, version) for a in listing.split(","))
                check(0 < len(ips) <= 8 and len(ips) == len(set(ips)))
                check(tls == "-" or host(tls))
                if https != "-":
                    check(re.fullmatch(r"https://[a-zA-Z0-9.-]+/[a-zA-Z0-9._~/-]{0,230}", https))
                    check(host(urlsplit(https).hostname))
                print(key, title, category, ",".join(ips), tls, https, sep="|")
            except (TypeError, ValueError):
                sys.exit(f"Cadastro inválido em {Path(path).name}, linha {n}.")
    check(len(ids) > 4)


def resolved(device):
    """Não exportar nomes TLS para a interface, para relatórios ou para o log."""
    found = False
    for link in json.load(sys.stdin):
        name = link.get("ifname")
        kind = "global" if not name else "link" if name == device else "other"
        if kind == "link":
            found = True
            if link.get("defaultRoute") is False:
                print("risk|split")
        if kind == "global" and link.get("resolvConfMode") != "stub":
            print("risk|stub")
        if link.get("searchDomains"):
            domains = link["searchDomains"]
            if kind in ("global", "link") and all(d.get("routeOnly") and d.get("name", d.get("domain")) in ("", ".")
                                      for d in domains):
                print("route|global" if kind == "global" else "risk|root-route")
            else:
                print("risk|split")
        if kind == "other":
            if link.get("servers"):
                print("risk|multiple")
            continue
        tls = link.get("dnsOverTLS")
        proto = {"yes": "dot", "no": "classic", "opportunistic": "mixed"}.get(tls, "unknown")
        if proto in ("mixed", "unknown"):
            print("risk|mixed")
        servers = []
        for s in link.get("servers") or []:
            ip = address(s["addressString"])
            sni = s.get("name", "")
            check(not sni or host(sni))
            if (s.get("port", 53) not in (0, 53, 853) or ipaddress.ip_address(ip).is_link_local
                    or (proto == "classic" and s.get("port") == 853)):
                print("risk|special")
            servers.append(ip + ("#" + sni if sni else ""))
        current = (link.get("currentServer") or {}).get("addressString", "-")
        print(kind, proto, ",".join(servers) or "-", current, sep="|")
    check(found)


def dhcp():
    values = []
    for line in sys.stdin:
        if re.match(r"DHCP[46]\.OPTION\[\d+\]:(?:domain_name_servers|dhcp6_name_servers|"
                    r"dhcp6_domain_name_servers|name_servers) = ", line):
            for value in line.split(" = ", 1)[1].split():
                values.append(address(value))
    print(",".join(dict.fromkeys(values)))


def proxy(listen, ips):
    def lp(value):
        data = value.encode("ascii")
        return bytes([len(data)]) + data

    url = urlsplit(sys.stdin.readline().strip())
    check(url.scheme == "https" and host(url.hostname))
    servers = {}
    for i, value in enumerate(ips.split(",")):
        ip = address(value)
        addr = f"[{ip}]" if ":" in ip else ip
        raw = b"\x02" + bytes(8) + lp(addr) + b"\0" + lp(url.hostname) + lp(url.path)
        servers[f"dac{i}"] = base64.urlsafe_b64encode(raw).decode().rstrip("=")
    check(listen in ("127.0.0.58", "::1"))
    bind = "[::1]" if listen == "::1" else listen
    print(f"listen_addresses = ['{bind}:53']")
    print(f"server_names = {list(servers)}")
    print("""lb_strategy = 'first'
ipv4_servers = true
ipv6_servers = true
dnscrypt_servers = false
doh_servers = true
require_dnssec = false
require_nolog = false
require_nofilter = false
ignore_system_dns = true
bootstrap_resolvers = []
netprobe_timeout = 0
cache = false
log_level = 3""")
    for key, stamp in servers.items():
        print(f"[static.{key}]\nstamp = 'sdns://{stamp}'")


def score(plan, results, count, tolerance):
    """Um IP por linha. Referências idênticas compartilham exatamente o mesmo lote."""
    count, tolerance = int(count), int(tolerance)
    samples = defaultdict(list)
    for line in Path(results).read_text().splitlines():
        idx, kind, value = line.split()
        check(value.isdigit() or value in ("timeout", "invalid", "failure"))
        samples[idx, kind].append(value)

    def fmt(value):
        return "-" if value is None else f"{value / 1000:.3f}"

    for line in Path(plan).read_text().splitlines():
        idx, proto, key, ip = line.split("|")[:4]
        errors = Counter()
        medians = []
        majority = True
        for kind in ("hot", "cold"):
            data = samples[idx, kind]
            check(len(data) == count // 2)
            valid = [int(v) for v in data if v.isdigit()]
            errors.update(v for v in data if not v.isdigit())
            medians.append(statistics.median(valid) if valid else None)
            majority = majority and len(valid) > len(data) // 2
        failures = sum(errors.values())
        stable = majority and failures * 100 <= count * tolerance
        avg = None if None in medians else statistics.mean(medians)
        print(proto, key, ip, fmt(medians[0]), fmt(medians[1]), fmt(avg), failures,
              f"{100 * failures / count:.1f}", int(stable), errors["timeout"],
              errors["invalid"], errors["failure"], sep="|")



if __name__ == "__main__":
    try:
        {"providers": providers, "resolved": resolved, "dhcp": dhcp,
         "proxy": proxy, "score": score}[sys.argv[1]](*sys.argv[2:])
    except (ValueError, KeyError, IndexError, OSError, TypeError, OverflowError, AttributeError):
        sys.exit("Dados inválidos ou indisponíveis. Operação cancelada.")
