#!/bin/bash
# Exercises the deployer (ansible/roles/deploy_after_merge/files/homelab-deploy) against a
# throwaway repository, a test release key and a stand-in for GitHub's API: what is refused,
# deployed and rolled back, and what each look leaves in the state directory.
#
# It needs root, as the deployer does (runuser), plus git, ssh-keygen, curl and python3.
# Run it in a disposable container, from the repository:
#   docker run --rm -v "$PWD":/repo:ro python:3.12-slim bash -c \
#     'apt-get update -qq && apt-get install -y -qq git openssh-client curl >/dev/null && /repo/scripts/test-homelab-deploy.sh'
set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "run me as root, in a throwaway container" >&2; exit 2; }
deployer="$(cd "$(dirname "$0")/.." && pwd)/ansible/roles/deploy_after_merge/files/homelab-deploy"
t=$(mktemp -d)
api_pid=''
trap 'kill "$api_pid" 2>/dev/null || true; rm -rf "$t"' EXIT
export HOME=$t GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

fails=0
check() { # check "what" command...
  local what=$1
  shift
  if "$@"; then echo "ok    $what"; else echo "FAIL  $what"; fails=$((fails + 1)); fi
}

# --- the repository, the release key and what trusts it ----------------------------------
ssh-keygen -q -t ed25519 -N '' -f "$t/release"
ssh-keygen -q -t ed25519 -N '' -f "$t/other"
git init -q --bare -b main "$t/origin.git"
git clone -q "$t/origin.git" "$t/work" 2>/dev/null
git -C "$t/work" config gpg.format ssh
git -C "$t/work" config user.signingkey "$t/release.pub"
git -C "$t/work" symbolic-ref HEAD refs/heads/main

commit() { # commit FILE [-S|--no-gpg-sign]  -> prints the new tip of origin/main
  echo "$RANDOM$RANDOM" > "$t/work/$1"
  git -C "$t/work" add -A
  git -C "$t/work" commit -q "${2:--S}" -m "$1"
  git -C "$t/work" push -q origin HEAD:main
  git -C "$t/work" rev-parse HEAD
}

base=$(commit base)
git clone -q "$t/origin.git" "$t/checkout"
git -C "$t/checkout" checkout -q --detach "$base"

mkdir -p "$t/etc" "$t/state/app"
printf 'homelab-release namespaces="git" %s\n' "$(cat "$t/release.pub")" > "$t/etc/allowed_signers"
echo dummy-token > "$t/etc/github-token"
# DEPLOY fails while the file "broken" is in the tree; ROLLBACK always works.
cat > "$t/etc/app.conf" <<EOF
BRANCH=main
DIR=$t/checkout
GITHUB_REPO=o/r
WORKFLOWS=.github/workflows/ci.yml
PATHS=''
RUN_AS=root
DEPLOY='test ! -e broken'
ROLLBACK=true
API=http://127.0.0.1:8765
MIN_FREE_MB=1
EOF
echo "$base" > "$t/state/app/deployed"

# --- a stand-in for GitHub: the conclusion for a sha is read from $t/ci/<sha> -------------
mkdir "$t/ci"
cat > "$t/api.py" <<'EOF'
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        sha = parse_qs(urlsplit(self.path).query)["head_sha"][0]
        verdict = Path(sys.argv[1], sha)
        run = {"head_branch": "main", "head_sha": sha, "event": "push", "path": ".github/workflows/ci.yml",
               "run_number": 1, "run_attempt": 1, "status": "completed",
               "conclusion": verdict.read_text().strip() if verdict.exists() else "success"}
        body = json.dumps({"workflow_runs": [run]}).encode()
        self.send_response(200)
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass

HTTPServer(("127.0.0.1", 8765), Handler).serve_forever()
EOF
python3 -I "$t/api.py" "$t/ci" &
api_pid=$!
for _ in $(seq 50); do curl -s -o /dev/null "http://127.0.0.1:8765/?head_sha=x" && break; sleep 0.1; done

deploy() { HOMELAB_DEPLOY_ETC="$t/etc" HOMELAB_DEPLOY_STATE="$t/state" bash "$deployer" app > "$t/out" 2>&1; }
fails_the_unit() { ! deploy; }
status_is() { [ "$(cut -d' ' -f2 "$t/state/app/status")" = "$1" ]; }
deployed_is() { [ "$(cat "$t/state/app/deployed")" = "$1" ]; }
released_is() { [ "$(cut -d' ' -f2 "$t/state/app/released")" = "$1" ]; }
last_event() { [ "$(tail -n 1 "$t/state/app/history" | cut -d' ' -f2-)" = "$1" ]; }
events() { wc -l < "$t/state/app/history"; }
# runs_last "<commit> <outcome>": the last deploy attempt recorded, with its seconds a number.
runs_last() {
  tail -n 1 "$t/state/app/runs" | grep -Eq "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z ${1% *} [0-9]+ ${1#* }\$"
}
stamped() { grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z( |$)' "$t/state/app/$1"; }
set_conf() { sed -i "s|^$1=.*|$1=$2|" "$t/etc/app.conf"; }

# --- scenarios ------------------------------------------------------------------------------
unsigned=$(commit one --no-gpg-sign)
check "an unsigned commit fails the unit" fails_the_unit
check "  and is refused" status_is refused
check "  and nothing moved" deployed_is "$base"
check "  recorded as unsigned" last_event "refused $unsigned unsigned"
check "  the look is stamped" stamped checked
check "  nothing counts as released" test ! -e "$t/state/app/released"
check "the next look stays quiet" deploy
check "  and records nothing more" [ "$(events)" -eq 1 ]

git -C "$t/work" config user.signingkey "$t/other.pub"
untrusted=$(commit two)
check "a commit signed by another key is refused" fails_the_unit
check "  recorded as untrusted-key" last_event "refused $untrusted untrusted-key"
git -C "$t/work" config user.signingkey "$t/release.pub"

red=$(commit three)
echo failure > "$t/ci/$red"
check "a red CI is said once" fails_the_unit
check "  then stays quiet" deploy
check "  and again" deploy
check "  as ci-failed" status_is ci-failed
check "  recorded once" [ "$(events)" -eq 3 ]
check "  as the event" last_event "ci-failed $red"

good=$(commit four)
check "a signed, green commit deploys" deploy
check "  and is counted" deployed_is "$good"
check "  as deployed" status_is deployed
check "  and is the release" released_is "$good"
check "  stamped" stamped released
check "  and recorded" last_event "deployed $good"
check "  with its run and how long it took" runs_last "$good deployed"
check "  the start of the attempt is gone" test ! -e "$t/state/app/attempt-at"
rm -f "$t/state/app/checked"
check "the next look finds it current" deploy
check "  as current" status_is current
check "  and stamps the look" stamped checked
check "  without a new event" [ "$(events)" -eq 4 ]

set_conf PATHS app
docs=$(commit docs)
before=$(cat "$t/state/app/released")
check "a commit outside PATHS is skipped" deploy
check "  as skipped" status_is skipped
check "  and counted as running" deployed_is "$docs"
check "  the release stays the same" [ "$(cat "$t/state/app/released")" = "$before" ]
check "  with no event" [ "$(events)" -eq 4 ]
set_conf PATHS "''"

echo x > "$t/work/broken"
bad=$(commit five)
check "a deploy that fails goes back" fails_the_unit
check "  to the previous commit" deployed_is "$docs"
check "  as rolled-back" status_is rolled-back
check "  the release is still the good one" released_is "$good"
check "  and recorded" last_event "rolled-back $bad"
check "  its run is recorded as failed" runs_last "$bad failed"
check "  the start of the attempt is gone" test ! -e "$t/state/app/attempt-at"

set_conf ROLLBACK false
worse=$(commit six)
check "a failed rollback fails the unit" fails_the_unit
check "  as rollback-failed" status_is rollback-failed
check "  and recorded" last_event "rollback-failed $worse"
set_conf ROLLBACK true

git -C "$t/work" rm -q broken
for i in $(seq 1 22); do
  git -C "$t/work" commit -q --allow-empty --no-gpg-sign -m "noise $i"
  git -C "$t/work" push -q origin HEAD:main
  deploy || true
done
check "the history keeps 20 events" [ "$(events)" -eq 20 ]

mkdir "$t/state/app/.history.tmp"    # the record's temporary file cannot be written
last=$(commit seven)
check "a history that cannot be written does not stop a deploy" deploy
check "  deployed" deployed_is "$last"
check "  released" released_is "$last"
check "  and it said so" grep -q "could not record deployed" "$t/out"
rmdir "$t/state/app/.history.tmp"

# A deploy that outlives the look: its end stamps checked again (here the deploy removes it).
set_conf DEPLOY "'rm -f $t/state/app/checked; test ! -e broken'"
slow=$(commit slow)
check "a deploy stamps the look again when it ends" deploy
check "  deployed" deployed_is "$slow"
check "  checked" stamped checked
set_conf ROLLBACK "'rm -f $t/state/app/checked'"
echo x > "$t/work/broken"
commit slowbad > /dev/null
check "a rollback stamps the look too" fails_the_unit
check "  rolled back" status_is rolled-back
check "  checked" stamped checked

# The deploy can see when it began, and the runs file keeps the last 30 attempts.
for _ in $(seq 1 35); do echo "2026-01-01T00:00:00Z $good 5 deployed"; done > "$t/state/app/runs"
set_conf DEPLOY "'test -s $t/state/app/attempt-at'"
timed=$(commit timed)
check "a deploy sees when it began" deploy
check "  deployed" deployed_is "$timed"
check "  its run is the last line" runs_last "$timed deployed"
check "  and the file keeps 30 lines" [ "$(wc -l < "$t/state/app/runs")" -eq 30 ]
check "  the start of the attempt is gone" test ! -e "$t/state/app/attempt-at"

echo "-- state files"
for f in status released checked; do
  echo "[$f]"
  sed "s/$base/<base>/g; s/$good/<good>/g; s/$docs/<docs>/g; s/$bad/<bad>/g; s/$worse/<worse>/g; s/$last/<last>/g" "$t/state/app/$f"
done

[ "$fails" -eq 0 ] || { echo "$fails check(s) failed"; tail -n 20 "$t/out"; exit 1; }
echo "all checks passed"
