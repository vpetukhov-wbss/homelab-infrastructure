import json
import os
import subprocess
import tempfile
from datetime import datetime
from pathlib import Path

from ..config import PostgreSQLSettings
from .cached_probe import observe

PSQL = "/usr/bin/psql"
# Every database of the server (the row with no name is the shared catalogs'). A reset of any
# of them moves the newest stats_reset, which the receiver takes as a new start.
QUERY = """
SELECT pg_catalog.row_to_json(sample)
FROM (
    SELECT pg_catalog.pg_is_in_recovery() AS "inRecovery",
           pg_catalog.sum(pg_catalog.pg_database_size(datid))::bigint AS "databaseBytes",
           pg_catalog.sum(numbackends)::bigint AS "connectedBackends",
           pg_catalog.sum(xact_commit)::bigint AS "commitsTotal",
           pg_catalog.sum(xact_rollback)::bigint AS "rollbacksTotal",
           pg_catalog.sum(blks_hit)::bigint AS "bufferHitsTotal",
           pg_catalog.sum(blks_read)::bigint AS "blocksReadTotal",
           pg_catalog.sum(deadlocks)::bigint AS "deadlocksTotal",
           pg_catalog.to_char(pg_catalog.max(stats_reset) AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') AS "statsResetAt"
    FROM pg_catalog.pg_stat_database
    WHERE datname IS NOT NULL
) AS sample
"""
COUNTERS = (
    "databaseBytes", "connectedBackends", "commitsTotal", "rollbacksTotal",
    "bufferHitsTotal", "blocksReadTotal", "deadlocksTotal",
)


def collect(settings: PostgreSQLSettings, cache_dir: Path | None) -> dict[str, object]:
    cache = cache_dir / "postgresql-stats.json" if cache_dir else None
    scope = [settings.host, settings.port, settings.database, settings.username, str(settings.pgpass_file)]
    return observe(cache, scope, lambda: _probe(settings), _metrics)


def _probe(settings: PostgreSQLSettings) -> dict[str, object]:
    password_file = settings.pgpass_file
    if password_file is None:
        directory = os.environ.get("CREDENTIALS_DIRECTORY")
        if not directory:
            return {}
        password_file = Path(directory) / "postgres-pgpass"
    if not password_file.is_file():
        return {}
    try:
        # libpq ignores a password file that its group can read, and systemd 255 hands
        # credentials over as root:root 0440 with an ACL. A private 0600 copy (in the unit's
        # own /tmp, PrivateTmp) works on every systemd; it is removed after the query.
        with tempfile.NamedTemporaryFile("wb", prefix="pgpass-") as private:
            private.write(password_file.read_bytes())
            private.flush()
            return _query(settings, Path(private.name))
    except OSError:
        return {}


def _query(settings: PostgreSQLSettings, password_file: Path) -> dict[str, object]:
    env = {
        "LANG": "C",
        "PATH": "/usr/bin:/bin",
        "PGHOST": settings.host,
        "PGHOSTADDR": settings.host,
        "PGPORT": str(settings.port),
        "PGDATABASE": settings.database,
        "PGUSER": settings.username,
        "PGPASSFILE": str(password_file),
        "PGCONNECT_TIMEOUT": "2",
        "PGSSLMODE": "prefer",
        "PGOPTIONS": "-c default_transaction_read_only=on -c statement_timeout=1000 -c lock_timeout=500",
    }
    try:
        result = subprocess.run(
            [PSQL, "-X", "-A", "-t", "-w", "-v", "ON_ERROR_STOP=1", "-c", QUERY],
            env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            timeout=2, check=False,
        )
        if result.returncode == 0 and 0 < len(result.stdout) <= 4096:
            return _metrics(json.loads(result.stdout))
    except (subprocess.TimeoutExpired, RecursionError):
        pass
    return {}


def _metrics(data: dict) -> dict[str, object]:
    if not isinstance(data, dict) or type(data.get("inRecovery")) is not bool:
        return {}
    if any(type(data.get(field)) is not int or data[field] < 0 for field in COUNTERS):
        return {}
    metrics = {field: data[field] for field in (*COUNTERS, "inRecovery")}
    reset = data.get("statsResetAt")
    if isinstance(reset, str) and reset.endswith("Z"):
        try:
            parsed = datetime.fromisoformat(reset[:-1] + "+00:00")
        except ValueError:
            pass
        else:
            metrics["statsResetAt"] = parsed.isoformat(timespec="microseconds").replace("+00:00", "Z")
    return metrics
