#!/usr/bin/python3 -I
"""Ativação opcional para uma instalação existente do DNS Auto Changer."""
import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys
import time

os.environ["PATH"] = "/usr/bin:/usr/sbin"
app = Path("/usr/local/bin/dns-auto-changer")
lib = Path("/usr/local/lib/dns-auto-changer")
route = Path("/etc/systemd/resolved.conf.d/90-dns-auto-changer-nextdns.conf")
content = "[Resolve]\nDomains=~.\n"


def output(*args):
    return subprocess.check_output(args, text=True, timeout=20)


def profile():
    data = json.loads(output("resolvectl", "-j", "status"))
    g, = [x for x in data if not x.get("ifname")]
    return g["dnsOverTLS"], sorted((s["addressString"], s.get("name"), s.get("port"))
                                   for s in g["servers"])


def current_status():
    return output(app, "--status").partition("\nÚltimo benchmark")[0]


def verify(before):
    for _ in range(5):
        time.sleep(1)
        if profile() == before and "NextDNS prioritário" in current_status():
            break
    else:
        raise RuntimeError("Perfil alterado ou rota global sem prioridade.")
    result = json.loads(output("curl", "-q", "--noproxy", "*", "--proto", "=https",
                               "-fsSL", "--max-time", "15", "https://test.nextdns.io/"))
    if result.get("status") != "ok" or result.get("protocol") != "DOT":
        raise RuntimeError("O teste do NextDNS não confirmou DoT.")
    print("NextDNS via DoT confirmado. Perfil preservado e rota global ~. ativa.")


def main():
    if sys.argv[1:] == ["--verificar"]:
        verify(profile())
        return
    if os.geteuid() or sys.argv[1:] not in ([], ["--desativar"]):
        sys.exit("Use sudo ./nextdns-prioridade.py [--desativar]")
    with app.open() as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if sys.argv[1:]:
            if route.is_symlink() or route.read_text() != content:
                sys.exit("Arquivo diferente do esperado. Nada removido.")
            route.unlink()
            output("systemctl", "restart", "systemd-resolved")
            return
        before = profile()
        if route.exists():
            verify(before)
            return
        status = current_status()
        if "NextDNS detectado" not in status or "em paralelo" not in status:
            sys.exit("Confira o perfil NextDNS e as rotas com dns-auto-changer --status.")
        for name in ("records.py", "network.sh", "benchmark.sh"):
            output("install", "-m", "0644", Path(__file__).resolve().parent / "lib" / name, lib / name)
        route.parent.mkdir(mode=0o755, exist_ok=True)
        with route.open("x") as f:
            f.write(content)
        try:
            output("systemctl", "restart", "systemd-resolved")
            verify(before)
        except BaseException:
            route.unlink()
            output("systemctl", "restart", "systemd-resolved")
            print("A rota adicionada foi desfeita.", file=sys.stderr)
            raise


if __name__ == "__main__":
    main()
