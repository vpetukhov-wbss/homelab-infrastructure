import ipaddress
import json
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import Mock

from pulse_agent import countries, security_probe
from pulse_agent.collect import tick
from pulse_agent.collectors import security
from pulse_agent.config import Config
from pulse_agent.transport import Outcome

from test_docker import AGENT_INI

NOW = datetime(2026, 12, 22, 8, 10, 0, tzinfo=timezone.utc)


def table():
    return countries.Table([
        (int(ipaddress.IPv4Address("198.51.100.0")), int(ipaddress.IPv4Address("198.51.100.255")), "BG"),
        (int(ipaddress.IPv4Address("203.0.113.0")), int(ipaddress.IPv4Address("203.0.113.255")), "DE"),
    ])


def ban(ip="203.0.113.77", jail="sshd", at="2026-12-22 08:07:29,836", word="Ban"):
    return f"{at} fail2ban.actions        [726]: NOTICE  [{jail}] {word} {ip}"


def stamp(age=0):
    return (datetime.now(timezone.utc) - timedelta(seconds=age)).strftime("%Y-%m-%dT%H:%M:%SZ")


class LineTests(unittest.TestCase):
    def test_a_ban_and_a_restored_ban_within_the_window_are_read(self):
        since = NOW - timedelta(seconds=600)
        lines = [ban(), ban(ip="198.51.100.9", word="Restore Ban", at="2026-12-22 08:08:00,000")]
        found = list(security_probe.bans(lines, since))
        self.assertEqual([(jail, ip) for _, jail, ip in found], [("sshd", "203.0.113.77"), ("sshd", "198.51.100.9")])

    def test_an_unban_a_reban_and_garbage_are_not_a_ban(self):
        lines = [
            "2026-12-22 08:07:29,836 fail2ban.actions        [726]: NOTICE  [sshd] Unban 203.0.113.77",
            "2026-12-22 08:07:29,836 fail2ban.actions        [726]: NOTICE  [sshd] Reban 203.0.113.77",
            "2026-12-22 08:07:29,836 fail2ban.server        [726]: NOTICE  Shutdown",
            "not even a log line",
            "",
        ]
        self.assertEqual(list(security_probe.bans(lines, NOW - timedelta(days=1))), [])

    def test_a_ban_older_than_the_window_is_left_out(self):
        since = NOW - timedelta(seconds=600)
        old = ban(at="2026-12-22 07:00:00,000")
        self.assertEqual(list(security_probe.bans([old], since)), [])

    def test_the_tail_reads_only_the_end_of_a_long_log(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "fail2ban.log"
            path.write_text("x" * 50 + "\n" + ban() + "\n")
            lines = security_probe.tail(path, max_bytes=len(ban()) + 1)
            self.assertEqual(lines[-1], ban())
            self.assertNotIn("x" * 50, lines)


class RefreshTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.log = self.root / "fail2ban.log"
        self.output = self.root / "security.json"

    def refresh(self, lines, now=NOW):
        self.log.write_text("\n".join(lines) + "\n" if lines else "")
        security_probe.refresh(self.log, table(), self.output, now)
        return json.loads(self.output.read_text())

    def test_a_ban_is_reported_by_jail_and_country_and_never_by_address(self):
        written = self.refresh([ban()])
        self.assertEqual(written["status"], "available")
        self.assertEqual(written["bans"], [{"jail": "sshd", "country": "DE", "at": "2026-12-22T08:07:29Z"}])
        self.assertNotIn("203.0.113", json.dumps(written))

    def test_an_address_with_no_known_country_is_left_out(self):
        written = self.refresh([ban(ip="192.0.2.1")])
        self.assertEqual(written["bans"], [])
        self.assertEqual(written["status"], "available")

    def test_an_ipv6_ban_is_left_out(self):
        written = self.refresh([ban(ip="2001:db8::1")])
        self.assertEqual(written["bans"], [])

    def test_no_bans_in_the_window_is_available_and_empty_not_unavailable(self):
        written = self.refresh([])
        self.assertEqual(written, {"observedAt": "2026-12-22T08:10:00Z", "status": "available", "bans": []})

    def test_more_than_one_jail_is_told_apart(self):
        written = self.refresh([ban(jail="sshd"), ban(ip="198.51.100.9", jail="other")])
        self.assertEqual({item["jail"] for item in written["bans"]}, {"sshd", "other"})

    def test_a_log_that_cannot_be_read_leaves_a_young_snapshot_and_marks_an_old_one_unavailable(self):
        missing = self.root / "gone.log"
        from pulse_agent.snapshots import write_snapshot
        write_snapshot(self.output, {"observedAt": security_probe._stamp(NOW), "status": "available", "bans": []})
        security_probe.refresh(missing, table(), self.output, NOW + timedelta(seconds=30))
        self.assertEqual(json.loads(self.output.read_text())["status"], "available")

        write_snapshot(self.output, {"observedAt": security_probe._stamp(NOW), "status": "available", "bans": []})
        security_probe.refresh(missing, table(), self.output, NOW + timedelta(seconds=300))
        self.assertEqual(json.loads(self.output.read_text())["status"], "unavailable")

    def test_no_old_snapshot_and_a_bad_log_writes_unavailable(self):
        security_probe.refresh(self.root / "gone.log", table(), self.output, NOW)
        self.assertEqual(json.loads(self.output.read_text())["status"], "unavailable")


class MainTests(unittest.TestCase):
    def test_the_output_path_must_be_absolute(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "fail2ban.log").write_text(ban() + "\n")
            countries.save(root, countries.merge([]), datetime.now(timezone.utc))
            with self.assertRaises(SystemExit):
                security_probe.main([str(root / "fail2ban.log"), str(root / countries.TABLE), "relative.json"])

    def test_a_missing_countries_table_exits_without_writing(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "fail2ban.log").write_text(ban() + "\n")
            output = root / "security.json"
            with self.assertRaises(SystemExit):
                security_probe.main([str(root / "fail2ban.log"), str(root / "missing.txt"), str(output)])
            self.assertFalse(output.exists())


class ReaderTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)

    def read(self, data):
        path = self.root / "security.json"
        path.write_text(json.dumps(data))
        return security.collect(str(path))

    @staticmethod
    def snapshot(age=0, **more):
        return {"status": "available", "observedAt": stamp(age),
                "bans": [{"jail": "sshd", "country": "KR", "at": "2026-12-22T08:07:29Z"}], **more}

    def test_a_good_reading_is_passed_on_and_an_old_one_is_stale(self):
        good = self.snapshot()
        self.assertEqual(self.read(good), good)
        self.assertEqual(self.read({"status": "available", "observedAt": stamp(), "bans": []})["bans"], [])
        self.assertEqual(self.read(self.snapshot(200))["status"], "stale")

    def test_anything_out_of_shape_makes_the_reading_unavailable(self):
        item = self.snapshot()["bans"][0]
        bad = [
            {"bans": [{**item, "address": "203.0.113.1"}]}, {"bans": [{**item, "jail": "SSHD"}]},
            {"bans": [{**item, "country": "de"}]}, {"bans": [{**item, "country": "DEU"}]},
            {"bans": [{**item, "at": "2026-13-45T00:00:00Z"}]}, {"bans": [item] * 51},
            {"bans": "sshd"}, {"bans": [{**item, "address": "203.0.113.1"}]},
        ]
        for wrong in bad:
            with self.subTest(wrong=wrong):
                self.assertEqual(self.read({**self.snapshot(), **wrong})["status"], "unavailable")

    def test_nothing_that_points_at_an_address_is_sent_or_kept(self):
        written = json.dumps(self.read(self.snapshot()))
        for secret in ("203.0.113", "10.44", "192.168"):
            self.assertNotIn(secret, written)

    def test_the_reading_travels_with_the_sample_and_an_older_receiver_gets_it_without(self):
        path = self.root / "security.json"
        path.write_text(json.dumps(self.snapshot()))
        config = self.root / "agent.ini"
        config.write_text(AGENT_INI + f"security_snapshot={path}\n")
        transport = Mock()
        transport.send.side_effect = (Outcome.REJECTED, Outcome.ACK)
        self.assertEqual(tick(Config.load(config), transport), 0)
        first, second = (json.loads(call.args[0])["values"] for call in transport.send.call_args_list)
        self.assertEqual(first["security"]["bans"][0]["country"], "KR")
        self.assertEqual(first.keys() - second.keys(), {"security"})
        config.write_text(AGENT_INI + "security_snapshot=security.json\n")
        with self.assertRaises(ValueError):
            Config.load(config)


if __name__ == "__main__":
    unittest.main()
