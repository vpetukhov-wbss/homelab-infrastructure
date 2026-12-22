"""Which country an IPv4 address is registered to, from the five regional registries' public lists.

AFRINIC, APNIC, ARIN, LACNIC and the RIPE NCC each publish every block of addresses they hand out,
with the country of whoever holds it. That is where an address is registered, not where its user
sits: a cloud's addresses may be listed under the cloud's own country. Good enough for a map of
visitors; not a way to find anybody.

`python -m pulse_agent.countries <directory>` rebuilds the table once a month (pulse-countries.timer).
A download that fails or looks thin leaves the table from before in place. The visits counter reads
it and looks up the first three parts of an address (a /24), which is all it ever has.
"""

import argparse
import bisect
import http.client
import ipaddress
import os
import re
import sys
import tempfile
import urllib.request
from array import array
from datetime import datetime, timezone
from pathlib import Path
from typing import Iterable, Iterator

TABLE = "countries-v4.txt"
SOURCES = {
    "afrinic": "https://ftp.afrinic.net/pub/stats/afrinic/delegated-afrinic-latest",
    "apnic": "https://ftp.apnic.net/stats/apnic/delegated-apnic-latest",
    "arin": "https://ftp.arin.net/pub/stats/arin/delegated-arin-extended-latest",
    "lacnic": "https://ftp.lacnic.net/pub/stats/lacnic/delegated-lacnic-latest",
    "ripencc": "https://ftp.ripe.net/pub/stats/ripencc/delegated-ripencc-latest",
}
# Without a contact or an address, like the site checks.
AGENT = "HomeLab-Pulse-countries/1"
DOWNLOAD_SECONDS = 120
MAX_LINE = 512
# Each registry lists thousands of IPv4 blocks; far fewer is a broken download, not a quiet month.
MIN_BLOCKS = {"afrinic": 1_000, "apnic": 10_000, "arin": 10_000, "lacnic": 5_000, "ripencc": 30_000}
COUNTRY = re.compile(r"[A-Z]{2}")
HEADER = "# pulse-countries v1"


class Table:
    """Merged IPv4 ranges, each with its country, ready for a lookup by halves."""

    def __init__(self, ranges: Iterable[tuple[int, int, str]] = ()):
        self.starts, self.ends, self.codes = array("L"), array("L"), []
        for start, end, code in ranges:
            self.starts.append(start)
            self.ends.append(end)
            self.codes.append(code)

    def __len__(self) -> int:
        return len(self.starts)

    def country(self, address: ipaddress.IPv4Address | ipaddress.IPv6Address) -> str | None:
        if address.version != 4:
            return None
        number = int(address)
        index = bisect.bisect_right(self.starts, number) - 1
        return self.codes[index] if index >= 0 and number <= self.ends[index] else None


def blocks(lines: Iterable[str]) -> Iterator[tuple[int, int, str]]:
    """The IPv4 blocks of one registry's list that are handed out, with their country.

    A line is `registry|cc|type|start|value|date|status[|...]`; the version line, the summaries and
    the comments do not have that shape, and neither do blocks that are only reserved or free.
    """
    for line in lines:
        fields = line.strip().split("|")
        if len(fields) < 7 or fields[2] != "ipv4" or fields[6] not in ("allocated", "assigned") \
                or not COUNTRY.fullmatch(fields[1]) or fields[1] == "ZZ":
            continue
        try:
            start = int(ipaddress.IPv4Address(fields[3]))
            size = int(fields[4])
        except ValueError:
            continue
        if 0 < size and start + size <= 2 ** 32:
            yield start, start + size - 1, fields[1]


def merge(found: Iterable[tuple[int, int, str]]) -> list[tuple[int, int, str]]:
    """In order, without overlaps, and neighbours of the same country joined.

    Where two lists claim the same addresses (a block moved between registries), the first keeps them.
    """
    merged: list[tuple[int, int, str]] = []
    for start, end, code in sorted(found):
        if merged and start <= merged[-1][1]:
            start = merged[-1][1] + 1
            if start > end:
                continue
        if merged and merged[-1][2] == code and merged[-1][1] + 1 == start:
            merged[-1] = (merged[-1][0], end, code)
        else:
            merged.append((start, end, code))
    return merged


def save(directory: Path, ranges: list[tuple[int, int, str]], made: datetime) -> Path:
    path = directory / TABLE
    fd, name = tempfile.mkstemp(dir=directory, prefix=".countries-")
    temporary = Path(name)
    try:
        with os.fdopen(fd, "w", encoding="ascii") as stream:
            stream.write(f"{HEADER} {made.strftime('%Y-%m-%dT%H:%M:%SZ')} {len(ranges)}\n")
            stream.writelines(f"{start} {end} {code}\n" for start, end, code in ranges)
            os.fchmod(stream.fileno(), 0o640)
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)
    return path


def load(path: Path) -> Table:
    """The table as saved; ValueError for anything else, so that a damaged file is not half believed."""
    with path.open(encoding="ascii") as stream:
        header = stream.readline().split()
        if " ".join(header[:3]) != HEADER or len(header) != 5:
            raise ValueError("Not a table of countries")
        count = int(header[4])
        table = Table()
        last = -1
        for line in stream:
            start_text, end_text, code = line.split()
            start, end = int(start_text), int(end_text)
            if not last < start <= end < 2 ** 32 or not COUNTRY.fullmatch(code):
                raise ValueError("The table is out of order")
            table.starts.append(start)
            table.ends.append(end)
            table.codes.append(code)
            last = end
    if len(table) != count:
        raise ValueError("The table is cut short")
    return table


def _download(url: str) -> Iterator[str]:
    request = urllib.request.Request(url, headers={"User-Agent": AGENT})
    with urllib.request.urlopen(request, timeout=DOWNLOAD_SECONDS) as answer:  # noqa: S310 - fixed https URLs
        for raw in answer:
            if len(raw) <= MAX_LINE:
                yield raw.decode("ascii", "replace")


def update(directory: Path, fetch=_download) -> int:
    found: list[tuple[int, int, str]] = []
    for registry, url in SOURCES.items():
        listed = list(blocks(fetch(url)))
        if len(listed) < MIN_BLOCKS[registry]:
            raise ValueError(f"{registry}: {len(listed)} blocks, fewer than {MIN_BLOCKS[registry]}")
        found.extend(listed)
    ranges = merge(found)
    save(directory, ranges, datetime.now(timezone.utc))
    return len(ranges)


def main() -> int:
    parser = argparse.ArgumentParser(description="Rebuild the table of the countries IPv4 addresses are registered to")
    parser.add_argument("directory", type=Path, help="Where the table is kept")
    args = parser.parse_args()
    try:
        count = update(args.directory)
    except (OSError, ValueError, http.client.HTTPException) as error:
        # The table from before stays. The reason names a registry, never an address.
        parser.exit(1, f"The table was not rebuilt ({type(error).__name__}: {error})\n")
    print(f"{count} ranges", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
