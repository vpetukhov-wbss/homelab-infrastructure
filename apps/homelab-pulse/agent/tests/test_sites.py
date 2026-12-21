import json
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import Mock, patch

from pulse_agent import docker_probe
from pulse_agent.collect import tick
from pulse_agent.collectors import site_containers, sites
from pulse_agent.config import Config
from pulse_agent.transport import Outcome

from test_docker import AGENT_INI, response

EDGE = {"result": "ok", "connectMs": 0.4, "tlsMs": 8.1, "waitMs": 3, "downloadMs": 0.2, "lookupMs": 1.1}
ID = "a" * 64
INSPECT = {
    "name": "/shop-web-1", "id": ID, "state": "running", "restartCount": 2,
    "startedAt": "2026-12-20T10:00:00.123456789Z", "createdAt": "2026-12-20T09:59:58Z",
    "memoryLimitBytes": 268435456, "nanoCpus": 500000000, "cpuPeriod": 0, "cpuQuota": 0,
    "image": "shop-web:0123456789abcdef", "revision": "fedcba9876543210fedcba9876543210fedcba98",
}


def stamp(age=0):
    return (datetime.now(timezone.utc) - timedelta(seconds=age)).strftime("%Y-%m-%dT%H:%M:%SZ")


class Files(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)


class SitesReaderTests(Files):
    def read(self, data):
        path = self.root / "sites.json"
        path.write_text(json.dumps(data))
        return sites.collect(str(path))

    @staticmethod
    def snapshot(age=0, **check):
        return {"status": "available", "observedAt": stamp(age), "sites": {"shop": {
            "checks": [{"at": stamp(age), "edge": EDGE, "direct": {"result": "ok", "totalMs": 2.5}, **check}],
            "certificateExpiresAt": "2027-02-01T00:00:00Z",
        }}}

    def test_a_good_reading_is_passed_on_and_an_old_one_is_stale(self):
        good = self.snapshot()
        self.assertEqual(self.read(good), good)
        self.assertEqual(self.read(self.snapshot(120))["status"], "stale")

    def test_anything_out_of_shape_makes_the_reading_unavailable(self):
        bad = [
            {"edge": {"result": "ok"}}, {"edge": {**EDGE, "address": "192.0.2.1"}}, {"edge": {**EDGE, "waitMs": -1}},
            {"edge": {**EDGE, "waitMs": True}}, {"edge": {"result": "timeout", "waitMs": 1}}, {"edge": {"result": "odd"}},
            {"direct": {"result": "ok"}}, {"direct": {"result": "status", "totalMs": 1}}, {"at": "2026-13-45T00:00:00Z"},
            {"page": "secret"},
        ]
        for change in bad:
            with self.subTest(change):
                self.assertEqual(self.read(self.snapshot(**change)), {"status": "unavailable"})
        checks = self.snapshot()
        checks["sites"]["shop"]["checks"] *= 5
        self.assertEqual(self.read(checks), {"status": "unavailable"})
        for wrong in ({}, {"Shop!": self.snapshot()["sites"]["shop"]}, []):
            self.assertEqual(self.read({**self.snapshot(), "sites": wrong}), {"status": "unavailable"})


class SiteContainerTests(Files):
    def setUp(self):
        super().setUp()
        self.state = self.root / "state"
        self.state.mkdir()
        self.cgroup = self.root / f"docker-{ID}.scope"
        self.cgroup.mkdir()
        self.spend(1_000_000)
        self.path = self.root / site_containers.SNAPSHOT

    def spend(self, microseconds, memory=50_000_000):
        (self.cgroup / "cpu.stat").write_text(f"usage_usec {microseconds}\nuser_usec 5\n")
        (self.cgroup / "memory.current").write_text(f"{memory}\n")
        (self.cgroup / "memory.stat").write_text("anon 1\ninactive_file 10000000\nactive_file 3\n")

    def produce(self, *inspected, names=None):
        result = response({}, code=0 if inspected else 1)
        result.stdout = b"\n".join(json.dumps(item).encode() for item in inspected)
        with patch.object(docker_probe, "_docker", return_value=result):
            docker_probe.refresh({}, self.root, sites=names or {"k1": "shop-web-1"})
        return json.loads(self.path.read_text())

    def read(self, at=100.0):
        with patch.object(site_containers, "monotonic", return_value=at):
            return site_containers.collect(str(self.path), self.state, self.root)

    def test_memory_and_processor_time_come_from_the_containers_own_files(self):
        self.produce(INSPECT)
        first = self.read()["containers"]["k1"]
        self.assertEqual(first, {
            "state": "running", "restartCount": 2, "startedAt": "2026-12-20T10:00:00Z",
            "createdAt": "2026-12-20T09:59:58Z", "version": "fedcba9", "memoryLimitBytes": 268435456,
            "cpuLimitCores": 0.5, "memoryUsageBytes": 40_000_000,
        })
        self.spend(4_000_000)
        self.assertEqual(self.read(115.0)["containers"]["k1"]["cpuUsageCores"], 0.2)

    def test_a_container_that_was_replaced_starts_its_count_again(self):
        self.produce(INSPECT)
        self.read()
        self.produce({**INSPECT, "id": "b" * 64})
        gone = self.read(115.0)["containers"]["k1"]
        self.assertNotIn("memoryUsageBytes", gone)
        self.cgroup.rename(self.root / f"docker-{'b' * 64}.scope")
        self.assertNotIn("cpuUsageCores", self.read(130.0)["containers"]["k1"])
        self.assertIn("cpuUsageCores", self.read(145.0)["containers"]["k1"])

    def test_a_missing_container_is_left_out_and_a_stopped_one_has_no_usage(self):
        names = {"k1": "shop-web-1", "k2": "shop-gone-1"}
        self.assertEqual(list(self.produce({**INSPECT, "state": "exited"}, names=names)["containers"]), ["k1"])
        self.assertNotIn("memoryUsageBytes", self.read()["containers"]["k1"])
        self.assertEqual(self.produce()["status"], "unavailable")
        self.assertEqual(self.read()["status"], "unavailable")

    def test_versions_are_read_from_the_image(self):
        for image, revision, expected in (
            ("shop:0123456789ab", None, "0123456"), ("shop:0123456789ab", "f" * 40, "fffffff"),
            ("gitea/gitea:1.27.1-rootless", "f" * 40, "1.27.1"), ("datalust/seq:2026.1", None, "2026.1"),
            ("registry:5000/shop:v3@sha256:" + "0" * 64, None, "3"), ("shop:latest", "f" * 40, None),
            ("registry:5000/shop", None, None), ("sha256:" + "0" * 64, None, None), (None, None, None),
        ):
            with self.subTest(image):
                self.assertEqual(docker_probe._version(image, revision), expected)

    def test_a_reading_out_of_shape_is_left_out(self):
        self.produce(INSPECT)
        good = json.loads(self.path.read_text())
        for change in ({"id": "../../etc"}, {"state": "odd"}, {"restartCount": -1}, {"startedAt": "yesterday"},
                       {"version": "<b>"}, {"memoryLimitBytes": 0}, {"cpuLimitCores": True}):
            with self.subTest(change):
                self.path.write_text(json.dumps({**good, "containers": {"k1": {**good["containers"]["k1"], **change}}}))
                self.assertEqual(self.read(), {"status": "unavailable"})
        for wrong in ([], None, {"K 1": good["containers"]["k1"]}):
            self.path.write_text(json.dumps({**good, "containers": wrong}))
            self.assertEqual(self.read(), {"status": "unavailable"})

    def test_both_readings_travel_with_the_sample_and_an_older_receiver_gets_it_without_them(self):
        self.produce(INSPECT)
        checks = self.root / "sites.json"
        checks.write_text(json.dumps(SitesReaderTests.snapshot()))
        config = self.root / "agent.ini"
        config.write_text(AGENT_INI + f"sites_snapshot={checks}\nsite_containers_snapshot={self.path}\n")
        config.write_text(config.read_text() + "[pipeline_snapshots]\np-shop=/nowhere/p-shop.json\n")
        transport = Mock()
        transport.send.side_effect = (Outcome.REJECTED, Outcome.ACK)
        self.assertEqual(tick(Config.load(config), transport), 0)
        first, second = (json.loads(call.args[0])["values"] for call in transport.send.call_args_list)
        self.assertEqual(first["sites"]["status"], "available")
        self.assertEqual(first["siteContainers"]["containers"]["k1"]["version"], "fedcba9")
        # What the receiver before this one knows is not lost with what it does not.
        self.assertEqual(first.keys() - second.keys(), {"sites", "siteContainers"})
        self.assertIn("pipelines", second)

        transport.send.reset_mock()
        transport.send.side_effect = (Outcome.REJECTED, Outcome.REJECTED, Outcome.ACK)
        self.assertEqual(tick(Config.load(config), transport), 0)
        oldest = json.loads(transport.send.call_args.args[0])["values"]
        self.assertEqual(first.keys() - oldest.keys(), {"sites", "siteContainers", "pipelines"})

    def test_snapshot_paths_are_absolute(self):
        config = self.root / "agent.ini"
        config.write_text(AGENT_INI + "sites_snapshot=sites.json\n")
        with self.assertRaises(ValueError):
            Config.load(config)


if __name__ == "__main__":
    unittest.main()
