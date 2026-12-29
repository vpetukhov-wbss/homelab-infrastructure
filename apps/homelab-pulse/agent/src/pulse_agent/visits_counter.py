"""Count the visits to the lab's sites from the edge's log, and keep nothing that points at a person.

Caddy on this machine sends a line for every request it answered for one of the sites to this
program's socket, cut down where it is made (role edge): no link, no header but the browser's name,
and the address shortened to its first three parts. Of each line this keeps counts: the minute, the
site, how it was answered and how long that took, whether a person, a program or the lab's own
network asked, and the country the address is registered to. The line itself is let go.

Where the owner has asked for it (role pulse_agent, pulse_agent_visit_places), a visit is also counted by the
city its address is listed in and the kind of network it belongs to (module places): a count for each day,
site, place and kind of network, in <state>/places/<date>.json, which the report of that module adds up. They
hold no address either, and the receiver and the dashboard never see them.

A visit is what one visitor asks of one site with no pause longer than half an hour. A visitor is
known again by a digest of the shortened address and the browser's name, salted with a secret that
is made at midnight (UTC) and never written anywhere: after midnight, or a restart, nobody can tell
whose a digest was, this program included.

Every five seconds it writes what it counted to <output>/visits.json for the agent, and once a
minute the counts of today to <state>/state.json, so that a restart loses none. Neither file holds
an address, a link or a browser's name.

Caddy keeps its connection open, and the lab's site checks pass through it every few seconds (they
are not counted). While no connection has been open for half a minute, the count does not know
whether nobody came or Caddy sends nothing, and visits.json says that it is unavailable instead.
"""

import argparse
import hashlib
import ipaddress
import json
import os
import re
import selectors
import signal
import socket
import stat
import sys
import tempfile
import time
from collections import deque
from datetime import datetime, timezone
from pathlib import Path

from . import countries, places
from .collectors import visits as contract
from .snapshots import write_snapshot

SOCKET = "caddy.sock"
SNAPSHOT = "visits.json"
STATE = "state.json"
# The site checks have their own place on the screens. The edge sends them only here (log_name), where
# they keep its connection: they are not counted.
CHECK_AGENT = "HomeLab-Pulse-check/1"
WRITE_SECONDS = 5
# Caddy is back within about ten seconds of a restart of either side: it dials again with a line.
CONNECTED_SECONDS = 30
SAVE_SECONDS = 60
TABLE_SECONDS = 300
VISIT_SECONDS = 30 * 60
REQUEST_SECONDS = 60
# Yesterday's countries are sent on for a while after midnight, so that its last minutes are not lost.
YESTERDAY_SECONDS = 10 * 60
# Lines whose time is further from the clock than this are counted now.
CLOCK_SKEW_SECONDS = 300
MAX_LINE = 16 * 1024
MAX_CONNECTIONS = 8
MAX_VISITORS = 200_000
# Places counted for one site on one day, the rest together: a scan from everywhere cannot fill the disk.
MAX_PLACES = 300
UNKNOWN_PLACE = "ZZ|||unknown"
OTHER_PLACE = "ZZ|||other"
# All the sites together, newest first, so that the reading stays well inside the agent's sample.
MAX_MINUTE_ROWS = 60
MAX_REQUEST_MARKS = 60
HOST = re.compile(r"[a-z0-9](?:[a-z0-9.-]{0,251}[a-z0-9])?")
# Where the lab and the owner ask from: the overlay and WireGuard, the home's LAN, Docker's networks and
# the machine itself. A visitor from the Internet never has such an address.
OWN = tuple(ipaddress.ip_network(network) for network in (
    "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16",
    "fc00::/7", "fe80::/10", "::1/128"))
RESULT = {1: "answered", 2: "answered", 3: "moved", 4: "missing", 5: "failed"}
VISITOR = {"person": "people", "bot": "bots", "own": "own"}
# A browser says it is one in the same words; a program names itself, and those that pretend to be a
# browser mostly still say what they are.
BROWSER = "Mozilla/5.0 ("
PROGRAM = re.compile(
    r"bot|crawl|spider|slurp|scan|fetch|monitor|preview|probe|check|curl|wget|python|httpx|aiohttp|requests"
    r"|go-http|java|okhttp|libwww|perl|ruby|php|node|axios|undici|headless|phantom|selenium|puppeteer"
    r"|playwright|zgrab|masscan|nmap|nikto|nuclei|sqlmap|censys|shodan|expanse|leakix|httpclient|winhttp"
    r"|postman|insomnia|facebookexternalhit|whatsapp|telegram|discord|slack|skype|embedly|pinterest"
    r"|lighthouse|pagespeed|gtmetrix|pingdom|uptime|statuscake|datadog|newrelic|site24x7|stripe",
    re.IGNORECASE,
)


def is_person(agent: str) -> bool:
    return agent.startswith(BROWSER) and not PROGRAM.search(agent)


def _stamp(moment: float, precise: bool = False) -> str:
    at = datetime.fromtimestamp(moment, timezone.utc)
    return at.strftime("%Y-%m-%dT%H:%M:%S.") + f"{at.microsecond // 1000:03d}Z" if precise \
        else at.strftime("%Y-%m-%dT%H:%M:%SZ")


def _date(moment: float) -> str:
    return datetime.fromtimestamp(moment, timezone.utc).strftime("%Y-%m-%d")


class Visits:
    """The counts, and the digests that tell today's visitors apart; nothing else of them."""

    def __init__(self, hosts: dict[str, str], table: countries.Table | None, now: float, saved: dict | None = None,
                 where: places.Table | None = None, kept_places: dict | None = None):
        self.hosts = hosts
        self.table = table
        # The table of cities and networks; None where places are not counted or it is not made yet.
        self.where = where
        # Day -> site -> "country|region|city|network" -> [visits of browsers, visits of programs].
        self.places: dict[str, dict[str, dict[str, list[int]]]] = {}
        self.today = _date(now)
        self._salt = os.urandom(32)
        # Digest -> when last seen; in the order last seen, so the oldest go first.
        self._seen: dict[bytes, float] = {}
        self.minutes: dict[tuple[str, int], dict[str, int]] = {}
        self.days: dict[str, dict[str, dict[str, int]]] = {}
        self.requests: dict[str, deque] = {}
        self._restore(saved or {}, now)
        self._restore_places(kept_places or {})

    def count(self, line: bytes, now: float) -> bool:
        """Count one line of the edge's log; False if it is not one to count."""
        try:
            entry = json.loads(line)
            request = entry["request"]
            host, status, agent = request["host"], entry["status"], entry.get("ua", "")
            address = ipaddress.ip_address(request.get("client_ip") or request["remote_ip"])
            duration, moment = entry["duration"], entry["ts"]
        except (ValueError, KeyError, TypeError, AttributeError, RecursionError):
            return False
        if not isinstance(host, str) or type(status) is not int or not isinstance(agent, str) \
                or type(duration) not in (int, float) or type(moment) not in (int, float):
            return False
        alias = self.hosts.get(host.split(":")[0].lower())
        # 101: a live connection that has just ended, which says nothing of when it began or how fast
        # it was answered.
        if alias is None or agent == CHECK_AGENT or not 100 <= status <= 599 or status == 101:
            return False

        self._turn(now)
        when = moment if abs(moment - now) < CLOCK_SKEW_SECONDS else now
        kind = "own" if any(address in network for network in OWN) else "person" if is_person(agent) else "bot"
        visit = self._is_new(alias, str(address), agent, when)
        result = RESULT[status // 100]
        minute = int(when // 60) * 60
        row = self.minutes.setdefault((alias, minute), dict.fromkeys((*contract.RESULTS, *contract.VISITORS), 0))
        row[result] += 1
        mark: dict[str, object] = {"at": when, "result": result, "from": kind, "visit": visit}
        if 0 <= duration * 1000 <= contract.MAX_MILLISECONDS:
            mark["ms"] = round(duration * 1000, 1)
        # Every visitor's request has its country, for the arcs of the globe; the lab's own has none.
        code = None if kind == "own" else (self.table.country(address) if self.table else None) or "ZZ"
        if code:
            mark["country"] = code
        if visit:
            row[VISITOR[kind]] += 1
            # The countries of the day are people's visits only: where visitors come from, not what scans.
            if kind == "person":
                per_site = self.days.setdefault(_date(when), {}).setdefault(alias, {})
                per_site[code] = per_site.get(code, 0) + 1
            if kind != "own" and self.where is not None:
                self._place(alias, address, kind, when)
        self.requests.setdefault(alias, deque(maxlen=contract.MAX_REQUESTS * 4)).append(mark)
        return True

    def snapshot(self, now: float) -> dict[str, object]:
        self._turn(now)
        self.forget(now)
        sites: dict[str, dict[str, list]] = {}
        rows = sorted(self.minutes.items(), key=lambda item: item[0][1])[-MAX_MINUTE_ROWS:]
        for (alias, minute), row in rows:
            sites.setdefault(alias, {}).setdefault("minutes", []).append({"at": _stamp(minute), **row})
        for date in sorted(self.days):
            for alias, codes in self.days[date].items():
                top = sorted(codes.items(), key=lambda item: (-item[1], item[0]))[:contract.MAX_COUNTRIES]
                sites.setdefault(alias, {}).setdefault("days", []).append({"date": date, "countries": dict(top)})
        marks = sorted(
            ((mark["at"], alias, mark) for alias, kept in self.requests.items() for mark in kept
             if mark["at"] > now - REQUEST_SECONDS),
            key=lambda item: item[0],
        )[-MAX_REQUEST_MARKS:]
        for at, alias, mark in marks:
            listed = sites.setdefault(alias, {}).setdefault("requests", [])
            if len(listed) < contract.MAX_REQUESTS:
                listed.append({**mark, "at": _stamp(at, precise=True)})
        return {"status": "available", "observedAt": _stamp(now), "sites": sites}

    def forget(self, now: float) -> None:
        """What is no longer sent: older minutes and requests, yesterday after a while, and visitors gone."""
        oldest = int(now // 60) * 60 - (contract.MAX_MINUTES - 1) * 60
        self.minutes = {key: row for key, row in self.minutes.items() if key[1] >= oldest}
        keep = {self.today, _date(now - YESTERDAY_SECONDS)}
        self.days = {date: counted for date, counted in self.days.items() if date in keep}
        # Written by the minute (_save_places), so that the days that go here are long on disk.
        self.places = {date: counted for date, counted in self.places.items() if date in keep}
        for kept in self.requests.values():
            while kept and kept[0]["at"] <= now - REQUEST_SECONDS:
                kept.popleft()
        while self._seen and (len(self._seen) > MAX_VISITORS or next(iter(self._seen.values())) < now - VISIT_SECONDS):
            del self._seen[next(iter(self._seen))]

    def saved(self) -> dict[str, object]:
        """Today's counts, to be read again after a restart. The digests and their salt are not in it."""
        return {
            "today": self.today,
            "minutes": [[alias, minute, row] for (alias, minute), row in self.minutes.items()],
            "days": self.days,
        }

    def _place(self, alias: str, address, kind: str, when: float) -> None:
        """One more visit from the place and the kind of network this address is in; the address is not kept."""
        try:
            place = self.where.place(address) if self.where is not None else None
        except (ValueError, IndexError):
            # A table that passed its checks and still cannot answer is no reason to stop counting.
            place = None
        counted = self.places.setdefault(_date(when), {}).setdefault(alias, {})
        key = place.key if place else UNKNOWN_PLACE
        if key not in counted and len(counted) >= MAX_PLACES:
            key = OTHER_PLACE
        counted.setdefault(key, [0, 0])[0 if kind == "person" else 1] += 1

    def _restore_places(self, kept: dict) -> None:
        """What was counted today before a restart, as places.read_day gave it back."""
        for day, sites in kept.items():
            for alias, counted in sites.items():
                if alias in self.hosts.values():
                    self.places.setdefault(day, {})[alias] = dict(list(counted.items())[:MAX_PLACES])

    def _is_new(self, alias: str, address: str, agent: str, when: float) -> bool:
        digest = hashlib.blake2b(
            "\0".join((alias, address, agent)).encode("utf-8", "replace"), key=self._salt, digest_size=16,
        ).digest()
        last = self._seen.pop(digest, None)
        self._seen[digest] = when
        return last is None or when - last > VISIT_SECONDS

    def _turn(self, now: float) -> None:
        """A new day, a new secret: nobody is known again from yesterday."""
        today = _date(now)
        if today != self.today:
            self.today, self._salt = today, os.urandom(32)
            self._seen.clear()

    def _restore(self, saved: dict, now: float) -> None:
        try:
            minutes, days = saved.get("minutes", []), saved.get("days", {})
            for alias, minute, row in minutes:
                if alias in self.hosts.values() and type(minute) is int and set(row) == set(contract.RESULTS) | set(contract.VISITORS) \
                        and all(type(value) is int and 0 <= value <= contract.MAX_COUNT for value in row.values()):
                    self.minutes[(alias, minute)] = dict(row)
            for date, counted in days.items():
                for alias, codes in counted.items():
                    if alias in self.hosts.values() and all(
                            contract.COUNTRY.fullmatch(code) and type(value) is int and 0 < value <= contract.MAX_COUNT
                            for code, value in codes.items()):
                        self.days.setdefault(date, {})[alias] = dict(codes)
        except (AttributeError, TypeError, ValueError):
            self.minutes, self.days = {}, {}
        self.forget(now)


def hosts_of(settings: dict) -> dict[str, str]:
    """The edge's name of each site -> its alias, as approved (role pulse_agent)."""
    hosts = settings["hosts"]
    if not isinstance(hosts, dict) or not 1 <= len(hosts) <= 64 \
            or not all(isinstance(host, str) and HOST.fullmatch(host) for host in hosts) \
            or not all(isinstance(alias, str) and contract.ALIAS.fullmatch(alias) for alias in hosts.values()) \
            or len(set(hosts.values())) > contract.MAX_SITES:
        raise ValueError("Invalid list of hosts")
    return dict(hosts)


def listen(path: Path) -> socket.socket:
    """The socket Caddy writes to. Only a socket left by an earlier run is replaced, never another file."""
    try:
        if not stat.S_ISSOCK(path.lstat().st_mode):
            raise ValueError(f"{path.name} exists and is not a socket")
        path.unlink()
    except FileNotFoundError:
        pass
    listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    old = os.umask(0o177)
    try:
        listener.bind(str(path))
    finally:
        os.umask(old)
    listener.listen(MAX_CONNECTIONS)
    listener.setblocking(False)
    return listener


def _load_table(path: Path) -> tuple[countries.Table | None, float]:
    try:
        return countries.load(path), path.stat().st_mtime
    except (OSError, ValueError):
        return None, 0.0


def _load_places(path: Path) -> tuple[places.Table | None, float]:
    """The table of cities and networks, and when its file was made. A bad file is answered by None, and is not
    read again until it is made again: reading it checks all of it."""
    try:
        made = path.stat().st_mtime
    except OSError:
        return None, 0.0
    try:
        return places.load(path), made
    except (OSError, ValueError):
        return None, made


def _save_places(state_dir: Path, visits: Visits) -> None:
    for day, sites in visits.places.items():
        places.write_day(state_dir, day, sites)
    places.prune(state_dir, visits.today)


def _load_state(path: Path) -> dict | None:
    try:
        with path.open(encoding="utf-8") as stream:
            saved = json.loads(stream.read(1024 * 1024))
        return saved if isinstance(saved, dict) else None
    except (OSError, ValueError, RecursionError):
        return None


def _save_state(path: Path, visits: Visits) -> None:
    fd, name = tempfile.mkstemp(dir=path.parent, prefix=".state-")
    temporary = Path(name)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            json.dump(visits.saved(), stream, separators=(",", ":"))
        temporary.replace(path)
    except OSError:
        pass  # counted on; the next save comes in a minute
    finally:
        temporary.unlink(missing_ok=True)


def serve(settings: dict, socket_dir: Path, output: Path, state_dir: Path, stopping: list | None = None,
          *, stop_after: float | None = None) -> None:
    """Until something is put into `stopping` (the signal handler), or for `stop_after` seconds."""
    hosts = hosts_of(settings)
    table_path = state_dir / countries.TABLE
    table, table_time = _load_table(table_path)
    # Places are counted where the settings say so and the table is made; the day's file is read again
    # after a restart, as the state is.
    counting_places = settings.get("places") is True
    places_path = state_dir / places.TABLE
    where, where_time = _load_places(places_path) if counting_places else (None, 0.0)
    started = time.time()
    visits = Visits(hosts, table, started, _load_state(state_dir / STATE), where,
                    {_date(started): places.read_day(state_dir, _date(started), lambda alias: alias in hosts.values())}
                    if counting_places else None)
    listener = listen(socket_dir / SOCKET)
    selector = selectors.DefaultSelector()
    selector.register(listener, selectors.EVENT_READ, None)
    stopping = [] if stopping is None else stopping
    if not counting_places:
        places_said = "no places"
    elif where is not None:
        places_said = f"places from a table of {len(where)} ranges"
    elif where_time:
        places_said = "places, but the table of them cannot be read"
    else:
        places_said = "places, but no table of them yet"
    print(f"Counting the visits to {len(set(hosts.values()))} sites; "
          f"{'a table of ' + str(len(table)) + ' ranges' if table else 'no table of countries yet'}; "
          f"{places_said}; unavailable until Caddy connects", file=sys.stderr)
    write_at = save_at = table_at = 0.0
    connected_at: float | None = None  # monotonic: when a connection of Caddy's was last open
    sending = False

    def connected() -> bool:
        return connected_at is not None and time.monotonic() - connected_at <= CONNECTED_SECONDS

    ends = time.monotonic() + stop_after if stop_after is not None else None
    try:
        while not stopping and (ends is None or time.monotonic() < ends):
            for key, _ in selector.select(timeout=0.5):
                if key.data is None:
                    _accept(selector, listener)
                else:
                    _read(selector, key, visits)
            if len(selector.get_map()) > 1:
                connected_at = time.monotonic()
            now = time.time()
            if now >= write_at:
                if connected() != sending:
                    sending = not sending
                    print("Caddy is connected: counting" if sending else
                          f"Caddy has not been connected for {CONNECTED_SECONDS} s: the count is unavailable",
                          file=sys.stderr)
                write_snapshot(output / SNAPSHOT, visits.snapshot(now) if sending else unavailable(now))
                write_at = now + WRITE_SECONDS
            if now >= save_at:
                _save_state(state_dir / STATE, visits)
                if counting_places:
                    _save_places(state_dir, visits)
                save_at = now + SAVE_SECONDS
            if now >= table_at:
                table_at = now + TABLE_SECONDS
                if _changed(table_path, table_time):
                    visits.table, table_time = _load_table(table_path)
                if counting_places and _changed(places_path, where_time):
                    fresh, where_time = _load_places(places_path)
                    if fresh is None:
                        print("Places: the new table cannot be read; going on with the one before", file=sys.stderr)
                    else:
                        old, visits.where = visits.where, fresh
                        if old is not None:
                            old.close()
                        print(f"Places: a table of {len(fresh)} ranges, made {fresh.made}", file=sys.stderr)
    finally:
        _save_state(state_dir / STATE, visits)
        if counting_places:
            _save_places(state_dir, visits)
        try:
            now = time.time()
            write_snapshot(output / SNAPSHOT, visits.snapshot(now) if connected() else unavailable(now))
        except OSError:
            pass
        for key in list(selector.get_map().values()):
            key.fileobj.close()
        selector.close()
        if visits.where is not None:
            visits.where.close()


def unavailable(now: float) -> dict[str, object]:
    """What the agent is told while Caddy sends nothing: no counts, which would be zeros nobody counted."""
    return {"status": "unavailable", "observedAt": _stamp(now)}


def _changed(path: Path, known: float) -> bool:
    try:
        return path.stat().st_mtime != known
    except OSError:
        return False


def _accept(selector: selectors.BaseSelector, listener: socket.socket) -> None:
    try:
        connection, _ = listener.accept()
    except OSError:
        return
    if len(selector.get_map()) > MAX_CONNECTIONS:
        connection.close()
        return
    connection.setblocking(False)
    selector.register(connection, selectors.EVENT_READ, bytearray())


def _read(selector: selectors.BaseSelector, key: selectors.SelectorKey, visits: Visits) -> None:
    connection, waiting = key.fileobj, key.data
    try:
        chunk = connection.recv(65536)
    except BlockingIOError:
        return
    except OSError:
        chunk = b""
    if not chunk:
        selector.unregister(connection)
        connection.close()
        return
    waiting += chunk
    while (end := waiting.find(b"\n")) >= 0:
        line = bytes(waiting[:end])
        del waiting[:end + 1]
        if len(line) <= MAX_LINE:
            visits.count(line, time.time())
    if len(waiting) > MAX_LINE:
        # Too long to be one of the edge's lines; what is left of it fails to read as one.
        waiting.clear()


def main() -> int:
    parser = argparse.ArgumentParser(description="Count the visits to the lab's sites for HomeLab Pulse")
    parser.add_argument("hosts", type=Path, help="The edge's names of the sites, as JSON")
    parser.add_argument("socket_dir", type=Path, help="Where Caddy finds the socket")
    parser.add_argument("output_dir", type=Path, help="Snapshot directory")
    parser.add_argument("state_dir", type=Path, help="Today's counts and the table of countries")
    args = parser.parse_args()
    stopping: list = []
    signal.signal(signal.SIGTERM, lambda *_: stopping.append(True))
    try:
        serve(json.loads(args.hosts.read_bytes()), args.socket_dir, args.output_dir, args.state_dir, stopping)
    except (OSError, KeyError, TypeError, ValueError, RecursionError) as error:
        parser.exit(1, f"The visits could not be counted ({type(error).__name__}: {error})\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
