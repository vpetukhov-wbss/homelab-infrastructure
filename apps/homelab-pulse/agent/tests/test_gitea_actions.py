import contextlib
import io
import json
import sqlite3
import tempfile
import unittest
from contextlib import closing
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import Mock, patch

from pulse_agent.collect import tick
from pulse_agent.collectors.gitea_actions import collect
from pulse_agent.config import Config
from pulse_agent.gitea_actions_probe import main, refresh
from pulse_agent.transport import Outcome


class GiteaActionsTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.database = self.root / "forge.db"
        self.snapshot = self.root / "actions.json"
        self.ini = self.root / "agent.ini"
        self.ini.write_text(
            "[agent]\ningest_url=http://localhost/internal/v1/telemetry\n"
            f"gitea_actions_snapshot={self.snapshot}\n"
        )

    def test_sanitized_sqlite_summary_is_queued_and_retried(self):
        now = int(datetime.now(timezone.utc).timestamp())
        with closing(sqlite3.connect(self.database)) as connection, connection:
            connection.executescript("""
                CREATE TABLE action_run_job (status, started, stopped, updated);
                CREATE TABLE action_runner (last_online, last_active, deleted, name);
            """)
            connection.executemany("INSERT INTO action_run_job VALUES (?, ?, ?, ?)", [
                (1, now - 70, now - 10, now - 10),
                (2, now - 90, now - 10, now - 10),
                (3, 0, 0, now - 20),
                (4, 0, 0, now - 20),
                (2, now - 4000, now - 3900, now - 3900),
                (5, 0, 0, now - 3900),
                (6, now - 20, 0, now - 20),
                (7, 0, 0, now - 20),
            ])
            connection.executemany("INSERT INTO action_runner VALUES (?, ?, ?, ?)", [
                (now, now, 0, "synthetic-active"),
                (now, now - 30, 0, "synthetic-idle"),
                (now - 80, now - 85, None, "synthetic-offline"),
                (now, now, now, "synthetic-deleted"),
            ])
        before = self.database.read_bytes()
        refresh(self.database, self.snapshot)
        self.assertEqual(self.database.read_bytes(), before)

        transport = Mock()
        transport.send.side_effect = [Outcome.RETRY, Outcome.ACK, Outcome.ACK]
        config = Config.load(self.ini)
        self.assertEqual(tick(config, transport), 1)
        self.assertEqual(tick(config, transport), 0)
        first, _, replay = [call.args[0] for call in transport.send.call_args_list]
        self.assertEqual(first, replay)
        reading = json.loads(first)["values"]["giteaActions"]
        self.assertEqual(reading, {
            "status": "available", "observedAt": reading["observedAt"],
            "waitingJobs": 1, "runningJobs": 1, "blockedJobs": 1,
            "successfulJobsLastHour": 1, "failedJobsLastHour": 1, "cancelledJobsLastHour": 1,
            "skippedJobsLastHour": 1, "activeRunners": 1, "idleRunners": 1, "offlineRunners": 1,
            "timedJobsLastHour": 2, "meanJobDurationSecondsLastHour": 70,
        })
        self.assertNotIn("synthetic-active", self.snapshot.read_text())

    def test_unavailable_and_stale_sources(self):
        self.assertEqual(collect(str(self.snapshot)), {"status": "unavailable"})
        refresh(self.database, self.snapshot)
        self.assertFalse(self.database.exists())
        status = collect(str(self.snapshot))
        self.assertEqual(status, {"status": "unavailable", "observedAt": status["observedAt"]})
        observed = (datetime.now(timezone.utc) - timedelta(minutes=4)).isoformat().replace("+00:00", "Z")
        self.snapshot.write_text(json.dumps({"status": "unavailable", "observedAt": observed}))
        self.assertEqual(collect(str(self.snapshot)), {"status": "stale", "observedAt": observed.split(".")[0] + "Z"})
        self.database.touch()
        refresh(self.database, self.snapshot)
        self.assertEqual(collect(str(self.snapshot))["status"], "unavailable")

    def test_config_requires_an_absolute_snapshot_path(self):
        self.ini.write_text(
            "[agent]\ningest_url=http://localhost/internal/v1/telemetry\ngitea_actions_snapshot=relative.json\n"
        )
        with self.assertRaisesRegex(ValueError, "Gitea Actions snapshot path"):
            Config.load(self.ini)


SCHEMA_V1 = """
    CREATE TABLE action_run_job (status, started, stopped, updated);
    CREATE TABLE action_runner (last_online, last_active, deleted, name);
"""
SCHEMA_V28 = """
    CREATE TABLE action_run_job (status, started, stopped, updated, is_reusable_caller NOT NULL DEFAULT 0);
    CREATE TABLE action_runner (last_online, last_active, deleted, name, is_disabled NOT NULL DEFAULT 0);
"""
EXPECTED_ZERO = {
    "waitingJobs": 0, "runningJobs": 0, "blockedJobs": 0, "successfulJobsLastHour": 0,
    "failedJobsLastHour": 0, "cancelledJobsLastHour": 0, "skippedJobsLastHour": 0,
    "activeRunners": 0, "idleRunners": 0, "offlineRunners": 0, "timedJobsLastHour": 0,
}


class ProbeSchemaTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.database = Path(directory.name) / "forge.db"
        self.snapshot = Path(directory.name) / "actions.json"
        self.settings = Path(directory.name) / "settings.json"
        self.settings.write_text(json.dumps(str(self.database)))
        self.now = int(datetime.now(timezone.utc).timestamp())

    def build(self, schema, jobs=(), runners=()):
        with closing(sqlite3.connect(self.database)) as connection, connection:
            connection.executescript(schema)
            for row in jobs:
                names = ("status", "started", "stopped", "updated", "is_reusable_caller")[:len(row)]
                connection.execute(
                    f"INSERT INTO action_run_job ({','.join(names)}) VALUES ({','.join('?' * len(row))})", row)
            for row in runners:
                connection.execute(
                    "INSERT INTO action_runner (last_online, last_active, deleted, name) VALUES (?,?,?,?)", row)

    def run_main(self):
        stderr = io.StringIO()
        with patch("sys.argv", ["probe", str(self.settings), str(self.snapshot)]), \
                contextlib.redirect_stderr(stderr):
            code = main()
        return code, stderr.getvalue()

    def reading(self):
        return json.loads(self.snapshot.read_text())

    def test_v28_statuses_callers_and_disabled_runners(self):
        n = self.now
        self.build(SCHEMA_V28, [
            (5, 0, 0, n, 0), (5, 0, 0, n, 1),              # waiting; the caller row is not a job
            (6, n - 5, 0, n, 0), (8, n - 5, 0, n, 0),      # running and cancelling
            (6, n - 5, 0, n, 1),                           # caller: ignored
            (7, 0, 0, n, 0), (9, 0, 0, n, 0), (9, 0, 0, n, 1),
            (1, n - 40, n - 10, n, 0), (1, n - 400, n - 10, n, 1),   # caller outcome ignored
            (2, n - 20, n - 10, n, 0),
        ], [
            (n, n, 0, "active"), (n, n - 30, 0, "idle"),
            (n, n, 0, "x"), (n - 90, n - 90, 0, "offline"),
        ])
        with closing(sqlite3.connect(self.database)) as connection, connection:
            connection.execute("UPDATE action_runner SET name='disabled' WHERE name='x'")
            connection.execute("UPDATE action_runner SET is_disabled=1 WHERE name='disabled'")
        before = self.database.read_bytes()
        code, err = self.run_main()
        self.assertEqual((code, err), (0, ""))
        self.assertEqual(self.database.read_bytes(), before)
        reading = self.reading()
        self.assertEqual(
            {key: reading[key] for key in EXPECTED_ZERO} | {"mean": reading["meanJobDurationSecondsLastHour"]},
            {**EXPECTED_ZERO, "waitingJobs": 1, "runningJobs": 2, "blockedJobs": 2,
             "successfulJobsLastHour": 1, "failedJobsLastHour": 1, "activeRunners": 1,
             "idleRunners": 1, "offlineRunners": 1, "timedJobsLastHour": 2, "mean": 20},
        )
        self.assertEqual(reading["status"], "available")

    def test_v1_schema_without_optional_columns_still_works(self):
        self.build(SCHEMA_V1, [(8, 0, 0, self.now), (9, 0, 0, self.now)], [(self.now, self.now, 0, "a")])
        code, _ = self.run_main()
        self.assertEqual(code, 0)
        self.assertEqual((self.reading()["runningJobs"], self.reading()["blockedJobs"]), (1, 1))

    def test_missing_required_column_fails_loudly_without_leaking(self):
        for schema, text in (
            (SCHEMA_V1.replace("stopped, ", ""), "column action_run_job.stopped is missing"),
            (SCHEMA_V1.replace("deleted, ", ""), "column action_runner.deleted is missing"),
            ("CREATE TABLE action_run_job (status, started, stopped, updated);", "table action_runner is missing"),
        ):
            with self.subTest(text=text):
                self.database.unlink(missing_ok=True)
                self.build(schema)
                code, err = self.run_main()
                self.assertEqual(code, 1)
                self.assertIn(text, err)
                self.assertEqual(set(self.reading()), {"status", "observedAt"})
                self.assertEqual(self.reading()["status"], "unavailable")
                self.assertNotIn("missing", self.snapshot.read_text())

    def test_unknown_status_fails_loudly(self):
        for status in (10, -1, None):
            with self.subTest(status=status):
                self.database.unlink(missing_ok=True)
                self.build(SCHEMA_V28, [(1, 0, 0, self.now, 0), (status, 0, 0, self.now, 0)])
                code, err = self.run_main()
                self.assertEqual(code, 1)
                self.assertIn("status outside 0-9", err)
                self.assertEqual(self.reading()["status"], "unavailable")

    def test_locked_or_missing_database_is_unavailable_and_non_zero(self):
        code, err = self.run_main()
        self.assertEqual(code, 1)
        self.assertIn("could not be read", err)
        self.assertNotIn(str(self.database), err)
        self.assertEqual(self.reading()["status"], "unavailable")
        self.build(SCHEMA_V28)
        holder = sqlite3.connect(self.database, isolation_level=None)
        self.addCleanup(holder.close)
        holder.execute("PRAGMA locking_mode=EXCLUSIVE")
        holder.execute("BEGIN EXCLUSIVE")
        code, err = self.run_main()
        self.assertEqual(code, 1)
        self.assertIn("could not be read", err)
        self.assertEqual(self.reading()["status"], "unavailable")

    def test_snapshot_keys_are_the_backend_contract(self):
        self.build(SCHEMA_V28, [(1, self.now - 9, self.now - 1, self.now, 0)])
        self.assertEqual(self.run_main()[0], 0)
        self.assertEqual(
            set(self.reading()),
            {"status", "observedAt", "meanJobDurationSecondsLastHour", *EXPECTED_ZERO},
        )
