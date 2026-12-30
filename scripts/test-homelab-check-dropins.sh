#!/usr/bin/env bash
# Tests the homelab-check drop-in loader (role alerts) without root, network or Docker.
# The role template is rendered into a sandbox (state, alert sender and drop-in directory
# are render-time variables), the loader runs against drop-ins written here, and a stub
# records what would have been sent to ntfy. A second render with the production values
# proves that the sandbox render differs from production in those variables only.
set -Eeuo pipefail

usage() {
  cat <<'USAGE'
Usage: scripts/test-homelab-check-dropins.sh [--keep]
  Renders ansible/roles/alerts/templates/homelab-check.sh.j2 and exercises the drop-in
  loader (K3 contract) in a sandbox. Takes about 30 s; exits non-zero on any failure.
  --keep   keep the sandbox directory (its path is printed)
USAGE
}
KEEP=0
case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  --keep) KEEP=1 ;;
  '') ;;
  *) usage >&2; exit 2 ;;
esac

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
ROLE="$REPO/ansible/roles/alerts"
PY=python3
[ -x "$HOME/homelab/.venv/bin/python" ] && PY="$HOME/homelab/.venv/bin/python"
"$PY" -c 'import jinja2, yaml' 2>/dev/null || { echo "need python3 with jinja2 and yaml" >&2; exit 2; }

T=$(mktemp -d "${TMPDIR:-/tmp}/homelab-check-loader-test.XXXXXX")
if [ "$KEEP" -eq 1 ]; then echo "sandbox: $T"; else trap 'rm -rf -- "$T"' EXIT; fi
ME=$(id -u)
pass=0; fail=0

render() { # outfile [var=value ...]: render the check from the role defaults plus overrides
  local out=$1; shift
  "$PY" - "$ROLE" "$out" "$@" <<'PYEOF'
import sys, yaml, jinja2
role, out, *pairs = sys.argv[1:]
v = yaml.safe_load(open(f"{role}/defaults/main.yml"))
v["alerts_age_checks"] = []  # a host-dependent expression in the defaults
v["inventory_hostname"] = "testhost"
for p in pairs:
    k, _, val = p.partition("=")
    v[k] = int(val) if val.isdigit() else val
env = jinja2.Environment(trim_blocks=True, keep_trailing_newline=True, undefined=jinja2.StrictUndefined)
open(out, "w").write(env.from_string(open(f"{role}/templates/homelab-check.sh.j2").read()).render(**v))
PYEOF
}

ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1${2:+: $2}"; }
expect() { # name; the rest is a test command
  local n=$1; shift
  if "$@"; then ok "$n"; else bad "$n"; fi
}

# Sandbox layout: bin (stubs), state, d (drop-ins), alerts.log
mkdir -p "$T/bin"
for c in docker systemctl smartctl journalctl wg; do printf '#!/bin/sh\nexit 0\n' > "$T/bin/$c"; done
printf '#!/bin/sh\nexit 0\n' > "$T/bin/ip"   # wg1 "up", no peers
cat > "$T/alert" <<'STUB'
#!/bin/sh
[ -f "$SANDBOX/alert_fail" ] && exit 1
printf '%s|%s\n' "$1" "$2" >> "$SANDBOX/alerts.log"
STUB
chmod +x "$T"/bin/* "$T/alert"
export SANDBOX=$T

render "$T/check.sh" "alerts_state_dir=$T/state" "alerts_alert_cmd=$T/alert" "alerts_dropin_dir=$T/d" \
  "alerts_dropin_owner_uid=$ME" alerts_dropin_timeout_s=2 alerts_dropin_budget_s=5 alerts_dropin_max_kib=4 alerts_dropin_max_lines=5
# A budget smaller than two full timeouts: the clamp of a drop-in's timeout to what is left.
render "$T/check-clamp.sh" "alerts_state_dir=$T/state" "alerts_alert_cmd=$T/alert" "alerts_dropin_dir=$T/d" \
  "alerts_dropin_owner_uid=$ME" alerts_dropin_timeout_s=4 alerts_dropin_budget_s=5 alerts_dropin_max_kib=4 alerts_dropin_max_lines=5
render "$T/check-prod.sh"
render "$T/check-prod-2.sh" alerts_dropin_timeout_s=60

# The sandbox render must differ from production in the paths and limits only.
strip() { grep -v -E '^(STATE|ALERT_CMD|DROPIN_[A-Z_]+)=' "$1"; }
expect "render: sandbox and production differ only in the injected variables" \
  diff <(strip "$T/check.sh") <(strip "$T/check-prod.sh") >/dev/null
expect "render: production keeps the real paths and a root-owned drop-in" \
  grep -q -x -e 'DROPIN_DIR="/etc/homelab-check.d"' -e 'DROPIN_UID=0' -e 'STATE="/var/lib/homelab-check"' -e 'ALERT_CMD="/usr/local/sbin/homelab-alert"' "$T/check-prod.sh"
expect "render: production budget 150 s, per-drop-in 60 s, below TimeoutStartSec=240" \
  grep -q -x -e 'DROPIN_TIMEOUT=60' -e 'DROPIN_BUDGET=150' "$T/check-prod.sh"
expect "render: bash -n" bash -n "$T/check.sh"
if command -v shellcheck >/dev/null; then expect "render: shellcheck" shellcheck -s bash -S warning "$T/check-prod.sh"; fi

reset() { rm -rf "$T/state" "$T/d" "$T/alerts.log" "$T/alert_fail" "$T/PWNED"; mkdir -p "$T/d"; chmod 700 "$T/d"; : > "$T/alerts.log"; }
dropin() { # name: body from stdin
  cat > "$T/d/$1.sh"; chmod 700 "$T/d/$1.sh"
}
run() { PATH="$T/bin:$PATH" MAX_DISK_PCT=100 bash "$T/check.sh" 2>/dev/null; }
# What was sent, without the wg1 noise of the stubs.
sent() { grep -v 'wg1' "$T/alerts.log" || true; }
has() { sent | grep -q -F -- "$1"; }
count() { sent | grep -c -F -- "$1" || true; }

reset; run
expect "missing directory (empty dir below): nothing sent" test -z "$(sent)"
reset; rmdir "$T/d"; run
expect "absent directory: nothing sent" test -z "$(sent)"
reset; run; run
expect "empty directory: nothing sent" test -z "$(sent)"

reset
dropin a <<'D'
echo 't:one|first problem'
echo 't:two|second problem'
D
run
expect "two problems from one drop-in: two alerts" test "$(count 't:')" -eq 2
run
expect "same problems next run: no new alert" test "$(count 't:')" -eq 2
dropin a <<'D'
echo 't:one|first problem'
D
run
expect "one problem gone: one recovered" test "$(count 'recovered: testhost')" -eq 0
expect "one problem gone: recovered sent for t:two" has 'Recovered: second problem'
dropin a <<'D'
exit 0
D
run
expect "all gone: recovered for t:one" has 'Recovered: first problem'

reset
dropin a <<'D'
echo 't:dup|same'
echo 't:dup|same'
D
run
expect "same key twice: exactly one alert line" test "$(sent | grep -c '^testhost: same|')" -eq 1

reset
dropin a <<'D'
echo 'no separator here'
echo 'bad/key|x'
echo '..|dots'
echo 'ok:key|fine'
D
run
expect "malformed lines: dropin:a raised" has 'a.sh printed 3 line(s)'
expect "malformed lines: the valid line is still reported" has 'testhost: fine|fine'
expect "malformed lines: no state file escaped" test -z "$(find "$T" -name '*dots*' -o -name 'bad*' | head -1)"

reset
dropin a <<'D'
exit 3
D
run
expect "non-zero exit and no output: dropin:a" has 'a.sh exited with status 3 and printed nothing'
reset
dropin a <<'D'
echo 'x:y|printed and then failed'
exit 3
D
run
expect "non-zero exit with output: exit status ignored" test "$(count 'a.sh exited')" -eq 0
expect "non-zero exit with output: output used" has 'printed and then failed'

reset
dropin a <<'D'
(sleep 30) &
sleep 30
D
dropin b <<'D'
echo 'b:ran|the rest still runs'
D
start=$SECONDS; run; took=$((SECONDS - start))
expect "hang with a background child: stopped within the timeout (took ${took}s)" test "$took" -le 8
expect "hang: dropin:a raised" has 'a.sh did not finish in 2 s'
expect "hang: the next drop-in still ran" has 'the rest still runs'

reset
for n in a b c; do dropin $n <<'D'
sleep 30
D
done
dropin d <<'D'
echo 'd:late|never reached'
D
start=$SECONDS; run; took=$((SECONDS - start))
expect "budget: total bounded (took ${took}s of 5 s budget)" test "$took" -le 9
expect "budget: later drop-in skipped with a reason" has 'was not run: the 5 s budget'

reset
dropin a <<'D'
yes 'f:flood|AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
D
dropin b <<'D'
echo 'b:ran|after the flood'
D
run
expect "flood: output ignored, dropin:a raised" has 'a.sh wrote more than 4 KiB'
expect "flood: nothing of it sent as a key" test "$(count 'f:flood')" -eq 0
expect "flood: the rest still ran" has 'after the flood'
reset
dropin a <<'D'
for i in 1 2 3 4 5 6 7 8; do echo "l:$i|line $i"; done
D
run
expect "many lines: capped at 5 plus dropin:a" test "$(sent | grep -c '^testhost: line')" -eq 5
expect "many lines: dropin:a says so" has 'more than 5 lines'

reset
dropin a <<'D'
echo 'k:1|safe'
D
chmod 770 "$T/d/a.sh"; run
expect "group-writable drop-in refused" has 'a.sh is not owned by root or is writable by others'
expect "group-writable drop-in not run" test "$(count 'safe')" -eq 0
reset
dropin a <<'D'
echo 'k:1|safe'
D
chmod 702 "$T/d/a.sh"; run
expect "world-writable drop-in refused" has 'is writable by others'
reset
dropin a <<'D'
echo 'k:1|safe'
D
sed -i "s/^DROPIN_UID=.*/DROPIN_UID=$((ME + 1))/" "$T/check.sh"; run
expect "wrong owner refused (the directory check fires first; the file branch needs root to test)" has 'not a root-owned directory'
sed -i "s/^DROPIN_UID=.*/DROPIN_UID=$ME/" "$T/check.sh"
reset
ln -s /etc/hostname "$T/d/link.sh"; run
expect "symlink refused" has 'link.sh is not a regular file'
reset; chmod 777 "$T/d"; run
expect "writable directory refused" has 'not a root-owned directory or is writable'
# Group-writable is enough to plant a script: the mask must cover the group bit too.
reset; dropin a <<'D'
echo 'k:1|safe'
D
chmod 775 "$T/d"; run
expect "group-writable directory refused" has 'not a root-owned directory or is writable'
expect "group-writable directory: nothing in it ran" test "$(count 'safe')" -eq 0
chmod 700 "$T/d"

# A drop-in that ignores TERM is killed by the follow-up KILL (timeout exits 137, not 124);
# either way it is a timeout, not "exited with status 137".
reset
dropin a <<'D'
trap '' TERM
sleep 30
D
start=$SECONDS; run; took=$((SECONDS - start))
expect "drop-in ignoring TERM: stopped by KILL (took ${took}s)" test "$took" -le 8
expect "drop-in ignoring TERM: reported as a timeout" has 'a.sh did not finish in 2 s'
expect "drop-in ignoring TERM: not reported as an exit status" test "$(count 'exited with status')" -eq 0

# The caller's environment never reaches a drop-in (it could carry tokens or steer tools).
reset
dropin a <<'D'
echo "e:env|[${HOMELAB_TEST_SENTINEL:-unset}] [${HOME}] [${LC_ALL}]"
D
HOMELAB_TEST_SENTINEL=leaked run
expect "environment: the caller's variable is absent" has '[unset]'
expect "environment: HOME and LC_ALL are the loader's fixed values" has '[/root] [C]'

# The per-drop-in timeout is clamped to what is left of the budget: with 4 s per drop-in
# and a 5 s budget, two hangs take about 5 s, not 8.
reset
for n in a b; do dropin $n <<'D'
sleep 30
D
done
start=$SECONDS; PATH="$T/bin:$PATH" MAX_DISK_PCT=100 bash "$T/check-clamp.sh" 2>/dev/null; took=$((SECONDS - start))
expect "budget clamp: two hangs end within the budget plus margin (took ${took}s, unclamped 8 s)" test "$took" -le 6

reset
cat > "$T/d/a.sh" <<'D'
printf 'm:meta|$(touch @PWNED@) `touch @PWNED@` "q" '"'"'s'"'"' a|b @/etc/hostname ; rm -rf / \033[31mred\r\n'
printf 'm:two|line one\nsecond line without a separator\n'
D
sed -i "s#@PWNED@#$T/PWNED#g" "$T/d/a.sh"
chmod 700 "$T/d/a.sh"; run
expect "metacharacters: nothing executed" test ! -e "$T/PWNED"
msgline=$(grep -F 'testhost: ' "$T/alerts.log" | head -1)
# shellcheck disable=SC2016  # the literal text is the point
expect "metacharacters: shell syntax arrives as inert text" grep -q -F '$(touch' <<<"$msgline"
expect "metacharacters: a | inside the message is kept" grep -q -F 'a|b' <<<"$msgline"
expect "metacharacters: the escape byte and CR are gone" test -z "$(LC_ALL=C grep -c -P '[\x00-\x08\x0b-\x1f\x7f]' "$T/alerts.log" | grep -v '^0$')"
expect "newline in a message: the second line is a malformed line" has 'printed 1 line(s)'
long=$(printf 'x%.0s' $(seq 1 400))
reset
dropin a <<D
echo "m:long|$long"
D
run
expect "message truncated to 300 characters" test "$(sent | head -1 | awk -F'|' '{print length($2)}')" -eq 300

# What a failed drop-in had open stays open: a hang is not "recovered".
reset
dropin a <<'D'
echo 'h:keep|a standing problem'
D
run
dropin a <<'D'
sleep 30
D
run
expect "failing drop-in: its open problem is not recovered" test "$(count 'Recovered')" -eq 0
dropin a <<'D'
exit 0
D
run
expect "drop-in healthy again: recovered, once" test "$(sent | grep -c '^testhost recovered: a standing problem|')" -eq 1
expect "drop-in healthy again: dropin:a recovered too" has 'Recovered: a.sh did not finish'

# An alert that could not be sent is retried on the next run (existing behaviour kept).
reset
dropin a <<'D'
echo 'r:retry|send me'
D
touch "$T/alert_fail"; rc=0; PATH="$T/bin:$PATH" MAX_DISK_PCT=100 bash "$T/check.sh" 2>/dev/null || rc=$?
expect "failed send: exit status 1" test "$rc" -eq 1
rm -f "$T/alert_fail"; run
expect "failed send: sent on the next run" has 'send me'

echo "---"; echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
