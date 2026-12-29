import contextlib
import io
import json
import re
import socket
import sys
import tempfile
import threading
import time
import unittest
from datetime import datetime, timezone
from pathlib import Path
from unittest.mock import patch

from pulse_agent import places, visits_counter
from pulse_agent.visits_counter import OTHER_PLACE, UNKNOWN_PLACE, Visits

from test_visits import FIREFOX, HOSTS, NOON, line, table, wait_for

MADE = datetime(2026, 12, 28, 12, 0, tzinfo=timezone.utc)
DAY = "2026-12-21"
BULGARIA = "BG|Plovdiv|Saedinenie|operator"
GERMANY = "DE|Bavaria|Munich|hosting"
INDIA = "IN|Delhi|New Delhi|cato"
GOOGLEBOT = "Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)"
# In order, as the lists are.
CITIES = ["192.0.2.0,192.0.2.255,AS,IN,Delhi,New Delhi,28.6,77.2",
          "198.51.100.0,198.51.100.255,EU,BG,Plovdiv,Saedinenie,42.1,24.7",
          "203.0.113.0,203.0.113.255,EU,DE,Bavaria,Munich,48.1,11.5"]
NETWORKS = ["192.0.2.0,192.0.2.255,13150,CATO NETWORKS LTD",
            "198.51.100.0,198.51.100.255,8866,Vivacom Bulgaria EAD",
            "203.0.113.0,203.0.113.255,14618,Amazon.com Inc"]


def built(cities=CITIES, networks=NETWORKS):
    return places.build(places.city_rows(cities), places.network_rows(networks), minimum=(1, 1))


class Folder(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.directory = Path(folder.name)
        self.where = self.made()

    def made(self, cities=CITIES, networks=NETWORKS):
        """A table as the counter reads it: saved to a file of its own, and mapped."""
        folder = Path(tempfile.mkdtemp(dir=self.directory))
        where = places.load(places.save(folder, built(cities, networks), MADE))
        self.addCleanup(where.close)
        return where

    def visits(self, where=True, **more):
        return Visits(HOSTS, table(), NOON, where=self.where if where is True else where, **more)


class CountingTests(Folder):
    def test_a_visit_is_counted_by_its_place_and_by_whether_a_browser_or_a_program_made_it(self):
        visits = self.visits()
        visits.count(line(), NOON)
        # The same visitor a minute later is the same visit; a program from the same place is another.
        visits.count(line(ts=NOON + 60), NOON + 60)
        visits.count(line(agent="curl/8.5"), NOON)
        visits.count(line(address="203.0.113.0", agent=GOOGLEBOT), NOON)
        visits.count(line(address="203.0.113.0", host="vault.lab.test"), NOON)
        self.assertEqual(visits.places, {DAY: {"shop": {BULGARIA: [1, 1], GERMANY: [0, 1]},
                                               "vault": {GERMANY: [1, 0]}}})
        # The requests of the visit were counted all the same.
        self.assertEqual(sum(row["answered"] for row in visits.minutes.values()), 5)

    def test_the_labs_own_network_is_left_out_and_what_no_list_knows_is_said_so(self):
        visits = self.visits()
        visits.count(line(address="10.44.1.0"), NOON)
        visits.count(line(address="192.168.1.0", agent="curl/8.5"), NOON)
        visits.count(line(address="8.8.4.0"), NOON)
        visits.count(line(address="2001:db8::", agent="curl/8.5"), NOON)
        self.assertEqual(visits.places, {DAY: {"shop": {UNKNOWN_PLACE: [1, 1]}}})

    def test_a_visit_from_the_addresses_of_cato_is_counted_as_one(self):
        visits = self.visits()
        visits.count(line(address="192.0.2.0"), NOON)
        self.assertEqual(visits.places, {DAY: {"shop": {INDIA: [1, 0]}}})

    def test_without_a_table_nothing_is_counted_by_place_and_the_rest_is_counted_as_ever(self):
        visits = self.visits(where=None)
        visits.count(line(), NOON)
        self.assertEqual(visits.places, {})
        self.assertEqual(visits.snapshot(NOON + 1)["sites"]["shop"]["days"][0]["countries"], {"BG": 1})

    def test_a_table_that_cannot_answer_does_not_stop_the_count(self):
        visits = self.visits()
        with patch.object(self.where, "place", side_effect=ValueError("damaged")):
            self.assertTrue(visits.count(line(), NOON))
        self.assertEqual(visits.places, {DAY: {"shop": {UNKNOWN_PLACE: [1, 0]}}})
        self.assertEqual(sum(row["answered"] for row in visits.minutes.values()), 1)

    def test_a_scan_from_everywhere_cannot_fill_the_disk_with_places(self):
        cities = [f"198.51.{n}.0,198.51.{n}.255,EU,BG,R{n},City{n},0,0" for n in range(10, 16)]
        visits = Visits(HOSTS, table(), NOON, where=self.made(cities, ["198.51.10.0,198.51.15.255,8866,Vivacom"]))
        with patch.object(visits_counter, "MAX_PLACES", 3):
            for n in range(10, 16):
                visits.count(line(address=f"198.51.{n}.0"), NOON)
            # A place that is counted already goes on being counted by itself.
            visits.count(line(address="198.51.10.0", agent=FIREFOX + " Other"), NOON)
        self.assertEqual(visits.places[DAY]["shop"], {"BG|R10|City10|operator": [2, 0], "BG|R11|City11|operator": [1, 0],
                                                      "BG|R12|City12|operator": [1, 0], OTHER_PLACE: [3, 0]})

    def test_the_days_that_are_done_go_from_memory_and_stay_on_disk(self):
        visits = self.visits()
        visits.count(line(), NOON)
        visits_counter._save_places(self.directory, visits)
        visits.snapshot(NOON + 3600)
        self.assertEqual(visits.places[DAY], {"shop": {BULGARIA: [1, 0]}})
        visits.snapshot(NOON + 2 * 86400)
        self.assertEqual(visits.places, {})
        self.assertEqual(places.read_day(self.directory, DAY), {"shop": {BULGARIA: [1, 0]}})

    def test_what_was_counted_before_a_restart_is_counted_on_and_only_for_the_sites_that_are_counted(self):
        visits = self.visits()
        visits.count(line(), NOON)
        visits.count(line(agent="curl/8.5"), NOON)
        visits_counter._save_places(self.directory, visits)
        kept = {DAY: places.read_day(self.directory, DAY, lambda alias: alias in HOSTS.values())}
        again = self.visits(kept_places=kept)
        again.count(line(address="203.0.113.0", ts=NOON + 10), NOON + 10)
        again.count(line(agent=FIREFOX + " Other", ts=NOON + 10), NOON + 10)
        self.assertEqual(again.places[DAY]["shop"], {BULGARIA: [2, 1], GERMANY: [1, 0]})
        # A site that is not one of ours is not taken up, and nobody can fill the memory through a file.
        foreign = {DAY: {"other": {BULGARIA: [5, 5]}, "shop": {BULGARIA: [1, 1]}}}
        self.assertEqual(self.visits(kept_places=foreign).places, {DAY: {"shop": {BULGARIA: [1, 1]}}})
        with patch.object(visits_counter, "MAX_PLACES", 2):
            many = {DAY: {"shop": {f"BG|R{n}|C{n}|operator": [1, 0] for n in range(5)}}}
            self.assertEqual(len(self.visits(kept_places=many).places[DAY]["shop"]), 2)

    def test_nothing_that_points_at_a_person_is_kept_by_place_or_sent_anywhere(self):
        visits = self.visits()
        for address, agent in (("198.51.100.0", FIREFOX), ("203.0.113.0", "curl/8.5"),
                               ("192.0.2.0", "Secret-Agent/7 (X11; Linux)"), ("8.8.4.0", FIREFOX)):
            visits.count(line(address=address, agent=agent), NOON)
        visits_counter._save_places(self.directory, visits)
        written = "".join(path.read_text() for path in (self.directory / "places").iterdir())
        self.assertIn("Saedinenie", written)
        for secret in ("198.51", "203.0", "192.0", "8.8.4", "Firefox", "Mozilla", "curl", "Secret-Agent", "Linux",
                       "example.test"):
            self.assertNotIn(secret, written)
        self.assertIsNone(re.search(r"\d+\.\d+\.\d+", written))
        # The reading the receiver gets and the state kept for a restart know nothing of places.
        sent = json.dumps(visits.snapshot(NOON + 1)) + json.dumps(visits.saved())
        for place in ("Saedinenie", "Munich", "New Delhi", "Plovdiv", "cato", "hosting", "places"):
            self.assertNotIn(place, sent)


class TableFileTests(Folder):
    def test_a_table_is_read_with_its_time_and_a_bad_one_is_refused_until_it_is_made_again(self):
        path = self.directory / places.TABLE
        self.assertEqual(visits_counter._load_places(path), (None, 0.0))
        places.save(self.directory, built(), MADE)
        where, made = visits_counter._load_places(path)
        self.assertEqual((made, len(where)), (path.stat().st_mtime, 3))
        where.close()
        path.write_bytes(b"not a table")
        again, bad = visits_counter._load_places(path)
        self.assertIsNone(again)
        self.assertEqual(bad, path.stat().st_mtime)
        self.assertFalse(visits_counter._changed(path, bad))


class ServeTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        for name in ("in", "out", "state"):
            (self.root / name).mkdir()
        self.state = self.root / "state"
        for name, value in (("WRITE_SECONDS", 0.05), ("SAVE_SECONDS", 0.1), ("TABLE_SECONDS", 0.1)):
            patcher = patch.object(visits_counter, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        # What the counter says, which is what the journal has of it.
        self.log = io.StringIO()
        patcher = patch.object(sys, "stderr", self.log)
        patcher.start()
        self.addCleanup(patcher.stop)

    @contextlib.contextmanager
    def running(self, settings):
        stopping: list = []
        path = self.root / "in" / visits_counter.SOCKET
        # The socket of a run before is left where it was; the next one replaces it, and until then it refuses.
        path.unlink(missing_ok=True)
        worker = threading.Thread(target=visits_counter.serve, args=(
            settings, self.root / "in", self.root / "out", self.state, stopping))
        worker.start()
        try:
            for _ in range(250):
                if path.exists():
                    break
                time.sleep(0.02)
            yield path
        finally:
            stopping.append(True)
            worker.join()

    @staticmethod
    def send(path, *lines):
        # The socket is there once it is bound, and refuses until it listens.
        ends = time.monotonic() + 5
        while True:
            client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            try:
                client.connect(str(path))
                break
            except (ConnectionRefusedError, FileNotFoundError):
                client.close()
                if time.monotonic() > ends:
                    raise
                time.sleep(0.02)
        with client:
            client.sendall(b"\n".join(lines) + b"\n")

    def day(self):
        return places.read_day(self.state, visits_counter._date(time.time()))

    def wait_for_places(self, wanted, seconds=8.0):
        return wait_for(self.day, lambda counted: counted.get("shop") == wanted, seconds)

    def test_places_are_counted_from_the_edges_lines_and_kept_for_each_day(self):
        places.save(self.state, built(), MADE)
        now = time.time()
        with self.running({"hosts": HOSTS, "places": True}) as path:
            self.send(path, line(ts=now), line(address="203.0.113.0", agent="curl/8.5", ts=now),
                      line(address="192.168.1.0", ts=now), line(address="203.0.113.0", agent="curl/8.5", ts=now + 1))
            self.assertEqual(self.wait_for_places({BULGARIA: [1, 0], GERMANY: [0, 1]}).get("shop"),
                             {BULGARIA: [1, 0], GERMANY: [0, 1]})
        saved = json.loads((self.state / "places" / f"{visits_counter._date(now)}.json").read_text())
        self.assertEqual((saved["v"], saved["date"]), (1, visits_counter._date(now)))
        # A restart goes on from what was kept: the visitor is a new one, as after any restart.
        with self.running({"hosts": HOSTS, "places": True}) as path:
            self.send(path, line(ts=time.time()))
            self.assertEqual(self.wait_for_places({BULGARIA: [2, 0], GERMANY: [0, 1]}).get("shop"),
                             {BULGARIA: [2, 0], GERMANY: [0, 1]})

    def test_places_are_not_counted_unless_the_settings_say_so(self):
        places.save(self.state, built(), MADE)
        for settings in ({"hosts": HOSTS}, {"hosts": HOSTS, "places": False}, {"hosts": HOSTS, "places": "yes"}):
            # What the run before counted would be counted on.
            (self.state / visits_counter.STATE).unlink(missing_ok=True)
            with self.running(settings) as path:
                self.send(path, line(ts=time.time()))
                counted = wait_for(lambda: json.loads((self.root / "out" / visits_counter.SNAPSHOT).read_text()),
                                   lambda reading: reading and reading["status"] == "available" and "shop" in reading["sites"])
                self.assertEqual(sum(row["answered"] for row in counted["sites"]["shop"]["minutes"]), 1)
                time.sleep(0.4)
            self.assertFalse((self.state / "places").exists(), settings)

    def test_the_table_is_taken_up_when_it_appears_and_again_when_it_is_made_anew(self):
        def probe(path, key, first):
            """New visitors, one by one, until the day's file has the place: the table has been read by then."""
            for number in range(first, first + 80):
                self.send(path, line(agent=f"{FIREFOX} probe {number}", ts=time.time()))
                found = wait_for(self.day, lambda counted: key in counted.get("shop", {}), 0.4) or {}
                if key in found.get("shop", {}):
                    return number + 1
            self.fail(f"{key} was never counted")

        with self.running({"hosts": HOSTS, "places": True}) as path:
            # No table yet: the visit is counted, by no place.
            self.send(path, line(ts=time.time()))
            wait_for(lambda: json.loads((self.root / "out" / visits_counter.SNAPSHOT).read_text()),
                     lambda reading: reading and reading["status"] == "available" and "shop" in reading["sites"])
            time.sleep(0.8)
            self.assertFalse((self.state / "places").exists())
            places.save(self.state, built(), MADE)
            number = probe(path, BULGARIA, 0)
            # Made anew, a month later: the lists have a different name for the city.
            moved = [CITIES[0], CITIES[1].replace("Plovdiv,Saedinenie", "Sofia-grad,Sofia"), CITIES[2]]
            places.save(self.state, built(moved), MADE)
            probe(path, "BG|Sofia-grad|Sofia|operator", number)
        self.assertIn("places, but no table of them yet", self.log.getvalue())
        self.assertEqual(self.log.getvalue().count("Places: a table of 3 ranges, made 2026-12-28T12:00:00Z"), 2)

    def test_a_table_that_is_damaged_is_not_used_and_the_counting_goes_on(self):
        (self.state / places.TABLE).write_bytes(b"not a table")
        with self.running({"hosts": HOSTS, "places": True}) as path:
            self.send(path, line(ts=time.time()))
            counted = wait_for(lambda: json.loads((self.root / "out" / visits_counter.SNAPSHOT).read_text()),
                               lambda reading: reading and reading["status"] == "available" and "shop" in reading["sites"])
            self.assertEqual(sum(row["answered"] for row in counted["sites"]["shop"]["minutes"]), 1)
            time.sleep(0.4)
            # Until a good one is made, which is taken up as any other.
            places.save(self.state, built(), MADE)
            self.send(path, line(agent=FIREFOX + " Other", ts=time.time()))
            self.assertIn(BULGARIA, self.wait_for_places({BULGARIA: [1, 0]}, 8.0).get("shop", {}))
        self.assertIn("places, but the table of them cannot be read", self.log.getvalue())
        self.assertIn("Places: a table of 3 ranges", self.log.getvalue())
        self.assertFalse(any(self.state.glob(".places-*")))

    def test_a_new_table_that_cannot_be_read_leaves_the_one_before_in_use(self):
        places.save(self.state, built(), MADE)
        with self.running({"hosts": HOSTS, "places": True}) as path:
            self.send(path, line(ts=time.time()))
            self.wait_for_places({BULGARIA: [1, 0]})
            # Replaced as the monthly update replaces it: a new file, not a change of the old one.
            broken = self.state / "broken.tmp"
            broken.write_bytes(b"not a table")
            broken.replace(self.state / places.TABLE)
            wait_for(lambda: self.log.getvalue(), lambda said: "going on with the one before" in said)
            self.send(path, line(agent=FIREFOX + " Other", ts=time.time()))
            self.assertEqual(self.wait_for_places({BULGARIA: [2, 0]}).get("shop"), {BULGARIA: [2, 0]})
        self.assertIn("the new table cannot be read; going on with the one before", self.log.getvalue())


if __name__ == "__main__":
    unittest.main()
