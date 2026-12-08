"""What the deployer (role deploy_after_merge) recorded about each app, read-only and bounded.

Only fixed words, times and shortened commits leave the machine, never the deployer's free text.
"""

import re
from datetime import datetime, timezone
from pathlib import Path

SHA = re.compile(r"[0-9a-f]{40}")
STAMP = re.compile(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z")
# The deployer's status words, as the states the dashboard knows.
STATES = {
    "current": "live", "deployed": "live", "skipped": "live", "waiting": "waiting",
    "ci-failed": "ci-failed", "refused": "refused", "rolled-back": "rolled-back",
    "rollback-failed": "rollback-failed",
}
EVENTS = ("deployed", "refused", "ci-failed", "rolled-back", "rollback-failed")
REASONS = ("unsigned", "untrusted-key", "not-descendant")
MAX_EVENTS = 4
MAX_BYTES = 4096


def collect(directories: dict[str, str]) -> dict[str, dict[str, object]]:
    return {alias: _read(Path(path)) for alias, path in directories.items()}


def _read(directory: Path) -> dict[str, object]:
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
    observed_at = datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")
    return {"status": "available" if values else "unavailable", "observedAt": observed_at, **values}


def _events(path: Path) -> list[dict[str, str]]:
    """The newest first; a line that is not exactly what the deployer writes is left out."""
    events: list[dict[str, str]] = []
    for line in reversed(_text(path).splitlines()):
        words = line.split()
        if len(words) not in (3, 4) or not _is_time(words[0]) or words[1] not in EVENTS or not SHA.fullmatch(words[2]):
            continue
        event = {"at": words[0], "event": words[1], "commit": words[2][:7]}
        if len(words) == 4:
            if words[1] != "refused" or words[3] not in REASONS:
                continue
            event["reason"] = words[3]
        events.append(event)
        if len(events) == MAX_EVENTS:
            break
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
