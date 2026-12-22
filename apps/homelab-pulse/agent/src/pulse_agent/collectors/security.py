"""Read fail2ban's recent bans from the local producer (security_probe).

What comes through here is only a jail name, the country the banned address is registered to, and
when fail2ban banned it. Never an address. What does not have exactly that shape makes the whole
reading unavailable.
"""

import re
from datetime import datetime, timezone
from pathlib import Path

from ..snapshots import read_snapshot

JAIL = re.compile(r"[a-z][a-z0-9_-]{0,31}")
COUNTRY = re.compile(r"[A-Z]{2}")
MOMENT = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")
FRESH_SECONDS = 180  # the producer writes every 60
MAX_BYTES = 16 * 1024
MAX_BANS = 50


class _Invalid(ValueError):
    pass


def collect(path: str) -> dict[str, object]:
    return read_snapshot(Path(path), datetime.now(timezone.utc), _security, FRESH_SECONDS, MAX_BYTES)


def _security(snapshot: dict) -> dict[str, object]:
    bans = snapshot["bans"]
    if not isinstance(bans, list) or len(bans) > MAX_BANS:
        raise _Invalid
    return {"bans": [_ban(item) for item in bans]}


def _ban(item: object) -> dict[str, object]:
    if not isinstance(item, dict) or item.keys() != {"jail", "country", "at"}:
        raise _Invalid
    jail, country, at = item["jail"], item["country"], item["at"]
    if (
        not isinstance(jail, str) or not JAIL.fullmatch(jail)
        or not isinstance(country, str) or not COUNTRY.fullmatch(country)
        or not isinstance(at, str) or not MOMENT.fullmatch(at)
    ):
        raise _Invalid
    datetime.strptime(at, "%Y-%m-%dT%H:%M:%SZ")  # ValueError (an _Invalid) for 2026-13-45
    return {"jail": jail, "country": country, "at": at}
