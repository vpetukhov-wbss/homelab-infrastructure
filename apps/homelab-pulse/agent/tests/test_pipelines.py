import json
import os
import signal
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import Mock

from pulse_agent import pipelines_probe
from pulse_agent.collect import tick
from pulse_agent.collectors import pipelines
from pulse_agent.config import Config
from pulse_agent.transport import Outcome

from test_docker import AGENT_INI
from test_pipelines_probe import SOURCE, FakeGitHub, job, run


def snapshot(observed=None, **changes):
    """What the producer writes, observed `observed` (now unless given)."""
    observed = observed or datetime.now(timezone.utc)

    def stamp(minutes):
        return (observed - timedelta(minutes=minutes)).strftime("%Y-%m-%dT%H:%M:%SZ")

    return {
        "status": "available", "observedAt": stamp(0), "windowDays": 7, "runs": 3, "succeeded": 2, "failed": 1,
        "cancelled": 0, "medianSeconds": 200, "slowestSeconds": 240,
        "recent": [
            {"workflows": ["pulse"], "commit": "abcdef1", "result": "success", "startedAt": stamp(30), "seconds": 240},
            {"workflows": ["pulse"], "commit": "abcdef2", "result": "failure", "startedAt": stamp(90), "seconds": 100},
            {"workflows": ["pulse"], "commit": "abcdef3", "result": "success", "startedAt": stamp(200), "seconds": 160},
        ],
        "active": [{"workflows": ["pulse"], "commit": "abcdef4", "state": "running", "startedAt": stamp(2), "jobs": [
            {"name": "receiver", "state": "running", "startedAt": stamp(2), "step": "Test", "stepsDone": 3, "stepsTotal": 9},
            {"name": "dashboard", "state": "queued"},
        ]}],
        **changes,
    }


class CollectorTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / "p-pulse.json"

    def read(self, data):
        self.path.write_text(data if isinstance(data, str) else json.dumps(data))
        return pipelines.collect({"p-pulse": str(self.path)})["p-pulse"]

    def test_a_snapshot_from_the_producer_is_read_as_it_is(self):
        data = snapshot()
        self.assertEqual(self.read(data), data)

    def test_a_push_may_have_run_up_to_four_workflows(self):
        data = snapshot()
        data["recent"][0]["workflows"] = ["build", "validate-setup"]
        data["active"][0]["workflows"] = ["a", "b", "c", "d"]
        self.assertEqual(self.read(data), data)

    def test_a_time_with_non_ascii_digits_is_not_a_time(self):
        data = snapshot()
        data["recent"][0]["startedAt"] = "\u0662\u0660\u0662\u0666-12-09T10:00:00Z"  # Arabic-Indic digits
        self.assertEqual(self.read(data), {"status": "unavailable"})

    def test_a_fifo_where_the_snapshot_should_be_does_not_hold_the_agent(self):
        os.mkfifo(self.path)
        signal.signal(signal.SIGALRM, lambda *_: self.fail("the agent waited on a FIFO"))
        signal.alarm(5)
        self.addCleanup(signal.alarm, 0)
        self.assertEqual(pipelines.collect({"p-pulse": str(self.path)})["p-pulse"], {"status": "unavailable"})

    def test_what_the_producer_did_not_promise_is_not_passed_on(self):
        reading = self.read(snapshot(token="ghp_secret", repository="owner/private"))
        self.assertNotIn("token", reading)
        self.assertNotIn("repository", reading)

    def test_anything_unexpected_makes_the_reading_unavailable(self):
        def change(mutate):
            data = snapshot()
            mutate(data)
            return data

        for what, data in {
            "a count that is not a number": change(lambda d: d.update(runs=True)),
            "counts that do not add up": change(lambda d: d.update(runs=4)),
            "a negative count": change(lambda d: d.update(failed=-1, succeeded=4)),
            "a window of no days": change(lambda d: d.update(windowDays=0)),
            "a median above the slowest": change(lambda d: d.update(medianSeconds=300)),
            "no median for successes": change(lambda d: d.pop("medianSeconds")),
            "a median without successes": change(lambda d: d.update(runs=1, succeeded=0, failed=1, recent=d["recent"][:1])),
            "more recent runs than runs": change(lambda d: d.update(runs=2, succeeded=1)),
            "no recent list": change(lambda d: d.pop("recent")),
            "no active list": change(lambda d: d.pop("active")),
            "three runs going": change(lambda d: d.update(active=d["active"] * 3)),
            "an extra field in a run": change(lambda d: d["recent"][0].update(author="somebody")),
            "a missing field in a run": change(lambda d: d["recent"][0].pop("seconds")),
            "an upper-case commit": change(lambda d: d["recent"][0].update(commit="ABCDEF1")),
            "a long commit": change(lambda d: d["recent"][0].update(commit="abcdef12")),
            "a result it does not know": change(lambda d: d["recent"][0].update(result="skipped")),
            "a workflow with a bad name": change(lambda d: d["recent"][0].update(workflows=["Pulse CI"])),
            "a workflow that is not a list": change(lambda d: d["recent"][0].update(workflows="pulse")),
            "no workflow": change(lambda d: d["recent"][0].update(workflows=[])),
            "five workflows": change(lambda d: d["recent"][0].update(workflows=["a", "b", "c", "d", "e"])),
            "a workflow twice": change(lambda d: d["active"][0].update(workflows=["pulse", "pulse"])),
            "the old single workflow": change(lambda d: d["recent"][0].update(workflow="pulse")),
            "a time that is no time": change(lambda d: d["recent"][0].update(startedAt="2026-13-45T00:00:00Z")),
            "a time without Z": change(lambda d: d["recent"][0].update(startedAt="2026-01-01T00:00:00+00:00")),
            "a fractional duration": change(lambda d: d["recent"][0].update(seconds=1.5)),
            "a duration over a day": change(lambda d: d["recent"][0].update(seconds=86401)),
            "a state it does not know": change(lambda d: d["active"][0].update(state="paused")),
            "more jobs than there are": change(lambda d: d["active"][0].update(jobs=d["active"][0]["jobs"] * 7)),
            "jobs that are not a list": change(lambda d: d["active"][0].update(jobs={})),
            "a job name with a newline": change(lambda d: d["active"][0]["jobs"][0].update(name="a\nb")),
            "a job name that is too long": change(lambda d: d["active"][0]["jobs"][0].update(name="x" * 65)),
            "a job name that is not trimmed": change(lambda d: d["active"][0]["jobs"][0].update(name=" receiver")),
            "an empty job name": change(lambda d: d["active"][0]["jobs"][0].update(name="")),
            "a job state it does not know": change(lambda d: d["active"][0]["jobs"][1].update(state="stuck")),
            "more steps done than steps": change(lambda d: d["active"][0]["jobs"][0].update(stepsDone=10)),
            "steps done without a total": change(lambda d: d["active"][0]["jobs"][0].pop("stepsTotal")),
            "an extra field in a job": change(lambda d: d["active"][0]["jobs"][0].update(id=1)),
        }.items():
            with self.subTest(what):
                self.assertEqual(self.read(data), {"status": "unavailable"})

    def test_a_running_pipeline_with_no_jobs_known_is_fine(self):
        data = snapshot()
        del data["active"][0]["jobs"]
        self.assertEqual(self.read(data), data)
        data["active"][0]["jobs"] = []
        self.assertEqual(self.read(data), data)

    def test_an_old_snapshot_is_stale_an_unreadable_one_unavailable_and_a_large_one_too(self):
        old = snapshot(datetime.now(timezone.utc) - timedelta(minutes=3))
        self.assertEqual(self.read(old), {"status": "stale", "observedAt": old["observedAt"]})
        unavailable = {"status": "unavailable", "observedAt": old["observedAt"]}
        self.assertEqual(self.read(unavailable)["status"], "stale")
        fresh = {"status": "unavailable", "observedAt": snapshot()["observedAt"]}
        self.assertEqual(self.read(fresh), fresh)
        self.assertEqual(self.read("not json"), {"status": "unavailable"})
        big = snapshot()
        big["x"] = "y" * 20000
        self.assertEqual(self.read(big), {"status": "unavailable"})
        self.assertEqual(pipelines.collect({"p-pulse": str(self.path.parent / "none.json")}), {"p-pulse": {"status": "unavailable"}})

    def test_what_the_probe_writes_goes_through_the_collector_and_the_tick(self):
        now = datetime.now(timezone.utc).replace(microsecond=0)
        github = FakeGitHub(
            [run(1, started=30, took=4, now=now), run(2, started=90, conclusion="failure", now=now),
             run(3, status="in_progress", conclusion=None, started=2, now=now)],
            {3: [job("receiver", status="in_progress", conclusion=None, now=now, steps=[("Test", "in_progress")])]},
        )
        root = self.path.parent
        pipelines_probe.refresh([SOURCE], github, root, now)
        ini = root / "agent.ini"
        ini.write_text(AGENT_INI + f"[pipeline_snapshots]\np-pulse={root / 'p-pulse.json'}\n")
        transport = Mock()
        transport.send.return_value = Outcome.ACK
        self.assertEqual(tick(Config.load(ini), transport), 0)
        reading = json.loads(transport.send.call_args.args[0])["values"]["pipelines"]["p-pulse"]
        self.assertEqual((reading["status"], reading["runs"], reading["succeeded"], reading["failed"]), ("available", 2, 1, 1))
        self.assertEqual(reading["active"][0]["jobs"][0], {
            "name": "receiver", "state": "running", "startedAt": reading["active"][0]["jobs"][0]["startedAt"],
            "stepsTotal": 1, "stepsDone": 0, "step": "Test"})

    def test_a_receiver_that_does_not_know_pipelines_gets_the_sample_without_them(self):
        root = self.path.parent
        (root / "p-pulse.json").write_text(json.dumps(snapshot()))
        ini = root / "agent.ini"
        ini.write_text(AGENT_INI + f"[pipeline_snapshots]\np-pulse={root / 'p-pulse.json'}\n")
        transport = Mock()
        transport.send.side_effect = [Outcome.REJECTED, Outcome.ACK]
        self.assertEqual(tick(Config.load(ini), transport), 0)
        first, second = (json.loads(call.args[0])["values"] for call in transport.send.call_args_list)
        self.assertIn("pipelines", first)
        self.assertNotIn("pipelines", second)
        self.assertEqual({key: value for key, value in first.items() if key != "pipelines"}, second)

    def test_snapshot_paths_must_be_absolute(self):
        ini = self.path.parent / "agent.ini"
        ini.write_text(AGENT_INI + "[pipeline_snapshots]\np-pulse=relative.json\n")
        with self.assertRaisesRegex(ValueError, "Pipeline snapshot paths"):
            Config.load(ini)
        ini.write_text(AGENT_INI + "[pipeline_snapshots]\n1bad=/run/x.json\n")
        with self.assertRaisesRegex(ValueError, "Invalid alias"):
            Config.load(ini)


if __name__ == "__main__":
    unittest.main()
