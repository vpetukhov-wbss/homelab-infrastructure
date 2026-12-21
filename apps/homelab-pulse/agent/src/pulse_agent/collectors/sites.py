"""Read the checks of the lab's sites from the local producer (sites_probe).

Every reading carries the last few checks of each site, so a sample that is lost or late leaves no
hole: the receiver keeps each check once, by its time. What does not have exactly the producer's
shape makes the whole reading unavailable.
"""

import re
from datetime import datetime, timezone
from pathlib import Path

from ..snapshots import read_snapshot

ALIAS = re.compile(r"[a-z][a-z0-9_-]{0,31}")
STAMP = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")
RESULTS = ("ok", "unreachable", "certificate", "timeout", "broken", "status")
PARTS = ("connectMs", "tlsMs", "waitMs", "downloadMs")
FRESH_SECONDS = 90   # the producer checks every 15
MAX_BYTES = 64 * 1024
MAX_SITES = 16
MAX_CHECKS = 4
MAX_MILLISECONDS = 60_000


class _Invalid(ValueError):
    pass


def collect(path: str) -> dict[str, object]:
    return read_snapshot(Path(path), datetime.now(timezone.utc), _sites, FRESH_SECONDS, MAX_BYTES)


def _sites(snapshot: dict) -> dict[str, object]:
    sites = snapshot["sites"]
    if not isinstance(sites, dict) or not 1 <= len(sites) <= MAX_SITES or not all(map(ALIAS.fullmatch, sites)):
        raise _Invalid
    return {"sites": {alias: site(reading) for alias, reading in sites.items()}}


def site(reading: object) -> dict[str, object]:
    fields = _fields(reading, {"checks"}, {"certificateExpiresAt"})
    checks = fields["checks"]
    if not isinstance(checks, list) or not 1 <= len(checks) <= MAX_CHECKS:
        raise _Invalid
    values: dict[str, object] = {"checks": [check(item) for item in checks]}
    if "certificateExpiresAt" in fields:
        values["certificateExpiresAt"] = _time(fields["certificateExpiresAt"])
    return values


def check(item: object) -> dict[str, object]:
    fields = _fields(item, {"at", "edge"}, {"direct"})
    values: dict[str, object] = {"at": _time(fields["at"]), "edge": _edge(fields["edge"])}
    if "direct" in fields:
        values["direct"] = _direct(fields["direct"])
    return values


def _edge(item: object) -> dict[str, object]:
    answered = isinstance(item, dict) and item.get("result") == "ok"
    fields = _fields(item, {"result", *PARTS} if answered else {"result"}, {"lookupMs"})
    if fields["result"] not in RESULTS:
        raise _Invalid
    return {key: value if key == "result" else _milliseconds(value) for key, value in fields.items()}


def _direct(item: object) -> dict[str, object]:
    answered = isinstance(item, dict) and item.get("result") == "ok"
    fields = _fields(item, {"result", "totalMs"} if answered else {"result"})
    if fields["result"] not in RESULTS:
        raise _Invalid
    return {"result": "ok", "totalMs": _milliseconds(fields["totalMs"])} if answered else {"result": fields["result"]}


def _fields(item: object, required: set[str], optional: frozenset[str] | set[str] = frozenset()) -> dict[str, object]:
    if not isinstance(item, dict) or not required <= item.keys() <= required | optional:
        raise _Invalid
    return item


def _milliseconds(value: object) -> float:
    if type(value) not in (int, float) or not 0 <= value <= MAX_MILLISECONDS:
        raise _Invalid
    return value


def _time(value: object) -> str:
    if not isinstance(value, str) or not STAMP.fullmatch(value):
        raise _Invalid
    datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ")  # ValueError (an _Invalid) for 2026-13-45
    return value
