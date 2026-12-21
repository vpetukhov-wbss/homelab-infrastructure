"""Ask every site of the lab for one page, the way a visitor's browser does, and time it.

Each site is asked twice. First through the edge, by its name: the edge's own address, the site's
certificate checked in full. Then straight from the app, past the edge, where it has an address of its
own. Together the two say where a site broke. The producer runs every 15 seconds as an account of
its own; what it writes is words, times and milliseconds, never an address, a name or a page.
"""

import argparse
import http.client
import io
import json
import re
import socket
import ssl
import threading
import time
from datetime import datetime, timedelta, timezone
from functools import lru_cache
from ipaddress import IPv4Address
from pathlib import Path

from .collectors import sites
from .snapshots import write_snapshot

# Without a contact or an address: the sites' logs show what is asking, and nothing more.
AGENT = "HomeLab-Pulse-check/1"
SNAPSHOT = "sites.json"
ANSWER_SECONDS = 5
# Straight from the app: only a second opinion, so that a run with everything down is still short.
DIRECT_SECONDS = 3
# One site after the other, so that the checks do not slow each other down: a healthy one is over
# long before the next begins, and one that hangs holds up nobody.
STAGGER_SECONDS = 0.12
RUN_SECONDS = 13
KEEP = timedelta(minutes=2)
MAX_PAGE_BYTES = 1024 * 1024
HOST = re.compile(r"[a-z0-9](?:[a-z0-9.-]{0,251}[a-z0-9])?")
PATH = re.compile(r"/[A-Za-z0-9._/-]{0,120}")


class Target:
    """Where to ask: an address that is written down, never one that a name resolves to."""

    def __init__(self, data: dict, trust: Path | None):
        self.address = str(IPv4Address(data["address"]))
        self.port = data["port"]
        if type(self.port) is not int or not 0 < self.port < 65536 or type(data["tls"]) is not bool:
            raise ValueError("Invalid site target")
        self.context = _trusting(trust) if data["tls"] else None


@lru_cache
def _trusting(authority: Path | None) -> ssl.SSLContext:
    """The checks a browser makes; reading the system's authorities takes longer than a check, so once."""
    return ssl.create_default_context(cafile=str(authority) if authority else None)


class Site:
    def __init__(self, data: dict, trust: Path | None):
        self.host, self.path, self.status = data["host"], data["path"], data["status"]
        if not HOST.fullmatch(self.host) or not PATH.fullmatch(self.path) or type(self.status) is not int:
            raise ValueError("Invalid site")
        self.edge = Target(data["edge"], None)
        self.direct = Target(data["direct"], trust if data["direct"].get("ownAuthority") else None) \
            if data.get("direct") else None


class Answer(io.RawIOBase):
    """The answering side of a connection. A socket's own time limit starts again with every piece that comes
    in, so a page that drips would hold a check for minutes; here all the pieces share one moment."""

    def __init__(self, connection: socket.socket, deadline: float):
        super().__init__()
        self.connection, self.deadline = connection, deadline

    def makefile(self, _mode: str) -> io.BufferedReader:
        return io.BufferedReader(self)

    def readable(self) -> bool:
        return True

    def readinto(self, buffer) -> int:
        self.connection.settimeout(_left(self.deadline))
        return self.connection.recv_into(buffer)


def ask(site: Site, target: Target, seconds: float = ANSWER_SECONDS) -> tuple[dict[str, object], str | None]:
    """One request on a connection of its own: the result with its four parts, and the certificate's end."""
    deadline = time.monotonic() + seconds
    expires = None
    marks = [time.monotonic()]
    connection = None
    step = "unreachable"
    try:
        connection = socket.create_connection((target.address, target.port), timeout=seconds)
        connection.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        marks.append(time.monotonic())
        step = "broken"
        if target.context:
            connection.settimeout(_left(deadline))
            connection = target.context.wrap_socket(connection, server_hostname=site.host)
            expires = _expiry(connection.getpeercert())
        marks.append(time.monotonic())
        client = http.client.HTTPConnection(site.host)
        client.sock = connection
        connection.settimeout(_left(deadline))
        client.request("GET", site.path, headers={"User-Agent": AGENT, "Accept": "*/*", "Connection": "close"})
        answer = http.client.HTTPResponse(Answer(connection, deadline), method="GET")
        answer.begin()
        marks.append(time.monotonic())
        size = 0
        while size <= MAX_PAGE_BYTES and not answer.isclosed():
            size += len(answer.read(65536))
        if answer.isclosed() and answer.length:
            raise http.client.IncompleteRead(b"", answer.length)
        marks.append(time.monotonic())
    except ssl.SSLCertVerificationError:
        return {"result": "certificate"}, None
    except TimeoutError:
        # Nobody at the address is not the same as somebody who does not answer.
        return {"result": step if step == "unreachable" else "timeout"}, expires
    except (OSError, http.client.HTTPException, ValueError):
        return {"result": step}, expires
    finally:
        if connection is not None:
            connection.close()
    if answer.status != site.status:
        return {"result": "status"}, expires
    parts = (round((after - before) * 1000, 1) for before, after in zip(marks, marks[1:]))
    return {"result": "ok", **dict(zip(sites.PARTS, parts))}, expires


def _left(deadline: float) -> float:
    left = deadline - time.monotonic()
    if left <= 0:
        raise TimeoutError
    return left


def _expiry(certificate: dict | None) -> str | None:
    end = (certificate or {}).get("notAfter")
    return _stamp(datetime.fromtimestamp(ssl.cert_time_to_seconds(end), timezone.utc)) if end else None


def _stamp(moment: datetime) -> str:
    return moment.strftime("%Y-%m-%dT%H:%M:%SZ")


def _look_up(host: str, found: dict[str, float]) -> None:
    started = time.monotonic()
    try:
        socket.getaddrinfo(host, 443, socket.AF_INET, socket.SOCK_STREAM)
        found["lookupMs"] = round((time.monotonic() - started) * 1000, 1)
    except OSError:
        pass  # the check goes to a known address: a resolver that is down is not the site's failure


def look(site: Site, delay: float, found: dict[str, object]) -> None:
    """One check of one site. `found` is filled only when both questions have their answers."""
    time.sleep(delay)
    lookup: dict[str, float] = {}
    threading.Thread(target=_look_up, args=(site.host, lookup), daemon=True).start()
    at = _stamp(datetime.now(timezone.utc))
    edge, expires = ask(site, site.edge)
    direct = ask(site, site.direct, DIRECT_SECONDS)[0] if site.direct else None
    check: dict[str, object] = {"at": at, "edge": {**edge, **lookup}}
    if direct:
        check["direct"] = {"result": "ok", "totalMs": round(sum(direct[part] for part in sites.PARTS), 1)} \
            if direct["result"] == "ok" else direct
    found["check"], found["expires"] = check, expires


def refresh(settings: dict, output: Path, trust: Path | None = None) -> None:
    approved = settings["sites"]
    if not isinstance(approved, dict) or not 1 <= len(approved) <= sites.MAX_SITES \
            or not all(map(sites.ALIAS.fullmatch, approved)):
        raise ValueError("Invalid site list")
    wanted = {alias: Site(data, trust) for alias, data in approved.items()}
    path = output / SNAPSHOT
    earlier = _earlier(path)
    found: dict[str, dict[str, object]] = {alias: {} for alias in wanted}
    threads = [
        threading.Thread(target=look, args=(site, index * STAGGER_SECONDS, found[alias]), daemon=True)
        for index, (alias, site) in enumerate(wanted.items())
    ]
    end = time.monotonic() + RUN_SECONDS
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join(max(0, end - time.monotonic()))

    readings = {}
    for alias, reading in found.items():
        before = earlier.get(alias, {})
        checks = before.get("checks", []) + ([reading["check"]] if "check" in reading else [])
        if checks:
            readings[alias] = {"checks": checks[-sites.MAX_CHECKS:]}
            expires = reading.get("expires") or before.get("certificateExpiresAt")
            if expires:
                readings[alias]["certificateExpiresAt"] = expires
    write_snapshot(path, {
        "status": "available" if readings else "unavailable", "observedAt": _stamp(datetime.now(timezone.utc)),
        "sites": readings,
    })


def _earlier(path: Path) -> dict[str, dict[str, object]]:
    """The last checks of the runs before, for a reading that overlaps with the one before it."""
    try:
        with path.open(encoding="utf-8") as stream:
            saved = json.loads(stream.read(sites.MAX_BYTES))["sites"]
        oldest = _stamp(datetime.now(timezone.utc) - KEEP)
        kept = {}
        for alias, reading in saved.items():
            reading = sites.site(reading)
            reading["checks"] = [check for check in reading["checks"] if check["at"] >= oldest]
            kept[alias] = reading
        return kept
    except (OSError, AttributeError, KeyError, TypeError, ValueError, RecursionError):
        return {}


def main() -> int:
    parser = argparse.ArgumentParser(description="Check the lab's sites for HomeLab Pulse")
    parser.add_argument("sites", type=Path, help="The approved sites, as JSON")
    parser.add_argument("output_dir", type=Path, help="Snapshot directory")
    parser.add_argument("--authority", type=Path, help="Certificate of the authority some apps sign their own with")
    args = parser.parse_args()
    try:
        refresh(json.loads(args.sites.read_bytes()), args.output_dir, args.authority)
    except (OSError, KeyError, TypeError, ValueError, RecursionError) as error:
        parser.exit(1, f"The sites could not be checked ({type(error).__name__})\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
