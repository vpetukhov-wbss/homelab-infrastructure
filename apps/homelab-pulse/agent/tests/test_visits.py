import ipaddress
import json
import socket
import tempfile
import threading
import time
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import Mock, patch

from pulse_agent import countries, visits_counter
from pulse_agent.collect import tick
from pulse_agent.collectors import visits
from pulse_agent.config import Config
from pulse_agent.transport import Outcome
from pulse_agent.visits_counter import CHECK_AGENT, Visits, is_person

from test_docker import AGENT_INI

FIREFOX = "Mozilla/5.0 (X11; Linux x86_64; rv:140.0) Gecko/20100101 Firefox/140.0"
HOSTS = {"shop.example.test": "shop", "api.shop.example.test": "shop", "vault.lab.test": "vault"}
# 2026-12-21 12:00:00 UTC
NOON = 1_797_854_400.0
REGISTRY = """2|ripencc|1700000000|4|19830705|20261220|+0100
ripencc|*|ipv4|*|3|summary
ripencc|BG|ipv4|198.51.100.0|256|20100101|allocated
ripencc|DE|ipv4|203.0.113.0|128|20100101|assigned|abc
ripencc|DE|ipv4|203.0.113.128|128|20100101|allocated
ripencc||ipv4|192.0.2.0|256||reserved
ripencc|ZZ|ipv4|100.0.0.0|256||available
ripencc|NL|ipv6|2001:db8::|32|20100101|allocated
ripencc|FR|asn|3215|1|19930901|allocated
# a comment
"""


def line(host="shop.example.test", status=200, agent=FIREFOX, address="198.51.100.0", duration=0.012, ts=NOON, **more):
    request = {"remote_ip": address, "client_ip": address, "proto": "HTTP/2.0", "method": "GET", "host": host}
    return json.dumps({"level": "info", "ts": ts, "logger": "http.log.access.visits", "msg": "handled request",
                       "request": request, "bytes_read": 0, "duration": duration, "size": 1234, "status": status,
                       "ua": agent, **more}).encode()


def table():
    return countries.Table(countries.merge(countries.blocks(REGISTRY.splitlines())))


class CountriesTests(unittest.TestCase):
    def test_only_handed_out_ipv4_blocks_with_a_country_are_read_and_neighbours_are_joined(self):
        self.assertEqual(countries.merge(countries.blocks(REGISTRY.splitlines())), [
            (int(ipaddress.IPv4Address("198.51.100.0")), int(ipaddress.IPv4Address("198.51.100.255")), "BG"),
            (int(ipaddress.IPv4Address("203.0.113.0")), int(ipaddress.IPv4Address("203.0.113.255")), "DE"),
        ])

    def test_an_address_is_found_in_its_block_and_nowhere_else(self):
        found = table()
        self.assertEqual(found.country(ipaddress.ip_address("198.51.100.0")), "BG")
        self.assertEqual(found.country(ipaddress.ip_address("203.0.113.200")), "DE")
        for elsewhere in ("198.51.99.255", "203.0.114.0", "192.0.2.1", "2001:db8::1", "0.0.0.0"):
            self.assertIsNone(found.country(ipaddress.ip_address(elsewhere)), elsewhere)

    def test_where_two_registries_claim_the_same_addresses_the_first_keeps_them(self):
        self.assertEqual(countries.merge([(10, 20, "BG"), (15, 30, "DE"), (12, 14, "FR"), (31, 40, "DE")]),
                         [(10, 20, "BG"), (21, 40, "DE")])

    def test_the_table_is_saved_and_read_back_and_a_damaged_one_is_not_believed(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            ranges = countries.merge(countries.blocks(REGISTRY.splitlines()))
            path = countries.save(root, ranges, datetime(2026, 12, 21, tzinfo=timezone.utc))
            self.assertEqual(oct(path.stat().st_mode & 0o777), "0o640")
            loaded = countries.load(path)
            self.assertEqual(loaded.country(ipaddress.ip_address("198.51.100.7")), "BG")
            text = path.read_text()
            for damaged in (text.replace(" 2\n", " 3\n", 1), text.replace("BG", "bg"), "nonsense\n",
                            text.splitlines()[0] + "\n" + "\n".join(reversed(text.splitlines()[1:])) + "\n"):
                path.write_text(damaged)
                with self.assertRaises(ValueError):
                    countries.load(path)

    def test_an_update_keeps_the_table_from_before_when_a_registry_sends_too_little(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            many = "\n".join(f"x|BG|ipv4|{ipaddress.IPv4Address(167772160 + 256 * n)}|256|2010|allocated"
                             for n in range(30_000))
            self.assertEqual(countries.update(root, fetch=lambda _url: many.splitlines()), 1)
            self.assertEqual(countries.load(root / countries.TABLE).country(ipaddress.ip_address("10.0.1.1")), "BG")
            before = (root / countries.TABLE).read_text()
            with self.assertRaisesRegex(ValueError, "fewer than"):
                countries.update(root, fetch=lambda url: [] if "afrinic" in url else many.splitlines())
            self.assertEqual((root / countries.TABLE).read_text(), before)


class CounterTests(unittest.TestCase):
    def setUp(self):
        self.visits = Visits(HOSTS, table(), NOON)

    def snapshot(self, now=NOON + 1):
        return self.visits.snapshot(now)

    def test_a_request_is_counted_by_its_minute_result_and_visitor(self):
        for status in (200, 204, 304, 301, 404, 403, 500, 502):
            self.assertTrue(self.visits.count(line(status=status), NOON))
        minute = self.snapshot()["sites"]["shop"]["minutes"]
        self.assertEqual(minute, [{"at": "2026-12-21T12:00:00Z", "answered": 2, "moved": 2, "missing": 2,
                                   "failed": 2, "people": 1, "bots": 0, "own": 0}])

    def test_people_programs_and_the_labs_own_network_are_told_apart(self):
        self.visits.count(line(agent="curl/8.5"), NOON)
        self.visits.count(line(agent=""), NOON)
        self.visits.count(line(agent="Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)"), NOON)
        self.visits.count(line(address="10.44.1.0"), NOON)
        self.visits.count(line(address="192.168.1.0", agent="curl/8.5"), NOON)
        self.visits.count(line(), NOON)
        row = self.snapshot()["sites"]["shop"]["minutes"][0]
        self.assertEqual((row["people"], row["bots"], row["own"]), (1, 3, 2))
        self.assertTrue(is_person(FIREFOX))
        self.assertFalse(is_person("Mozilla/5.0 (X11; Linux x86_64) HeadlessChrome/131.0"))

    def test_a_visit_is_what_one_visitor_asks_of_one_site_without_a_pause_of_half_an_hour(self):
        self.visits.count(line(), NOON)
        self.visits.count(line(ts=NOON + 29 * 60), NOON + 29 * 60)
        self.visits.count(line(host="api.shop.example.test", ts=NOON + 30 * 60), NOON + 30 * 60)
        self.visits.count(line(ts=NOON + 61 * 60), NOON + 61 * 60)
        self.visits.count(line(agent=FIREFOX + " Other", ts=NOON + 61 * 60), NOON + 61 * 60)
        self.visits.count(line(host="vault.lab.test", address="10.44.1.0", ts=NOON + 61 * 60), NOON + 61 * 60)
        rows = self.visits.minutes
        self.assertEqual(sum(row["people"] for row in rows.values()), 3)
        self.assertEqual(sum(row["own"] for row in rows.values()), 1)

    def test_after_midnight_nobody_is_known_again(self):
        late = NOON + 11 * 3600 + 59 * 60
        self.visits.count(line(ts=late), late)
        self.visits.count(line(ts=late + 120), late + 120)
        days = self.visits.snapshot(late + 125)["sites"]["shop"]["days"]
        self.assertEqual(days, [{"date": "2026-12-21", "countries": {"BG": 1}},
                                {"date": "2026-12-22", "countries": {"BG": 1}}])
        # Yesterday is sent for ten minutes more, and then no longer.
        self.assertEqual([day["date"] for day in self.visits.snapshot(late + 60 + 11 * 60)["sites"]["shop"]["days"]],
                         ["2026-12-22"])

    def test_lines_that_are_not_a_sites_request_are_not_counted(self):
        for wrong in (line(host="other.example.test"), line(agent=CHECK_AGENT), line(status=101), line(status=0),
                      line(status=600), line(address="not an address"), line(status="200"), b"{", b"[]",
                      json.dumps({"request": {"host": "shop.example.test"}}).encode()):
            self.assertFalse(self.visits.count(wrong, NOON), wrong)
        self.assertNotIn("shop", self.snapshot()["sites"])
        self.assertTrue(self.visits.count(line(host="SHOP.example.test:443"), NOON))

    def test_every_visitors_request_has_its_country_and_only_peoples_visits_are_counted_by_it(self):
        self.visits.count(line(address="203.0.113.0"), NOON)
        self.visits.count(line(address="203.0.113.0"), NOON)
        self.visits.count(line(address="192.0.2.0"), NOON)
        self.visits.count(line(address="198.51.100.0", agent="curl/8.5"), NOON)
        self.visits.count(line(address="10.44.0.0"), NOON)
        site = self.snapshot()["sites"]["shop"]
        # The same person's second request is no new visit, and a bot's visit is not a person's.
        self.assertEqual(site["days"], [{"date": "2026-12-21", "countries": {"DE": 1, "ZZ": 1}}])
        self.assertEqual([(mark["visit"], mark.get("country")) for mark in site["requests"]],
                         [(True, "DE"), (False, "DE"), (True, "ZZ"), (True, "BG"), (True, None)])
        without = Visits(HOSTS, None, NOON)
        without.count(line(), NOON)
        self.assertEqual(without.snapshot(NOON + 1)["sites"]["shop"]["days"][0]["countries"], {"ZZ": 1})

    def test_the_last_minute_of_requests_is_sent_with_their_times_and_results(self):
        self.visits.count(line(ts=NOON - 90), NOON - 90)
        self.visits.count(line(status=404, duration=0.0004), NOON)
        self.visits.count(line(duration=75), NOON)
        requests = self.snapshot()["sites"]["shop"]["requests"]
        self.assertEqual(requests, [
            {"at": "2026-12-21T12:00:00.000Z", "result": "missing", "from": "person", "visit": False, "ms": 0.4,
             "country": "BG"},
            {"at": "2026-12-21T12:00:00.000Z", "result": "answered", "from": "person", "visit": False,
             "country": "BG"},
        ])

    def test_minutes_are_sent_again_for_five_minutes_and_then_forgotten(self):
        self.visits.count(line(ts=NOON), NOON)
        self.assertEqual(len(self.visits.snapshot(NOON + 4 * 60)["sites"]["shop"]["minutes"]), 1)
        self.assertNotIn("minutes", self.visits.snapshot(NOON + 5 * 60).get("sites", {}).get("shop", {}))

    def test_a_line_far_from_the_clock_counts_now(self):
        self.visits.count(line(ts=NOON - 3600), NOON)
        self.assertEqual(self.snapshot()["sites"]["shop"]["minutes"][0]["at"], "2026-12-21T12:00:00Z")

    def test_the_reading_stays_small_however_busy_the_sites_are(self):
        hosts = {f"s{n}.example.test": f"s{n}" for n in range(16)}
        busy = Visits(hosts, table(), NOON)
        for second in range(0, 300, 2):
            for host in hosts:
                for address in range(3):
                    busy.count(line(host=host, address=f"198.51.{address}.0", ts=NOON + second), NOON + second)
        snapshot = busy.snapshot(NOON + 300)
        self.assertLessEqual(sum(len(site.get("requests", [])) for site in snapshot["sites"].values()), 60)
        self.assertLessEqual(sum(len(site.get("minutes", [])) for site in snapshot["sites"].values()), 60)
        self.assertLess(len(json.dumps(snapshot)), visits.MAX_BYTES)
        for site in snapshot["sites"].values():
            visits.site(site)

    def test_nothing_that_points_at_a_person_is_sent_or_kept(self):
        self.visits.count(line(address="203.0.113.0", agent=FIREFOX), NOON)
        self.visits.count(line(address="10.44.1.0", agent="Secret-Agent/7"), NOON)
        written = json.dumps(self.snapshot()) + json.dumps(self.visits.saved())
        for secret in ("203.0.113", "10.44", "Firefox", "Secret-Agent", "Linux"):
            self.assertNotIn(secret, written)

    def test_todays_counts_survive_a_restart_and_yesterdays_visitors_do_not(self):
        self.visits.count(line(), NOON)
        saved = json.loads(json.dumps(self.visits.saved()))
        again = Visits(HOSTS, table(), NOON + 10, saved)
        again.count(line(ts=NOON + 10), NOON + 10)
        self.assertEqual(again.snapshot(NOON + 11)["sites"]["shop"]["minutes"][0]["answered"], 2)
        self.assertEqual(again.snapshot(NOON + 11)["sites"]["shop"]["days"][0]["countries"], {"BG": 2})
        for wrong in ({"minutes": [["shop", "x", {}]]}, {"days": {"2026-12-21": {"shop": {"bg": 1}}}},
                      {"minutes": [["other", 0, {}]]}, {"days": []}):
            self.assertEqual(Visits(HOSTS, None, NOON, wrong).minutes, {})


class ServeTests(unittest.TestCase):
    def test_the_edges_lines_come_through_the_socket_and_the_counts_go_to_the_snapshot(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            for name in ("in", "out", "state"):
                (root / name).mkdir()
            countries.save(root / "state", countries.merge(countries.blocks(REGISTRY.splitlines())),
                           datetime(2026, 12, 21, tzinfo=timezone.utc))
            settings = {"hosts": HOSTS}
            worker = threading.Thread(target=visits_counter.serve,
                                      args=(settings, root / "in", root / "out", root / "state"),
                                      kwargs={"stop_after": 2.5})
            worker.start()
            path = root / "in" / visits_counter.SOCKET
            for _ in range(50):
                if path.exists():
                    break
                time.sleep(0.02)
            self.assertEqual(oct(path.stat().st_mode & 0o777), "0o600")
            now = time.time()
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
                client.connect(str(path))
                # A line in two pieces, an over-long line and a broken one between two good ones.
                first = line(ts=now)
                client.sendall(first[:20])
                time.sleep(0.05)
                client.sendall(first[20:] + b"\n" + b"x" * 70_000 + b"\n{broken\n" + line(ts=now, status=404) + b"\n")
            worker.join()
            written = json.loads((root / "out" / visits_counter.SNAPSHOT).read_text())
            rows = written["sites"]["shop"]["minutes"]
            self.assertEqual((sum(row["answered"] for row in rows), sum(row["missing"] for row in rows)), (1, 1))
            self.assertEqual(oct((root / "out" / visits_counter.SNAPSHOT).stat().st_mode & 0o777), "0o640")
            saved = json.loads((root / "state" / visits_counter.STATE).read_text())
            self.assertEqual(sum(row[2]["answered"] for row in saved["minutes"]), 1)

    def test_the_count_is_unavailable_until_caddy_connects_and_again_once_it_has_gone(self):
        # Zeros while Caddy sends nothing would be zeros nobody counted.
        with tempfile.TemporaryDirectory() as temp, patch.object(visits_counter, "WRITE_SECONDS", 0.05), \
                patch.object(visits_counter, "CONNECTED_SECONDS", 0.6):
            root = Path(temp)
            for name in ("in", "out", "state"):
                (root / name).mkdir()
            stopping: list = []
            worker = threading.Thread(target=visits_counter.serve,
                                      args=({"hosts": HOSTS}, root / "in", root / "out", root / "state", stopping))
            worker.start()
            try:
                path, written = root / "in" / visits_counter.SOCKET, root / "out" / visits_counter.SNAPSHOT
                first = wait_for(lambda: json.loads(written.read_text()), lambda reading: reading is not None)
                self.assertEqual(first["status"], "unavailable")
                self.assertNotIn("sites", first)
                self.assertEqual(visits.collect(str(written))["status"], "unavailable")

                client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                client.connect(str(path))
                client.sendall(line(ts=time.time()) + b"\n")
                counted = wait_for(lambda: json.loads(written.read_text()),
                                   lambda reading: reading and reading["status"] == "available"
                                   and "shop" in reading["sites"])
                self.assertEqual(sum(row["answered"] for row in counted["sites"]["shop"]["minutes"]), 1)
                self.assertEqual(visits.collect(str(written))["status"], "available")

                client.close()
                gone = wait_for(lambda: json.loads(written.read_text()),
                                lambda reading: reading and reading["status"] == "unavailable")
                self.assertEqual(gone["status"], "unavailable")
            finally:
                stopping.append(True)
                worker.join()

    def test_only_a_socket_is_ever_replaced(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / visits_counter.SOCKET
            path.write_text("not mine")
            with self.assertRaisesRegex(ValueError, "not a socket"):
                visits_counter.listen(path)
            path.unlink()
            visits_counter.listen(path).close()
            visits_counter.listen(path).close()

    def test_the_list_of_hosts_is_checked(self):
        for wrong in ({"hosts": {}}, {"hosts": {"Shop.Example": "shop"}}, {"hosts": {"shop.example": "Shop"}},
                      {"hosts": {f"s{n}.example": f"s{n}" for n in range(17)}}, {"hosts": []}):
            with self.assertRaises((ValueError, KeyError)):
                visits_counter.hosts_of(wrong)


def wait_for(read, done, seconds=5.0):
    """What `read` gives once `done` holds of it, or its last answer when the time is up."""
    ends = time.monotonic() + seconds
    value = None
    while time.monotonic() < ends:
        try:
            value = read()
        except (OSError, ValueError):
            value = None
        if done(value):
            break
        time.sleep(0.02)
    return value


def stamp(age=0):
    return (datetime.now(timezone.utc) - timedelta(seconds=age)).strftime("%Y-%m-%dT%H:%M:%SZ")


class ReaderTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)

    def read(self, data):
        path = self.root / "visits.json"
        path.write_text(json.dumps(data))
        return visits.collect(str(path))

    @staticmethod
    def snapshot(age=0, **site):
        return {"status": "available", "observedAt": stamp(age), "sites": {"shop": {
            "minutes": [{"at": "2026-12-21T12:00:00Z", "answered": 2, "moved": 0, "missing": 1, "failed": 0,
                         "people": 1, "bots": 0, "own": 0}],
            "days": [{"date": "2026-12-21", "countries": {"BG": 1}}],
            "requests": [{"at": "2026-12-21T12:00:01.250Z", "result": "answered", "from": "person", "visit": True,
                          "ms": 12.5, "country": "BG"}],
            **site,
        }}}

    def test_a_good_reading_is_passed_on_and_an_old_one_is_stale(self):
        good = self.snapshot()
        self.assertEqual(self.read(good), good)
        request = good["sites"]["shop"]["requests"][0]
        # A bot's request has its country too, and so has a request that begins no visit.
        more = self.snapshot(requests=[request, {**request, "from": "bot"}, {**request, "visit": False}])
        self.assertEqual(self.read(more), more)
        self.assertEqual(self.read({"status": "available", "observedAt": stamp(), "sites": {}})["sites"], {})
        self.assertEqual(self.read(self.snapshot(90))["status"], "stale")

    def test_anything_out_of_shape_makes_the_reading_unavailable(self):
        minute = self.snapshot()["sites"]["shop"]["minutes"][0]
        request = self.snapshot()["sites"]["shop"]["requests"][0]
        bad = [
            {"minutes": [{**minute, "address": "198.51.100.0"}]}, {"minutes": [{**minute, "answered": -1}]},
            {"minutes": [{**minute, "answered": True}]}, {"minutes": [{**minute, "at": "2026-12-21T12:00:01Z"}]},
            {"minutes": [minute] * 6}, {"minutes": []},
            {"days": [{"date": "2026-13-01", "countries": {"BG": 1}}]}, {"days": [{"date": "2026-12-21", "countries": {}}]},
            {"days": [{"date": "2026-12-21", "countries": {"bg": 1}}]}, {"days": [{"date": "2026-12-21", "countries": {"BG": 0}}]},
            {"requests": [{**request, "link": "/invite/x"}]}, {"requests": [{**request, "from": "own"}]},
            {"requests": [{**request, "country": "bg"}]}, {"requests": [{**request, "ms": 60_001}]},
            {"requests": [{**request, "result": "odd"}]}, {"requests": [{**request, "at": "2026-12-21T12:00:01Z"}]},
            {"requests": [request] * 41}, {"agent": FIREFOX},
        ]
        for wrong in bad:
            with self.subTest(wrong=wrong):
                self.assertEqual(self.read(self.snapshot(**wrong))["status"], "unavailable")
        self.assertEqual(self.read({"status": "available", "observedAt": stamp(), "sites": {"shop": {}}})["status"],
                         "unavailable")

    def test_the_reading_travels_with_the_sample_and_an_older_receiver_gets_it_without(self):
        path = self.root / "visits.json"
        path.write_text(json.dumps(self.snapshot()))
        config = self.root / "agent.ini"
        config.write_text(AGENT_INI + f"visits_snapshot={path}\n")
        transport = Mock()
        transport.send.side_effect = (Outcome.REJECTED, Outcome.ACK)
        self.assertEqual(tick(Config.load(config), transport), 0)
        first, second = (json.loads(call.args[0])["values"] for call in transport.send.call_args_list)
        self.assertEqual(first["visits"]["sites"]["shop"]["days"][0]["countries"], {"BG": 1})
        self.assertEqual(first.keys() - second.keys(), {"visits"})
        config.write_text(AGENT_INI + "visits_snapshot=visits.json\n")
        with self.assertRaises(ValueError):
            Config.load(config)


if __name__ == "__main__":
    unittest.main()
