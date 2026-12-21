"""The containers the lab's sites run in: their memory and processor time, every 15 seconds.

Only the Docker producer may ask Docker, once a minute, and it writes down which container is which.
The numbers that move are in the kernel's own files for each container (cgroup v2), which any account
may read: that takes no privilege, no Docker request and a fraction of a millisecond each.
"""

import json
import re
from datetime import datetime, timezone
from pathlib import Path
from time import monotonic

from ..snapshots import read_snapshot, write_snapshot
from .docker import ALIAS, MAX_INTEGER, STATES

SNAPSHOT = "site-containers.json"
CGROUPS = Path("/sys/fs/cgroup/system.slice")
CONTAINER_ID = re.compile(r"[a-f0-9]{64}")
STAMP = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")
VERSION = re.compile(r"[0-9a-f]{7}|[0-9]{1,8}(\.[0-9]{1,8}){0,3}")
FRESH_SECONDS = 180   # the producer looks every 60
MAX_BYTES = 32 * 1024
MAX_CONTAINERS = 32


def described(data: object) -> dict[str, object]:
    """What the producer says of one container, without its id; nothing if any of it is out of place."""
    if not isinstance(data, dict) or not isinstance(data.get("id"), str) or not CONTAINER_ID.fullmatch(data["id"]):
        return {}
    if data.get("state") not in STATES or type(data.get("restartCount")) is not int \
            or not 0 <= data["restartCount"] <= MAX_INTEGER:
        return {}
    values = {"state": data["state"], "restartCount": data["restartCount"]}
    for key in ("startedAt", "createdAt"):
        if key in data:
            if not isinstance(data[key], str) or not STAMP.fullmatch(data[key]):
                return {}
            values[key] = data[key]
    if "version" in data:
        if not isinstance(data["version"], str) or not VERSION.fullmatch(data["version"]):
            return {}
        values["version"] = data["version"]
    for key, kinds in (("memoryLimitBytes", (int,)), ("cpuLimitCores", (int, float))):
        if key in data:
            if type(data[key]) not in kinds or not 0 < data[key] <= MAX_INTEGER:
                return {}
            values[key] = data[key]
    return values


def collect(path: str, state: Path | None, cgroups: Path = CGROUPS) -> dict[str, object]:
    ids: dict[str, str] = {}

    def select(snapshot: dict) -> dict[str, object]:
        found = {}
        for alias, data in snapshot["containers"].items():
            values = described(data)
            if ALIAS.fullmatch(alias) and values and len(found) < MAX_CONTAINERS:
                found[alias], ids[alias] = values, data["id"]
        return {"containers": found} if found else {}

    try:
        reading = read_snapshot(Path(path), datetime.now(timezone.utc), select, FRESH_SECONDS, MAX_BYTES)
    except AttributeError:
        return {"status": "unavailable"}
    if reading["status"] == "available":
        _measure(reading["containers"], ids, state / "site-cpu.json" if state else None, cgroups)
    return reading


def _measure(containers: dict[str, dict], ids: dict[str, str], cache: Path | None, cgroups: Path) -> None:
    before, now = _saved(cache), {}
    for alias, values in containers.items():
        if values["state"] not in ("running", "paused"):
            continue
        directory = cgroups / f"docker-{ids[alias]}.scope"
        try:
            # As docker stats counts it: without the file pages the kernel would drop first.
            used = int((directory / "memory.current").read_text()) - _entry(directory / "memory.stat", "inactive_file")
            spent, moment = _entry(directory / "cpu.stat", "usage_usec"), monotonic()
        except (OSError, ValueError):
            continue  # replaced since the producer looked: the next minute knows the new one
        values["memoryUsageBytes"] = max(0, used)
        now[alias] = [ids[alias], spent, moment]
        previous = before.get(alias)
        if previous and previous[0] == ids[alias] and moment > previous[2] and spent >= previous[1]:
            values["cpuUsageCores"] = round((spent - previous[1]) / 1_000_000 / (moment - previous[2]), 4)
    if cache:
        try:
            write_snapshot(cache, now)
        except OSError:
            pass


def _entry(path: Path, name: str) -> int:
    for line in path.read_text().splitlines():
        key, _, value = line.partition(" ")
        if key == name:
            return int(value)
    raise ValueError(name)


def _saved(cache: Path | None) -> dict[str, list]:
    if cache is None:
        return {}
    try:
        saved = json.loads(cache.read_text(encoding="utf-8"))
        return {
            alias: entry for alias, entry in saved.items()
            if isinstance(entry, list) and len(entry) == 3 and type(entry[1]) is int and type(entry[2]) in (int, float)
        }
    except (OSError, AttributeError, ValueError, RecursionError):
        return {}
