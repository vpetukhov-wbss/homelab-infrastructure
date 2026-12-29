#!/usr/bin/env python3
"""Rebuild the geoblock address lists from their public sources.

Writes into ansible/roles/geoblock/files/:
  il-v4.txt, il-v6.txt   every IPv4/IPv6 block the RIPE NCC registry lists for Israel (IL)
  cato-v4.txt            what Cato Networks publishes in its Production PoP Guide: the ranges it
                         owns and every range or address of the per-PoP table (a few of those are
                         leased from local carriers and lie outside the owned ranges)
  cato-bgp-v4.txt        what Cato's two autonomous systems (AS13150, AS138627) announce in BGP, from
                         RIPEstat, and the guide does not list. Kept apart, so that cato-v4.txt stays
                         a copy of what Cato itself published and this one says where it came from.

Usage: python3 -I scripts/refresh-geoblock-lists.py [il] [cato]      (no argument: both)

Standard library only. Review `git diff` before committing. A parse that suddenly returns far fewer
lines than before stops with an error instead of writing a thin list, and so does a block shorter
than a /16 (nothing Cato publishes or announces is that big).

Not covered, by nature: a Cato customer can have dedicated egress addresses that Cato publishes
nowhere. Those that lie in a range Cato announces are in the second list; the rest cannot be listed.
"""
import html
import ipaddress
import json
import re
import sys
import urllib.request
from pathlib import Path

RIPE = "https://ftp.ripe.net/pub/stats/ripencc/delegated-ripencc-extended-latest"
CATO = "https://knowledge.catonetworks.com/docs/production-pop-guide"
RIPESTAT = "https://stat.ripe.net/data/announced-prefixes/data.json?resource={}"
CATO_ASNS = ("AS13150", "AS138627")
OUT = Path(__file__).resolve().parent.parent / "ansible/roles/geoblock/files"
# A shrink beyond this fraction of the existing list is treated as a broken parse.
MAX_SHRINK = 0.5
# Nothing Cato publishes or announces is wider than this; a wider block is read before it is blocked.
MIN_PREFIXLEN = 16
# RIPEstat answering with fewer IPv4 prefixes than this for both systems together is a broken answer
# (262 + 5 on 2026-12-29), not a Cato that shrank.
MIN_ANNOUNCED = 100

ADDRESS = r"\d{1,3}(?:\.\d{1,3}){3}"
CIDR = re.compile(r"^(" + ADDRESS + r"/\d{1,2})(?:\s|$)")
SPAN = re.compile(r"^(" + ADDRESS + r")\s*[-\u2013]\s*(" + ADDRESS + r")(?:\s|$)")


def fetch(url: str) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 (homelab geoblock refresh)"})
    with urllib.request.urlopen(req, timeout=90) as r:  # noqa: S310 - fixed https URLs above
        return r.read().decode("utf-8", "replace")


def collapse(nets):
    nets = [n for n in nets if not (n.is_private or n.is_loopback or n.is_link_local or n.is_multicast)]
    return list(ipaddress.collapse_addresses(sorted(nets, key=lambda n: (n.version, n.network_address, n.prefixlen))))


def refuse_wide(nets, what: str) -> None:
    wide = [str(n) for n in nets if n.prefixlen < MIN_PREFIXLEN]
    if wide:
        sys.exit(f"{what}: a block shorter than /{MIN_PREFIXLEN} ({', '.join(wide)}); read it before it is blocked")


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
    """The guide's two sections, the ranges Cato owns and the per-PoP table. Only a line that begins
    with an address counts, as a CIDR block ("45.62.176.0/20") or a span ("124.105.152.64 - 124.105.152.71",
    with a hyphen or an en dash), so that the prose's examples and the page's furniture do not."""
    text = re.sub(r"(?s)<(script|style).*?</\1>", "", text)
    text = html.unescape(re.sub(r"<[^>]+>", "\n", text))
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
    start = next((i for i, ln in enumerate(lines) if ln == "IP Ranges Owned by Cato Networks"), None)
    if start is None:
        sys.exit("the guide has no section 'IP Ranges Owned by Cato Networks': the page changed, read it")
    end = next((i for i in range(start, len(lines)) if lines[i].startswith(("Was this article helpful", "Previous article"))),
               len(lines))
    nets = []
    for ln in lines[start:end]:
        m = CIDR.match(ln)
        if m:
            nets.append(ipaddress.IPv4Network(m.group(1), strict=False))
            continue
        m = SPAN.match(ln)
        if m:
            first, last = ipaddress.IPv4Address(m.group(1)), ipaddress.IPv4Address(m.group(2))
            nets.extend(ipaddress.summarize_address_range(first, last))
    nets = collapse(nets)
    refuse_wide(nets, "the guide")
    return nets


def announced():
    """The IPv4 prefixes that Cato's autonomous systems announce now, from RIPEstat."""
    nets = []
    for asn in CATO_ASNS:
        answer = json.loads(fetch(RIPESTAT.format(asn)))
        if answer.get("status") != "ok":
            sys.exit(f"RIPEstat did not answer {asn} with status ok")
        nets.extend(ipaddress.IPv4Network(p["prefix"]) for p in answer["data"]["prefixes"] if ":" not in p["prefix"])
    if len(nets) < MIN_ANNOUNCED:
        sys.exit(f"RIPEstat gave {len(nets)} IPv4 prefixes for {' and '.join(CATO_ASNS)}; not taken for an answer")
    nets = collapse(nets)
    refuse_wide(nets, "BGP")
    return nets


def subtract(nets, listed):
    """What of nets no block of listed covers, as blocks that do not overlap listed."""
    out = []
    for n in nets:
        rest = [n]
        for block in listed:
            left = []
            for r in rest:
                if not r.overlaps(block):
                    left.append(r)
                elif not block.supernet_of(r):  # block lies inside r: keep what is around it
                    left.extend(r.address_exclude(block))
            rest = left
        out.extend(rest)
    return collapse(out)


def write(name: str, nets, header: str, allow_empty: bool = False) -> None:
    path = OUT / name
    old = len([x for x in path.read_text().splitlines() if x and not x.startswith("#")]) if path.exists() else 0
    if old and len(nets) < old * MAX_SHRINK:
        sys.exit(f"{name}: {len(nets)} entries against {old} before; refusing to write a thin list")
    if not nets and not allow_empty:
        sys.exit(f"{name}: empty")
    path.write_text(f"# {header}\n" + "".join(f"{n}\n" for n in nets))
    print(f"{name}: {len(nets)} (was {old})")


def main(argv) -> None:
    what = set(argv) or {"il", "cato"}
    if not what <= {"il", "cato"}:
        sys.exit("usage: refresh-geoblock-lists.py [il] [cato]")
    OUT.mkdir(parents=True, exist_ok=True)
    if "il" in what:
        v4, v6 = israel(fetch(RIPE))
        write("il-v4.txt", v4, "Israel (IL), RIPE NCC delegation file; rebuilt by scripts/refresh-geoblock-lists.py")
        write("il-v6.txt", v6, "Israel (IL), RIPE NCC delegation file; rebuilt by scripts/refresh-geoblock-lists.py")
    if "cato" in what:
        published = cato(fetch(CATO))
        write("cato-v4.txt", published, f"Cato Networks PoP ranges, {CATO}; rebuilt by scripts/refresh-geoblock-lists.py")
        write("cato-bgp-v4.txt", subtract(announced(), published),
              f"Cato Networks, announced in BGP by {' and '.join(CATO_ASNS)} (RIPEstat) and not in cato-v4.txt; "
              "rebuilt by scripts/refresh-geoblock-lists.py", allow_empty=True)


if __name__ == "__main__":
    main(sys.argv[1:])
