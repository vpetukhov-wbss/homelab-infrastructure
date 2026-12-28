"""Where an IPv4 address is: its city, and what kind of network it belongs to, from DB-IP's free lists.

DB-IP publishes every month, without an account and under CC BY 4.0, a list of the city each block of IPv4
addresses is in ("IP to City Lite") and a list of the autonomous system, the network operator, that announces
each block ("IP to ASN Lite"). Attribution: IP Geolocation by DB-IP, https://db-ip.com. It is shown wherever a
figure from these lists is shown (the report below, the runbook).

A city here is where the address is listed, not where its user sits: a mobile operator's addresses are listed
where the operator has its gateways, and a company's proxy is listed where the proxy is. Good enough to see
what kind of visitors come; not a way to find anybody.

The counter (visits_counter) sees only the first three parts of an address (a /24), so a lookup is made for the
first address of that /24, and rows of the lists that cover no such address are never kept.

`python -m pulse_agent.places update <directory>` rebuilds the table once a month (pulse-places.timer); a
download that fails or looks thin leaves the table from before in place. `check` reads it back and looks two
well-known addresses up; `report` adds up what the counter has kept of the visits by place. The table is a
mapped file: the counter holds none of it in memory but the pages a lookup touches.
"""

import argparse
import bisect
import csv
import gzip
import hashlib
import http.client
import io
import ipaddress
import json
import mmap
import os
import re
import struct
import sys
import tempfile
import urllib.error
import urllib.request
import zlib
from array import array
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from typing import IO, Callable, Iterable, Iterator, NamedTuple

TABLE = "places-v4.bin"
# What the counter has kept, one file for each UTC day: <state>/places/<date>.json.
DAYS = "places"
CITIES = "https://download.db-ip.com/free/dbip-city-lite-{month}.csv.gz"
NETWORKS = "https://download.db-ip.com/free/dbip-asn-lite-{month}.csv.gz"
# Without a contact or an address, like the site checks.
AGENT = "HomeLab-Pulse-places/1"
DOWNLOAD_SECONDS = 120
# The month's lists come out in its first days: the month before is used until then.
MONTHS_BACK = 3
# The lists have some three million IPv4 city rows and four hundred thousand network rows; a good deal fewer is a
# broken download, not a quiet month.
MIN_CITY_RANGES = 1_000_000
MIN_NETWORK_RANGES = 100_000
KEEP_DAYS = 400
COUNTRY = re.compile(r"[A-Z]{2}")
UNSAFE = re.compile(r"[|\x00-\x1f\x7f]")
# country|region|city|network, as the counter keeps it.
KEY = re.compile(r"[A-Z]{2}\|[^|\x00-\x1f\x7f]{0,64}\|[^|\x00-\x1f\x7f]{0,64}\|(?:operator|hosting|gateway|cato|unknown|other)")
MAX_COUNT = 10_000_000
MAGIC = b"PULSEPL1"
HEADER = struct.Struct("<8s20s4I32s4x")

OPERATOR, HOSTING, GATEWAY, CATO = range(4)
NETWORK_NAMES = ("operator", "hosting", "gateway", "cato")
UNKNOWN = "unknown"

# The two autonomous systems Cato Networks announces its addresses from, whatever they are called.
CATO_NUMBERS = frozenset({13150, 138627})
CATO_NAME = re.compile(r"cato networks", re.IGNORECASE)
# Companies' security gateways: the traffic of many employees leaves from the gateway's addresses.
GATEWAY_NAME = re.compile(r"netskope|zscaler", re.IGNORECASE)
# Data centres and clouds, by the operator's name. A guess, and it says so in the report: a person on a VPN
# hosted in a data centre is counted with the machines, and a data centre called something else is not.
HOSTING_NAME = re.compile(
    r"\b(?:aws|ovh|vps)\b|amazon|google|microsoft|azure|digital ?ocean|hetzner|alibaba|aliyun|tencent|linode|akamai"
    r"|vultr|choopa|cloudflare|oracle|m247|leaseweb|contabo|scaleway|hosting|data ?cent(?:er|re)|cloud|server"
    r"|netcup|ionos|psychz|quadranet|zenlayer|ucloud|huawei|baidu|kamatera|upcloud|rackspace|frantech|colocation"
    r"|dedicated|ipxo|stark industries|datacamp|cdn77|hostinger|godaddy|gcore|selectel|timeweb|aeza|alexhost"
    r"|serverius|worldstream|tzulo|sharktech|ddos-guard|pq hosting",
    re.IGNORECASE,
)
if array("I").itemsize != 4 or sys.byteorder != "little":  # pragma: no cover - every node is x86-64
    raise ImportError("The table of places is made for 4-byte integers, least significant byte first")


def network_of(number: int, name: str) -> int:
    if number in CATO_NUMBERS or CATO_NAME.search(name):
        return CATO
    if GATEWAY_NAME.search(name):
        return GATEWAY
    return HOSTING if HOSTING_NAME.search(name) else OPERATOR


class Place(NamedTuple):
    country: str
    region: str
    city: str
    network: str

    @property
    def key(self) -> str:
        return "|".join(self)


def _number(text: str) -> int:
    parts = text.split(".")
    if len(parts) != 4:
        raise ValueError("Not an IPv4 address")
    first, second, third, fourth = (int(part) for part in parts)
    if not all(0 <= part <= 255 for part in (first, second, third, fourth)):
        raise ValueError("Not an IPv4 address")
    return (first << 24) | (second << 16) | (third << 8) | fourth


def _label(text: str, limit: int) -> str:
    return UNSAFE.sub(" ", text).strip()[:limit]


def _v4(lines: Iterable[str]) -> Iterator[str]:
    """The IPv4 rows; the lists keep them ahead of the IPv6 ones, and a row of either is told by its first field."""
    for line in lines:
        comma = line.find(",")
        if comma > 0 and ":" not in line[:comma]:
            yield line


def city_rows(lines: Iterable[str]) -> Iterator[tuple[int, int, str]]:
    """`first,last,continent,country,region,city,latitude,longitude` rows as (first, last, "CC|region|city")."""
    for row in csv.reader(_v4(lines)):
        if len(row) < 6 or not COUNTRY.fullmatch(row[3]) or row[3] == "ZZ":
            continue
        try:
            first, last = _number(row[0]), _number(row[1])
        except ValueError:
            continue
        if first <= last:
            yield first, last, f"{row[3]}|{_label(row[4], 64)}|{_label(row[5], 64)}"


def network_rows(lines: Iterable[str]) -> Iterator[tuple[int, int, int]]:
    """`first,last,number,name` rows as (first, last, kind of network)."""
    for row in csv.reader(_v4(lines)):
        if len(row) < 4:
            continue
        try:
            first, last, number = _number(row[0]), _number(row[1]), int(row[2])
        except ValueError:
            continue
        if first <= last:
            yield first, last, network_of(number, row[3])


def _asked(first: int, last: int) -> bool:
    """Whether the range holds the first address of some /24, which is the only kind a lookup is made for."""
    return ((first + 255) >> 8) <= (last >> 8)


class Built:
    """The ranges, in order and without overlaps, and the names of the places they point at."""

    def __init__(self) -> None:
        self.city_starts, self.city_ends, self.city_names = array("I"), array("I"), array("I")
        self.network_starts, self.network_ends, self.network_kinds = array("I"), array("I"), array("B")
        self.names: list[str] = []


def build(cities: Iterable[tuple[int, int, str]], networks: Iterable[tuple[int, int, int]],
          minimum: tuple[int, int] | None = None) -> Built:
    """The ranges of both lists in order; ValueError for a list that is out of order or far too short.

    The list of networks is read first: it is the small one, and the other download waits, unread, for as long as
    that takes. A server does not wait for long for a client that reads nothing."""
    minimum = minimum or (MIN_CITY_RANGES, MIN_NETWORK_RANGES)
    built = Built()
    last = -1
    for first, end, kind in networks:
        if first <= last:
            raise ValueError("The list of networks is out of order")
        last = end
        if not _asked(first, end):
            continue
        if built.network_kinds and built.network_kinds[-1] == kind and built.network_ends[-1] + 1 == first:
            built.network_ends[-1] = end
            continue
        built.network_starts.append(first)
        built.network_ends.append(end)
        built.network_kinds.append(kind)
    ids: dict[str, int] = {}
    last = -1
    for first, end, name in cities:
        if first <= last:
            raise ValueError("The list of cities is out of order")
        last = end
        if not _asked(first, end):
            continue
        index = ids.get(name)
        if index is None:
            index = ids[name] = len(built.names)
            built.names.append(name)
        if built.city_names and built.city_names[-1] == index and built.city_ends[-1] + 1 == first:
            built.city_ends[-1] = end
            continue
        built.city_starts.append(first)
        built.city_ends.append(end)
        built.city_names.append(index)
    if len(built.city_starts) < minimum[0]:
        raise ValueError(f"{len(built.city_starts)} city ranges, fewer than {minimum[0]}")
    if len(built.network_starts) < minimum[1]:
        raise ValueError(f"{len(built.network_starts)} network ranges, fewer than {minimum[1]}")
    return built


def save(directory: Path, built: Built, made: datetime) -> Path:
    """Header, then the columns, each on a 4-byte boundary; the header holds the digest of all that follows."""
    # Each name ends with a newline, so that name i is blob[offsets[i]:offsets[i + 1] - 1].
    encoded = [name.encode("utf-8") + b"\n" for name in built.names]
    blob = b"".join(encoded)
    offsets = array("I", [0])
    for name in encoded:
        offsets.append(offsets[-1] + len(name))
    padding = bytes(-len(built.network_kinds) % 4)
    parts = [built.city_starts, built.city_ends, built.city_names, built.network_starts, built.network_ends,
             built.network_kinds, padding, offsets, blob]
    digest = hashlib.sha256()
    for part in parts:
        digest.update(part)
    head = HEADER.pack(MAGIC, made.strftime("%Y-%m-%dT%H:%M:%SZ").encode("ascii"), len(built.city_starts),
                       len(built.network_starts), len(built.names), len(blob), digest.digest())
    path = directory / TABLE
    fd, name = tempfile.mkstemp(dir=directory, prefix=".places-")
    temporary = Path(name)
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(head)
            for part in parts:
                stream.write(part)
            os.fchmod(stream.fileno(), 0o640)
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)
    return path


class Table:
    """A table as saved, read where it lies: only the pages a lookup touches are ever in memory."""

    def __init__(self, mapped: mmap.mmap, made: str, cities: int, networks: int, names: int, blob: int) -> None:
        self.made, self._map = made, mapped
        self._views: list[memoryview] = []
        try:
            whole = self._keep(memoryview(mapped))
            position = HEADER.size

            def column(count: int, size: int) -> memoryview:
                nonlocal position
                view = whole[position:position + count * size]
                position += count * size
                return self._keep(view.cast("I") if size == 4 else view)

            self.city_starts, self.city_ends, self.city_names = column(cities, 4), column(cities, 4), column(cities, 4)
            self.network_starts, self.network_ends = column(networks, 4), column(networks, 4)
            self.network_kinds = column(networks, 1)
            position += -networks % 4
            self._offsets = column(names + 1, 4)
            self._blob = self._keep(whole[position:position + blob])
        except (ValueError, TypeError):
            self._release()
            raise

    def _keep(self, view: memoryview) -> memoryview:
        self._views.append(view)
        return view

    def _release(self) -> None:
        for view in reversed(self._views):
            view.release()
        self._views.clear()

    def __len__(self) -> int:
        return len(self.city_starts)

    @property
    def networks(self) -> int:
        return len(self.network_starts)

    def close(self) -> None:
        self._release()
        self._map.close()

    def _name(self, index: int) -> str:
        return bytes(self._blob[self._offsets[index]:self._offsets[index + 1] - 1]).decode("utf-8")

    def place(self, address) -> Place | None:
        """The place and network of the /24 an address is in; None for IPv6 and for what the lists do not know."""
        if address.version != 4:
            return None
        number = int(address) & ~0xFF
        country = region = city = ""
        at = bisect.bisect_right(self.city_starts, number) - 1
        if at >= 0 and number <= self.city_ends[at]:
            country, region, city = self._name(self.city_names[at]).split("|", 2)
        network = UNKNOWN
        at = bisect.bisect_right(self.network_starts, number) - 1
        if at >= 0 and number <= self.network_ends[at]:
            network = NETWORK_NAMES[self.network_kinds[at]]
        if not country and network == UNKNOWN:
            return None
        return Place(country or "ZZ", region, city, network)


def load(path: Path) -> Table:
    """The table as saved; ValueError for anything else, so that a damaged file is not half believed."""
    with path.open("rb") as stream:
        head = stream.read(HEADER.size)
        if len(head) != HEADER.size:
            raise ValueError("Not a table of places")
        magic, made, cities, networks, names, blob, digest = HEADER.unpack(head)
        if magic != MAGIC:
            raise ValueError("Not a table of places")
        size = HEADER.size + 12 * cities + 9 * networks + -networks % 4 + 4 * (names + 1) + blob
        if os.fstat(stream.fileno()).st_size != size:
            raise ValueError("The table is cut short")
        if not cities or not networks:
            raise ValueError("The table is empty")
        mapped = mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_READ)
        try:
            with memoryview(mapped) as whole:
                if hashlib.sha256(whole[HEADER.size:]).digest() != digest:
                    raise ValueError("The table is damaged")
            # Every page was read to check the table; the lookups read again what they need, a few pages each and
            # none of their neighbours.
            mapped.madvise(mmap.MADV_DONTNEED)
            mapped.madvise(mmap.MADV_RANDOM)
            os.posix_fadvise(stream.fileno(), 0, 0, os.POSIX_FADV_DONTNEED)
            return Table(mapped, made.decode("ascii"), cities, networks, names, blob)
        except (ValueError, TypeError):
            mapped.close()
            raise


class _Download:
    """The lines of a gzipped list, read as they arrive; `close` lets go of the connection if they never are."""

    def __init__(self, answer: IO[bytes]) -> None:
        self._answer = answer

    def __iter__(self) -> Iterator[str]:
        try:
            with gzip.GzipFile(fileobj=self._answer) as unzipped:
                yield from io.TextIOWrapper(unzipped, encoding="utf-8", errors="replace", newline="")
        finally:
            self._answer.close()

    def close(self) -> None:
        self._answer.close()


def _download(url: str) -> _Download:
    """The request is made now, so that a missing file is known before any reading."""
    request = urllib.request.Request(url, headers={"User-Agent": AGENT})
    return _Download(urllib.request.urlopen(request, timeout=DOWNLOAD_SECONDS))  # noqa: S310 - fixed https URLs


def _months(now: datetime) -> Iterator[str]:
    year, month = now.year, now.month
    for _ in range(MONTHS_BACK):
        yield f"{year:04d}-{month:02d}"
        year, month = (year - 1, 12) if month == 1 else (year, month - 1)


def update(directory: Path, fetch: Callable[[str], Iterable[str]] = _download, now: datetime | None = None) -> tuple[int, int]:
    """Rebuild the table from the newest month whose two lists are both out; its ranges of cities and of networks."""
    now = now or datetime.now(timezone.utc)
    for month in _months(now):
        opened: list[Iterable[str]] = []
        try:
            for url in (CITIES, NETWORKS):
                opened.append(fetch(url.format(month=month)))
            built = build(city_rows(opened[0]), network_rows(opened[1]))
        except urllib.error.HTTPError as error:
            error.close()
            if error.code == 404:
                continue
            raise
        finally:
            for kept in opened:
                getattr(kept, "close", lambda: None)()
        save(directory, built, now)
        return len(built.city_starts), len(built.network_starts)
    raise ValueError(f"No lists for the last {MONTHS_BACK} months")


# ---- what the counter keeps: one file for each UTC day -------------------------------------------------------

def day_path(directory: Path, day: str) -> Path:
    return directory / DAYS / f"{day}.json"


def write_day(directory: Path, day: str, sites: dict[str, dict[str, list[int]]]) -> None:
    """The counts of one day, by site and place: [visits of browsers, visits of programs]. No address, no link."""
    folder = directory / DAYS
    temporary: Path | None = None
    try:
        folder.mkdir(mode=0o750, exist_ok=True)
        fd, name = tempfile.mkstemp(dir=folder, prefix=".day-")
        temporary = Path(name)
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            json.dump({"v": 1, "date": day, "sites": sites}, stream, separators=(",", ":"), sort_keys=True)
        temporary.replace(day_path(directory, day))
    except OSError:
        pass  # counted on; the next save comes in a minute
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def read_day(directory: Path, day: str, valid: Callable[[str], bool] = lambda alias: True) -> dict[str, dict[str, list[int]]]:
    """A day as saved; what does not have the shape of one is left out, not believed."""
    try:
        with day_path(directory, day).open(encoding="utf-8") as stream:
            saved = json.loads(stream.read(16 * 1024 * 1024))
        sites = saved["sites"] if saved["v"] == 1 and saved["date"] == day else {}
        return {
            alias: {key: [cell[0], cell[1]] for key, cell in counted.items() if KEY.fullmatch(key)
                    and isinstance(cell, list) and len(cell) == 2
                    and all(type(count) is int and 0 <= count <= MAX_COUNT for count in cell)}
            for alias, counted in sites.items() if isinstance(alias, str) and valid(alias) and isinstance(counted, dict)
        }
    except (OSError, ValueError, KeyError, TypeError, AttributeError, RecursionError):
        return {}


def prune(directory: Path, today: str, keep: int = KEEP_DAYS) -> None:
    """Days older than `keep` go, as the receiver's day counts do."""
    oldest = (date.fromisoformat(today) - timedelta(days=keep)).isoformat()
    try:
        for path in (directory / DAYS).glob("????-??-??.json"):
            if path.stem < oldest:
                path.unlink(missing_ok=True)
    except OSError:
        pass


# ---- the report -----------------------------------------------------------------------------------------------

def _add(group: dict[str, list[int]], name: str, cell: list[int]) -> None:
    kept = group.setdefault(name, [0, 0])
    kept[0] += cell[0]
    kept[1] += cell[1]


def _line(out: IO[str], title: str, group: dict[str, list[int]], limit: int) -> None:
    ranked = sorted(group.items(), key=lambda item: (-sum(item[1]), item[0]))[:limit]
    print(f"  {title}: " + "; ".join(f"{name} {sum(cell)} ({cell[0]} browsers, {cell[1]} programs)" for name, cell in ranked),
          file=out)


def report(directory: Path, days: int, site: str | None, top: int, out: IO[str], today: date | None = None) -> int:
    today = today or datetime.now(timezone.utc).date()
    wanted = [(today - timedelta(days=back)).isoformat() for back in range(days - 1, -1, -1)]
    sites: dict[str, dict[str, list[int]]] = {}
    counted_days: dict[str, set[str]] = {}
    for day in wanted:
        for alias, counted in read_day(directory, day).items():
            if site is None or alias == site:
                counted_days.setdefault(alias, set()).add(day)
                for key, cell in counted.items():
                    _add(sites.setdefault(alias, {}), key, cell)
    print(f"Visits by place, {wanted[0]} .. {wanted[-1]} (UTC). IP Geolocation by DB-IP, https://db-ip.com (CC BY 4.0).",
          file=out)
    print("A visit is one visitor's requests to one site with no pause over half an hour. 'browsers' are clients that "
          "call themselves one (scanners that do are among them); 'programs' say what they are. A place is where the "
          "address is listed, which is not where its user is; 'hosting' is a guess from the network's name.", file=out)
    if not sites:
        print("\nNothing has been counted for these days.", file=out)
        return 0
    for alias in sorted(sites):
        total = [sum(cell[0] for cell in sites[alias].values()), sum(cell[1] for cell in sites[alias].values())]
        print(f"\n{alias}: {sum(total)} visits on {len(counted_days[alias])} days, {total[0]} by browsers, "
              f"{total[1]} by programs", file=out)
        by_network: dict[str, list[int]] = {}
        by_country: dict[str, list[int]] = {}
        by_city: dict[str, list[int]] = {}
        for key, cell in sites[alias].items():
            country, region, city, network = key.split("|")
            _add(by_network, network, cell)
            _add(by_country, country, cell)
            _add(by_city, f"{country} {city} ({region})" if city else f"{country} (no city)", cell)
        _line(out, "networks", by_network, len(NETWORK_NAMES) + 2)
        _line(out, "countries", by_country, top)
        _line(out, "cities", by_city, top)
        if "cato" in by_network:
            print(f"  !! {sum(by_network['cato'])} visits came from addresses of Cato Networks that the geoblock does "
                  "not list (role geoblock): its list is missing a range.", file=out)
    return 0


def check(directory: Path, out: IO[str]) -> int:
    """Reads the table back and looks two well-known addresses up; a table that does that is a table that works."""
    table = load(directory / TABLE)
    try:
        print(f"{TABLE}: made {table.made}, {len(table)} city ranges, {table.networks} network ranges", file=out)
        known = 0
        for address in ("8.8.8.0", "1.1.1.0"):
            place = table.place(ipaddress.ip_address(address))
            print(f"  {address}: {place.key if place else 'unknown'}", file=out)
            known += bool(place and place.country != "ZZ" and place.network != UNKNOWN)
        if known != 2:
            raise ValueError("Two well-known addresses are not in the table")
    finally:
        table.close()
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="The city and kind of network of visitors' addresses, for HomeLab Pulse")
    commands = parser.add_subparsers(dest="command", required=True)
    for name, text in (("update", "Rebuild the table from DB-IP's lists"), ("check", "Read the table back and use it"),
                       ("report", "Add up what the counter has kept of the visits by place")):
        command = commands.add_parser(name, help=text)
        command.add_argument("directory", type=Path, help="Where the table and the days are kept")
        if name == "report":
            command.add_argument("--days", type=int, default=7, help="How many days back, today included")
            command.add_argument("--site", help="One site's alias")
            command.add_argument("--top", type=int, default=12, help="How many countries and cities for each site")
    args = parser.parse_args()
    try:
        if args.command == "update":
            cities, networks = update(args.directory)
            print(f"{cities} city ranges, {networks} network ranges", file=sys.stderr)
            return 0
        if args.command == "check":
            return check(args.directory, sys.stdout)
        return report(args.directory, max(1, min(args.days, KEEP_DAYS)), args.site, max(1, args.top), sys.stdout)
    except (OSError, ValueError, EOFError, zlib.error, csv.Error, http.client.HTTPException) as error:
        # The table from before stays. The reason names a file or a list, never an address.
        parser.exit(1, f"{args.command} failed ({type(error).__name__}: {error})\n")


if __name__ == "__main__":
    raise SystemExit(main())
