#!/usr/bin/env bash
# Offline test of the divergence-guard drop-in (role repo_sync_check). Planned, not applied.
#
# Usage: scripts/test-repo-sync-check.sh [--help]
#
# Renders the drop-in template with fake values and points both "remotes" at local bare
# repositories through a test-only render (production has no URL override: the URLs are role
# variables, the test overrides them, and the production render is checked to contain none of
# it). A recording `git` wrapper stands in for the real binary to inject failures and to record
# every child's argv. It then proves the behaviours of docs/runbooks/repo-sync-check.md and runs
# two mutation checks (an assertion must fail on a deliberately broken drop-in).
#
# What this does NOT prove: GitHub's and Gitea's real HTTP answers (rate-limit text, 404 for a
# bad token, the Basic header being accepted, redirects), the loader running it as root with
# an empty environment on node4, and real latency. Those stay live gates.
set -Eeuo pipefail

if [ "${1:-}" = -h ] || [ "${1:-}" = --help ]; then
  sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
  exit 0
fi
[ $# -eq 0 ] || { echo "usage: $0 [--help]" >&2; exit 2; }

REPO=$(cd "$(dirname "$0")/.." && pwd)
export PATH="$HOME/homelab/.venv/bin:$PATH"
W=$(mktemp -d "${TMPDIR:-/tmp}/rsc-test.XXXXXX")
trap 'rm -rf "$W"' EXIT
TPL="$REPO/ansible/roles/repo_sync_check/templates/homelab-check-repo-sync.sh.j2"
DEFAULTS="$REPO/ansible/roles/repo_sync_check/defaults/main.yml"   # the role defaults, as the role would load them
GH_TOKEN=FAKE-TOKEN-0000-GITHUB
GT_TOKEN=FAKE-TOKEN-0000-GITEA
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
: >"$W/ansible.cfg"
export ANSIBLE_CONFIG="$W/ansible.cfg"   # never reads the real vault password file

pass=0; failn=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { failn=$((failn + 1)); printf 'FAIL %s\n' "$1"; }
expect() { local d=$1; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }

g() { git -c init.defaultBranch=main -c commit.gpgsign=false -c tag.gpgsign=false "$@"; }

# ---- the recording git wrapper ----------------------------------------------------------
# $W/ctl/<side>: down | ratelimit | slow (the side is the URL's directory: gh or gt).
mkdir -p "$W/ctl" "$W/rec"
cat >"$W/git-wrapper" <<EOF
#!/bin/bash
W="$W"
url="\${@: -1}"
case "\$url" in */gh/*) side=gh;; *) side=gt;; esac
n=\$(ls "\$W/rec" | wc -l)
{ printf 'argv:'; printf ' [%s]' "\$@"; echo; printf 'parent:'; tr '\\0' ' ' </proc/\$PPID/cmdline; echo; } >"\$W/rec/\$n.\$\$"
hv="\${GIT_CONFIG_VALUE_0-}"
want=\$(printf '%s' "x-access-token:\$( [ "\$side" = gh ] && echo $GH_TOKEN || echo $GT_TOKEN)" | base64 -w0)
[ "\$hv" = "Authorization: Basic \$want" ] && echo "header-ok \$side" >>"\$W/rec/headers" || echo "header-BAD \$side" >>"\$W/rec/headers"
[ "\${GIT_CONFIG_VALUE_1-}" = false ] && echo "norediect-ok" >>"\$W/rec/headers"
mode=\$(cat "\$W/ctl/\$side" 2>/dev/null || true)
case "\$mode" in
  down) echo "fatal: unable to access '\$url': Failed to connect: Connection refused" >&2; exit 128;;
  ratelimit) echo "fatal: unable to access '\$url': The requested URL returned error: 429 rate limit" >&2; exit 128;;
  slow) exec sleep 100;;
esac
exec /usr/bin/git "\$@"
EOF
chmod 0755 "$W/git-wrapper"

# ---- render ------------------------------------------------------------------------------
# render OUT NAMES... : repos example-org/<name> with branches main (and release on r1).
render() {
  local out=$1; shift
  python3 -I - "$W" "$out" "$@" <<'PY'
import json, sys
w, out, *names = sys.argv[1:]
repos = [{"name": n, "github": f"example/{n}", "branches": ["main", "release"] if n == "r1" else ["main"]} for n in names]
vars_ = {
  "repo_sync_check_repos": repos,
  "repo_sync_check_github_url_fmt": f"file://{w}/gh/{{repo}}.git",
  "repo_sync_check_gitea_url_fmt": f"file://{w}/gt/{{repo}}.git",
  "repo_sync_check_dir": f"{w}/tokens",
  "repo_sync_check_state_dir": f"{w}/state",
  "repo_sync_check_git_bin": f"{w}/git-wrapper",
}
json.dump(vars_, open(f"{w}/vars.json", "w"))
PY
  (cd "$W" && ansible localhost -i localhost, -c local -m ansible.builtin.template \
    -a "src=$TPL dest=$out mode=0700" -e "@$DEFAULTS" -e "@$W/vars.json" >"$W/render.log" 2>&1) || { cat "$W/render.log"; return 1; }
}
mkdir -p "$W/tokens" "$W/state"; chmod 0700 "$W/tokens" "$W/state"
printf '%s\n' "$GH_TOKEN" >"$W/tokens/github.token"; printf '%s\n' "$GT_TOKEN" >"$W/tokens/gitea.token"
chmod 0600 "$W"/tokens/*

# run DROPIN: like the loader (empty environment, stdin /dev/null, 60 s kill, stderr discarded).
run() { timeout -k 2 60 env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root LC_ALL=C bash "$1" </dev/null 2>/dev/null; }

# ---- repositories ------------------------------------------------------------------------
mk() { # name: bare repos on both sides, one commit on main in both
  local n=$1
  mkdir -p "$W/gh/example" "$W/work"
  g init -q --bare "$W/gh/example/$n.git"; g init -q --bare "$W/gt/$n.git"
  g init -q "$W/work/$n"
  (cd "$W/work/$n" && echo 1 >f && g add f && g commit -qm one && g branch -M main &&
    g remote add gh "$W/gh/example/$n.git" && g remote add gt "$W/gt/$n.git" &&
    g push -q gh main && g push -q gt main)
}
commit() { (cd "$W/work/$1" && echo "$2" >>f && g commit -qam "$2"); }
push() { (cd "$W/work/$1" && g push -q "$2" "${3:-main}"); }   # push NAME gh|gt [ref]
reset_ctl() { rm -f "$W/ctl/"*; }
state_clear() { rm -f "$W/state/"*; }

# ---- assertions as functions, so that a mutated drop-in can be judged by them ------------
a_silent_once() { # drop-in: a difference is silent first, reported second
  state_clear; reset_ctl
  commit r1 a; push r1 gh
  [ -z "$(run "$1")" ] || return 1
  run "$1" | grep -q '^repo:diverged:r1|refs/heads/main differs: GitHub [0-9a-f]\{7\}, Gitea [0-9a-f]\{7\}$' || return 1
  push r1 gt   # heal for the next assertion
  [ -z "$(run "$1")" ]
}
a_token_hygiene() { # drop-in: no token in output, argv records or state
  state_clear; reset_ctl; rm -f "$W"/rec/*
  commit r1 b; push r1 gh; run "$1" >"$W/o1"; run "$1" >"$W/o2"; push r1 gt
  ! grep -rqF -e "$GH_TOKEN" -e "$GT_TOKEN" "$W/o1" "$W/o2" "$W/state" "$W"/rec/[0-9]* || return 1
  local b64; b64=$(printf '%s' "x-access-token:$GH_TOKEN" | base64 -w0)
  ! grep -rqF -e "$b64" "$W/o1" "$W/o2" "$W/state" "$W"/rec/[0-9]* || return 1
  grep -q 'header-ok gh' "$W/rec/headers" && grep -q 'header-ok gt' "$W/rec/headers" && ! grep -q BAD "$W/rec/headers"
}

NAMES=(r1 r2 r3 r4 r5)
for n in "${NAMES[@]}"; do mk "$n"; done
render "$W/dropin.sh" "${NAMES[@]}"

# 0. production render carries no test hook, parses, and is shellcheck-clean
python3 -I - "$W" <<'PY'
import json, sys
w = sys.argv[1]
json.dump({"repo_sync_check_repos": [{"name": "example-repo", "github": "example/example-repo"}],
           "repo_sync_check_gitea_url_fmt": "http://192.0.2.3:3000/example-org/{repo}.git"}, open(f"{w}/prod.json", "w"))
PY
(cd "$W" && ansible localhost -i localhost, -c local -m ansible.builtin.template \
  -a "src=$TPL dest=$W/prod.sh mode=0700" -e "@$DEFAULTS" -e "@$W/prod.json" >"$W/render.log" 2>&1) || cat "$W/render.log"
expect "production render: bash -n" bash -n "$W/prod.sh"
if command -v shellcheck >/dev/null; then expect "production render: shellcheck" shellcheck -s bash "$W/prod.sh"; else echo "skip shellcheck (not installed)"; fi
expect "production render: github URL fixed, plain git, no file:// or test path" \
  bash -c "grep -q 'GITHUB_FMT=\"https://github.com/{repo}.git\"' '$W/prod.sh' && grep -q '^GIT=\"git\"' '$W/prod.sh' && ! grep -q -e 'file://' -e '$W' -e git-wrapper '$W/prod.sh'"
expect "test render: bash -n and shellcheck" bash -c "bash -n '$W/dropin.sh' && { ! command -v shellcheck >/dev/null || shellcheck -s bash '$W/dropin.sh'; }"

# 1. equal -> silent, twice
state_clear; reset_ctl
expect "equal: silent on two runs" bash -c "$(declare -f run); W='$W'; [ -z \"\$(run '$W/dropin.sh')\" ] && [ -z \"\$(run '$W/dropin.sh')\" ]"
expect "equal: the wrapper saw both headers via the environment and no redirects" \
  bash -c "grep -q 'header-ok gh' '$W/rec/headers' && grep -q 'header-ok gt' '$W/rec/headers' && grep -q norediect-ok '$W/rec/headers' && ! grep -q BAD '$W/rec/headers'"

# 2. a push to one side: silent once, then reported, cleared on recovery
expect "push to one side: silent, then repo:diverged with both short SHAs, then silent after healing" a_silent_once "$W/dropin.sh"
expect "recovery removed the state file" test ! -e "$W/state/r1.diverged"

# 2b. the same difference keeps being reported on the third run
state_clear; commit r1 c; push r1 gh; run "$W/dropin.sh" >/dev/null; run "$W/dropin.sh" >/dev/null
expect "third run still reports it" bash -c "$(declare -f run); run '$W/dropin.sh' | grep -q '^repo:diverged:r1|'"
# a new difference (hash changes) is silent again: in flight
commit r1 d; push r1 gh
expect "a changed difference is treated as new (silent)" bash -c "$(declare -f run); [ -z \"\$(run '$W/dropin.sh')\" ]"
push r1 gt   # r1: gt now has c,d? gh has c,d; gt gets both
expect "healed again" bash -c "$(declare -f run); [ -z \"\$(run '$W/dropin.sh')\" ] && [ ! -e '$W/state/r1.diverged' ]"

# 3. missing repository
state_clear; mv "$W/gt/r2.git" "$W/gt/r2.away"
run "$W/dropin.sh" >/dev/null
expect "missing: reported on the second run" bash -c "$(declare -f run); run '$W/dropin.sh' | grep -q '^repo:missing:r2|repository example/r2 is absent on Gitea$'"
mv "$W/gt/r2.away" "$W/gt/r2.git"
expect "missing: recovery is silent and clears the state" bash -c "$(declare -f run); [ -z \"\$(run '$W/dropin.sh')\" ] && [ ! -e '$W/state/r2.missing' ]"
# not-found everywhere is a probe (a rejected token looks like that), never a false "missing"
state_clear; mv "$W/gt" "$W/gt.away"
run "$W/dropin.sh" >/dev/null; out=$(run "$W/dropin.sh")
mv "$W/gt.away" "$W/gt"
expect "not found for every repository: repo:probe, no repo:missing" bash -c "[[ '$out' == repo:probe\|* ]] && [[ '$out' != *repo:missing* ]]"

# 4. unreadable side -> repo:probe, never a divergence; GitHub rate limit; recovery
state_clear; reset_ctl; commit r3 e; push r3 gh   # a real difference exists while GitHub is limited
echo ratelimit >"$W/ctl/gh"
run "$W/dropin.sh" >/dev/null; out=$(run "$W/dropin.sh")
expect "GitHub rate limit: one repo:probe line, no divergence" bash -c "[ \$(printf '%s\n' '$out' | wc -l) -eq 1 ] && [[ '$out' == 'repo:probe|cannot compare 5 of 5 repositories: r1: GitHub refused the read'* ]]"
reset_ctl; echo down >"$W/ctl/gt"
state_clear; run "$W/dropin.sh" >/dev/null; out=$(run "$W/dropin.sh")
expect "Gitea down: repo:probe naming Gitea, no divergence" bash -c "[[ '$out' == repo:probe\|*Gitea\ unreadable* ]] && [[ '$out' != *repo:diverged* ]]"
reset_ctl
run "$W/dropin.sh" >/dev/null
expect "probe recovery is silent and clears _probe" test ! -e "$W/state/_probe"
push r3 gt
# an unreadable token file is a probe, not silence
mv "$W/tokens/github.token" "$W/tokens/github.away"; state_clear
run "$W/dropin.sh" >/dev/null; out=$(run "$W/dropin.sh"); mv "$W/tokens/github.away" "$W/tokens/github.token"
expect "missing token file: repo:probe 'token unreadable'" bash -c "[[ '$out' == repo:probe\|*GitHub\ token\ unreadable* ]]"

# 5. tags: a lightweight tag on one side; an annotated tag on both sides is equal (peeled lines)
state_clear; reset_ctl
(cd "$W/work/r4" && g tag v1) ; push r4 gh v1
run "$W/dropin.sh" >/dev/null
expect "tag-only difference: repo:diverged names the tag" bash -c "$(declare -f run); run '$W/dropin.sh' | grep -q '^repo:diverged:r4|refs/tags/v1 differs: GitHub [0-9a-f]\{7\}, Gitea ABSENT$'"
push r4 gt v1
(cd "$W/work/r4" && g tag -a v2 -m two) ; push r4 gh v2; push r4 gt v2
expect "annotated tag on both sides (peeled ^{} lines): silent" bash -c "$(declare -f run); state_clear(){ rm -f '$W'/state/*; }; state_clear; run '$W/dropin.sh' >/dev/null; [ -z \"\$(run '$W/dropin.sh')\" ]"

# 6. refs outside the list never alert: another branch, refs/pull/*
state_clear
(cd "$W/work/r5" && g branch feature && echo x >>f && g commit -qam x) ; push r5 gh feature 2>/dev/null || (cd "$W/work/r5" && g push -q gh feature)
g -C "$W/gh/example/r5.git" update-ref refs/pull/1/head "$(g -C "$W/gh/example/r5.git" rev-parse refs/heads/main)"
run "$W/dropin.sh" >/dev/null; run "$W/dropin.sh" >/dev/null
expect "branch not in the list and refs/pull/*: silent on three runs" bash -c "$(declare -f run); [ -z \"\$(run '$W/dropin.sh')\" ]"
# r1 lists 'release': a difference there is reported
state_clear; (cd "$W/work/r1" && g branch release) ; push r1 gh release
run "$W/dropin.sh" >/dev/null
expect "listed second branch is compared" bash -c "$(declare -f run); run '$W/dropin.sh' | grep -q '^repo:diverged:r1|refs/heads/release differs'"
push r1 gt release

# 7. token hygiene (output, argv of the wrapper and its parent, state files)
expect "tokens appear in no output, argv record or state file; headers arrive by environment" a_token_hygiene "$W/dropin.sh"
expect "state files are 0600 and the state directory 0700" bash -c "[ \"\$(stat -c %a '$W/state')\" = 700 ] && ! find '$W/state' -type f -perm /077 | grep -q ."

# 8. budgets: 15 repositories all diverged + a probe stay within 20 lines; five with a slow side within 45 s
big=(); for i in $(seq 1 15); do big+=("b$i"); mk "b$i"; done
render "$W/big.sh" "${big[@]}"
for n in "${big[@]}"; do commit "$n" z; push "$n" gh; done
state_clear; run "$W/big.sh" >/dev/null; lines=$(run "$W/big.sh" | wc -l)
expect "15 diverged repositories: $lines lines (limit 20)" test "$lines" -le 20 -a "$lines" -eq 15
for n in "${big[@]}"; do push "$n" gt; done
state_clear; reset_ctl; echo slow >"$W/ctl/gt"
start=$(date +%s); run "$W/dropin.sh" >"$W/slow.out"; el=$(( $(date +%s) - start ))
expect "five repositories with a hanging Gitea: finished in ${el}s (limit 45), silent on the first run" test "$el" -lt 45 -a ! -s "$W/slow.out"
reset_ctl
leftover=$(find "$W/state" -name 'run.*' | wc -l)
expect "no work directory left behind" test "$leftover" -eq 0

# 9. concurrent runs: the lock serialises, state stays one hash
state_clear; commit r1 y; push r1 gh
( run "$W/dropin.sh" >/dev/null & run "$W/dropin.sh" >/dev/null & wait )
expect "two overlapping runs leave a single, well-formed state file" bash -c "[ \$(wc -l <'$W/state/r1.diverged') -eq 1 ] && [ \$(wc -c <'$W/state/r1.diverged') -eq 65 ]"
push r1 gt

# 10. mutation checks: the assertions must catch a broken drop-in
# shellcheck disable=SC2016  # the patterns are literal text of the drop-in
sed 's/\[ "$prev" = "$2" \] && return 0/return 0/' "$W/dropin.sh" >"$W/mut1.sh"
# shellcheck disable=SC2016
sed 's|"$GIT" ls-remote|"$GIT" -c "http.extraHeader=Authorization: Basic $b64" ls-remote|' "$W/dropin.sh" >"$W/mut2.sh"
cmp -s "$W/dropin.sh" "$W/mut1.sh" && bad "mutation 1 did not change the file"
cmp -s "$W/dropin.sh" "$W/mut2.sh" && bad "mutation 2 did not change the file"
if ( a_silent_once "$W/mut1.sh" ) 2>/dev/null; then bad "MUTATION 1 SURVIVED: a drop-in without the two-run rule passed the silent-once assertion"; else ok "mutation 1 (two-run rule removed) is caught by the silent-once assertion"; fi
if ( a_token_hygiene "$W/mut2.sh" ) 2>/dev/null; then bad "MUTATION 2 SURVIVED: a token in argv passed the hygiene assertion"; else ok "mutation 2 (token in argv) is caught by the hygiene assertion"; fi

printf '\n%d passed, %d failed\n' "$pass" "$failn"
[ "$failn" -eq 0 ]
