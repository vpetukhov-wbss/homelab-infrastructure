#!/usr/bin/env bash
# Offline test of scripts/github-repo-inventory.sh against a Python stub standing in for
# api.github.com on a loopback port. Fake token only; touches no network and no real
# repository. Usage: scripts/test-github-repo-inventory.sh
set -Eeuo pipefail
src=$(cd "$(dirname "$0")" && pwd)/github-repo-inventory.sh
work=$(mktemp -d)
stub_pid=""
cleanup() { [ -z "$stub_pid" ] || kill "$stub_pid" 2>/dev/null || true; rm -rf "$work"; }
trap cleanup EXIT
TOKEN=github_pat_FAKE0000TOKEN0000aaaa

cat >"$work/stub.py" <<'PY'
import json, sys
from urllib.parse import parse_qs, urlparse
from http.server import BaseHTTPRequestHandler, HTTPServer
log = open(sys.argv[2], "a")
GATTR = "*.bin filter=lfs diff=lfs merge=lfs -text\n"
def repo(name):
    return {"full_name": name, "private": name != "example/small", "visibility": "public" if name == "example/small" else "private",
            "size": 1500 if name == "example/small" else 2500, "default_branch": "main", "archived": False, "fork": False,
            "has_wiki": True, "open_issues_count": 5}
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def send(self, code, body, raw=False):
        data = body.encode() if raw else json.dumps(body).encode()
        self.send_response(code); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
    def do_GET(self):
        auth = self.headers.get("Authorization", "")
        log.write(json.dumps({"path": self.path, "auth": auth}) + "\n"); log.flush()
        if auth != "Bearer " + sys.argv[3]:
            return self.send(401, {"message": "bad token"})
        path = self.path.split("?")[0]
        page = int(parse_qs(urlparse(self.path).query).get("page", ["1"])[0])
        parts = path.strip("/").split("/")          # repos owner name ...
        if parts[0] != "repos" or len(parts) < 3: return self.send(404, {})
        name = parts[1] + "/" + parts[2]; rest = "/".join(parts[3:])
        if name == "example/gone": return self.send(404, {"message": "Not Found"})
        if rest == "": return self.send(200, repo(name))
        if rest in ("branches", "tags"): return self.send(200, [{"name": "n%d" % i} for i in range(2)] if page == 1 else [])
        if rest == "releases": return self.send(200, [{"id": i} for i in range(100)] if page == 1 else [{"id": 1000}])
        if rest == "pulls": return self.send(200, [{"number": 1}, {"number": 2}] if page == 1 else [])
        if rest == "contents/.gitattributes": return self.send(200, GATTR, raw=True)
        if rest == "contents/.gitmodules": return self.send(404, {})
        if rest == "contents/.github/workflows": return self.send(200, [{"name": "ci.yml", "type": "file"}, {"name": "dir", "type": "dir"}])
        if rest == "actions/secrets":
            if name == "example/locked": return self.send(403, {"message": "Resource not accessible"})
            return self.send(200, {"total_count": 2, "secrets": [{"name": "DEPLOY_KEY"}, {"name": "NPM_TOKEN"}]})
        if rest == "actions/variables": return self.send(200, {"total_count": 1, "variables": [{"name": "REGION", "value": "must-not-be-stored"}]})
        if rest == "hooks": return self.send(200, [{"active": True, "config": {"url": "https://user:pw@hooks.example.com/path"}}])
        if rest == "keys": return self.send(200, [{"title": "deploy-prod", "read_only": True}])
        if rest == "rulesets": return self.send(404, {})
        if rest == "branches/main/protection": return self.send(404, {"message": "Branch not protected"})
        return self.send(404, {})
srv = HTTPServer(("127.0.0.1", 0), H)
open(sys.argv[1], "w").write(str(srv.server_port))
srv.serve_forever()
PY
python3 "$work/stub.py" "$work/port" "$work/requests.log" "$TOKEN" &
stub_pid=$!
for _ in $(seq 50); do [ -s "$work/port" ] && break; sleep 0.1; done
port=$(cat "$work/port")
export GITHUB_API_URL="http://127.0.0.1:$port"

# A throwaway repository with the ignore pattern, and a curl shim that records every argv
# and whether the token was in the environment, then runs the real curl.
mkdir -p "$work/repo/scripts" "$work/repo/inventory" "$work/bin"
cp "$src" "$work/repo/scripts/"
git -C "$work/repo" init -q
printf 'inventory/github-inventory*.json\n' >"$work/repo/.gitignore"
real_curl=$(command -v curl)
cat >"$work/bin/curl" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$work/curl-argv.log"
if grep -qa -- '$TOKEN' /proc/\$\$/environ 2>/dev/null; then echo leak >>"$work/curl-env.log"; fi
exec "$real_curl" "\$@"
SH
chmod +x "$work/bin/curl"
tool="$work/repo/scripts/github-repo-inventory.sh"
out="$work/repo/inventory/github-inventory.json"

n=0
ok() { n=$((n + 1)); printf 'ok %d  %s\n' "$n" "$1"; }
bad() { printf 'NOT OK  %s\n' "$1" >&2; [ -z "${text:-}" ] || printf '%s\n' "$text" >&2; exit 1; }
run() { text=$(PATH="$work/bin:$PATH" "$@" 2>&1) && rc=0 || rc=$?; }

# 1. no terminal and no --token-stdin: refuse, send nothing
: >"$work/requests.log"
run "$tool" example/small </dev/null
[ "$rc" -ne 0 ] && [ ! -s "$work/requests.log" ] || bad "must refuse without a terminal"
case $text in *"--token-stdin"*) ;; *) bad "the refusal must name --token-stdin" ;; esac
ok "refuses to run without a terminal, no request made"

# 2. a non-loopback API host is refused without --allow-host
GITHUB_API_URL=https://example.com/api run "$tool" --token-stdin example/small <<<"$TOKEN"
[ "$rc" -ne 0 ] || bad "non-loopback host must be refused"
case $text in *"--allow-host"*) ;; *) bad "the refusal must name --allow-host" ;; esac
ok "non-loopback API host refused without --allow-host"

# 3. output path that is not git-ignored is refused before any request
: >"$work/requests.log"
run "$tool" --token-stdin --out "$work/repo/inventory/other.txt" example/small <<<"$TOKEN"
[ "$rc" -ne 0 ] && [ ! -s "$work/requests.log" ] || bad "a non-ignored output must be refused before requests"
ok "refuses a path that git does not ignore"

# 4. the main run: three repositories, one without permission for secrets, one missing
printf '# comment\nexample/small\nexample/locked  # trailing\nexample/gone\n' >"$work/list.txt"
: >"$work/requests.log"
run "$tool" --token-stdin --list "$work/list.txt" <<<"$TOKEN"
[ "$rc" -eq 0 ] || bad "main run failed (rc=$rc)"
[ -f "$out" ] || bad "no output file"
[ "$(stat -c %a "$out")" = 600 ] || bad "output is not 0600"
ok "run succeeds, output written with mode 0600"

case $text$(cat "$out") in *"$TOKEN"*) bad "the token appears in the output or the terminal text" ;; esac
ok "token absent from the terminal output and from the file"

grep -qF -- "$TOKEN" "$work/curl-argv.log" && bad "the token reached curl's argv"
[ ! -e "$work/curl-env.log" ] || bad "the token was in curl's environment"
[ "$(grep -c . "$work/curl-argv.log")" -gt 20 ] || bad "the curl shim saw too few calls: the check proves nothing"
ok "token never in curl's argv or environment ($(grep -c . "$work/curl-argv.log") calls recorded)"

[ "$(grep -vc "\"auth\": \"Bearer $TOKEN\"" "$work/requests.log")" -eq 0 ] || bad "a request arrived without the token"
ok "every request carried the token in the Authorization header"

jq -e '.repositories | length == 3' "$out" >/dev/null || bad "expected three entries"
jq -e '.repositories[0] | .full_name == "example/small" and .visibility == "public" and .size_kib == 1500 and .default_branch == "main"
       and .branches == 2 and .tags == 2 and .releases == 101 and .open_prs == 2 and .open_issues == 3
       and .lfs == true and .submodules == false and .workflows == ["ci.yml"]
       and .actions_secret_names == ["DEPLOY_KEY","NPM_TOKEN"] and .actions_variable_names == ["REGION"]
       and .webhooks == [{"host":"hooks.example.com","active":true}] and .deploy_keys == [{"title":"deploy-prod","read_only":true}]
       and .branch_protection.protected == false and .wiki_enabled == true' "$out" >/dev/null || bad "repository fields are wrong"
grep -q 'must-not-be-stored\|user:pw' "$out" && bad "a variable value or a URL credential was stored"
ok "fields, pagination (101 releases), webhook host only, variable names only"

jq -e '.repositories[1] | .actions_secret_names == null and .access.actions_secret_names == "no permission" and .rulesets == null and .access.rulesets == "not found" and .branches == 2' "$out" >/dev/null \
  || bad "a 403 must be reported as no permission and the rest must continue"
case $text in *"no permission"*) ;; *) bad "the terminal summary must mention no permission" ;; esac
jq -e '.repositories[2].error' "$out" >/dev/null || bad "a missing repository must be reported"
ok "403 on one endpoint is 'no permission', the run continues; a missing repository is reported"

jq -e '.budget.sum_size_kib == 4000 and .budget.over_threshold == false' "$out" >/dev/null || bad "budget figure"
case $text in *"R is within 2 GB"*) ;; *) bad "the budget verdict is missing" ;; esac
ok "budget figure R is the sum of the sizes (4000 KiB), within 2 GB"

# 5. positional arguments, and the 2 GB rule
run "$tool" --token-stdin --out "$work/repo/inventory/github-inventory-b.json" example/small <<<"$TOKEN"
[ "$rc" -eq 0 ] && [ -f "$work/repo/inventory/github-inventory-b.json" ] || bad "positional argument run failed"
ok "owner/name as an argument works"

# 6. the hidden prompt: a pty, token typed, nothing echoed
python3 - "$tool" "$out" "$TOKEN" "$work/bin" <<'PY' || { printf 'NOT OK  prompt test\n' >&2; exit 1; }
import os, pty, sys, select
tool, out, token, shim = sys.argv[1:5]
env = dict(os.environ, PATH=shim + ":" + os.environ["PATH"])
pid, fd = pty.fork()
if pid == 0:
    os.execve(tool, [tool, "--out", out.replace("github-inventory.json", "github-inventory-c.json"), "example/small"], env)
buf = b""
sent = False
while True:
    r, _, _ = select.select([fd], [], [], 20)
    if not r: sys.exit("timeout")
    try: d = os.read(fd, 4096)
    except OSError: break
    if not d: break
    buf += d
    if not sent and b"hidden" in buf:
        os.write(fd, token.encode() + b"\n"); sent = True
_, status = os.waitpid(pid, 0)
if not sent or os.WEXITSTATUS(status) != 0: sys.exit("prompt run failed: %r" % buf[-300:])
if token.encode() in buf.replace(b"\r", b"").split(b"hidden):")[-1]: sys.exit("token echoed")
PY
[ -f "$work/repo/inventory/github-inventory-c.json" ] || bad "the prompt run wrote nothing"
ok "hidden prompt on a terminal works and does not echo the token"

# 7. a bad token shape is refused before any request
: >"$work/requests.log"
run "$tool" --token-stdin example/small <<<'bad token"; header = "x'
[ "$rc" -ne 0 ] && [ ! -s "$work/requests.log" ] || bad "a token with quotes must be refused (curl config injection)"
ok "a token with unexpected characters is refused before any request"

printf 'all %d checks passed\n' "$n"
