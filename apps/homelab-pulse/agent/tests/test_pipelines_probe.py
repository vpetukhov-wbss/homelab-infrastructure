import contextlib
import io
import json
import tempfile
import threading
import unittest
from datetime import datetime, timedelta, timezone
from http.client import IncompleteRead
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from unittest.mock import patch

from pulse_agent import pipelines_probe
from pulse_agent.pipelines_probe import Source, load_sources, refresh

NOW = datetime(2026, 12, 9, 14, 30, 0, tzinfo=timezone.utc)
PULSE = ".github/workflows/pulse.yml"
BUILD = ".github/workflows/build.yml"
VALIDATE = ".github/workflows/validate-setup.yml"
SOURCE = Source("p-pulse", "owner/repo", "main", {PULSE: "pulse"})


def stamp(minutes_ago: float, now: datetime = NOW) -> str:
    return (now - timedelta(minutes=minutes_ago)).strftime("%Y-%m-%dT%H:%M:%SZ")


def run(number, path=PULSE, status="completed", conclusion="success", started=60, took=3, sha=None, now=NOW, **more):
    """A run as GitHub lists it (a few of its 14 KB), `started` minutes before `now`."""
    return {
        "id": number, "path": path, "head_sha": sha or f"{number:07x}".ljust(40, "0"), "status": status, "conclusion": conclusion,
        "created_at": stamp(started + 1, now), "run_started_at": stamp(started, now),
        "updated_at": stamp(started - took, now) if status == "completed" else stamp(started - 1, now),
        "event": "push", "head_branch": "main", "repository": {"huge": "x" * 100}, **more,
    }


def job(name, status="completed", conclusion="success", started=5, steps=(), now=NOW):
    return {"name": name, "status": status, "conclusion": conclusion, "started_at": stamp(started, now),
            "steps": [{"name": step, "status": state, "conclusion": None, "number": i} for i, (step, state) in enumerate(steps, 1)]}


class FakeGitHub:
    """What the producer asks and gets: the run list (with an ETag) and the jobs of a run."""

    def __init__(self, runs, jobs=None):
        self.runs, self.jobs, self.version, self.asked, self.failure = runs, jobs or {}, 1, [], None

    def __call__(self, url, etag, timeout):
        self.asked.append((url, etag))
        if self.failure:
            raise self.failure
        if "/jobs" in url:
            run_id = int(url.split("/runs/")[1].split("/")[0])
            return (200, None, {"jobs": self.jobs[run_id]}) if run_id in self.jobs else (404, None, None)
        current = f'"v{self.version}"'
        if etag == current:
            return 304, etag, None
        return 200, current, {"total_count": len(self.runs), "workflow_runs": self.runs}


class DeployerSettingsTests(unittest.TestCase):
    def sources(self, **apps):
        with tempfile.TemporaryDirectory() as temp:
            for app, text in apps.items():
                (Path(temp) / f"{app}.conf").write_text(text)
            return load_sources({"pipelines": {f"p-{app}": app for app in apps}}, Path(temp))

    def test_the_repository_branch_and_workflows_are_the_deployers(self):
        pulse = (
            "# Managed by Ansible\nREPO_URL='https://github.com/owner/repo.git'\nBRANCH=main\nDIR=/srv/deploy/homelab\n"
            f"GITHUB_REPO=owner/repo\nWORKFLOWS={PULSE}\nPATHS='apps/a apps/b'\nRUN_AS=vpetukhov\n"
            "DEPLOY='cd ansible && $HOME/venv/bin/ansible-playbook playbooks/pulse-server.yml'\nROLLBACK=''\n"
        )
        company = (
            f"BRANCH=main\nGITHUB_REPO=org/site\nWORKFLOWS='{BUILD}|{VALIDATE}'\n"
            "DEPLOY='cd deploy && scripts/deploy.sh'\nROLLBACK='cd deploy && scripts/rollback.sh \"${PREVIOUS:0:12}\"'\n"
        )
        self.assertEqual(
            self.sources(pulse=pulse, company=company),
            [Source("p-pulse", "owner/repo", "main", {PULSE: "pulse"}),
             Source("p-company", "org/site", "main", {BUILD: "build", VALIDATE: "validate-setup"})],
        )

    def test_anything_that_is_not_a_plain_repository_branch_and_workflow_is_refused(self):
        good = f"BRANCH=main\nGITHUB_REPO=owner/repo\nWORKFLOWS={PULSE}\n"
        for what, text in {
            "a url in the repository": good.replace("owner/repo", "https://evil.example/x"),
            "a query in the branch": good.replace("BRANCH=main", "BRANCH='main&per_page=1'"),
            "a workflow outside .github": good.replace(PULSE, "../../etc/passwd.yml"),
            "no workflows": good.replace(f"WORKFLOWS={PULSE}\n", ""),
            "the same workflow name twice": good.replace(PULSE, ".github/workflows/a.yml|.github/workflows/A.yml"),
            "no repository": "BRANCH=main\nWORKFLOWS=.github/workflows/a.yml\n",
        }.items():
            with self.subTest(what), self.assertRaises(ValueError):
                self.sources(app=text)
        for settings in ({}, {"pipelines": []}, {"pipelines": {"P-Bad": "app"}}, {"pipelines": {"p-app": "../app"}}):
            with self.subTest(settings), self.assertRaises(ValueError):
                load_sources(settings, Path("/nonexistent"))


class RefreshTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.out = Path(directory.name)
        quiet = patch("sys.stderr", io.StringIO())  # a failed look says why; most tests need not hear it
        quiet.start()
        self.addCleanup(quiet.stop)

    def snapshot(self, source=SOURCE):
        return json.loads((self.out / f"{source.alias}.json").read_text())

    def test_a_week_of_runs_becomes_counts_times_the_newest_and_what_is_going(self):
        github = FakeGitHub(
            [
                run(1, started=30, took=4),                                    # newest finished
                run(2, started=90, took=2, conclusion="failure"),
                run(3, started=200, took=3),
                run(4, started=300, took=9, conclusion="timed_out"),
                run(5, started=400, took=1, conclusion="cancelled"),
                run(6, started=500, conclusion="skipped"),                      # ran nothing: no result
                run(7, path=".github/workflows/other.yml", started=40),         # not this pipeline's
                run(8, started=60 * 24 * 8),                                    # older than the window
                run(9, started=2, status="in_progress", conclusion=None),
                run(10, started=1, status="queued", conclusion=None),
                run(11, started=45, status="completed", conclusion="success", took=-5),  # an impossible time
            ],
            {9: [
                job("receiver", status="in_progress", conclusion=None, steps=[("Set up", "completed"), ("Test", "in_progress"), ("Post", "queued")]),
                job("dashboard", conclusion="success", steps=[("Set up", "completed"), ("Build", "completed")]),
                job("agent (3.10)\x1b[31m", status="queued", conclusion=None),
            ], 10: []},
        )
        refresh([SOURCE], github, self.out, NOW)
        snapshot = self.snapshot()
        self.assertEqual({key: snapshot[key] for key in ("status", "observedAt", "windowDays", "runs", "succeeded", "failed", "cancelled", "medianSeconds", "slowestSeconds")}, {
            "status": "available", "observedAt": "2026-12-09T14:30:00Z", "windowDays": 7,
            "runs": 5, "succeeded": 2, "failed": 2, "cancelled": 1, "medianSeconds": round(3.5 * 60), "slowestSeconds": 4 * 60,
        })
        self.assertEqual([(item["commit"], item["result"], item["seconds"]) for item in snapshot["recent"]], [
            (f"{n:07x}", result, seconds) for n, result, seconds in
            ((1, "success", 240), (2, "failure", 120), (3, "success", 180), (4, "failure", 540), (5, "cancelled", 60))
        ])
        self.assertEqual(snapshot["recent"][0], {
            "workflows": ["pulse"], "commit": "0000001", "result": "success", "startedAt": "2026-12-09T14:00:00Z", "seconds": 240})
        self.assertEqual(snapshot["active"], [
            {"workflows": ["pulse"], "commit": "0000009", "state": "running", "startedAt": "2026-12-09T14:28:00Z", "jobs": [
                {"name": "receiver", "state": "running", "startedAt": "2026-12-09T14:25:00Z", "stepsTotal": 3, "stepsDone": 1, "step": "Test"},
                {"name": "dashboard", "state": "success", "startedAt": "2026-12-09T14:25:00Z", "stepsTotal": 2, "stepsDone": 2},
                {"name": "agent (3.10)[31m", "state": "queued", "startedAt": "2026-12-09T14:25:00Z"},
            ]},
            {"workflows": ["pulse"], "commit": "000000a", "state": "queued", "startedAt": "2026-12-09T14:29:00Z", "jobs": []},
        ])
        # Nothing of GitHub's own objects leaves: the snapshot is small and its names are ours.
        self.assertLess(len(json.dumps(snapshot)), 4000)
        self.assertNotIn("huge", json.dumps(snapshot))

    def test_at_most_eight_runs_and_two_going_and_none_without_results(self):
        github = FakeGitHub([run(n, started=10 * n) for n in range(1, 13)]
                            + [run(100 + n, status="in_progress", conclusion=None, started=n) for n in range(1, 5)])
        refresh([SOURCE], github, self.out, NOW)
        snapshot = self.snapshot()
        self.assertEqual((snapshot["runs"], len(snapshot["recent"]), len(snapshot["active"])), (12, 8, 2))
        self.assertEqual([item["commit"] for item in snapshot["active"]], [f"{104:07x}", f"{103:07x}"])  # the oldest first
        empty = FakeGitHub([])
        empty.version = 2   # another answer than the cached one
        refresh([SOURCE], empty, self.out, NOW)
        self.assertEqual(self.snapshot(), {
            "status": "available", "observedAt": "2026-12-09T14:30:00Z", "windowDays": 7, "runs": 0, "succeeded": 0,
            "failed": 0, "cancelled": 0, "recent": [], "active": [],
        })

    def test_the_runs_of_one_commit_are_one_push_with_the_worst_result_and_the_longest_time(self):
        source = Source("p-site", "org/site", "main", {BUILD: "build", VALIDATE: "validate-setup"})
        sha = lambda n: f"{n:x}".rjust(7, "0").ljust(40, "0")
        github = FakeGitHub([
            run(1, path=BUILD, started=20, took=12, sha=sha(1)), run(2, path=VALIDATE, started=20, took=1, sha=sha(1)),
            run(3, path=BUILD, started=100, took=11, sha=sha(2)), run(4, path=VALIDATE, started=100, took=1, sha=sha(2),
                                                                      conclusion="failure"),
            run(5, path=BUILD, started=200, took=9, sha=sha(3), conclusion="cancelled"),
            run(6, path=VALIDATE, started=200, took=1, sha=sha(3)),
            run(7, path=BUILD, started=300, took=10, sha=sha(4)),
            run(8, path=VALIDATE, started=300, took=1, sha=sha(4), conclusion="skipped"),   # ran nothing: it does not count
            run(9, path=BUILD, started=400, conclusion="skipped", sha=sha(5)),              # nothing ran at all: no push
        ])
        refresh([source], github, self.out, NOW)
        snapshot = self.snapshot(source)
        self.assertEqual((snapshot["runs"], snapshot["succeeded"], snapshot["failed"], snapshot["cancelled"]), (4, 2, 1, 1))
        self.assertEqual([(item["commit"], item["workflows"], item["result"], item["seconds"]) for item in snapshot["recent"]], [
            ("0000001", ["build", "validate-setup"], "success", 720),
            ("0000002", ["build", "validate-setup"], "failure", 660),
            ("0000003", ["build", "validate-setup"], "cancelled", 540),
            ("0000004", ["build"], "success", 600),
        ])
        self.assertEqual((snapshot["medianSeconds"], snapshot["slowestSeconds"]), (660, 720))   # of the two that passed

    def test_a_workflow_run_again_hours_later_does_not_stretch_the_push(self):
        source = Source("p-site", "org/site", "main", {BUILD: "build", VALIDATE: "validate-setup"})
        sha = "a" * 40
        github = FakeGitHub([run(1, path=BUILD, started=300, took=12, sha=sha),
                             run(2, path=VALIDATE, started=100, took=1, sha=sha)])   # a re-run, three hours on
        refresh([source], github, self.out, NOW)
        push = self.snapshot(source)["recent"][0]
        self.assertEqual((push["seconds"], push["startedAt"]), (720, "2026-12-09T09:30:00Z"))

    def test_a_push_is_going_while_any_of_its_workflows_is_and_shows_the_jobs_of_those(self):
        source = Source("p-site", "org/site", "main", {BUILD: "build", VALIDATE: "validate-setup"})
        sha = "b" * 40
        github = FakeGitHub(
            [run(1, path=BUILD, status="in_progress", conclusion=None, started=5, sha=sha),
             run(2, path=VALIDATE, started=5, took=1, sha=sha),                       # finished already
             run(3, path=BUILD, status="queued", conclusion=None, started=1, sha="c" * 40)],
            {1: [job("backend", status="in_progress", conclusion=None), job("frontend", status="queued", conclusion=None)],
             3: []},
        )
        refresh([source], github, self.out, NOW)
        snapshot = self.snapshot(source)
        self.assertEqual((snapshot["runs"], snapshot["recent"]), (0, []))          # neither is a finished push
        first, second = snapshot["active"]
        self.assertEqual((first["workflows"], first["commit"], first["state"], first["startedAt"]),
                         (["build", "validate-setup"], "bbbbbbb", "running", "2026-12-09T14:25:00Z"))
        self.assertEqual([item["name"] for item in first["jobs"]], ["backend", "frontend"])
        self.assertEqual((second["workflows"], second["state"], second["jobs"]), (["build"], "queued", []))
        asked = [url.split("/runs/")[1] for url, _ in github.asked if "/jobs" in url]
        self.assertEqual(asked, ["1/jobs?per_page=100", "3/jobs?per_page=100"])      # the finished run's jobs are not asked

    def test_a_push_whose_jobs_are_only_partly_known_shows_none_of_them(self):
        source = Source("p-site", "org/site", "main", {BUILD: "build", VALIDATE: "validate-setup"})
        sha = "d" * 40
        github = FakeGitHub(
            [run(1, path=BUILD, status="in_progress", conclusion=None, started=5, sha=sha),
             run(2, path=VALIDATE, status="in_progress", conclusion=None, started=5, sha=sha)],
            {1: [job("backend", status="in_progress", conclusion=None)]},             # run 2's jobs answer 404
        )
        refresh([source], github, self.out, NOW)
        active = self.snapshot(source)["active"]
        self.assertEqual(len(active), 1)
        self.assertNotIn("jobs", active[0])

    def test_the_list_is_asked_for_the_branch_and_pushes_and_again_only_when_it_changed(self):
        github = FakeGitHub([run(1)])
        refresh([SOURCE], github, self.out, NOW)
        url, etag = github.asked[0]
        self.assertIn("/repos/owner/repo/actions/runs?branch=main&event=push&per_page=100&created=%3E%3D2026-12-02", url)
        self.assertIsNone(etag)
        first = self.snapshot()
        refresh([SOURCE], github, self.out, NOW + timedelta(seconds=15))
        self.assertEqual(github.asked[1], (url, '"v1"'))     # conditional: a 304 costs nothing
        second = self.snapshot()
        self.assertEqual({**second, "observedAt": first["observedAt"]}, first)
        self.assertEqual(second["observedAt"], "2026-12-09T14:30:15Z")
        github.runs, github.version = [run(1), run(2, status="in_progress", conclusion=None, started=1)], 2
        refresh([SOURCE], github, self.out, NOW + timedelta(seconds=30))
        self.assertEqual(github.asked[2][1], '"v1"')
        self.assertEqual(len(self.snapshot()["active"]), 1)

    def test_a_cache_for_another_question_is_not_used(self):
        github = FakeGitHub([run(1)])
        refresh([SOURCE], github, self.out, NOW)
        refresh([SOURCE], github, self.out, NOW + timedelta(days=1))  # another created= date
        self.assertIsNone(github.asked[1][1])
        (self.out / ".cache-p-pulse.json").write_text("not json")
        refresh([SOURCE], github, self.out, NOW + timedelta(days=1, seconds=15))
        self.assertIsNone(github.asked[2][1])

    def test_a_failed_look_keeps_a_young_good_snapshot_and_replaces_an_old_one(self):
        github = FakeGitHub([run(1)])
        refresh([SOURCE], github, self.out, NOW)
        good = self.snapshot()
        github.failure = OSError("no route to GitHub")
        refresh([SOURCE], github, self.out, NOW + timedelta(seconds=30))
        self.assertEqual(self.snapshot(), good)
        refresh([SOURCE], github, self.out, NOW + timedelta(seconds=75))
        self.assertEqual(self.snapshot(), {"observedAt": "2026-12-09T14:31:15Z", "status": "unavailable"})
        refresh([SOURCE], FakeGitHub([run(1)]), self.out, NOW + timedelta(seconds=90))
        self.assertEqual(self.snapshot()["status"], "available")

    def test_what_gitHub_answers_that_is_not_a_run_list_is_unavailable(self):
        for answer in ((403, None, None), (500, None, None), (200, "x", ["not", "a", "dict"]), (200, "x", {"workflow_runs": "no"}),
                       (304, "x", None)):
            with self.subTest(answer):
                refresh([SOURCE], lambda url, etag, timeout, answer=answer: answer, self.out, NOW)
                self.assertEqual(self.snapshot(), {"observedAt": "2026-12-09T14:30:00Z", "status": "unavailable"})

    def test_a_failed_look_says_why_in_the_journal_and_a_good_one_says_nothing(self):
        errors = io.StringIO()
        with contextlib.redirect_stderr(errors):
            refresh([SOURCE], FakeGitHub([run(1)]), self.out, NOW)
        self.assertEqual(errors.getvalue(), "")
        for answer, said in (((403, None, None), "p-pulse: ValueError: GitHub answered 403\n"),
                             ((200, "x", ["no"]), "p-pulse: ValueError: GitHub answered 200\n")):
            with self.subTest(answer), contextlib.redirect_stderr(io.StringIO()) as errors:
                refresh([SOURCE], lambda url, etag, timeout, answer=answer: answer, self.out, NOW + timedelta(minutes=5))
            self.assertEqual(errors.getvalue(), said)
        broken = FakeGitHub([run(1)])
        broken.failure = OSError("no route\x1b[31m to\nGitHub " + "x" * 100)
        with contextlib.redirect_stderr(io.StringIO()) as errors:
            refresh([SOURCE], broken, self.out, NOW + timedelta(minutes=5))
        line = errors.getvalue()
        self.assertEqual(line.count("\n"), 1)
        self.assertTrue(line.isascii() and line.startswith("p-pulse: OSError: no route[31m toGitHub "))
        self.assertLessEqual(len(line), 100)

    def test_a_run_whose_jobs_cannot_be_read_is_still_shown(self):
        github = FakeGitHub([run(9, status="in_progress", conclusion=None, started=2)])
        refresh([SOURCE], github, self.out, NOW)
        self.assertEqual(self.snapshot()["active"], [
            {"workflows": ["pulse"], "commit": "0000009", "state": "running", "startedAt": "2026-12-09T14:28:00Z"}])

    def test_more_jobs_than_are_shown_show_none_of_them(self):
        many = [job(f"job-{i}", status="in_progress" if i == 0 else "completed", conclusion=None if i == 0 else "success")
                for i in range(13)]
        github = FakeGitHub([run(9, status="in_progress", conclusion=None, started=2)], {9: many})
        refresh([SOURCE], github, self.out, NOW)
        self.assertNotIn("jobs", self.snapshot()["active"][0])    # "12 of 12 finished" would be false
        github.jobs[9] = many[:12]
        refresh([SOURCE], github, self.out, NOW + timedelta(seconds=15))
        self.assertEqual(len(self.snapshot()["active"][0]["jobs"]), 12)

    def test_a_chunked_answer_cut_short_costs_one_look_of_one_pipeline_only(self):
        other = Source("p-other", "owner/other", "main", {PULSE: "pulse"})

        def fetch(url, etag, timeout):
            if "owner/other" in url:
                raise IncompleteRead(b"partial")      # http.client's, not an OSError
            return 200, '"x"', {"workflow_runs": [run(1)]}

        with contextlib.redirect_stderr(io.StringIO()) as errors:
            refresh([other, SOURCE], fetch, self.out, NOW)
        self.assertEqual((self.snapshot()["status"], self.snapshot(other)["status"]), ("available", "unavailable"))
        self.assertTrue(errors.getvalue().startswith("p-other: IncompleteRead"))

    def test_runs_that_wait_do_not_hide_a_newer_one_that_runs(self):
        github = FakeGitHub([
            run(1, status="queued", conclusion=None, started=90), run(2, status="waiting", conclusion=None, started=80),
            run(3, status="in_progress", conclusion=None, started=1)], {3: []})
        refresh([SOURCE], github, self.out, NOW)
        shown = [(item["commit"], item["state"]) for item in self.snapshot()["active"]]
        self.assertEqual(shown, [("0000003", "running"), ("0000001", "queued")])

    def test_each_pipeline_has_its_own_failure(self):
        other = Source("p-other", "owner/other", "main", {PULSE: "pulse"})

        def fetch(url, etag, timeout):
            if "owner/other" in url:
                return 500, None, None
            return 200, '"x"', {"workflow_runs": [run(1)]}

        refresh([SOURCE, other], fetch, self.out, NOW)
        self.assertEqual((self.snapshot()["status"], self.snapshot(other)["status"]), ("available", "unavailable"))


class HttpTests(unittest.TestCase):
    """The real fetch, against a server on this machine that stands in for GitHub."""

    def serve(self, handler):
        server = HTTPServer(("127.0.0.1", 0), handler)
        self.addCleanup(server.server_close)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(thread.join, 5)
        self.addCleanup(server.shutdown)
        return f"http://127.0.0.1:{server.server_port}"

    def test_the_token_goes_in_a_header_a_304_is_a_304_and_a_redirect_is_not_followed(self):
        seen = []

        class Handler(BaseHandler):
            def do_GET(self):
                seen.append((self.path, self.headers.get("Authorization"), self.headers.get("If-None-Match"),
                             self.headers.get("User-Agent"), self.headers.get("Accept")))
                if self.path == "/moved":
                    self.send_response(302)
                    self.send_header("Location", "/elsewhere")
                    self.end_headers()
                elif self.headers.get("If-None-Match") == '"abc"':
                    self.send_response(304)
                    self.end_headers()
                else:
                    body = b'{"ok": true}'
                    self.send_response(200)
                    self.send_header("ETag", '"abc"')
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)

        base = self.serve(Handler)
        with patch.object(pipelines_probe, "API", base):
            fetch = pipelines_probe.github_fetch("tok-123")
            self.assertEqual(fetch(base + "/runs", None, 5), (200, '"abc"', {"ok": True}))
            self.assertEqual(fetch(base + "/runs", '"abc"', 5), (304, '"abc"', None))
            self.assertEqual(fetch(base + "/moved", None, 5)[0], 302)
            with self.assertRaises(ValueError):
                fetch("https://example.com/x", None, 5)
        self.assertEqual(seen[0][1:], ("Bearer tok-123", None, "homelab-pulse", "application/vnd.github+json"))
        self.assertEqual(seen[1][2], '"abc"')
        self.assertEqual([path for path, *_ in seen], ["/runs", "/runs", "/moved"])  # /elsewhere was never asked

    def test_an_answer_that_is_too_large_is_refused(self):
        class Handler(BaseHandler):
            def do_GET(self):
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'["' + b"x" * 200 + b'"]')

        base = self.serve(Handler)
        with patch.object(pipelines_probe, "API", base), patch.object(pipelines_probe, "MAX_BODY", 100):
            with self.assertRaises(ValueError):
                pipelines_probe.github_fetch("t")(base + "/runs", None, 5)


class BaseHandler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass


class CommandLineTests(unittest.TestCase):
    def test_the_command_reads_settings_and_token_and_writes_a_snapshot_per_pipeline(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "pulse.conf").write_text(f"BRANCH=main\nGITHUB_REPO=owner/repo\nWORKFLOWS={PULSE}\n")
            (root / "settings.json").write_text(json.dumps({"pipelines": {"p-pulse": "pulse"}}))
            (root / "token").write_text("tok\n")
            out = root / "out"
            out.mkdir()
            github = FakeGitHub([run(1, started=1, took=0)])
            real = pipelines_probe.refresh
            with patch.object(pipelines_probe, "DEPLOYER_ETC", root), patch.object(pipelines_probe, "github_fetch", return_value=github), \
                    patch.object(pipelines_probe, "refresh", side_effect=lambda sources, fetch, output: real(sources, fetch, output, NOW)):
                self.assertEqual(pipelines_probe.main([str(root / "settings.json"), str(root / "token"), str(out)]), 0)
            self.assertEqual(json.loads((out / "p-pulse.json").read_text())["runs"], 1)
            self.assertEqual(oct((out / "p-pulse.json").stat().st_mode & 0o777), "0o640")

    def test_a_bad_token_a_relative_output_or_missing_settings_fail_the_command(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "settings.json").write_text(json.dumps({"pipelines": {}}))
            (root / "token").write_text("two words\n")
            for arguments in ((root / "settings.json", root / "token", root), (root / "settings.json", root / "token", "relative"),
                              (root / "missing.json", root / "token", root)):
                with self.subTest(arguments), self.assertRaises(SystemExit) as stopped:
                    pipelines_probe.main([str(argument) for argument in arguments])
                self.assertEqual(stopped.exception.code, 1)


if __name__ == "__main__":
    unittest.main()
