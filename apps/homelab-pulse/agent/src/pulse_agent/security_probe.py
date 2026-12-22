"""Read fail2ban's own log for its recent bans, and leave the agent one snapshot: jail and country,
never an address.

fail2ban already decides who it bans; this only reports what it did, as a comet on a map. It runs as
an account of its own (pulse-fail2ban, role pulse_agent) that can read /var/log/fail2ban.log (group
adm, granted by the unit, not by this account's own membership) and nothing more.

Only the sshd jail exists today, so a ban reported here is a scan or a guessed login, not a web
attack; geoblock is a standing policy, not a response to anything, and is never read here.

fail2ban logs a ban as `fail2ban.actions ... NOTICE [<jail>] Ban <ip>`, or, restored from before this
run, `Restore Ban <ip>`; an Unban, or one banned again (`Reban`), is not reported. The log has no
time zone; the role that installs fail2ban requires the host's clock to be UTC, so these timestamps
are read as UTC.
"""

import argparse
import ipaddress
import json
import re
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Iterator

from .countries import Table
from .countries import load as load_countries
from .snapshots import write_snapshot

WINDOW_SECONDS = 600     # how far back a look reports: many misses of the minute-long tick, not one
MAX_TAIL_BYTES = 262_144  # the log rotates weekly; this is minutes of it, not the whole file
MAX_BANS = 50
HOLD_SECONDS = 180        # a failed look leaves a snapshot this young as it is
LINE = re.compile(
    r"^(?P<stamp>\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}),\d{3}\s+fail2ban\.actions\s+\[\d+\]:\s+NOTICE\s+"
    r"\[(?P<jail>[a-z][a-z0-9_-]{0,31})\]\s+(?:Restore\s+)?Ban\s+(?P<ip>[0-9a-fA-F:.]{2,45})$"
)


def tail(path: Path, max_bytes: int = MAX_TAIL_BYTES) -> list[str]:
    with path.open("rb") as stream:
        stream.seek(0, 2)
        size = stream.tell()
        stream.seek(max(0, size - max_bytes))
        data = stream.read()
    # A partial first line, if the seek landed inside one, simply does not match a Ban line.
    return data.decode("utf-8", "replace").splitlines()


def bans(lines: list[str], since: datetime) -> Iterator[tuple[datetime, str, str]]:
    for line in lines:
        if not (match := LINE.match(line)):
            continue
        try:
            at = datetime.strptime(match["stamp"], "%Y-%m-%d %H:%M:%S").replace(tzinfo=timezone.utc)
        except ValueError:
            continue
        if at >= since:
            yield at, match["jail"], match["ip"]


def _recent(log: Path, table: Table, now: datetime) -> list[dict[str, object]]:
    since = now - timedelta(seconds=WINDOW_SECONDS)
    found = []
    for at, jail, ip in bans(tail(log), since):
        try:
            address = ipaddress.ip_address(ip)
        except ValueError:
            continue
        # IPv6 is not looked up (countries.Table is IPv4 only): left out, not shown without a country.
        if country := table.country(address):
            found.append({"jail": jail, "country": country, "at": _stamp(at)})
    return found[-MAX_BANS:]


def _young(path: Path, now: datetime) -> bool:
    """Whether the snapshot there is a good one that is still too young to give up on."""
    try:
        snapshot = json.loads(path.read_bytes())
        observed = datetime.fromisoformat(snapshot["observedAt"][:-1] + "+00:00")
        return snapshot["status"] == "available" and 0 <= (now - observed).total_seconds() < HOLD_SECONDS
    except (OSError, ValueError, KeyError, TypeError, AttributeError, RecursionError):
        return False


def _stamp(moment: datetime) -> str:
    return moment.astimezone(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def refresh(log: Path, table: Table, output: Path, now: datetime | None = None) -> None:
    now = now or datetime.now(timezone.utc)
    try:
        recent = _recent(log, table, now)
    except OSError as failure:
        print(f"security: {type(failure).__name__}: {failure}", file=sys.stderr)
        if not _young(output, now):
            write_snapshot(output, {"observedAt": _stamp(now), "status": "unavailable"})
        return
    write_snapshot(output, {"observedAt": _stamp(now), "status": "available", "bans": recent})


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Summarize fail2ban's recent bans by jail and country")
    parser.add_argument("log", type=Path, help="fail2ban's own log, e.g. /var/log/fail2ban.log")
    parser.add_argument("countries", type=Path, help="The table of countries built by pulse-countries")
    parser.add_argument("output", type=Path)
    args = parser.parse_args(argv)
    try:
        if not args.output.is_absolute():
            raise ValueError("The output path must be absolute")
        table = load_countries(args.countries)
    except (OSError, ValueError) as failure:
        parser.exit(1, f"Security snapshot could not be updated ({type(failure).__name__})\n")
    refresh(args.log, table, args.output)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
