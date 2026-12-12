"""Um lote por endereço. A abertura inicial da conexão fica no aquecimento."""
import base64
import ipaddress
import re
import secrets
import subprocess
import sys
import tempfile
from pathlib import Path
from urllib.parse import urlsplit

POPULAR = ("www.google.com.", "www.youtube.com.", "www.whatsapp.com.",
           "www.instagram.com.", "www.globo.com.")


def questions(count):
    result = [("warm", POPULAR[0])]
    for i in range(count // 2):
        result.append(("hot", POPULAR[i % len(POPULAR)]))
        result.append(("cold", f"t{secrets.token_hex(6)}.example.com."))
    return result


def dig_value(block, kind, name, proto):
    if "timed out" in block:
        return "timeout"
    if "no servers could be reached" in block or "failed:" in block:
        return "failure"
    status = re.search(r"HEADER.*status: (\w+),", block)
    elapsed = re.search(r"^;; Query time: (\d+) usec$", block, re.M)
    transport = re.search(r"^;; SERVER: .* \((\w+)\)$", block, re.M)
    expected = ("TLS",) if proto == "dot" else ("UDP", "TCP")
    if (not status or not elapsed or not transport or transport[1] not in expected
            or not re.search(r"^;; flags: qr [^;]*;", block, re.M)
            or not re.search(r"^;" + re.escape(name) + r"\s+IN\s+A$", block, re.M)):
        return "invalid"
    if status[1] not in ("NOERROR", "NXDOMAIN"):
        return "failure"
    if kind == "cold":
        if "ANSWER: 0," in block and re.search(r"^example\.com\.\s+\d+\s+IN\s+SOA\s", block, re.M):
            return elapsed[1]
        return "invalid"
    if status[1] != "NOERROR":
        return "failure"
    # Aceitar A após CNAME, sem contar registros de outros nomes.
    aliases, addresses = {}, {}
    for owner, record, value in re.findall(r"^(\S+)\s+\d+\s+IN\s+(CNAME|A)\s+(\S+)", block, re.M):
        if record == "CNAME":
            aliases[owner.lower()] = value.lower()
        else:
            addresses.setdefault(owner.lower(), []).append(value)
    for _ in range(len(aliases)):
        if name not in aliases:
            break
        name = aliases[name]
    try:
        if name in addresses and all(not ipaddress.IPv4Address(ip).is_unspecified for ip in addresses[name]):
            return elapsed[1]
    except ValueError:
        pass
    return "invalid"


def dig_batch(ip, endpoint, proto, queries, limit):
    cmd = ["dig", "-r", "-u", "+tries=1", f"+timeout={limit}", "+noall",
           "+comments", "+question", "+answer", "+authority", "+stats"]
    flags = ""
    if proto == "dot":
        cmd.append("+keepopen")
        flags = " +tls +tls-ca"
        if endpoint != "-":
            flags += " +tls-hostname=" + endpoint
    # O host de autenticação fica na entrada padrão, fora dos argumentos do processo.
    batch = "".join(f"@{ip} {name} A{flags}\n" for _, name in queries)
    result = subprocess.run(cmd + ["-f", "-"], input=batch, text=True, errors="replace",
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            timeout=len(queries) * (limit + 1) + 2, check=False)
    blocks, lines = [], []
    for line in result.stdout.splitlines():
        lines.append(line)
        if (line.startswith(";; MSG SIZE") or "no servers could be reached" in line
                or "TLS peer certificate verification" in line):
            blocks.append("\n".join(lines))
            lines = []
    if len(blocks) != len(queries):
        # Não deslocar uma resposta para a posição de outra se o lote foi interrompido.
        if "timed out" in result.stdout:
            return ["timeout"] * len(queries)
        return ["failure" if result.returncode else "invalid"] * len(queries)
    return [dig_value(block, kind, name, proto)
            for block, (kind, name) in zip(blocks, queries)]


def doh_value(path, info, query, kind):
    import dns.exception
    import dns.flags
    import dns.message
    import dns.rcode
    import dns.rdatatype

    try:
        code, status, elapsed, mime = info.split("|")
        if code != "0":
            return "timeout" if code == "28" else "failure"
        if status != "200" or mime.split(";")[0].lower() != "application/dns-message":
            return "invalid"
        reply = dns.message.from_wire(path.read_bytes())
        if not query.is_response(reply) or reply.flags & dns.flags.TC:
            return "invalid"
        if reply.rcode() not in (dns.rcode.NOERROR, dns.rcode.NXDOMAIN):
            return "failure"
        if kind == "cold":
            valid = not reply.answer and any(rr.rdtype == dns.rdatatype.SOA
                                             and rr.name.to_text() == "example.com."
                                             for rr in reply.authority)
        else:
            rrset = reply.resolve_chaining().answer
            valid = (reply.rcode() == dns.rcode.NOERROR and rrset is not None
                     and rrset.rdtype == dns.rdatatype.A
                     and all(r.address != "0.0.0.0" for r in rrset))
        return str(round(float(elapsed) * 1_000_000)) if valid else "invalid"
    except (ValueError, OSError, dns.exception.DNSException):
        return "invalid"


def doh_batch(ip, endpoint, queries, limit):
    import dns.message

    host = urlsplit(endpoint).hostname
    addr = f"[{ip}]" if ":" in ip else ip
    messages = [dns.message.make_query(name, "A") for _, name in queries]
    # Um processo curl por IP, sem --parallel. A mesma conexão atende o lote.
    config = [f'resolve = "{host}:443:{addr}"']
    for i, message in enumerate(messages):
        encoded = base64.urlsafe_b64encode(message.to_wire()).decode().rstrip("=")
        config.extend((f'url = "{endpoint}?dns={encoded}"', f'output = "{i}.dns"'))
    with tempfile.TemporaryDirectory(dir="/tmp") as directory:
        result = subprocess.run(
            ["curl", "-q", "--silent", "--noproxy", "*", "--proto", "=https",
             "--max-time", str(limit), "--max-filesize", "65535", "--config", "-",
             "-H", "Accept: application/dns-message",
             "-w", "%{exitcode}|%{http_code}|%{time_total}|%{content_type}\n"],
            cwd=directory, input="\n".join(config) + "\n", text=True,
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            timeout=len(queries) * (limit + 1) + 2, check=False)
        lines = result.stdout.splitlines()
        if len(lines) != len(queries):
            return ["failure"] * len(queries)
        return [doh_value(Path(directory) / f"{i}.dns", lines[i], messages[i], kind)
                for i, (kind, _) in enumerate(queries)]


def main():
    count, limit = map(int, sys.argv[1:])
    idx, proto, _, ip, endpoint = sys.stdin.readline().strip().split("|")
    queries = questions(count)
    try:
        if proto == "doh":
            values = doh_batch(ip, endpoint, queries, limit)
        else:
            values = dig_batch(ip, endpoint, proto, queries, limit)
    except subprocess.TimeoutExpired:
        values = ["timeout"] * len(queries)
    except (OSError, UnicodeError):
        sys.exit("Não foi possível executar o lote de consultas.")
    for (kind, _), value in zip(queries[1:], values[1:]):
        print(idx, kind, value)


if __name__ == "__main__":
    main()

