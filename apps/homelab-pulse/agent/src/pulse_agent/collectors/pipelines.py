"""Read the sanitized GitHub Actions snapshot of each pipeline from the local producer.

The producer (pipelines_probe) is a separate account that reaches GitHub; what it hands over is
checked again here, field by field, and one thing that is not exactly what it writes makes the
whole reading unavailable. Only fixed words, numbers, times and shortened commits go on.
"""

import re
from datetime import datetime, timezone
from pathlib import Path

from ..snapshots import read_snapshot

ALIAS = re.compile(r"[a-z][a-z0-9_-]{0,31}")
COMMIT = re.compile(r"[0-9a-f]{7}")
STAMP = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")
TEXT = re.compile(r"[\x20-\x7e]{1,64}")
MAX_BYTES = 16 * 1024
FRESH_SECONDS = 90   # the producer looks every 15
MAX_COUNT = 1000
MAX_SECONDS = 86400
MAX_RECENT = 8
MAX_ACTIVE = 2
MAX_JOBS = 12
MAX_WORKFLOWS = 4
RESULTS = ("success", "failure", "cancelled")
RUN_STATES = ("queued", "running")
JOB_STATES = ("queued", "running", "success", "failure", "cancelled", "skipped")


class _Invalid(ValueError):
    pass


def collect(snapshots: dict[str, str]) -> dict[str, dict[str, object]]:
    now = datetime.now(timezone.utc)
    return {alias: read_snapshot(Path(path), now, metrics, FRESH_SECONDS, MAX_BYTES) for alias, path in snapshots.items()}


def metrics(data: dict) -> dict[str, object]:
    try:
        return _metrics(data)
    except (ValueError, TypeError, AttributeError, KeyError, RecursionError):  # _Invalid is a ValueError
        return {}


def _metrics(data: dict) -> dict[str, object]:
    counts = {key: _count(data.get(key), MAX_COUNT) for key in ("runs", "succeeded", "failed", "cancelled")}
    if counts["succeeded"] + counts["failed"] + counts["cancelled"] != counts["runs"]:
        raise _Invalid
    window = _count(data.get("windowDays"), 30)
    if window == 0:
        raise _Invalid
    values: dict[str, object] = {"windowDays": window, **counts}
    timed = ("medianSeconds", "slowestSeconds")
    if counts["succeeded"]:
        median, slowest = (_count(data.get(key), MAX_SECONDS) for key in timed)
        if median > slowest:
            raise _Invalid
        values.update(medianSeconds=median, slowestSeconds=slowest)
    elif any(key in data for key in timed):
        raise _Invalid

    recent, active = data.get("recent"), data.get("active")
    if not isinstance(recent, list) or len(recent) > min(MAX_RECENT, counts["runs"]) or not isinstance(active, list) \
            or len(active) > MAX_ACTIVE:
        raise _Invalid
    values["recent"] = [_recent(run) for run in recent]
    values["active"] = [_active(run) for run in active]
    return values


def _recent(run: object) -> dict[str, object]:
    fields = _fields(run, {"workflows", "commit", "result", "startedAt", "seconds"})
    return {
        "workflows": _workflows(fields["workflows"]), "commit": _commit(fields["commit"]), "result": _word(fields["result"], RESULTS),
        "startedAt": _time(fields["startedAt"]), "seconds": _count(fields["seconds"], MAX_SECONDS),
    }


def _active(run: object) -> dict[str, object]:
    fields = _fields(run, {"workflows", "commit", "state", "startedAt"}, {"jobs"})
    values = {
        "workflows": _workflows(fields["workflows"]), "commit": _commit(fields["commit"]), "state": _word(fields["state"], RUN_STATES),
        "startedAt": _time(fields["startedAt"]),
    }
    if "jobs" in fields:
        jobs = fields["jobs"]
        if not isinstance(jobs, list) or len(jobs) > MAX_JOBS:
            raise _Invalid
        values["jobs"] = [_job(job) for job in jobs]
    return values


def _job(job: object) -> dict[str, object]:
    fields = _fields(job, {"name", "state"}, {"startedAt", "step", "stepsDone", "stepsTotal"})
    values: dict[str, object] = {"name": _text(fields["name"]), "state": _word(fields["state"], JOB_STATES)}
    if "startedAt" in fields:
        values["startedAt"] = _time(fields["startedAt"])
    if "step" in fields:
        values["step"] = _text(fields["step"])
    if ("stepsDone" in fields) != ("stepsTotal" in fields):
        raise _Invalid
    if "stepsTotal" in fields:
        total = _count(fields["stepsTotal"], 99)
        done = _count(fields["stepsDone"], 99)
        if total == 0 or done > total:
            raise _Invalid
        values.update(stepsDone=done, stepsTotal=total)
    return values


def _fields(item: object, required: set[str], optional: frozenset[str] | set[str] = frozenset()) -> dict[str, object]:
    if not isinstance(item, dict) or not required <= item.keys() <= required | optional:
        raise _Invalid
    return item


def _count(value: object, limit: int) -> int:
    if type(value) is not int or not 0 <= value <= limit:
        raise _Invalid
    return value


def _word(value: object, allowed: tuple[str, ...]) -> str:
    if not isinstance(value, str) or value not in allowed:
        raise _Invalid
    return value


def _alias(value: object) -> str:
    if not isinstance(value, str) or not ALIAS.fullmatch(value):
        raise _Invalid
    return value


def _workflows(value: object) -> list[str]:
    """The workflows a push ran, by their short names: one to four, each once."""
    if not isinstance(value, list) or not 1 <= len(value) <= MAX_WORKFLOWS:
        raise _Invalid
    names = [_alias(name) for name in value]
    if len(set(names)) != len(names):
        raise _Invalid
    return names


def _commit(value: object) -> str:
    if not isinstance(value, str) or not COMMIT.fullmatch(value):
        raise _Invalid
    return value


def _text(value: object) -> str:
    if not isinstance(value, str) or not TEXT.fullmatch(value) or value != value.strip():
        raise _Invalid
    return value


def _time(value: object) -> str:
    if not isinstance(value, str) or not STAMP.fullmatch(value):
        raise _Invalid
    datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ")  # ValueError (an _Invalid) for 2026-13-45
    return value
