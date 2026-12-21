import json
import shutil
import ssl
import stat
import subprocess
import tempfile
import threading
import time
import unittest
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest.mock import patch

from pulse_agent import sites_probe
from pulse_agent.collectors import sites
from pulse_agent.sites_probe import Site, ask

NAME = "shop.example.test"


class Page(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        self.server.asked.append((self.headers["Host"], self.path, self.headers["User-Agent"]))
        if self.path == "/slow":
            time.sleep(1)
        if self.path in ("/drip-head", "/drip-page"):
            # Never a pause as long as the time limit, and never an end.
            self.close_connection = True
            self.wfile.write(b"HTTP/1.1 200 OK\r\n" + (b"" if self.path == "/drip-head" else b"Content-Length: 900\r\n\r\n"))
            for _ in range(30):
                self.wfile.write(b"X-Slow: 1\r\n" if self.path == "/drip-head" else b"x")
                time.sleep(0.05)
            return
        body = b"x" * 100_000
        if self.path == "/chunked":
            self.send_response(200)
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            self.wfile.write(b"5\r\nhello\r\n0\r\n\r\n")
            return
        self.send_response({"/moved": 302, "/gone": 404}.get(self.path, 200))
        self.send_header("Content-Length", str(0 if self.path == "/moved" else len(body)))
        self.end_headers()
        if self.path == "/cut":
            self.wfile.write(body[:10])
            self.close_connection = True
        elif self.path != "/moved":
            self.wfile.write(body)

    def log_message(self, *args):
        pass


def serve(test, context=None):
    server = ThreadingHTTPServer(("127.0.0.1", 0), Page)
    server.daemon_threads, server.asked, server.handle_error = True, [], lambda *args: None
    if context:
        server.socket = context.wrap_socket(server.socket, server_side=True)
    threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.01}, daemon=True).start()
    test.addCleanup(server.server_close)
    test.addCleanup(server.shutdown)
    return server


def target(server, tls=False, **more):
    return {"address": "127.0.0.1", "port": server.server_address[1], "tls": tls, **more}


def site(server, path="/", status=200, **more):
    return {"host": NAME, "path": path, "status": status, "edge": target(server), **more}


@unittest.skipUnless(shutil.which("openssl"), "openssl makes the certificates")
class CertificateTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        directory = tempfile.TemporaryDirectory()
        cls.addClassCleanup(directory.cleanup)
        cls.root = Path(directory.name)

        def openssl(*args):
            subprocess.run(["openssl", *args], cwd=cls.root, check=True, capture_output=True, timeout=30)

        openssl("req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes",
                "-keyout", "ca.key", "-out", "ca.crt", "-days", "30", "-subj", "/CN=test authority",
                "-addext", "keyUsage=critical,keyCertSign,cRLSign")
        (cls.root / "leaf.ext").write_text(
            f"subjectAltName=DNS:{NAME}\nauthorityKeyIdentifier=keyid\nkeyUsage=digitalSignature\n")
        openssl("req", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes",
                "-keyout", "leaf.key", "-out", "leaf.csr", "-subj", f"/CN={NAME}")
        openssl("x509", "-req", "-in", "leaf.csr", "-CA", "ca.crt", "-CAkey", "ca.key", "-CAcreateserial",
                "-out", "leaf.crt", "-days", "10", "-extfile", "leaf.ext")

    def setUp(self):
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(self.root / "leaf.crt", self.root / "leaf.key")
        self.server = serve(self, context)

    def checked(self, host=NAME, authority="ca.crt"):
        data = {"host": host, "path": "/", "status": 200, "edge": target(self.server),
                "direct": target(self.server, tls=True, ownAuthority=True)}
        wanted = Site(data, self.root / authority if authority else None)
        return ask(wanted, wanted.direct)

    def test_a_certificate_is_checked_in_full_and_its_end_is_read(self):
        result, expires = self.checked()
        self.assertEqual(result["result"], "ok")
        self.assertGreater(result["tlsMs"], 0)
        end = datetime.strptime(expires, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
        self.assertAlmostEqual((end - datetime.now(timezone.utc)).total_seconds(), 10 * 86400, delta=600)

    def test_a_certificate_for_another_name_or_from_an_unknown_authority_is_a_failure(self):
        for reading in (self.checked(host="other.example.test"), self.checked(authority=None)):
            self.assertEqual(reading, ({"result": "certificate"}, None))
        self.assertEqual(self.server.asked, [])


class AskTests(unittest.TestCase):
    def ask(self, server, path="/", status=200, seconds=5):
        wanted = Site(site(server, path, status), None)
        return ask(wanted, wanted.edge, seconds)[0]

    def test_a_page_is_read_to_its_end_by_the_sites_own_name(self):
        server = serve(self)
        for path, status in (("/", 200), ("/chunked", 200), ("/moved", 302), ("/gone", 404)):
            with self.subTest(path):
                result = self.ask(server, path, status)
                self.assertEqual(set(result), {"result", *sites.PARTS})
                self.assertEqual(result["result"], "ok")
                self.assertTrue(all(0 <= result[part] < 1000 for part in sites.PARTS))
        self.assertEqual(server.asked[0], (NAME, "/", "HomeLab-Pulse-check/1"))

    def test_every_way_to_fail_has_its_word(self):
        server = serve(self)
        self.assertEqual(self.ask(server, "/gone"), {"result": "status"})
        self.assertEqual(self.ask(server, "/cut"), {"result": "broken"})
        self.assertEqual(self.ask(server, "/slow", seconds=0.2), {"result": "timeout"})
        server.shutdown()
        server.server_close()
        self.assertEqual(self.ask(server), {"result": "unreachable"})

    def test_an_answer_that_drips_in_is_not_waited_for_longer_than_one_that_does_not_come(self):
        server = serve(self)
        for path in ("/drip-head", "/drip-page"):
            with self.subTest(path):
                started = time.monotonic()
                self.assertEqual(self.ask(server, path, seconds=0.3), {"result": "timeout"})
                self.assertLess(time.monotonic() - started, 0.6)

    def test_only_written_down_addresses_names_and_paths_are_asked(self):
        server = serve(self)
        good = site(server)
        for bad in ({"host": "a b"}, {"host": "x\r\ny"}, {"path": "relative"}, {"path": "/a\r\nb"}, {"path": "/?q"},
                    {"status": "200"}, {"edge": {**good["edge"], "address": "example.test"}},
                    {"edge": {**good["edge"], "port": 0}}, {"edge": {**good["edge"], "tls": 1}}):
            with self.subTest(bad), self.assertRaises(ValueError):
                Site({**good, **bad}, None)


class RefreshTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.path = self.root / "sites.json"
        for name, value in (("STAGGER_SECONDS", 0), ("_look_up", lambda host, found: found.update(lookupMs=1.5))):
            patcher = patch.object(sites_probe, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def read(self):
        return sites.collect(str(self.path))

    def test_the_reader_takes_what_the_producer_writes(self):
        server = serve(self)
        closed = serve(self)
        closed.shutdown()
        closed.server_close()
        sites_probe.refresh({"sites": {
            "shop": site(server, direct=target(server)), "gate": site(closed, direct=target(server)),
        }}, self.root)

        self.assertEqual(stat.S_IMODE(self.path.stat().st_mode), 0o640)
        reading = self.read()
        self.assertEqual(reading, json.loads(self.path.read_text()))
        check = reading["sites"]["shop"]["checks"][0]
        self.assertEqual(check["edge"]["lookupMs"], 1.5)
        self.assertEqual(check["direct"]["result"], "ok")
        # The page breaks before the app does: the edge's address is where nobody answers.
        gate = reading["sites"]["gate"]["checks"][0]
        self.assertEqual((gate["edge"], gate["direct"]["result"]), ({"result": "unreachable", "lookupMs": 1.5}, "ok"))
        self.assertNotIn(NAME, self.path.read_text())
        self.assertNotIn("127.0.0.1", self.path.read_text())

    def test_a_reading_overlaps_with_the_ones_before_it(self):
        server = serve(self)
        settings = {"sites": {"shop": site(server)}}
        now = datetime.now(timezone.utc)

        def stamp(seconds):
            return (now - timedelta(seconds=seconds)).strftime("%Y-%m-%dT%H:%M:%SZ")

        old = [{"at": stamp(age), "edge": {"result": "timeout"}} for age in (300, 60, 45, 30)]
        self.path.write_text(json.dumps({"status": "available", "observedAt": stamp(30), "sites": {
            "shop": {"checks": old, "certificateExpiresAt": "2027-01-01T00:00:00Z"},
            "gone": {"checks": old[-1:]},
        }}))
        sites_probe.refresh(settings, self.root)
        reading = self.read()["sites"]
        self.assertEqual(list(reading), ["shop"])
        self.assertEqual([check["edge"]["result"] for check in reading["shop"]["checks"]], ["timeout"] * 3 + ["ok"])
        self.assertEqual(reading["shop"]["certificateExpiresAt"], "2027-01-01T00:00:00Z")
        sites_probe.refresh(settings, self.root)
        self.assertEqual(len(self.read()["sites"]["shop"]["checks"]), sites.MAX_CHECKS)

    def test_a_site_that_hangs_holds_up_nobody_and_a_damaged_file_costs_only_the_past(self):
        server = serve(self)
        self.path.write_text('{"sites": [')
        with patch.object(sites_probe, "RUN_SECONDS", 0.4):
            sites_probe.refresh({"sites": {"slow": site(server, "/slow"), "shop": site(server)}}, self.root)
        self.assertEqual(list(self.read()["sites"]), ["shop"])

    def test_main_fails_without_a_name_or_an_address_in_its_message(self):
        settings = self.root / "settings.json"
        settings.write_text(json.dumps({"sites": {"shop": {"host": "bad name", "path": "/", "status": 200}}}))
        done = subprocess.run(
            ["python3", "-m", "pulse_agent.sites_probe", str(settings), str(self.root)],
            capture_output=True, text=True, timeout=30, cwd=Path(sites_probe.__file__).parents[1])
        self.assertEqual((done.returncode, done.stderr), (1, "The sites could not be checked (ValueError)\n"))


if __name__ == "__main__":
    unittest.main()
