"""Read the GitHub Actions runs of the approved pipelines and leave the agent one snapshot each.

This is the one part of Pulse that reaches the Internet, and it holds the deployer's read-only
GitHub token to do it, so it runs as an account of its own with no other rights (the unit
pulse-pipelines, role pulse_agent). A pipeline is what the deployer already gates a release on:
the repository, the live branch and the workflows it requires come from the deployer's settings
(/etc/homelab-deploy/<app>.conf), so the two cannot drift. It asks GitHub for the push runs of
the last week and for the jobs of the ones still going, and writes only fixed words, numbers,
times and shortened commits; the agent checks them again before they leave the machine.

A run of the pipeline is a push: the runs of every required workflow for one commit, as the
deployer waits for them. Its result is the worst of theirs, its duration the longest of theirs (they
start together; a re-run hours later must not stretch it), and it is going while any of them is.

A conditional request that GitHub answers with 304 costs nothing against its rate limit, so the
list is asked on every look and a full answer comes only when a run starts, moves or ends.
"""

import argparse
import json
import re
import shlex
import sys
import time
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from http.client import HTTPException
from pathlib import Path
from statistics import median
from typing import Callable
from urllib import error, request

from .snapshots import write_snapshot

API = "https://api.github.com"
DEPLOYER_ETC = Path("/etc/homelab-deploy")
WINDOW_DAYS = 7
PAGE = 100            # one page of the run list: more than a week of pushes holds
RECENT = 8            # finished pushes the dashboard lists
MAX_ACTIVE = 2        # pushes shown while going; the oldest first
MAX_WORKFLOWS = 4
MAX_JOBS = 12
MAX_SECONDS = 86400
MAX_BODY = 4 * 1024 * 1024
BUDGET_SECONDS = 12.0  # for the whole look; the unit's timeout is 20
REQUEST_SECONDS = 5.0
HOLD_SECONDS = 60      # a failed look leaves a snapshot this young as it is

ALIAS = re.compile(r"[a-z][a-z0-9_-]{0,31}")
REPOSITORY = re.compile(r"[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}")
BRANCH = re.compile(r"[A-Za-z0-9._/-]{1,100}")
WORKFLOW = re.compile(r"\.github/workflows/[A-Za-z0-9_.-]{1,100}\.ya?ml")
STAMP = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")
SHA = re.compile(r"[0-9a-f]{40}")
# What GitHub calls a run that is still going, and the two words the dashboard knows for it.
GOING = {"queued": "queued", "waiting": "queued", "requested": "queued", "pending": "queued",
         "in_progress": "running"}
# The conclusions that are a result. skipped, neutral and stale ran nothing worth timing.
RESULTS = {"success": "success", "failure": "failure", "timed_out": "failure", "startup_failure": "failure",
           "action_required": "failure", "cancelled": "cancelled"}
JOB_STATES = {"queued": "queued", "waiting": "queued", "pending": "queued", "requested": "queued",
              "in_progress": "running"}
JOB_RESULTS = {"success": "success", "failure": "failure", "timed_out": "failure", "startup_failure": "failure",
               "cancelled": "cancelled", "skipped": "skipped", "neutral": "skipped"}

# (url, etag, timeout) -> (HTTP status, ETag, decoded JSON); a 304 has no body.
Fetch = Callable[[str, "str | None", float], "tuple[int, str | None, object]"]


@dataclass(frozen=True)
class Source:
    alias: str                  # the agent's name for the snapshot
    repository: str
    branch: str
    workflows: dict[str, str]   # workflow file -> the short name the dashboard shows


@dataclass(frozen=True)
class Run:
    id: int
    workflow: str
    sha: str          # the full commit
    status: str
    result: str | None
    started: datetime
    seconds: int      # from its start to its last update: how long a finished run took


@dataclass(frozen=True)
class Push:
    """What one commit set going: its runs of the required workflows, finished or not."""
    commit: str                  # shortened to 7
    workflows: list[str]
    started: datetime
    seconds: int
    result: str | None = None    # of a finished push: the worst result of its runs
    state: str | None = None     # of a push that is going: queued, or running once any run is
    live: tuple[Run, ...] = ()   # its runs that are going: their jobs are what is shown


class _NoRedirect(request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def github_fetch(token: str) -> Fetch:
    opener = request.build_opener(_NoRedirect)

    def fetch(url: str, etag: str | None, timeout: float) -> tuple[int, str | None, object]:
        if not url.startswith(API + "/"):
            raise ValueError("Only GitHub's API is asked")
        asking = request.Request(url, headers={
            "Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": "homelab-pulse",
        })
        # Not a plain header: those are copied to wherever a redirect might point.
        asking.add_unredirected_header("Authorization", "Bearer " + token)
        if etag:
            asking.add_header("If-None-Match", etag)
        try:
            with opener.open(asking, timeout=timeout) as response:
                body = response.read(MAX_BODY + 1)
                if len(body) > MAX_BODY:
                    raise ValueError("GitHub's answer is too large")
                return response.status, response.headers.get("ETag"), json.loads(body)
        except error.HTTPError as failure:
            return failure.code, etag if failure.code == 304 else None, None

    return fetch


def read_token(path: Path) -> str:
    token = path.read_text(encoding="utf-8").strip()
    if not token or not token.isascii() or not token.isprintable() or " " in token:
        raise ValueError("Invalid GitHub token")
    return token


def load_sources(settings: object, etc: Path | None = None) -> list[Source]:
    """`{"pipelines": {"<snapshot alias>": "<deployer app>"}}`, resolved from the app's settings."""
    etc = etc or DEPLOYER_ETC
    if not isinstance(settings, dict) or not isinstance(settings.get("pipelines"), dict):
        raise ValueError("Expected pipelines")
    sources = []
    for alias, app in settings["pipelines"].items():
        if not isinstance(app, str) or not ALIAS.fullmatch(alias) or not re.fullmatch(r"[a-z0-9-]{1,32}", app):
            raise ValueError("Invalid pipeline")
        values = _deployer_settings(etc / f"{app}.conf")
        repository, branch = values.get("GITHUB_REPO", ""), values.get("BRANCH", "")
        paths = values.get("WORKFLOWS", "").split("|")
        names = [Path(path).stem.lower() for path in paths]
        if (
            not REPOSITORY.fullmatch(repository) or not BRANCH.fullmatch(branch) or branch.startswith("/")
            or not all(WORKFLOW.fullmatch(path) for path in paths) or not all(ALIAS.fullmatch(name) for name in names)
            or len(set(names)) != len(names)
        ):
            raise ValueError("Invalid deployer settings")
        sources.append(Source(alias, repository, branch, dict(zip(paths, names))))
    return sources


def _deployer_settings(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        try:
            words = shlex.split(line, comments=True)
        except ValueError:
            continue
        key, _, value = words[0].partition("=") if len(words) == 1 else ("", "", "")
        if key in ("GITHUB_REPO", "BRANCH", "WORKFLOWS"):
            values[key] = value
    return values


def refresh(sources: list[Source], fetch: Fetch, output: Path, now: datetime | None = None) -> None:
    now = now or datetime.now(timezone.utc)
    deadline = time.monotonic() + BUDGET_SECONDS
    for source in sources:
        target = output / f"{source.alias}.json"
        try:
            reading = _observe(source, fetch, output, now, deadline)
        except (OSError, HTTPException, ValueError, KeyError, TypeError, AttributeError, RecursionError) as failure:
            _report(source, failure)
            if _young(target, now):
                continue
            reading = {"status": "unavailable"}
        write_snapshot(target, {"observedAt": _stamp(now), **reading})


def _report(source: Source, failure: Exception) -> None:
    """Why a look failed, for the journal: the kind of failure and its message as plain printable text."""
    print(f"{source.alias}: {type(failure).__name__}: {_text(str(failure))}", file=sys.stderr)


def _young(path: Path, now: datetime) -> bool:
    """Whether the snapshot there is a good one that is still too young to give up on."""
    try:
        snapshot = json.loads(path.read_bytes())
        observed = datetime.fromisoformat(snapshot["observedAt"][:-1] + "+00:00")
        return snapshot["status"] == "available" and 0 <= (now - observed).total_seconds() < HOLD_SECONDS
    except (OSError, ValueError, KeyError, TypeError, AttributeError, RecursionError):
        return False


def _observe(source: Source, fetch: Fetch, output: Path, now: datetime, deadline: float) -> dict[str, object]:
    since = (now - timedelta(days=WINDOW_DAYS)).date().isoformat()
    url = (
        f"{API}/repos/{source.repository}/actions/runs?branch={source.branch}&event=push&per_page={PAGE}"
        f"&created=%3E%3D{since}"
    )
    cache = output / f".cache-{source.alias}.json"
    etag, raw = _cached(cache, url)
    status, new_etag, body = fetch(url, etag if raw is not None else None, _timeout(deadline))
    if status == 200 and isinstance(body, dict) and isinstance(body.get("workflow_runs"), list):
        raw = [item for item in map(_trim, body["workflow_runs"][:PAGE]) if item]
        try:
            cache.write_text(json.dumps({"url": url, "etag": new_etag, "runs": raw}), encoding="utf-8")
        except OSError:
            pass
    elif status != 304 or raw is None:
        raise ValueError(f"GitHub answered {status}")

    finished, going = _pushes([run for run in (_run(item, source.workflows) for item in raw) if run], now)
    reading: dict[str, object] = {"status": "available", **_summary(finished)}
    reading["recent"] = [
        {"workflows": push.workflows, "commit": push.commit, "result": push.result,
         "startedAt": _stamp(push.started), "seconds": push.seconds}
        for push in finished[:RECENT]
    ]
    reading["active"] = [_active(source, push, fetch, deadline) for push in going[:MAX_ACTIVE]]
    return reading


def _pushes(runs: list[Run], now: datetime) -> tuple[list[Push], list[Push]]:
    """The runs by commit: the pushes finished in the window, newest first, and those going: running before
    queued (two stuck in a queue must not hide a newer one that runs), then the oldest first."""
    by_commit: dict[str, list[Run]] = {}
    for run in runs:
        by_commit.setdefault(run.sha, []).append(run)
    finished, going = [], []
    for group in by_commit.values():
        live = tuple(run for run in group if run.status in GOING)
        done = [run for run in group if run.status == "completed" and run.result]
        names = sorted({run.workflow for run in (*live, *done)})[:MAX_WORKFLOWS]
        commit = group[0].sha[:7]
        if live:
            state = "running" if any(GOING[run.status] == "running" for run in live) else "queued"
            going.append(Push(commit, names, min(run.started for run in live), 0, state=state, live=live))
        elif done and (started := min(run.started for run in done)) >= now - timedelta(days=WINDOW_DAYS):
            results = {run.result for run in done}
            result = "failure" if "failure" in results else "cancelled" if "cancelled" in results else "success"
            finished.append(Push(commit, names, started, max(run.seconds for run in done), result=result))
    finished.sort(key=lambda push: push.started, reverse=True)
    going.sort(key=lambda push: (push.state != "running", push.started))
    return finished, going


def _timeout(deadline: float) -> float:
    left = deadline - time.monotonic()
    if left <= 0.2:
        raise OSError("The time for this look is over")
    return min(REQUEST_SECONDS, left)


def _cached(path: Path, url: str) -> tuple[str | None, list[dict[str, object]] | None]:
    try:
        data = json.loads(path.read_bytes())
        if data["url"] == url and isinstance(data["runs"], list) and (data["etag"] is None or isinstance(data["etag"], str)):
            return data["etag"], data["runs"]
    except (OSError, ValueError, KeyError, TypeError, RecursionError):
        pass
    return None, None


def _trim(run: object) -> dict[str, object] | None:
    """Only what is used, and only a run that has all of it: GitHub's run objects are 14 KB each."""
    if not isinstance(run, dict):
        return None
    item = {key: run.get(key) for key in ("id", "path", "head_sha", "status", "conclusion", "created_at",
                                          "run_started_at", "updated_at")}
    return item if type(item["id"]) is int and isinstance(item["path"], str) else None


def _run(item: dict[str, object], workflows: dict[str, str]) -> Run | None:
    run_id, path, sha, status = item.get("id"), item.get("path"), item.get("head_sha"), item.get("status")
    if (
        type(run_id) is not int or not isinstance(path, str) or path not in workflows
        or not isinstance(sha, str) or not SHA.fullmatch(sha) or not isinstance(status, str)
    ):
        return None
    started = _parse(item.get("run_started_at")) or _parse(item.get("created_at"))
    ended = _parse(item.get("updated_at"))
    if started is None or ended is None:
        return None
    conclusion = item.get("conclusion")
    seconds = int((ended - started).total_seconds())
    if status == "completed" and not 0 <= seconds <= MAX_SECONDS:
        return None
    return Run(
        run_id, workflows[path], sha, status,
        RESULTS.get(conclusion) if isinstance(conclusion, str) else None, started, seconds,
    )


def _summary(finished: list[Push]) -> dict[str, object]:
    count = {result: sum(1 for push in finished if push.result == result) for result in ("success", "failure", "cancelled")}
    values: dict[str, object] = {
        "windowDays": WINDOW_DAYS, "runs": len(finished), "succeeded": count["success"],
        "failed": count["failure"], "cancelled": count["cancelled"],
    }
    seconds = [push.seconds for push in finished if push.result == "success"]
    if seconds:
        values["medianSeconds"] = round(median(seconds))
        values["slowestSeconds"] = max(seconds)
    return values


def _active(source: Source, push: Push, fetch: Fetch, deadline: float) -> dict[str, object]:
    active: dict[str, object] = {
        "workflows": push.workflows, "commit": push.commit, "state": push.state, "startedAt": _stamp(push.started),
    }
    jobs: list[dict[str, object]] = []
    try:
        for run in push.live:
            status, _, body = fetch(
                f"{API}/repos/{source.repository}/actions/runs/{run.id}/jobs?per_page=100", None, _timeout(deadline))
            if status != 200 or not isinstance(body, dict) or not isinstance(body.get("jobs"), list):
                return active  # shown without its jobs: some of them would make "2 of 3 finished" wrong
            jobs += [job for job in map(_job, body["jobs"]) if job]
            if len(body["jobs"]) > MAX_JOBS or len(jobs) > MAX_JOBS:
                return active  # more than the page shows: a part of them would make "12 of 12 finished" wrong
    except (OSError, HTTPException, ValueError, KeyError, TypeError, AttributeError, RecursionError):
        return active
    active["jobs"] = jobs
    return active


def _job(job: object) -> dict[str, object] | None:
    if not isinstance(job, dict) or not isinstance(job.get("name"), str) or not isinstance(job.get("status"), str):
        return None
    conclusion = job.get("conclusion")
    state = JOB_RESULTS.get(conclusion) if job["status"] == "completed" and isinstance(conclusion, str) \
        else JOB_STATES.get(job["status"])
    name = _text(job["name"])
    if state is None or not name:
        return None
    values: dict[str, object] = {"name": name, "state": state}
    if started := _parse(job.get("started_at")):
        values["startedAt"] = _stamp(started)
    listed = job.get("steps")
    steps = [step for step in listed if isinstance(step, dict)] if isinstance(listed, list) else []
    if steps and len(steps) <= 99:
        values["stepsTotal"] = len(steps)
        values["stepsDone"] = sum(1 for step in steps if step.get("status") == "completed")
        current = next((step for step in steps if step.get("status") == "in_progress"), None)
        if state == "running" and current and (step := _text(current.get("name"))):
            values["step"] = step
    return values


def _text(value: object) -> str:
    """A name from a workflow, as plain printable ASCII of at most 64 characters."""
    return re.sub(r"[^\x20-\x7e]", "", value)[:64].strip() if isinstance(value, str) else ""


def _parse(value: object) -> datetime | None:
    if not isinstance(value, str) or not STAMP.fullmatch(value):
        return None
    try:
        return datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
    except ValueError:
        return None


def _stamp(moment: datetime) -> str:
    return moment.astimezone(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Summarize the GitHub Actions runs of approved pipelines")
    parser.add_argument("settings", type=Path)
    parser.add_argument("token", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args(argv)
    try:
        if not args.output.is_absolute():
            raise ValueError("The output directory must be absolute")
        refresh(load_sources(json.loads(args.settings.read_bytes())), github_fetch(read_token(args.token)), args.output)
    except (OSError, HTTPException, ValueError, KeyError, TypeError, RecursionError):
        parser.exit(1, "Pipeline snapshots could not be updated\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
