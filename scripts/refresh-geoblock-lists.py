#!/usr/bin/env python3
"""Rebuild the geoblock address lists from their public sources.

Writes into ansible/roles/geoblock/files/:
  il-v4.txt, il-v6.txt   every IPv4/IPv6 block the RIPE NCC registry lists for Israel (IL)
  cato-v4.txt            the ranges Cato Networks publishes for its PoPs (owned, used,
                         and the China ranges), from its Production PoP Guide

Standard library only. Run with `python3 -I`. Review `git diff` before committing: a
parse that suddenly returns far fewer lines than before stops with an error instead of
writing a thin list.

Not covered, by nature: a Cato customer can have dedicated egress addresses allocated
from Cato's pool; those are not published and cannot be listed here.
"""
import html
import ipaddress
import re
import sys
import urllib.request
from pathlib import Path

RIPE = "https://ftp.ripe.net/pub/stats/ripencc/delegated-ripencc-extended-latest"
CATO = "https://knowledge.catonetworks.com/docs/production-pop-guide"
OUT = Path(__file__).resolve().parent.parent / "ansible/roles/geoblock/files"
# A shrink beyond this fraction of the existing list is treated as a broken parse.
MAX_SHRINK = 0.5


def fetch(url: str) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 (homelab geoblock refresh)"})
    with urllib.request.urlopen(req, timeout=90) as r:  # noqa: S310 - fixed https URLs above
        return r.read().decode("utf-8", "replace")


def collapse(nets):
    nets = [n for n in nets if not (n.is_private or n.is_loopback or n.is_link_local or n.is_multicast)]
    return list(ipaddress.collapse_addresses(sorted(nets, key=lambda n: (n.version, n.network_address, n.prefixlen))))


def israel(text: str):
    v4, v6 = [], []
    for line in text.splitlines():
        f = line.split("|")
        if len(f) < 7 or f[1] != "IL" or f[6] not in ("allocated", "assigned"):
            continue
        if f[2] == "ipv4":
            first = ipaddress.IPv4Address(f[3])
            last = ipaddress.IPv4Address(int(first) + int(f[4]) - 1)
            v4.extend(ipaddress.summarize_address_range(first, last))
        elif f[2] == "ipv6":
            v6.append(ipaddress.IPv6Network(f"{f[3]}/{f[4]}"))
    return collapse(v4), collapse(v6)


def cato(text: str):
    text = re.sub(r"(?s)<(script|style).*?</\1>", "", text)
    text = html.unescape(re.sub(r"<[^>]+>", "\n", text))
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
    start = next(i for i, ln in enumerate(lines) if ln == "IP Ranges Owned by Cato Networks")
    # The per-PoP tables repeat these ranges more finely; the sections above are enough.
    end = next(i for i in range(start, len(lines)) if lines[i] == "IP Ranges per PoP Location" and i > start + 5)
    nets = []
    for ln in lines[start:end]:
        m = re.match(r"^(\d{1,3}(?:\.\d{1,3}){3}/\d{1,2})(?:\s|$)", ln)
        if m:
            nets.append(ipaddress.IPv4Network(m.group(1), strict=False))
    return collapse(nets)


def write(name: str, nets, header: str) -> None:
    path = OUT / name
    old = len([x for x in path.read_text().splitlines() if x and not x.startswith("#")]) if path.exists() else 0
    if old and len(nets) < old * MAX_SHRINK:
        sys.exit(f"{name}: {len(nets)} entries against {old} before; refusing to write a thin list")
    if not nets:
        sys.exit(f"{name}: empty")
    path.write_text(f"# {header}\n" + "\n".join(str(n) for n in nets) + "\n")
    print(f"{name}: {len(nets)} (was {old})")


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    v4, v6 = israel(fetch(RIPE))
    write("il-v4.txt", v4, "Israel (IL), RIPE NCC delegation file; rebuilt by scripts/refresh-geoblock-lists.py")
    write("il-v6.txt", v6, "Israel (IL), RIPE NCC delegation file; rebuilt by scripts/refresh-geoblock-lists.py")
    write("cato-v4.txt", cato(fetch(CATO)), f"Cato Networks PoP ranges, {CATO}; rebuilt by scripts/refresh-geoblock-lists.py")


if __name__ == "__main__":
    main()
