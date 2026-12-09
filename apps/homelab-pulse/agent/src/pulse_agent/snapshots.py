import json
import os
import stat
import tempfile
from datetime import datetime, timezone
from pathlib import Path
from typing import Callable


def write_snapshot(path: Path, snapshot: dict[str, object]) -> None:
    fd, name = tempfile.mkstemp(dir=path.parent, prefix=".snapshot-")
    temporary = Path(name)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            json.dump(snapshot, stream)
            stream.write("\n")
            os.fchmod(stream.fileno(), 0o640)
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)


def read_snapshot(
    path: Path, now: datetime, extract: Callable[[dict], dict], fresh_seconds: int, max_bytes: int = 2048,
) -> dict[str, object]:
    unavailable = {"status": "unavailable"}
    try:
        # O_NONBLOCK: a FIFO planted by a less trusted producer must not hold the agent's cycle.
        fd = os.open(path, os.O_RDONLY | os.O_CLOEXEC | os.O_NONBLOCK)
        with os.fdopen(fd, encoding="utf-8") as stream:
            if not stat.S_ISREG(os.fstat(stream.fileno()).st_mode):
                return unavailable
            payload = stream.read(max_bytes + 1)
        if len(payload) > max_bytes:
            return unavailable
        snapshot = json.loads(payload)
        observed = snapshot["observedAt"]
        if not isinstance(observed, str) or not observed.endswith("Z"):
            return unavailable
        observed_at = datetime.fromisoformat(observed[:-1] + "+00:00")
        age = (now - observed_at).total_seconds()
        if age < 0:
            return unavailable
        status = snapshot["status"]
        selected = extract(snapshot) if status == "available" else {}
    except (OSError, KeyError, TypeError, ValueError, RecursionError):
        return unavailable

    stamp = observed_at.isoformat(timespec="seconds").replace("+00:00", "Z")
    if age > fresh_seconds and (selected or status == "unavailable"):
        return {"status": "stale", "observedAt": stamp}
    if selected:
        return {"status": "available", "observedAt": stamp, **selected}
    return {"status": "unavailable", "observedAt": stamp} if status == "unavailable" else unavailable
