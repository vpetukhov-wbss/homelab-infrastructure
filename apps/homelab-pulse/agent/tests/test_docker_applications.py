import json
import subprocess
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

from pulse_agent import docker_probe
from pulse_agent.collect import tick
from pulse_agent.collectors import docker
from pulse_agent.config import Config
from pulse_agent.outbox import Outbox
from pulse_agent.transport import Outcome

from test_docker import AGENT_INI
from test_docker_stats import reply, stats

WEB, JOB, PAUSED, ORPHAN = (character * 64 for character in "abcd")


def member(container_id, state="running", health=None, restarts=0, policy="unless-stopped", exit_code=0):
    return {
        "id": container_id, "state": state, "exitCode": exit_code, "health": health,
        "restartCount": restarts, "restartPolicy": policy,
    }


def lines(*members, code=0):
    return subprocess.CompletedProcess([], code, "".join(json.dumps(item) + "\n" for item in members).encode())


class FakeDocker:
    """The two docker commands and the stats request the producer makes."""

    def __init__(self, ids, members, inspect_code=0, usage=None):
        self.ids, self.members, self.inspect_code, self.usage = ids, members, inspect_code, usage or {}
        self.calls = []

    def __call__(self, argv, **kwargs):
        self.calls.append(argv)
        if argv[0].endswith("curl"):
            container_id = argv[-1].split("/containers/")[1].split("/")[0]
            report = self.usage.get(container_id, stats())
            return reply(report) if report is not None else subprocess.CompletedProcess([], 22, b"")
        if "ps" in argv:
            return subprocess.CompletedProcess([], 0, "".join(f"{item}\n" for item in self.ids).encode())
        return lines(*self.members, code=self.inspect_code)


class ApplicationProbeTests(unittest.TestCase):
    def refresh(self, fake):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            with patch.object(docker_probe.subprocess, "run", side_effect=fake):
                docker_probe.refresh({}, root, applications={"a-shop": "internal-shop"})
            return json.loads((root / "a-shop.json").read_text())

    def test_members_are_found_by_project_and_summed_without_finished_jobs(self):
        fake = FakeDocker(
            [WEB, JOB, PAUSED],
            [
                member(WEB, health="unhealthy", restarts=2),
                member(JOB, state="exited", policy="", exit_code=0),
                member(PAUSED, state="paused", restarts=1),
            ],
        )
        reading = self.refresh(fake)
        self.assertEqual(reading, {
            "status": "available", "observedAt": reading["observedAt"], "containers": 2, "running": 1,
            "paused": 1, "unhealthy": 1, "restartCount": 3, "memoryUsageBytes": 2 * 12288, "cpuUsageCores": 1.0,
        })
        listing = fake.calls[0]
        self.assertIn("label=com.docker.compose.project=internal-shop", listing)
        self.assertIn("label=com.docker.compose.oneoff=False", listing)
        # The finished job's memory is not asked for.
        self.assertEqual(sum(call[0].endswith("curl") for call in fake.calls), 2)
        self.assertNotIn("internal-shop", json.dumps(reading))

    def test_a_missing_reading_leaves_the_sum_out_and_a_failed_job_stays(self):
        fake = FakeDocker(
            [WEB, JOB],
            [member(WEB), member(JOB, state="exited", policy="no", exit_code=1)],
            usage={WEB: None},
        )
        reading = self.refresh(fake)
        self.assertEqual(
            {key: reading.get(key) for key in ("containers", "running", "memoryUsageBytes", "cpuUsageCores")},
            {"containers": 2, "running": 1, "memoryUsageBytes": None, "cpuUsageCores": None},
        )

    def test_a_removed_application_reads_as_empty_and_a_vanished_container_is_skipped(self):
        empty = self.refresh(FakeDocker([], []))
        self.assertEqual((empty["status"], empty["containers"], empty["running"], empty["memoryUsageBytes"]),
                         ("available", 0, 0, 0))
        partial = self.refresh(FakeDocker([WEB, ORPHAN], [member(WEB)], inspect_code=1))
        self.assertEqual((partial["status"], partial["containers"]), ("available", 1))
        for fake in (FakeDocker([WEB], [], inspect_code=1), FakeDocker(["not-an-id"], [])):
            with self.subTest(ids=fake.ids):
                self.assertEqual(self.refresh(fake)["status"], "unavailable")
        with tempfile.TemporaryDirectory() as temp, patch.object(
            docker_probe.subprocess, "run", side_effect=subprocess.TimeoutExpired([], 2),
        ):
            docker_probe.refresh({}, Path(temp), applications={"a-shop": "internal-shop"})
            self.assertEqual(json.loads((Path(temp) / "a-shop.json").read_text())["status"], "unavailable")

    def test_readings_still_missing_at_the_deadline_are_unavailable_not_lost(self):
        def slow(container_id):
            time.sleep(0.5)
            return {"status": "available", "memoryUsageBytes": 1}

        with patch.object(docker_probe, "read_usage", side_effect=slow):
            usage = docker_probe._usage({WEB, JOB}, time.monotonic() + 0.05)
        self.assertEqual(usage, {})

    def test_application_mapping_is_checked_before_docker_is_asked(self):
        for mapping in ({"a-shop": "Internal Shop"}, {"a-shop": "--help"}, {f"a-{i}": "shop" for i in range(9)}):
            with self.subTest(mapping=mapping), patch.object(docker_probe.subprocess, "run") as run:
                with self.assertRaises(ValueError):
                    docker_probe.refresh({}, Path("/fixture"), applications=mapping)
                run.assert_not_called()


class ApplicationDeliveryTests(unittest.TestCase):
    def config(self, root, *snapshots):
        config = root / "agent.ini"
        config.write_text(AGENT_INI + "[docker_application_snapshots]\n" + "".join(
            f"{alias}={root / alias}.json\n" for alias in snapshots
        ))
        return Config.load(config)

    def test_only_known_counts_are_sent_and_a_missing_snapshot_is_unavailable(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            with patch.object(docker_probe.subprocess, "run", side_effect=FakeDocker([WEB], [member(WEB)])):
                docker_probe.refresh({}, root, applications={"a-shop": "internal-shop"})
            path = root / "a-shop.json"
            path.write_text(json.dumps(json.loads(path.read_text()) | {"project": "internal-shop"}))
            transport = Mock()
            transport.send.return_value = Outcome.ACK
            self.assertEqual(tick(self.config(root, "a-shop", "a-missing"), transport), 0)
            payload = transport.send.call_args.args[0]
            readings = json.loads(payload)["values"]["dockerApplications"]
            self.assertEqual(readings["a-missing"], {"status": "unavailable"})
            self.assertEqual(readings["a-shop"]["running"], 1)
            self.assertNotIn(b"internal-shop", payload)
            self.assertEqual(docker.application_metrics({"containers": 1, "running": True}), {})

    def test_a_receiver_that_rejects_the_new_sections_still_gets_the_host_metrics(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            config = self.config(root, "a-shop")
            transport = Mock()
            transport.send.side_effect = (Outcome.REJECTED, Outcome.ACK)
            self.assertEqual(tick(config, transport), 0)
            first, second = (json.loads(call.args[0]) for call in transport.send.call_args_list)
            self.assertIn("dockerApplications", first["values"])
            self.assertNotIn("dockerApplications", second["values"])
            self.assertEqual(second["sampleId"], first["sampleId"])
            self.assertIn("cpuTimesSeconds", second["values"])
            self.assertEqual(Outbox(config.state_directory).pending(), [])

            plain = root / "plain.ini"
            plain.write_text(AGENT_INI)
            transport.reset_mock()
            transport.send.side_effect = (Outcome.REJECTED,)
            self.assertEqual(tick(Config.load(plain), transport), 0)
            self.assertEqual(transport.send.call_count, 1)


if __name__ == "__main__":
    unittest.main()
