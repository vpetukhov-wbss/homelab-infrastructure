"""Summarize the Gitea 1.22 and 28.x Actions tables through a read-only SQLite connection."""

import argparse
import json
import sqlite3
import sys
from contextlib import closing
from datetime import datetime, timezone
from pathlib import Path
from time import monotonic

from .collectors.gitea_actions import COUNT_KEYS, metrics
from .snapshots import write_snapshot

# Status numbers, identical in both releases for 0-7; 8 and 9 are new in 28.x.
# Sources (models/actions/status.go): v1.22.6 and v28.4.0 (consts StatusUnknown..StatusPending).
#   0 unknown   1 success   2 failure   3 cancelled   4 skipped
#   5 waiting   6 running   7 blocked   8 cancelling (28.x)   9 pending (28.x)
# 28.4.0 services/actions/job_emitter.go: a job is Pending(9) exactly while its needs are
# unfinished and becomes Blocked(7) when they are done and it still waits (for an approval or
# a concurrency slot). Both are "not startable yet", so 7 and 9 count as blocked. Cancelling(8)
# is a task a runner is still stopping, so it counts as running.
# Reusable-workflow caller rows (28.x models/actions/run_job.go, ActionRunJob.IsReusableCaller,
# column is_reusable_caller) "do not run on a runner; their status is derived from their child
# jobs". They are excluded so that a job is not counted twice. The column does not exist in 1.22.6.
# Runner columns (models/actions/runner.go): last_online, last_active, deleted (both releases);
# is_disabled is 28.x-only ("should not pick up new jobs"), so a disabled runner is not counted.
REQUIRED = {
    "action_run_job": ("status", "started", "stopped", "updated"),
    "action_runner": ("last_online", "last_active", "deleted"),
}
STATUS_OUT_OF_RANGE = "SELECT EXISTS(SELECT 1 FROM action_run_job WHERE status IS NULL OR status < 0 OR status > 9)"
QUEUE = """
SELECT count(CASE WHEN status=5 THEN 1 END),
       count(CASE WHEN status IN (6,8) THEN 1 END),
       count(CASE WHEN status IN (7,9) THEN 1 END)
  FROM action_run_job WHERE status IN (5,6,7,8,9){caller}
"""
RECENT = """
SELECT count(CASE WHEN status=1 THEN 1 END),
       count(CASE WHEN status=2 THEN 1 END),
       count(CASE WHEN status=3 THEN 1 END),
       count(CASE WHEN status=4 THEN 1 END),
       count(duration), CAST(avg(duration) AS INTEGER)
  FROM (
      SELECT status, CASE WHEN started > 0 AND stopped BETWEEN started AND :now
                          THEN stopped-started END AS duration
        FROM action_run_job
       WHERE status IN (1,2,3,4) AND updated BETWEEN :cutoff AND :now{caller}
  )
"""
RUNNERS = """
SELECT count(CASE WHEN last_online >= :online AND last_active >= :active THEN 1 END),
       count(CASE WHEN last_online >= :online AND coalesce(last_active,0) < :active THEN 1 END),
       count(CASE WHEN coalesce(last_online,0) < :online THEN 1 END)
  FROM action_runner WHERE (deleted IS NULL OR deleted=0){disabled}
"""
CALLER_FILTER = " AND coalesce(is_reusable_caller,0)=0"
DISABLED_FILTER = " AND coalesce(is_disabled,0)=0"


def _columns(connection: sqlite3.Connection, table: str) -> set[str]:
    # Table names come from the constants above, never from input.
    return {row[1] for row in connection.execute(f"PRAGMA table_info({table})")}


def _read(db: Path, now: int) -> tuple[dict[str, int], str | None]:
    """Return (values, problem). Empty values always come with a problem for stderr only."""
    deadline = monotonic() + 1
    try:
        with closing(sqlite3.connect(db.as_uri() + "?mode=ro", uri=True, timeout=0.2)) as connection:
            connection.set_progress_handler(lambda: int(monotonic() >= deadline), 1000)
            connection.execute("PRAGMA query_only=ON")
            connection.execute("PRAGMA trusted_schema=OFF")
            connection.execute("BEGIN")
            present = {table: _columns(connection, table) for table in REQUIRED}
            for table, needed in REQUIRED.items():
                if not present[table]:
                    return {}, f"table {table} is missing"
                for column in needed:
                    if column not in present[table]:
                        return {}, f"column {table}.{column} is missing"
            if connection.execute(STATUS_OUT_OF_RANGE).fetchone()[0]:
                return {}, "action_run_job has a status outside 0-9; the mapping needs review"
            caller = CALLER_FILTER if "is_reusable_caller" in present["action_run_job"] else ""
            disabled = DISABLED_FILTER if "is_disabled" in present["action_runner"] else ""
            queue = connection.execute(QUEUE.format(caller=caller)).fetchone()
            outcomes = connection.execute(
                RECENT.format(caller=caller), {"now": now, "cutoff": now - 3600}).fetchone()
            runners = connection.execute(
                RUNNERS.format(disabled=disabled), {"online": now - 60, "active": now - 10}).fetchone()
    except sqlite3.Error as error:
        # The class and SQLite code name only: the message text could carry a path.
        name = getattr(error, "sqlite_errorname", None) or type(error).__name__
        return {}, f"database could not be read ({name})"
    values = dict(zip(COUNT_KEYS, (*queue, *outcomes[:4], *runners, outcomes[4])))
    values["meanJobDurationSecondsLastHour"] = outcomes[5]
    values = metrics(values)
    return (values, None) if values else ({}, "query results failed validation")


def refresh(database: Path, output: Path) -> str | None:
    """Write the snapshot; return the reason when it is unavailable, else None."""
    if not database.is_absolute():
        raise ValueError("Gitea Actions database path must be absolute")
    now = datetime.now(timezone.utc)
    values, problem = _read(database, int(now.timestamp()))
    observed = now.isoformat(timespec="seconds").replace("+00:00", "Z")
    write_snapshot(output, {"status": "available" if values else "unavailable", "observedAt": observed, **values})
    return problem


def main() -> int:
    parser = argparse.ArgumentParser(description="Summarize local Gitea Actions usage")
    parser.add_argument("settings", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    try:
        path = json.loads(args.settings.read_bytes())
        if not isinstance(path, str):
            raise ValueError("Expected an absolute Gitea database path")
        problem = refresh(Path(path), args.output)
    except (OSError, ValueError, RecursionError):
        parser.exit(1, "Gitea Actions snapshot could not be updated\n")
    if problem:
        # Non-zero so the oneshot unit shows as failed and homelab-check alerts; the cause goes
        # to the journal only, never into the snapshot that is sent to the backend.
        print(f"gitea-actions-probe: snapshot unavailable: {problem}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
