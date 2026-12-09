"""What the deployer (role deploy_after_merge) recorded about each app, read-only and bounded.

Only fixed words, times and shortened commits leave the machine, never the deployer's free text.
"""

import re
from datetime import datetime, timedelta, timezone
from pathlib import Path
from statistics import median

SHA = re.compile(r"[0-9a-f]{40}")
STAMP = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")
# The deployer's status words, as the states the dashboard knows.
STATES = {
    "current": "live", "deployed": "live", "skipped": "live", "waiting": "waiting",
    "ci-failed": "ci-failed", "refused": "refused", "rolled-back": "rolled-back",
    "rollback-failed": "rollback-failed",
}
EVENTS = ("deployed", "refused", "ci-failed", "rolled-back", "rollback-failed")
REASONS = ("unsigned", "untrusted-key", "not-descendant")
MAX_EVENTS = 4  # of each kind: releases, and every other outcome
MAX_BYTES = 4096
DEPLOY_WINDOW = timedelta(days=7)
MAX_SECONDS = 86400  # a deploy is bounded to 40 minutes; more than a day is not a duration
MAX_RUNS = 30  # the lines the deployer keeps in `runs`: a file this full may have lost the week's oldest


def collect(directories: dict[str, str], now: datetime | None = None) -> dict[str, dict[str, object]]:
    now = now or datetime.now(timezone.utc)
    return {alias: _read(Path(path), now) for alias, path in directories.items()}


def _read(directory: Path, now: datetime) -> dict[str, object]:
    values: dict[str, object] = {}
    released = _words(directory / "released")
    if len(released) == 2 and _is_time(released[0]) and SHA.fullmatch(released[1]):
        values.update(commit=released[1][:7], releasedAt=released[0])
    checked = _words(directory / "checked")
    if checked and _is_time(checked[0]):
        values["checkedAt"] = checked[0]

    attempt = _words(directory / "attempt")
    status = _words(directory / "status")  # <time> <state> <commit> [detail]
    if attempt and SHA.fullmatch(attempt[0]) and attempt != _words(directory / "deployed"):
        values.update(state="deploying", candidate=attempt[0][:7])
        began = _words(directory / "attempt-at")
        if len(began) == 1 and _is_time(began[0]):
            values["attemptAt"] = began[0]
    elif len(status) >= 3 and status[1] in STATES and SHA.fullmatch(status[2]):
        state = STATES[status[1]]
        if state == "waiting" and status[3:4] == ["auth:"]:
            state = "auth-failed"
        values["state"] = state
        if state != "live":
            values["candidate"] = status[2][:7]

    events = _events(directory / "history")
    if events:
        values["events"] = events
    if deploys := _deploys(directory / "runs", now):
        values["deploys"] = deploys
    observed_at = now.isoformat(timespec="seconds").replace("+00:00", "Z")
    return {"status": "available" if values else "unavailable", "observedAt": observed_at, **values}


def _deploys(path: Path, now: datetime) -> dict[str, int]:
    """How the deploy attempts of the last week went: <UTC end> <commit> <seconds> deployed|failed.

    Successful deploys are counted, timed (median and the newest) apart from failed ones: the
    receiver hides the failed ones for a private repository. Nothing is said (the count is unknown,
    not none) while the deployer has recorded nothing, and when the file is full to the brim with
    this week's, because the week's oldest may be gone.
    """
    seconds: list[int] = []  # of the deploys that succeeded, oldest first
    failed = 0
    recorded: list[datetime] = []
    for line in _text(path).splitlines():
        words = line.split()
        if (
            len(words) != 4 or not _is_time(words[0]) or not SHA.fullmatch(words[1])
            or words[3] not in ("deployed", "failed") or not (words[2].isascii() and words[2].isdigit()) or len(words[2]) > 5
            or int(words[2]) > MAX_SECONDS
        ):
            continue
        ended = datetime.strptime(words[0], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
        recorded.append(ended)
        if not now - DEPLOY_WINDOW <= ended <= now + timedelta(minutes=5):
            continue
        if words[3] == "failed":
            failed += 1
        else:
            seconds.append(int(words[2]))
    if not recorded or (len(recorded) >= MAX_RUNS and min(recorded) >= now - DEPLOY_WINDOW):
        return {}
    values = {"count": len(seconds), "failed": failed}
    if seconds:
        values.update(medianSeconds=round(median(seconds)), lastSeconds=seconds[-1])
    return values


def _events(path: Path) -> list[dict[str, str]]:
    """The newest first; a line that is not exactly what the deployer writes is left out.

    Releases and the other outcomes are counted apart: the receiver hides the others for a
    private repository, and they must not push its releases out of the public log.
    """
    events: list[dict[str, str]] = []
    kept = {True: 0, False: 0}
    for line in reversed(_text(path).splitlines()):
        words = line.split()
        if len(words) not in (3, 4) or not _is_time(words[0]) or words[1] not in EVENTS or not SHA.fullmatch(words[2]):
            continue
        event = {"at": words[0], "event": words[1], "commit": words[2][:7]}
        if len(words) == 4:
            if words[1] != "refused" or words[3] not in REASONS:
                continue
            event["reason"] = words[3]
        released = words[1] == "deployed"
        if kept[released] == MAX_EVENTS:
            continue
        kept[released] += 1
        events.append(event)
    return events


def _text(path: Path) -> str:
    try:
        with path.open("rb") as stream:
            data = stream.read(MAX_BYTES + 1)
    except OSError:
        return ""
    return data.decode("ascii", "replace") if len(data) <= MAX_BYTES else ""


def _words(path: Path) -> list[str]:
    return _text(path).split()


def _is_time(value: str) -> bool:
    if not STAMP.fullmatch(value):
        return False
    try:
        datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ")
    except ValueError:
        return False
    return True
