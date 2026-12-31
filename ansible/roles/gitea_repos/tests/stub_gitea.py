#!/usr/bin/env python3
"""Offline stand-in for the Gitea API (and the GitHub release list) used by tests/run.sh.

Loopback only, stdlib only, fake tokens only. Behaviour is steered by a JSON control file that
the harness rewrites between runs. Every request is appended to a JSON-lines log, including its
body, so that the harness can prove where a token appeared.
"""
import json
import os
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

CFG = json.load(open(sys.argv[1]))
CTL_PATH = sys.argv[2]
LOG = open(sys.argv[3], "a")
LOCK = threading.Lock()
REPOS = {}
RULES = {}
GH_RELEASES = [{"tag_name": "v1", "draft": False}, {"tag_name": "v2", "draft": False}, {"tag_name": "v3-draft", "draft": True}]


def ctl():
    try:
        return json.load(open(CTL_PATH))
    except (OSError, ValueError):
        return {}


def git(*args):
    subprocess.run(["git", *args], check=True, capture_output=True)


def make_wiki(name, mode):
    """A <name>.wiki.git next to the code repository: clean, with a remote, or with a token prefix in a file."""
    dest = os.path.join(CFG["gitea_root"], CFG["org"].lower(), name.lower() + ".wiki.git")
    git("init", "--quiet", "--bare", dest)
    if mode == "wiki_remote":
        git("-C", dest, "remote", "add", "origin", "https://github.com/example/" + name + ".wiki.git")
    if mode == "wiki_trace":
        prefix = CFG["github_token"].removeprefix("github_pat_")[:8]
        with open(os.path.join(dest, "leaked"), "w") as f:
            f.write("junk" + prefix + "junk")


def make_repo(name, github_path, leave_remote=False):
    dest = os.path.join(CFG["gitea_root"], CFG["org"].lower(), name.lower() + ".git")
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    git("clone", "--quiet", "--mirror", os.path.join(CFG["gh_root"], github_path + ".git"), dest)
    if not leave_remote:
        git("-C", dest, "remote", "remove", "origin")
    # Gitea's defaults in this stub: Actions, issues and pull requests start ON, so that the
    # role's switch-off has something to do and its read-back has something to prove.
    REPOS[name] = {"name": name, "owner": {"login": CFG["org"]}, "empty": False, "default_branch": "main", "mirror": False,
                   "private": True, "has_actions": True, "has_issues": True, "has_pull_requests": True}


class H(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, code, body):
        data = json.dumps(body).encode()
        try:
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass  # the client gave up (the timeout test)

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n).decode() if n else ""
        return raw, (json.loads(raw) if raw else {})

    def handle_any(self, method):
        raw, js = self.body()
        with LOCK:
            LOG.write(json.dumps({"method": method, "path": self.path, "auth": self.headers.get("Authorization", ""), "body": raw}) + "\n")
            LOG.flush()
        url = urlparse(self.path)
        q = parse_qs(url.query)
        parts = url.path.strip("/").split("/")
        c = ctl()
        if parts[0] == "gh":  # GitHub: /gh/repos/<o>/<r>/releases
            if self.headers.get("Authorization") != "Bearer " + CFG["github_token"]:
                return self.reply(401, {"message": "bad credentials"})
            page = int(q.get("page", ["1"])[0])
            return self.reply(200, GH_RELEASES if page == 1 else [])
        if self.headers.get("Authorization") != "token " + CFG["provisioner"]:
            return self.reply(401, {"message": "unauthorized"})
        if parts[:2] != ["api", "v1"]:
            return self.reply(404, {})
        rest = parts[2:]
        for name in c.get("empty", []):
            REPOS.setdefault(name, {"name": name, "owner": {"login": CFG["org"]}, "empty": True, "default_branch": "", "mirror": False,
                                    "private": True, "has_actions": False, "has_issues": False, "has_pull_requests": False})
        for name in c.get("existing", []):
            if name not in REPOS:
                make_repo(name, "example/" + name)
        if rest[:1] == ["orgs"] and len(rest) == 2:
            return self.reply(200, {"username": rest[1], "visibility": "private"})
        if rest == ["repos", "migrate"] and method == "POST":
            name = js.get("repo_name", "")
            mode = c.get("migrate", {}).get(name, "ok")
            if mode.startswith("delay:"):
                time.sleep(float(mode.split(":")[1]))
                mode = "ok"
            if mode in ("409", "422", "500"):
                return self.reply(int(mode), {"message": "stub failure"})
            if js.get("auth_token") != CFG["github_token"] or not str(js.get("clone_addr", "")).startswith("https://github.com/"):
                return self.reply(422, {"message": "stub: bad token or address"})
            with LOCK:
                make_repo(name, urlparse(js["clone_addr"]).path.strip("/")[: -len(".git")], leave_remote=(mode == "leave_remote"))
                if mode.startswith("wiki"):
                    make_wiki(name, mode)
            return self.reply(201, {"name": name})
        if rest[:1] == ["repos"] and len(rest) >= 3:
            name = rest[2]
            repo = REPOS.get(name)
            tail = rest[3:]
            if repo is None:
                return self.reply(404, {"message": "not found"})
            if not tail:
                if method == "PATCH":
                    if name not in c.get("ignore_patch", []):
                        for k in ("has_actions", "has_issues", "has_pull_requests"):
                            if k in js:
                                repo[k] = js[k]
                return self.reply(200, repo)
            if len(tail) == 3 and tail[0] == "collaborators" and tail[2] == "permission":
                perm = c.get("permission", {}).get(name, "admin")
                if perm == "absent":
                    return self.reply(404, {"message": "not found"})
                return self.reply(200, {"permission": perm, "user": {"login": tail[1]}})
            if tail == ["branch_protections"]:
                rules = RULES.setdefault(name, list(c.get("protections", {}).get(name, [])))
                if method == "POST":
                    rule = dict(js)
                    rule.setdefault("require_signed_commits", False)
                    rules.append(rule)
                    return self.reply(201, rule)
                return self.reply(200, rules)
            if tail == ["releases"]:
                page = int(q.get("page", ["1"])[0])
                items = [r for r in GH_RELEASES if r["tag_name"] not in c.get("drop_releases", {}).get(name, [])]
                return self.reply(200, items if page == 1 else [])
        return self.reply(404, {"message": "stub: no such endpoint"})

    def do_GET(self):
        self.handle_any("GET")

    def do_POST(self):
        self.handle_any("POST")

    def do_PATCH(self):
        self.handle_any("PATCH")

    def do_PUT(self):
        self.handle_any("PUT")

    def do_DELETE(self):
        self.handle_any("DELETE")


srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
open(CFG["port_file"], "w").write(str(srv.server_port))
srv.serve_forever()
