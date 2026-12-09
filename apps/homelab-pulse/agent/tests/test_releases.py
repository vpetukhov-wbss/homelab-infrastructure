import json
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path
from unittest.mock import Mock

from pulse_agent.collect import tick
from pulse_agent.collectors import releases
from pulse_agent.config import Config
from pulse_agent.transport import Outcome

from test_docker import AGENT_INI

OLD, NEW, BAD = (character * 40 for character in "abc")


def write(directory, **files):
    directory.mkdir(exist_ok=True)
    for name, text in files.items():
        (directory / name).write_text(text + "\n")


class ReleaseTests(unittest.TestCase):
    def read(self, **files):
        with tempfile.TemporaryDirectory() as temp:
            write(Path(temp) / "app", **files)
            reading = releases.collect({"r-app": str(Path(temp) / "app")})["r-app"]
            self.assertTrue(reading.pop("observedAt").endswith("Z"))
            return reading

    def test_the_running_release_its_state_and_the_newest_events(self):
        history = "\n".join(
            [f"2026-01-0{day}T10:00:00Z deployed {OLD}" for day in range(1, 5)]
            + [
                f"2026-01-05T10:00:00Z refused {BAD} unsigned",
                f"2026-01-06T10:00:00Z deployed {NEW}",
                "2026-01-07T10:00:00Z deployed not-a-commit",
                f"2026-01-07T10:00:00Z refused {BAD} signed-by-someone-else",
                f"2026-13-07T10:00:00Z deployed {NEW}",
                f"2026-01-07T10:00:00Z shouted {NEW}",
            ]
        )
        self.assertEqual(
            self.read(
                released=f"2026-01-06T10:00:00Z {NEW}", deployed=NEW, checked="2026-01-08T09:00:00Z",
                status=f"2026-01-08T09:00:00Z current {NEW}", history=history,
            ),
            {
                "status": "available", "commit": "bbbbbbb", "releasedAt": "2026-01-06T10:00:00Z",
                "checkedAt": "2026-01-08T09:00:00Z", "state": "live",
                "events": [
                    {"at": "2026-01-06T10:00:00Z", "event": "deployed", "commit": "bbbbbbb"},
                    {"at": "2026-01-05T10:00:00Z", "event": "refused", "commit": "ccccccc", "reason": "unsigned"},
                    {"at": "2026-01-04T10:00:00Z", "event": "deployed", "commit": "aaaaaaa"},
                    {"at": "2026-01-03T10:00:00Z", "event": "deployed", "commit": "aaaaaaa"},
                    {"at": "2026-01-02T10:00:00Z", "event": "deployed", "commit": "aaaaaaa"},
                ],
            },
        )

    def test_failures_never_push_releases_out_of_the_events(self):
        # In the deployer's order: five releases, then seven failures, newer than all of them.
        history = "\n".join(
            [f"2026-01-{day:02d}T10:00:00Z deployed {OLD}" for day in range(1, 6)]
            + [f"2026-01-{day:02d}T10:00:00Z ci-failed {BAD}" for day in range(6, 13)]
        )
        events = self.read(history=history)["events"]
        self.assertEqual(
            [(event["event"], event["at"][8:10]) for event in events],
            [("ci-failed", day) for day in ("12", "11", "10", "09")]
            + [("deployed", day) for day in ("05", "04", "03", "02")],
        )

    def test_each_status_word_and_a_deploy_in_progress(self):
        for word, detail, state in (
            ("deployed", "", "live"), ("skipped", "", "live"), ("waiting", " pending: build in_progress", "waiting"),
            ("waiting", " auth: GitHub answered 401 (the token expired)", "auth-failed"),
            ("ci-failed", " failure: build failure", "ci-failed"), ("refused", " signed, but not by the release key", "refused"),
            ("rolled-back", " back to " + OLD, "rolled-back"), ("rollback-failed", " " + OLD, "rollback-failed"),
        ):
            with self.subTest(word=word, detail=detail):
                reading = self.read(deployed=OLD, status=f"2026-01-08T09:00:00Z {word} {BAD}{detail}")
                self.assertEqual(reading.get("state"), state)
                self.assertEqual(reading.get("candidate"), None if state == "live" else "ccccccc")
                self.assertNotIn("GitHub", json.dumps(reading))
        deploying = self.read(deployed=OLD, attempt=NEW, status=f"2026-01-08T09:00:00Z waiting {NEW}")
        self.assertEqual((deploying["state"], deploying["candidate"]), ("deploying", "bbbbbbb"))

    def test_when_the_running_deploy_began(self):
        deploying = self.read(deployed=OLD, attempt=NEW, **{"attempt-at": "2026-01-08T09:01:00Z"})
        self.assertEqual((deploying["state"], deploying["attemptAt"]), ("deploying", "2026-01-08T09:01:00Z"))
        for what, text in {"no time": "", "a bad time": "2026-13-08T09:01:00Z", "two words": "2026-01-08T09:01:00Z later"}.items():
            with self.subTest(what):
                self.assertNotIn("attemptAt", self.read(deployed=OLD, attempt=NEW, **{"attempt-at": text}))
        # A time left from an attempt that is over says nothing about the state.
        self.assertNotIn("attemptAt", self.read(deployed=OLD, status=f"2026-01-08T09:00:00Z current {OLD}",
                                                **{"attempt-at": "2026-01-08T09:01:00Z"}))

    def test_how_the_deploys_of_the_last_week_went(self):
        now = datetime(2026, 1, 8, 12, 0, tzinfo=timezone.utc)
        runs = "\n".join([
            f"2025-12-31T11:59:00Z {OLD} 900 deployed",       # just over a week ago
            f"2026-01-02T10:00:00Z {OLD} 120 deployed",
            f"2026-01-03T10:00:00Z {BAD} 300 failed",
            f"2026-01-05T10:00:00Z {NEW} 180 deployed",
            f"2026-01-07T10:00:00Z {NEW} 60 deployed",
            f"2026-01-07T11:00:00Z {NEW} 61 shouted",         # not what the deployer writes, from here on
            f"2026-01-07T11:00:00Z not-a-commit 61 deployed",
            f"2026-01-07T11:00:00Z {NEW} -1 deployed",
            f"2026-01-07T11:00:00Z {NEW} 99999 deployed",
            f"2026-01-07T11:00:00Z {NEW} 61",
            f"2026-13-07T11:00:00Z {NEW} 61 deployed",
            f"2026-02-01T11:00:00Z {NEW} 61 deployed",         # in the future
        ])
        with tempfile.TemporaryDirectory() as temp:
            write(Path(temp) / "app", deployed=NEW, runs=runs)
            reading = releases.collect({"r-app": str(Path(temp) / "app")}, now)["r-app"]
            self.assertEqual(reading["deploys"], {"count": 3, "failed": 1, "medianSeconds": 120, "lastSeconds": 60})
            write(Path(temp) / "app", runs=f"2026-01-03T10:00:00Z {BAD} 300 failed")
            self.assertEqual(releases.collect({"r-app": str(Path(temp) / "app")}, now)["r-app"]["deploys"], {"count": 0, "failed": 1})
            # a quiet week, with the deployer's record of an older one: none, not unknown
            write(Path(temp) / "app", runs=f"2025-01-03T10:00:00Z {BAD} 300 failed")
            self.assertEqual(releases.collect({"r-app": str(Path(temp) / "app")}, now)["r-app"]["deploys"], {"count": 0, "failed": 0})
            # nothing the deployer wrote: unknown
            for nothing in ("", f"2026-01-07T11:00:00Z {NEW} 61 shouted"):
                write(Path(temp) / "app", runs=nothing)
                self.assertNotIn("deploys", releases.collect({"r-app": str(Path(temp) / "app")}, now)["r-app"])
            # the file full of this week's lines may have lost the oldest of them: unknown
            full = "\n".join(f"2026-01-0{day}T10:00:00Z {NEW} 60 deployed" for day in (2, 3, 4, 5, 6) for _ in range(6))
            write(Path(temp) / "app", runs=full)
            self.assertNotIn("deploys", releases.collect({"r-app": str(Path(temp) / "app")}, now)["r-app"])
            write(Path(temp) / "app", runs="\n".join(full.splitlines()[1:]))
            self.assertEqual(releases.collect({"r-app": str(Path(temp) / "app")}, now)["r-app"]["deploys"]["count"], 29)

    def test_a_skipped_commit_is_not_a_release_and_nothing_readable_is_unavailable(self):
        skipped = self.read(deployed=NEW, status=f"2026-01-08T09:00:00Z skipped {NEW}")
        self.assertNotIn("commit", skipped)
        self.assertEqual(self.read(status="garbage", released="yesterday maybe"), {"status": "unavailable"})
        with tempfile.TemporaryDirectory() as temp:
            self.assertEqual(releases.collect({"r-app": str(Path(temp) / "none")})["r-app"]["status"], "unavailable")

    def test_releases_are_sent_with_the_sample_and_need_absolute_paths(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            write(root / "app", released=f"2026-01-06T10:00:00Z {NEW}")
            config = root / "agent.ini"
            config.write_text(AGENT_INI + f"[releases]\nr-app={root / 'app'}\n")
            transport = Mock()
            transport.send.return_value = Outcome.ACK
            self.assertEqual(tick(Config.load(config), transport), 0)
            values = json.loads(transport.send.call_args.args[0])["values"]
            self.assertEqual(values["releases"]["r-app"]["commit"], "bbbbbbb")
            config.write_text(AGENT_INI + "[releases]\nr-app=relative\n")
            with self.assertRaisesRegex(ValueError, "release paths"):
                Config.load(config)


if __name__ == "__main__":
    unittest.main()
