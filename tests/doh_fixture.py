"""Simula o contrato de um lote curl com respostas DNS reais em formato binário."""
import base64
import re
import sys
from pathlib import Path

import dns.message
import dns.rrset

lines = sys.stdin.read().splitlines()
assert lines[0].startswith('resolve = "dns.google:443:')
assert len(lines) == 7  # um aquecimento e duas medições
for i, line in enumerate(lines[1::2]):
    encoded = re.fullmatch(r'url = "https://dns.google/dns-query\?dns=([\w-]+)"', line)[1]
    assert lines[2 + 2 * i] == f'output = "{i}.dns"'
    query = dns.message.from_wire(base64.urlsafe_b64decode(encoded + "==="))
    resp = dns.message.make_response(query)
    if i == 2:
        resp.authority.append(dns.rrset.from_text(
            "example.com.", 60, "IN", "SOA", "ns.example.com. admin.example.com. 1 2 3 4 5"))
    else:
        resp.answer.append(dns.rrset.from_text(query.question[0].name, 60, "IN", "A", "192.0.2.1"))
    Path(f"{i}.dns").write_bytes(resp.to_wire())
    duration = 0.9 if i == 0 else 0.015 if "8.8.4.4" in lines[0] else 0.1
    print(f"0|200|{duration}|application/dns-message")

