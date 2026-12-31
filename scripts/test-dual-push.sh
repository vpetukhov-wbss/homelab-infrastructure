#!/usr/bin/env bash
# Offline proof of the dual-push claims (plan Phase 1.5), with the INSTALLED git. Only local git and
# a closed loopback port: no network, no real remote, nothing outside a temp directory is touched.
#
# Claims proven (a-e of WP-P1b):
#  a  both push URLs get the same SHA when both are reachable
#  b  Gitea (second) unreachable: GitHub (first) has the commit, exit != 0, the next push catches up
#  c  GitHub (first) unreachable: the second URL is NOT pushed to  <- GATE: if this fails the PLAN is wrong
#  d  dual-push-setup.sh: --apply idempotent; --check fails on wrong order, missing second URL, credentials
#  e  tags travel with --follow-tags and --tags to both URLs
#
# Test the tester: DUAL_PUSH_SETUP=<mutated copy> ./test-dual-push.sh must FAIL (see the runbook).
# ok/bad always return 0, so the A && ok || bad pattern is safe here.
# shellcheck disable=SC2015
set -Eeuo pipefail

case "${1:-}" in
  -h|--help) echo "Usage: test-dual-push.sh   (env DUAL_PUSH_SETUP=path overrides the script under test)"; exit 0 ;;
esac

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
setup=${DUAL_PUSH_SETUP:-$here/dual-push-setup.sh}
[ -x "$setup" ] || { echo "error: $setup is not executable" >&2; exit 2; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
# A closed port answers "connection refused" at once; BatchMode stops any prompt.
export GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=3 -o StrictHostKeyChecking=yes -o UserKnownHostsFile=/dev/null"

port=$(python3 -I -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()')
dead="ssh://git@127.0.0.1:$port/example-org/example-repo.git"
echo "git version under test: $(git --version); closed port: $port"

pass=0 fail=0
ok()  { pass=$((pass+1)); echo "  ok   $*"; }
bad() { fail=$((fail+1)); echo "  FAIL $*"; }
expect() { # description, then a command that must succeed
  local d=$1; shift
  if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi
}
expect_not() {
  local d=$1; shift
  if "$@" >/dev/null 2>&1; then bad "$d"; else ok "$d"; fi
}
sha() { git ls-remote "$1" "$2" 2>/dev/null | cut -f1; }

new_case() { # name -> creates $tmp/name/{a.git,b.git,w} with one commit on main
  local d=$tmp/$1
  mkdir -p "$d"
  git init -q --bare "$d/a.git"; git init -q --bare "$d/b.git"
  git init -q -b main "$d/w"
  git -C "$d/w" commit -q --allow-empty -m c1
  git -C "$d/w" remote add origin "$d/a.git"
  case_dir=$d
}
commit() { git -C "$1" commit -q --allow-empty -m "$2"; }

echo "(a) both reachable"
new_case a; A=$case_dir/a.git; B=$case_dir/b.git; W=$case_dir/w
git -C "$W" config --add remote.origin.pushurl "$A"
git -C "$W" config --add remote.origin.pushurl "$B"
expect "push succeeds" git -C "$W" push origin main
head=$(git -C "$W" rev-parse main)
[ "$(sha "$A" refs/heads/main)" = "$head" ] && ok "first URL has the SHA" || bad "first URL has the SHA"
[ "$(sha "$B" refs/heads/main)" = "$head" ] && ok "second URL has the same SHA" || bad "second URL has the same SHA"

echo "(b) second URL (Gitea) unreachable"
new_case b; A=$case_dir/a.git; B=$case_dir/b.git; W=$case_dir/w
git -C "$W" config --add remote.origin.pushurl "$A"
git -C "$W" config --add remote.origin.pushurl "$dead"
expect_not "push exits non-zero" git -C "$W" push origin main
head=$(git -C "$W" rev-parse main)
[ "$(sha "$A" refs/heads/main)" = "$head" ] && ok "first URL (GitHub) got the commit" || bad "first URL (GitHub) got the commit"
commit "$W" c2
git -C "$W" push origin main >/dev/null 2>&1 || true
git -C "$W" config --unset-all remote.origin.pushurl
git -C "$W" config --add remote.origin.pushurl "$A"
git -C "$W" config --add remote.origin.pushurl "$B"
expect "push after the URL works" git -C "$W" push origin main
head=$(git -C "$W" rev-parse main)
[ "$(sha "$B" refs/heads/main)" = "$head" ] && ok "next push carried the missing commits to the second URL" || bad "next push carried the missing commits to the second URL"
[ "$(git -C "$A" rev-list --count main)" = 2 ] && [ "$(git -C "$B" rev-list --count main)" = 2 ] && ok "both hold both commits" || bad "both hold both commits"

echo "(c) first URL (GitHub) unreachable: the second must NOT be pushed (GATE)"
new_case c; A=$case_dir/a.git; B=$case_dir/b.git; W=$case_dir/w
git -C "$W" config --add remote.origin.pushurl "$dead"
git -C "$W" config --add remote.origin.pushurl "$B"
expect_not "push exits non-zero" git -C "$W" push origin main
if [ -z "$(sha "$B" refs/heads/main)" ]; then
  ok "second URL untouched: git stops at the first failing URL"
else
  bad "GATE FAILED: this git CONTINUES to the second URL after the first failed; the plan's property 'Gitea never holds a commit GitHub lacks' does NOT hold with this git"
fi

echo "(d) dual-push-setup.sh"
new_case d; W=$case_dir/w
GH=git@github.com:example/example-repo.git
GT=$dead
expect "dry run exits 0" "$setup" --repo "$W" --github "$GH" --gitea "$GT"
[ -z "$(git -C "$W" config --get-all remote.origin.pushurl || true)" ] && ok "dry run changed nothing" || bad "dry run changed nothing"
expect "--apply succeeds" "$setup" --repo "$W" --github "$GH" --gitea "$GT" --apply
c1=$(git -C "$W" config --list --local | sort)
expect "second --apply succeeds" "$setup" --repo "$W" --github "$GH" --gitea "$GT" --apply
c2=$(git -C "$W" config --list --local | sort)
[ "$c1" = "$c2" ] && ok "--apply is idempotent" || bad "--apply is idempotent"
[ "$(git -C "$W" config --get-all remote.origin.pushurl | paste -sd' ')" = "$GH $GT" ] && ok "order read back: GitHub then Gitea" || bad "order read back: GitHub then Gitea"
expect "--check passes on a correct setup" "$setup" --repo "$W" --github "$GH" --gitea "$GT" --check
git -C "$W" config --unset-all remote.origin.pushurl
git -C "$W" config --add remote.origin.pushurl "$GT"
git -C "$W" config --add remote.origin.pushurl "$GH"
expect_not "--check fails on wrong order" "$setup" --repo "$W" --github "$GH" --gitea "$GT" --check
git -C "$W" config --unset-all remote.origin.pushurl
git -C "$W" config --add remote.origin.pushurl "$GH"
expect_not "--check fails on a missing second URL" "$setup" --repo "$W" --github "$GH" --gitea "$GT" --check
git -C "$W" config --add remote.origin.pushurl "ssh://git:FAKE-PASSWORD-0000@127.0.0.1:$port/example-org/example-repo.git"
expect_not "--check fails on credentials in a URL" "$setup" --repo "$W" --github "$GH" --gitea "$GT" --check
git -C "$W" config --unset-all remote.origin.pushurl
git -C "$W" config --add remote.origin.pushurl "$GH"
git -C "$W" config --add remote.origin.pushurl "ssh://git@127.0.0.1/example-org/example-repo.git"
expect_not "--check fails when the Gitea URL lacks the port" "$setup" --repo "$W" --github "$GH" --gitea "ssh://git@127.0.0.1/example-org/example-repo.git"
echo "  refusals"
expect_not "refuses a non-work-tree" "$setup" --repo "$tmp/d" --github "$GH" --gitea "$GT"
expect_not "refuses a missing remote" "$setup" --repo "$W" --remote nope --github "$GH" --gitea "$GT"
expect_not "refuses credentials in --gitea" "$setup" --repo "$W" --github "$GH" --gitea "ssh://git:FAKE-PASSWORD-0000@127.0.0.1:$port/o/r.git" --apply
expect_not "refuses a token in an https GitHub URL" "$setup" --repo "$W" --github "https://FAKE-TOKEN-0000@github.com/example/example-repo.git" --gitea "$GT" --apply
expect_not "refuses http for Gitea" "$setup" --repo "$W" --github "$GH" --gitea "http://127.0.0.1:3000/example-org/example-repo.git" --apply
expect_not "refuses identical URLs" "$setup" --repo "$W" --github "$GT" --gitea "$GT" --apply
if "$setup" --repo "$W" --github "$GH" --gitea "ssh://git:FAKE-PASSWORD-0000@127.0.0.1:$port/o/r.git" 2>&1 | grep -q FAKE-PASSWORD; then
  bad "an error message leaks the password"
else
  ok "error messages do not echo credentials"
fi

echo "(e) tags"
new_case e; A=$case_dir/a.git; B=$case_dir/b.git; W=$case_dir/w
git -C "$W" config --add remote.origin.pushurl "$A"
git -C "$W" config --add remote.origin.pushurl "$B"
git -C "$W" tag -a v1 -m v1
expect "push --follow-tags succeeds" git -C "$W" push --follow-tags origin main
[ -n "$(sha "$A" refs/tags/v1)" ] && [ -n "$(sha "$B" refs/tags/v1)" ] && ok "annotated tag reached both (--follow-tags)" || bad "annotated tag reached both (--follow-tags)"
git -C "$W" tag light
expect "push --tags succeeds" git -C "$W" push --tags origin
[ -n "$(sha "$A" refs/tags/light)" ] && [ -n "$(sha "$B" refs/tags/light)" ] && ok "lightweight tag reached both (--tags)" || bad "lightweight tag reached both (--tags)"

echo
echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
