import contextlib
import io
import ipaddress
import sys
import tempfile
import unittest
import urllib.error
import zlib
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch

from pulse_agent import places

MADE = datetime(2026, 12, 28, 12, 0, tzinfo=timezone.utc)
# In order, as DB-IP's lists are: first, last, continent, country, region, city, latitude, longitude. The
# row of a country that is not known, the row of a /26 (no /24 starts in it) and the IPv6 row are all left out.
CITIES = """1.1.1.0,1.1.1.255,OC,AU,"New South Wales",Sydney,-33.86,151.2
8.8.8.0,8.8.8.255,NA,US,California,"Mountain View",37.38,-122.08
10.20.30.0,10.20.30.255,ZZ,ZZ,,,0,0
192.0.2.0,192.0.2.255,EU,DE,Bavaria,"Munich, Old Town",48.13,11.57
192.0.3.64,192.0.3.127,EU,DE,Bavaria,Augsburg,48.37,10.89
198.51.100.0,198.51.100.255,EU,BG,Plovdiv,Saedinenie,42.1,24.7
203.0.113.0,203.0.113.255,NA,US,Virginia,Ashburn,39.04,-77.49
2001:db8::,2001:db8::ffff,EU,FR,Paris,Paris,48.85,2.35
"""
# first, last, number of the autonomous system, its name.
NETWORKS = """1.1.1.0,1.1.1.255,13335,"Cloudflare, Inc."
8.8.8.0,8.8.8.255,15169,"Google LLC"
10.20.30.0,10.20.30.255,64512,"Some Operator"
192.0.2.0,192.0.2.255,13150,"CATO NETWORKS LTD"
198.51.100.0,198.51.100.255,8866,"Vivacom Bulgaria EAD"
203.0.113.0,203.0.113.255,14618,"Amazon.com, Inc."
2001:db8::,2001:db8::ffff,64496,"Documentation"
"""


def lines(text):
    return text.splitlines(keepends=True)


def built(cities=CITIES, networks=NETWORKS):
    return places.build(places.city_rows(lines(cities)), places.network_rows(lines(networks)), minimum=(1, 1))


def ip(text):
    return ipaddress.ip_address(text)


class Folder(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.directory = Path(folder.name)

    def table(self, cities=CITIES, networks=NETWORKS):
        """A table made from these lists, saved and read back."""
        places.save(self.directory, built(cities, networks), MADE)
        table = places.load(self.directory / places.TABLE)
        self.addCleanup(table.close)
        return table


class RowTests(unittest.TestCase):
    def test_the_rows_of_both_lists_are_read_and_the_ones_nobody_asks_about_are_left_out(self):
        rows = list(places.city_rows(lines(CITIES)))
        self.assertEqual(rows[0], (int(ip("1.1.1.0")), int(ip("1.1.1.255")), "AU|New South Wales|Sydney"))
        self.assertIn((int(ip("192.0.2.0")), int(ip("192.0.2.255")), "DE|Bavaria|Munich, Old Town"), rows)
        # Unknown country and IPv6 are gone; the /26 is still a row, and is left out when the table is built.
        self.assertEqual([row[2].split("|")[2] for row in rows],
                         ["Sydney", "Mountain View", "Munich, Old Town", "Augsburg", "Saedinenie", "Ashburn"])
        networks = list(places.network_rows(lines(NETWORKS)))
        self.assertEqual(len(networks), 6)
        self.assertEqual(networks[3], (int(ip("192.0.2.0")), int(ip("192.0.2.255")), places.CATO))

    def test_a_row_that_is_broken_is_skipped_and_the_rest_are_read(self):
        text = ("not an address,1.1.1.255,OC,AU,NSW,Sydney,0,0\n"
                "1.1.2.0,1.1.1.255,OC,AU,NSW,Backwards,0,0\n"
                "1.1.3.0,1.1.3.255,OC,au,NSW,Lowercase,0,0\n"
                "1.1.4.0,1.1.4.255,OC\n"
                "1.1.5.0,1.1.5.255,OC,AU,NSW,Sydney,0,0\n")
        self.assertEqual(list(places.city_rows(lines(text))),
                         [(int(ip("1.1.5.0")), int(ip("1.1.5.255")), "AU|NSW|Sydney")])
        self.assertEqual(list(places.network_rows(lines("1.1.1.0,1.1.1.255,x,Name\n1.1.2.0,1.1.2.255\n"))), [])

    def test_text_that_would_break_a_key_is_made_harmless(self):
        text = '198.51.100.0,198.51.100.255,EU,BG,"Plo|vdiv\x07","  Saedinenie  ",42.1,24.7\n'
        result = built(cities=text, networks="198.51.100.0,198.51.100.255,8866,Vivacom\n")
        self.assertEqual(result.names, ["BG|Plo vdiv|Saedinenie"])

    def test_the_kind_of_a_network_comes_from_its_number_or_its_name(self):
        for number, name, kind in (
                (13150, "Anything", places.CATO), (138627, "Anything", places.CATO),
                (1, "Cato Networks, Inc.", places.CATO),
                (55256, "Netskope Inc", places.GATEWAY), (22616, "ZSCALER, INC.", places.GATEWAY),
                (14618, "Amazon.com, Inc.", places.HOSTING), (16509, "AMAZON-02", places.HOSTING),
                (16276, "OVH SAS", places.HOSTING), (60068, "Datacamp Limited", places.HOSTING),
                (8866, "Vivacom Bulgaria EAD", places.OPERATOR), (29244, "CETIN Bulgaria EAD", places.OPERATOR),
                (12716, "A1 Bulgaria EAD", places.OPERATOR),
                # "aws" inside a word is no cloud.
                (1, "Lawson Telecom", places.OPERATOR)):
            self.assertEqual(places.network_of(number, name), kind, name)


class BuildTests(unittest.TestCase):
    def test_neighbours_of_one_city_are_joined_and_rows_nobody_can_ask_for_are_left_out(self):
        text = ("198.51.100.0,198.51.100.255,EU,BG,Plovdiv,Saedinenie,42.1,24.7\n"
                "198.51.101.0,198.51.101.255,EU,BG,Plovdiv,Saedinenie,42.1,24.7\n"
                "198.51.102.0,198.51.102.127,EU,BG,Plovdiv,Saedinenie,42.1,24.7\n"
                "198.51.102.128,198.51.102.255,EU,BG,Sofia-grad,Sofia,42.7,23.3\n"
                "198.51.103.5,198.51.103.9,EU,BG,Varna,Varna,43.2,27.9\n")
        result = built(cities=text, networks="198.51.100.0,198.51.103.255,8866,Vivacom\n")
        # Of the third row only the /24's first half is the city's, and the only address asked for is in it. The
        # fourth and the fifth hold no first address of a /24.
        self.assertEqual(list(result.city_starts), [int(ip("198.51.100.0"))])
        self.assertEqual(list(result.city_ends), [int(ip("198.51.102.127"))])
        self.assertEqual(result.names, ["BG|Plovdiv|Saedinenie"])

    def test_two_networks_of_one_kind_next_to_each_other_are_one(self):
        result = built(networks="1.1.1.0,1.1.1.255,8866,Vivacom\n1.1.2.0,1.1.2.255,29244,CETIN\n"
                                "1.1.3.0,1.1.3.255,16509,AMAZON-02\n")
        self.assertEqual(list(result.network_starts), [int(ip("1.1.1.0")), int(ip("1.1.3.0"))])
        self.assertEqual(list(result.network_ends), [int(ip("1.1.2.255")), int(ip("1.1.3.255"))])
        self.assertEqual(list(result.network_kinds), [places.OPERATOR, places.HOSTING])

    def test_lists_out_of_order_or_far_too_short_are_not_built(self):
        with self.assertRaisesRegex(ValueError, "cities is out of order"):
            built(cities="8.8.8.0,8.8.8.255,NA,US,California,Mountain View,0,0\n"
                         "1.1.1.0,1.1.1.255,OC,AU,NSW,Sydney,0,0\n")
        with self.assertRaisesRegex(ValueError, "networks is out of order"):
            built(networks="1.1.1.0,1.1.2.255,1,One\n1.1.2.0,1.1.2.255,2,Two\n")
        # The usual minimums are those of the real lists, millions of rows.
        with self.assertRaisesRegex(ValueError, "city ranges, fewer than"):
            places.build(places.city_rows(lines(CITIES)), places.network_rows(lines(NETWORKS)))
        with self.assertRaisesRegex(ValueError, "network ranges, fewer than"):
            places.build(places.city_rows(lines(CITIES)), places.network_rows(lines(NETWORKS)), minimum=(1, 100))


class TableTests(Folder):
    def test_an_address_is_found_by_the_first_address_of_its_24_and_only_where_the_lists_know_it(self):
        table = self.table()
        self.assertEqual(table.place(ip("198.51.100.77")), places.Place("BG", "Plovdiv", "Saedinenie", "operator"))
        self.assertEqual(table.place(ip("198.51.100.0")), table.place(ip("198.51.100.255")))
        self.assertEqual(table.place(ip("203.0.113.9")).key, "US|Virginia|Ashburn|hosting")
        self.assertEqual(table.place(ip("192.0.2.200")).key, "DE|Bavaria|Munich, Old Town|cato")
        # Neither list has the first of these; the second is in the /26 that was left out; an IPv6 address is not
        # asked for at all.
        for unknown in ("8.8.4.4", "192.0.3.100", "100.64.1.1", "255.255.255.255", "0.0.0.1", "2001:db8::1"):
            self.assertIsNone(table.place(ip(unknown)), unknown)

    def test_a_network_without_a_city_and_a_city_without_a_network_are_both_said(self):
        table = self.table(cities="198.51.101.0,198.51.101.255,EU,BG,Sofia-grad,Sofia,42.7,23.3\n",
                           networks="10.20.30.0,10.20.30.255,64512,Some Operator\n")
        self.assertEqual(table.place(ip("10.20.30.5")), places.Place("ZZ", "", "", "operator"))
        self.assertEqual(table.place(ip("198.51.101.1")), places.Place("BG", "Sofia-grad", "Sofia", "unknown"))

    def test_the_names_of_places_come_back_whatever_they_are_made_of(self):
        table = self.table(cities='198.51.100.0,198.51.100.255,EU,BG,"Благоевград","Дунавци",42.1,24.7\n'
                                  '198.51.101.0,198.51.101.255,EU,CI,"Lagunes","Abidjan, Plateau",5.3,-4.0\n',
                           networks="198.51.100.0,198.51.101.255,8866,Vivacom\n")
        self.assertEqual(table.place(ip("198.51.100.1")).key, "BG|Благоевград|Дунавци|operator")
        self.assertEqual(table.place(ip("198.51.101.1")).key, "CI|Lagunes|Abidjan, Plateau|operator")

    def test_the_file_is_private_and_whole_and_leaves_nothing_behind(self):
        path = places.save(self.directory, built(), MADE)
        self.assertEqual(path, self.directory / places.TABLE)
        self.assertEqual(oct(path.stat().st_mode & 0o777), "0o640")
        self.assertEqual([item.name for item in self.directory.iterdir()], [places.TABLE])
        # Saved again, the file is replaced as a whole, and a table already read keeps what it read.
        table = places.load(path)
        self.addCleanup(table.close)
        places.save(self.directory, built(cities=CITIES.replace("Sydney", "Melbourne")), MADE)
        self.assertEqual(table.place(ip("1.1.1.1")).city, "Sydney")
        self.assertEqual([item.name for item in self.directory.iterdir()], [places.TABLE])

    def test_a_damaged_file_is_not_believed(self):
        good = places.save(self.directory, built(), MADE).read_bytes()
        damaged = self.directory / "damaged.bin"
        for name, content in (("cut short", good[:-3]), ("grown", good + b"\0"), ("empty", b""),
                              ("a bit flipped", good[:100] + bytes([good[100] ^ 1]) + good[101:]),
                              ("the header flipped", good[:60] + bytes([good[60] ^ 1]) + good[61:]),
                              ("not one", b"PULSEXXX" + good[8:])):
            damaged.write_bytes(content)
            with self.assertRaises(ValueError, msg=name):
                places.load(damaged)
        damaged.write_bytes(good)
        places.load(damaged).close()

    def test_a_table_without_a_range_of_either_kind_is_not_one(self):
        with self.assertRaisesRegex(ValueError, "empty"):
            places.load(places.save(self.directory, places.Built(), MADE))

    def test_a_closed_table_lets_go_of_its_file(self):
        table = places.load(places.save(self.directory, built(), MADE))
        self.assertEqual(table.made, "2026-12-28T12:00:00Z")
        self.assertEqual((len(table), table.networks), (5, 6))
        table.close()
        with self.assertRaises(ValueError):
            table.city_starts[0]


class CheckTests(Folder):
    def test_two_well_known_addresses_are_looked_up_to_check_the_table(self):
        places.save(self.directory, built(), MADE)
        out = io.StringIO()
        self.assertEqual(places.check(self.directory, out), 0)
        self.assertIn("places-v4.bin: made 2026-12-28T12:00:00Z, 5 city ranges, 6 network ranges", out.getvalue())
        self.assertIn("8.8.8.0: US|California|Mountain View|hosting", out.getvalue())
        self.assertIn("1.1.1.0: AU|New South Wales|Sydney|hosting", out.getvalue())

    def test_a_table_that_does_not_know_them_is_not_one_that_works(self):
        moved = CITIES.replace("8.8.8.0,8.8.8.255,NA,US", "9.9.9.0,9.9.9.255,NA,US")
        places.save(self.directory, built(cities=moved), MADE)
        with self.assertRaisesRegex(ValueError, "well-known"):
            places.check(self.directory, io.StringIO())

    def test_the_command_line_checks_and_reports_in_words(self):
        places.save(self.directory, built(), MADE)
        out = io.StringIO()
        with patch.object(sys, "argv", ["places", "check", str(self.directory)]), contextlib.redirect_stdout(out):
            self.assertEqual(places.main(), 0)
        self.assertIn("8.8.8.0: US|California", out.getvalue())
        # No table: the reason is named, with the exit status of a failure, and no traceback.
        empty = self.directory / "empty"
        empty.mkdir()
        err = io.StringIO()
        with patch.object(sys, "argv", ["places", "check", str(empty)]), contextlib.redirect_stderr(err), \
                self.assertRaises(SystemExit) as stopped:
            places.main()
        self.assertEqual(stopped.exception.code, 1)
        self.assertIn("check failed (FileNotFoundError", err.getvalue())


class UpdateTests(Folder):
    NOW = datetime(2026, 12, 2, 6, 0, tzinfo=timezone.utc)

    def setUp(self):
        super().setUp()
        for name in ("MIN_CITY_RANGES", "MIN_NETWORK_RANGES"):
            patcher = patch.object(places, name, 1)
            patcher.start()
            self.addCleanup(patcher.stop)

    @staticmethod
    def fetch(missing=(), seen=None):
        def get(url):
            if seen is not None:
                seen.append(url)
            if any(month in url for month in missing):
                raise urllib.error.HTTPError(url, 404, "Not Found", None, None)
            return lines(CITIES if "city" in url else NETWORKS)
        return get

    def test_the_newest_month_whose_two_lists_are_out_is_used(self):
        seen: list[str] = []
        counts = places.update(self.directory, self.fetch(missing=("2026-12",), seen=seen), self.NOW)
        self.assertEqual(counts, (5, 6))
        self.assertEqual(seen, [places.CITIES.format(month="2026-12"), places.CITIES.format(month="2026-11"),
                                places.NETWORKS.format(month="2026-11")])
        table = places.load(self.directory / places.TABLE)
        self.addCleanup(table.close)
        self.assertEqual(table.place(ip("8.8.8.1")).country, "US")
        self.assertEqual(table.made, "2026-12-02T06:00:00Z")

    def test_without_a_list_in_three_months_or_with_a_thin_one_the_table_from_before_stays(self):
        places.update(self.directory, self.fetch(), self.NOW)
        before = (self.directory / places.TABLE).read_bytes()
        with self.assertRaisesRegex(ValueError, "No lists for the last 3 months"):
            places.update(self.directory, self.fetch(missing=("2026-12", "2026-11", "2026-10")), self.NOW)
        with patch.object(places, "MIN_CITY_RANGES", 100), self.assertRaisesRegex(ValueError, "fewer than"):
            places.update(self.directory, self.fetch(), self.NOW)
        self.assertEqual((self.directory / places.TABLE).read_bytes(), before)
        self.assertEqual([item.name for item in self.directory.iterdir()], [places.TABLE])

    def test_another_answer_than_not_found_is_an_error_and_every_download_is_closed(self):
        closed = []

        class Download(list):
            def close(self):
                closed.append(True)

        def get(url):
            if "asn" in url:
                raise urllib.error.HTTPError(url, 500, "Server Error", None, None)
            return Download(lines(CITIES))

        with self.assertRaises(urllib.error.HTTPError):
            places.update(self.directory, get, self.NOW)
        self.assertEqual(closed, [True])
        self.assertEqual(list(self.directory.iterdir()), [])

    def test_the_small_list_of_networks_is_read_before_the_big_one_of_cities(self):
        # The download that is not read yet waits, and a server does not wait long for a client that reads nothing.
        order = []

        def cities():
            order.append("cities")
            yield from places.city_rows(lines(CITIES))

        def networks():
            order.append("networks")
            yield from places.network_rows(lines(NETWORKS))

        places.build(cities(), networks(), minimum=(1, 1))
        self.assertEqual(order, ["networks", "cities"])

    def test_a_download_that_breaks_is_told_in_one_line_and_the_table_from_before_stays(self):
        places.update(self.directory, self.fetch(), self.NOW)
        before = (self.directory / places.TABLE).read_bytes()
        for error in (EOFError("Compressed file ended before the end-of-stream marker was reached"),
                      zlib.error("Error -3 while decompressing data"), urllib.error.URLError("timed out"),
                      ValueError("1 city ranges, fewer than 1000000")):
            err = io.StringIO()
            with patch.object(sys, "argv", ["places", "update", str(self.directory)]), \
                    patch.object(places, "update", side_effect=error), contextlib.redirect_stderr(err), \
                    self.assertRaises(SystemExit) as stopped:
                places.main()
            self.assertEqual(stopped.exception.code, 1)
            self.assertEqual(err.getvalue().count("\n"), 1)
            self.assertIn(f"update failed ({type(error).__name__}", err.getvalue())
        self.assertEqual((self.directory / places.TABLE).read_bytes(), before)

    def test_an_update_that_works_says_how_much_it_made(self):
        err = io.StringIO()
        with patch.object(sys, "argv", ["places", "update", str(self.directory)]), \
                patch.object(places, "update", return_value=(3, 4)), contextlib.redirect_stderr(err):
            self.assertEqual(places.main(), 0)
        self.assertEqual(err.getvalue(), "3 city ranges, 4 network ranges\n")

    def test_the_months_run_back_over_a_new_year(self):
        self.assertEqual(list(places._months(datetime(2026, 1, 3, tzinfo=timezone.utc))),
                         ["2026-01", "2025-12", "2025-11"])


class DayTests(Folder):
    KEY = "BG|Plovdiv|Saedinenie|operator"
    UNKNOWN = "ZZ|||unknown"

    def day(self, text):
        folder = self.directory / "places"
        folder.mkdir(exist_ok=True)
        (folder / "2026-12-21.json").write_text(text)
        return places.read_day(self.directory, "2026-12-21")

    def test_a_day_is_written_and_read_back(self):
        places.write_day(self.directory, "2026-12-21", {"shop": {self.KEY: [2, 1], self.UNKNOWN: [0, 3]}})
        self.assertEqual(places.read_day(self.directory, "2026-12-21"),
                         {"shop": {self.KEY: [2, 1], self.UNKNOWN: [0, 3]}})
        # Closed to others, and no temporary file left.
        self.assertEqual((self.directory / "places").stat().st_mode & 0o007, 0)
        self.assertEqual((self.directory / "places" / "2026-12-21.json").stat().st_mode & 0o077, 0)
        self.assertEqual([item.name for item in (self.directory / "places").iterdir()], ["2026-12-21.json"])
        # Only the sites that are asked for, and no day that was never written.
        self.assertEqual(places.read_day(self.directory, "2026-12-21", lambda alias: alias == "vault"), {})
        self.assertEqual(places.read_day(self.directory, "2026-12-22"), {})

    def test_only_what_has_the_shape_of_a_day_is_read(self):
        for wrong in ('{"v":2,"date":"2026-12-21","sites":{"shop":{"%s":[1,1]}}}' % self.KEY,
                      '{"v":1,"date":"2026-12-20","sites":{"shop":{"%s":[1,1]}}}' % self.KEY,
                      "[]", "{", "", "null", '{"v":1,"date":"2026-12-21","sites":[]}',
                      '{"v":1,"date":"2026-12-21","sites":{"shop":[]}}'):
            self.assertEqual(self.day(wrong), {}, wrong)
        for wrong in ('"BG|a|b|nowhere":[1,1]', '"bg|a|b|cato":[1,1]', '"BG|a|b|cato":[1]', '"BG|a|b|cato":[1,1,1]',
                      '"BG|a|b|cato":[-1,1]', '"BG|a|b|cato":[1.5,1]', '"BG|a|b|cato":[true,1]',
                      '"BG|a|b|cato":[10000001,1]', '"BG|a|b|cato":"11"', '"BG|a|b\\u0007|cato":[1,1]',
                      '"BG|%s|b|cato":[1,1]' % ("x" * 65)):
            self.assertEqual(self.day('{"v":1,"date":"2026-12-21","sites":{"shop":{%s}}}' % wrong), {"shop": {}}, wrong)
        # What is right stays next to what is not.
        mixed = '{"v":1,"date":"2026-12-21","sites":{"shop":{"%s":[1,2],"x":[1,1]},"vault":3}}' % self.KEY
        self.assertEqual(self.day(mixed), {"shop": {self.KEY: [1, 2]}})

    def test_a_day_that_cannot_be_written_does_not_stop_the_count(self):
        (self.directory / "places").write_text("a file where the folder should be")
        places.write_day(self.directory, "2026-12-21", {"shop": {self.KEY: [1, 0]}})
        self.assertEqual(places.read_day(self.directory, "2026-12-21"), {})
        missing = self.directory / "nowhere" / "state"
        places.write_day(missing, "2026-12-21", {"shop": {self.KEY: [1, 0]}})
        self.assertFalse(missing.exists())

    def test_days_older_than_the_retention_go_and_nothing_else(self):
        today = date(2026, 12, 26)
        old, edge = today - timedelta(days=places.KEEP_DAYS + 1), today - timedelta(days=places.KEEP_DAYS)
        for day in (old, edge, today):
            places.write_day(self.directory, day.isoformat(), {"shop": {self.KEY: [1, 0]}})
        (self.directory / "places" / "notes.txt").write_text("not a day")
        places.prune(self.directory, today.isoformat())
        self.assertEqual(sorted(item.name for item in (self.directory / "places").iterdir()),
                         sorted([f"{edge}.json", f"{today}.json", "notes.txt"]))
        places.prune(self.directory / "nowhere", today.isoformat())


class ReportTests(Folder):
    TODAY = date(2026, 12, 28)

    def written(self):
        places.write_day(self.directory, "2026-12-27", {"shop": {"BG|Plovdiv|Saedinenie|operator": [3, 0],
                                                                  "US|Virginia|Ashburn|hosting": [1, 4]}})
        places.write_day(self.directory, "2026-12-28", {"shop": {"BG|Plovdiv|Saedinenie|operator": [2, 0],
                                                                  "IN|Delhi|New Delhi|cato": [1, 0]},
                                                         "vault": {"ZZ|||unknown": [0, 1]}})
        places.write_day(self.directory, "2026-12-01", {"shop": {"FR|Paris|Paris|operator": [9, 9]}})

    def report(self, days=7, site=None, top=5):
        out = io.StringIO()
        self.assertEqual(places.report(self.directory, days, site, top, out, self.TODAY), 0)
        return out.getvalue()

    def test_the_days_are_added_up_by_network_country_and_city_and_a_cato_visit_is_called_out(self):
        self.written()
        text = self.report()
        self.assertIn("2026-12-22 .. 2026-12-28 (UTC). IP Geolocation by DB-IP", text)
        self.assertIn("shop: 11 visits on 2 days, 7 by browsers, 4 by programs", text)
        self.assertIn("operator 5 (5 browsers, 0 programs)", text)
        self.assertIn("hosting 5 (1 browsers, 4 programs)", text)
        self.assertIn("BG 5 (5 browsers, 0 programs)", text)
        self.assertIn("BG Saedinenie (Plovdiv) 5 (5 browsers, 0 programs)", text)
        self.assertIn("!! 1 visits came from addresses of Cato Networks that the geoblock does not list", text)
        self.assertIn("vault: 1 visits on 1 days, 0 by browsers, 1 by programs", text)
        self.assertIn("ZZ (no city) 1 (0 browsers, 1 programs)", text)
        # A day outside the days asked for is not in it.
        self.assertNotIn("Paris", text)
        self.assertIn("Paris", self.report(days=30))

    def test_one_site_and_the_longest_lists_can_be_asked_for(self):
        self.written()
        only = self.report(site="vault")
        self.assertIn("vault: 1 visits", only)
        self.assertNotIn("shop", only)
        short = self.report(top=1)
        self.assertIn("BG Saedinenie (Plovdiv) 5", short)
        self.assertNotIn("Ashburn", short)
        self.assertIn("Ashburn", self.report(top=3))

    def test_a_report_says_when_nothing_was_counted_and_says_nothing_of_cato_when_there_is_nothing(self):
        self.assertIn("Nothing has been counted for these days.", self.report())
        places.write_day(self.directory, "2026-12-28", {"shop": {"BG|Plovdiv|Saedinenie|operator": [2, 0]}})
        text = self.report()
        self.assertIn("shop: 2 visits on 1 days", text)
        self.assertNotIn("Cato", text)
        self.assertNotIn("!!", text)

    def test_the_command_line_reports_the_days_it_is_asked_for(self):
        today = datetime.now(timezone.utc).date()
        places.write_day(self.directory, today.isoformat(), {"shop": {"BG|Plovdiv|Saedinenie|operator": [2, 1]}})
        out = io.StringIO()
        with patch.object(sys, "argv", ["places", "report", str(self.directory), "--days", "3", "--top", "2",
                                        "--site", "shop"]), contextlib.redirect_stdout(out):
            self.assertEqual(places.main(), 0)
        self.assertIn("shop: 3 visits on 1 days, 2 by browsers, 1 by programs", out.getvalue())


if __name__ == "__main__":
    unittest.main()
