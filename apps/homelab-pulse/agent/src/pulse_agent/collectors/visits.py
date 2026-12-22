"""Read the visits to the lab's sites from the local counter (visits_counter).

What comes through here is counts: per minute and site, how the requests were answered and how many
visits began, by people, by programs and from the lab's own network; per day, the countries people's
addresses are registered to; and the requests of the last minute, each with its time, result and
duration. Never an address, a link or a browser's name. What does not have exactly the counter's
shape makes the whole reading unavailable.
"""

import re
from datetime import datetime, timezone
from pathlib import Path

from ..snapshots import read_snapshot

ALIAS = re.compile(r"[a-z][a-z0-9_-]{0,31}")
MINUTE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:00Z")
DATE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}")
MOMENT = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z")
COUNTRY = re.compile(r"[A-Z]{2}")
RESULTS = ("answered", "moved", "missing", "failed")
VISITORS = ("people", "bots", "own")
FROM = ("person", "bot", "own")
FRESH_SECONDS = 60  # the counter writes every 5
MAX_BYTES = 32 * 1024
MAX_SITES = 16
MAX_MINUTES = 5  # of one site: the counter sends a minute again until it is surely through
MAX_DAYS = 2  # today, and yesterday for a few minutes after midnight
MAX_COUNTRIES = 64
MAX_REQUESTS = 40
MAX_COUNT = 1_000_000
MAX_MILLISECONDS = 60_000


class _Invalid(ValueError):
    pass


def collect(path: str) -> dict[str, object]:
    return read_snapshot(Path(path), datetime.now(timezone.utc), _visits, FRESH_SECONDS, MAX_BYTES)


def _visits(snapshot: dict) -> dict[str, object]:
    sites = snapshot["sites"]
    if not isinstance(sites, dict) or len(sites) > MAX_SITES or not all(map(ALIAS.fullmatch, sites)):
        raise _Invalid
    return {"sites": {alias: site(reading) for alias, reading in sites.items()}}


def site(reading: object) -> dict[str, object]:
    fields = _fields(reading, set(), {"minutes", "days", "requests"})
    values: dict[str, object] = {}
    if "minutes" in fields:
        values["minutes"] = _list(fields["minutes"], MAX_MINUTES, minute)
    if "days" in fields:
        values["days"] = _list(fields["days"], MAX_DAYS, day)
    if "requests" in fields:
        values["requests"] = _list(fields["requests"], MAX_REQUESTS, request)
    if not values:
        raise _Invalid
    return values


def minute(item: object) -> dict[str, object]:
    fields = _fields(item, {"at", *RESULTS, *VISITORS})
    if not isinstance(fields["at"], str) or not MINUTE.fullmatch(fields["at"]):
        raise _Invalid
    _moment(fields["at"], "%Y-%m-%dT%H:%M:%SZ")
    return {"at": fields["at"], **{key: _count(fields[key]) for key in (*RESULTS, *VISITORS)}}


def day(item: object) -> dict[str, object]:
    fields = _fields(item, {"date", "countries"})
    countries = fields["countries"]
    if not isinstance(fields["date"], str) or not DATE.fullmatch(fields["date"]) \
            or not isinstance(countries, dict) or not 1 <= len(countries) <= MAX_COUNTRIES \
            or not all(map(COUNTRY.fullmatch, countries)):
        raise _Invalid
    _moment(fields["date"], "%Y-%m-%d")
    return {"date": fields["date"], "countries": {code: _count(value, 1) for code, value in countries.items()}}


def request(item: object) -> dict[str, object]:
    fields = _fields(item, {"at", "result", "from", "visit"}, {"ms", "country"})
    if not isinstance(fields["at"], str) or not MOMENT.fullmatch(fields["at"]) \
            or fields["result"] not in RESULTS or fields["from"] not in FROM or type(fields["visit"]) is not bool:
        raise _Invalid
    _moment(fields["at"], "%Y-%m-%dT%H:%M:%S.%fZ")
    values: dict[str, object] = {key: fields[key] for key in ("at", "result", "from", "visit")}
    if "ms" in fields:
        if type(fields["ms"]) not in (int, float) or not 0 <= fields["ms"] <= MAX_MILLISECONDS:
            raise _Invalid
        values["ms"] = fields["ms"]
    if "country" in fields:
        # Only the visit of a person has one: the one thing the map needs.
        if not fields["visit"] or fields["from"] != "person" \
                or not isinstance(fields["country"], str) or not COUNTRY.fullmatch(fields["country"]):
            raise _Invalid
        values["country"] = fields["country"]
    return values


def _list(items: object, most: int, read) -> list[dict[str, object]]:
    if not isinstance(items, list) or not 1 <= len(items) <= most:
        raise _Invalid
    return [read(item) for item in items]


def _fields(item: object, required: set[str], optional: frozenset[str] | set[str] = frozenset()) -> dict[str, object]:
    if not isinstance(item, dict) or not required <= item.keys() <= required | optional:
        raise _Invalid
    return item


def _count(value: object, least: int = 0) -> int:
    if type(value) is not int or not least <= value <= MAX_COUNT:
        raise _Invalid
    return value


def _moment(value: str, shape: str) -> None:
    datetime.strptime(value, shape)  # ValueError (an _Invalid) for 2026-13-45
