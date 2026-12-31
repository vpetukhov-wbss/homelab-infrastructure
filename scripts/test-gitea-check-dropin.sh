#!/usr/bin/env bash
# Tests the Gitea homelab-check drop-in (role gitea, templates/homelab-check-gitea.sh.j2)
# against fixture SQLite databases in the Gitea 1.22 and 28.x shapes. No root, no Docker;
# a throwaway HTTP server on 127.0.0.1 stands in for /api/healthz.
set -Eeuo pipefail

usage() {
  cat <<'USAGE'
Usage: scripts/test-gitea-check-dropin.sh
  Renders the drop-in with the Ansible template module, builds fixture databases and
  checks every alert key, the silent cases, the fail-loud cases and the read-only
  behaviour against a locked database. Takes about 40 s; exits non-zero on any failure.
USAGE
}
case "${1:-}" in -h|--help) usage; exit 0 ;; '') ;; *) usage >&2; exit 2 ;; esac

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SRC="$REPO/ansible/roles/gitea/templates/homelab-check-gitea.sh.j2"
VENV="$HOME/homelab/.venv/bin"
# Only the rendering uses the controller venv; the drop-in runs with the system python3
# and curl, as it will on the node.
PATH="$VENV:$PATH" command -v ansible >/dev/null || { echo "need ansible (controller venv)" >&2; exit 2; }
T=$(mktemp -d "${TMPDIR:-/tmp}/gitea-check-dropin-test.XXXXXX")
SRV=
cleanup() { [ -z "$SRV" ] || kill "$SRV" 2>/dev/null || true; rm -rf -- "$T"; }
trap cleanup EXIT
pass=0; fail=0
ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1${2:+: $2}"; }
expect() { local n=$1; shift; if "$@"; then ok "$n"; else bad "$n"; fi; }

# Health endpoint: answers 200 on a free port; a second, closed port for the failing case.
cat > "$T/srv.py" <<'PY'
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(b"{}")
    def log_message(self, *a): pass
s = http.server.HTTPServer(("127.0.0.1", 0), H)
open(sys.argv[1], "w").write(str(s.server_port))
s.serve_forever()
PY
python3 "$T/srv.py" "$T/port" & SRV=$!
for _ in $(seq 1 50); do [ -s "$T/port" ] && break; sleep 0.1; done
PORT=$(cat "$T/port")
CLOSED=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')

render() { # out db url runner_check
  PATH="$VENV:$PATH" ANSIBLE_LOCAL_TEMP="$T/ans" ANSIBLE_REMOTE_TEMP="$T/ans" ansible localhost -i localhost, -c local \
    -m ansible.builtin.template -a "src=$SRC dest=$1" \
    -e ansible_python_interpreter=auto_silent -e "gitea_monitor_db=$2 gitea_monitor_health_url=$3 gitea_monitor_runner_offline=$4 wg_overlay_ip=192.0.2.3 gitea_http_port=3000 stack_dir=/nonexistent" >/dev/null
}
OKURL="http://127.0.0.1:$PORT/api/healthz"

fixture() { # path shape(122|28) mode(delete|wal) [skip]  [bodies via python below]
  python3 -I - "$@" <<'PY'
import sqlite3, sys
path, shape, mode, *skip = sys.argv[1:]
con = sqlite3.connect(path)
con.execute(f"PRAGMA journal_mode={mode}")
job_extra = ", is_reusable_caller INTEGER NOT NULL DEFAULT 0" if shape == "28" else ""
run_extra = ", is_disabled INTEGER NOT NULL DEFAULT 0" if shape == "28" else ""
if "nojobs" not in skip:
    con.execute(f"CREATE TABLE action_run_job (id INTEGER PRIMARY KEY, status INTEGER, started INTEGER, stopped INTEGER, updated INTEGER{job_extra})")
if "norunners" not in skip:
    last = "" if "nolastonline" in skip else "last_online INTEGER, "
    con.execute(f"CREATE TABLE action_runner (id INTEGER PRIMARY KEY, name TEXT, {last}last_active INTEGER, deleted INTEGER{run_extra})")
con.commit(); con.close()
PY
}
sql() { python3 -I -c 'import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute(sys.argv[2]); c.commit()' "$1" "$2"; }
now() { date +%s; }
out() { bash "$T/dropin.sh" 2>/dev/null; }
silent() { [ -z "$(out)" ]; }
reports() { out | grep -q -F -- "$1|"; }

for shape in 122 28; do
  echo "== schema shape $shape"
  DB="$T/g$shape.db"; rm -f "$DB"*
  fixture "$DB" "$shape" delete
  render "$T/dropin.sh" "$DB" "$OKURL" true
  expect "[$shape] no runners, empty tables: silent" silent
  N=$(now)
  sql "$DB" "INSERT INTO action_runner(name,last_online,last_active,deleted) VALUES('r',$((N - 3000)),0,NULL)"
  expect "[$shape] stale runner: ci:runner-offline" reports ci:runner-offline
  render "$T/dropin-off.sh" "$DB" "$OKURL" false
  expect "[$shape] runner check not enabled (default): silent" test -z "$(bash "$T/dropin-off.sh" 2>/dev/null)"
  sql "$DB" "UPDATE action_runner SET last_online=$((N - 10))"
  expect "[$shape] runner seen 10 s ago: silent" silent
  sql "$DB" "UPDATE action_runner SET last_online=$((N - 3000)), deleted=$((N - 5))"
  expect "[$shape] stale but deleted runner: silent" silent
  if [ "$shape" = 28 ]; then
    sql "$DB" "UPDATE action_runner SET deleted=NULL, is_disabled=1"
    expect "[28] stale but disabled runner: silent" silent
  fi
  sql "$DB" "DELETE FROM action_runner"
  sql "$DB" "INSERT INTO action_runner(name,last_online,last_active,deleted) VALUES('r',$((N - 3000)),0,NULL),('s',$((N - 5)),0,NULL)"
  expect "[$shape] one stale, one online runner: silent" silent

  sql "$DB" "INSERT INTO action_run_job(status,updated) VALUES(5,$((N - 600)))"
  expect "[$shape] waiting job 10 min old: silent" silent
  sql "$DB" "UPDATE action_run_job SET updated=$((N - 1200))"
  expect "[$shape] waiting job 20 min old: ci:queue" reports ci:queue
  sql "$DB" "UPDATE action_run_job SET status=9"
  expect "[$shape] job in status 9 (needs unfinished) 20 min old: silent" silent
  sql "$DB" "UPDATE action_run_job SET status=6"
  expect "[$shape] running job 20 min old: silent" silent
  if [ "$shape" = 28 ]; then
    sql "$DB" "UPDATE action_run_job SET status=5, is_reusable_caller=1"
    expect "[28] waiting reusable-workflow caller row: silent" silent
  fi
  sql "$DB" "DELETE FROM action_run_job"
  for i in 1 2 3 4; do sql "$DB" "INSERT INTO action_run_job(status,updated) VALUES(2,$((N - i * 60)))"; done
  for i in 5 6 7 8 9 10; do sql "$DB" "INSERT INTO action_run_job(status,updated) VALUES(1,$((N - i * 60)))"; done
  expect "[$shape] 4 of 10 failed: silent" silent
  sql "$DB" "UPDATE action_run_job SET status=2 WHERE updated=$((N - 300))"
  expect "[$shape] 5 of 10 failed: ci:failures" reports ci:failures
  sql "$DB" "UPDATE action_run_job SET updated=updated-7200"
  expect "[$shape] failures older than an hour: silent" silent
  sql "$DB" "DELETE FROM action_run_job"
  for i in 1 2 3 4 5; do sql "$DB" "INSERT INTO action_run_job(status,updated) VALUES(2,$((N - i * 60)))"; done
  for i in 6 7 8 9 10 11 12; do sql "$DB" "INSERT INTO action_run_job(status,updated) VALUES(1,$((N - i * 60)))"; done
  expect "[$shape] failures older than the newest 10 do not count" test "$(out | grep -c ci:failures)" -eq 1

  # Cancelled jobs are finished jobs: they stay in the sample of the newest 10 and dilute
  # it. 6 cancelled newest + 6 older failures: only 4 failures fall in the sample (silent);
  # were cancelled left out, all 6 failures would count.
  sql "$DB" "DELETE FROM action_run_job"
  for i in 1 2 3 4 5 6; do sql "$DB" "INSERT INTO action_run_job(status,updated) VALUES(3,$((N - i * 60)))"; done
  for i in 7 8 9 10 11 12; do sql "$DB" "INSERT INTO action_run_job(status,updated) VALUES(2,$((N - i * 60)))"; done
  expect "[$shape] 6 cancelled newest dilute the sample (4 failures of 10): silent" silent
  # The message reports the sample size: 5 cancelled + 5 failed is "5 of the last 10".
  sql "$DB" "DELETE FROM action_run_job"
  for i in 1 2 3 4 5; do sql "$DB" "INSERT INTO action_run_job(status,updated) VALUES(3,$((N - i * 60)))"; done
  for i in 6 7 8 9 10; do sql "$DB" "INSERT INTO action_run_job(status,updated) VALUES(2,$((N - i * 60)))"; done
  expect "[$shape] 5 failed among 5 cancelled: ci:failures counts the whole sample" bash -c "bash '$T/dropin.sh' 2>/dev/null | grep -q 'ci:failures|5 of the last 10 '"
  # Skipped jobs (status 4) are not finished: they neither dilute nor count.
  sql "$DB" "DELETE FROM action_run_job"
  for i in 1 2 3 4 5 6; do sql "$DB" "INSERT INTO action_run_job(status,updated) VALUES(4,$((N - i * 60)))"; done
  for i in 7 8 9 10 11; do sql "$DB" "INSERT INTO action_run_job(status,updated) VALUES(2,$((N - i * 60)))"; done
  expect "[$shape] skipped jobs do not dilute the sample: ci:failures" reports ci:failures

  # The queue limit is 15 min = 900 s; probe both sides with a margin for the run time.
  sql "$DB" "DELETE FROM action_run_job"
  sql "$DB" "INSERT INTO action_run_job(status,updated) VALUES(5,$(( $(now) - 895 )))"
  expect "[$shape] waiting job 895 s old: silent" silent
  sql "$DB" "UPDATE action_run_job SET updated=$(( $(now) - 905 ))"
  expect "[$shape] waiting job 905 s old: ci:queue" reports ci:queue

  sql "$DB" "DELETE FROM action_run_job"
  sql "$DB" "INSERT INTO action_run_job(status,updated) VALUES(10,$N)"
  expect "[$shape] unknown status 10 (just above the known 0-9): gitea:probe" reports gitea:probe
  sql "$DB" "DELETE FROM action_run_job"
  sql "$DB" "INSERT INTO action_run_job(status,updated) VALUES(12,$N)"
  expect "[$shape] unknown status 12: gitea:probe" reports gitea:probe
  sql "$DB" "UPDATE action_run_job SET status=NULL"
  expect "[$shape] NULL status: gitea:probe" reports gitea:probe
  sql "$DB" "DELETE FROM action_run_job"

  fixture "$T/t.db" "$shape" delete nojobs; rm -f "$T/t.db"
  rm -f "$T/m.db"; fixture "$T/m.db" "$shape" delete nojobs
  render "$T/d2.sh" "$T/m.db" "$OKURL" true
  expect "[$shape] missing table: gitea:probe names it" bash -c "bash '$T/d2.sh' 2>/dev/null | grep -q 'gitea:probe|.*action_run_job'"
  rm -f "$T/m.db"; fixture "$T/m.db" "$shape" delete nolastonline
  expect "[$shape] missing column: gitea:probe names it" bash -c "bash '$T/d2.sh' 2>/dev/null | grep -q 'gitea:probe|.*last_online'"
  render "$T/d3.sh" "$T/absent.db" "$OKURL" true
  expect "[$shape] file absent: gitea:probe" bash -c "bash '$T/d3.sh' 2>/dev/null | grep -q '^gitea:probe|'"
  echo "not a database, just text" > "$T/junk.db"
  render "$T/d4.sh" "$T/junk.db" "$OKURL" true
  expect "[$shape] not a database: gitea:probe" bash -c "bash '$T/d4.sh' 2>/dev/null | grep -q '^gitea:probe|'"
done

echo "== health"
DB="$T/h.db"; fixture "$DB" 28 delete
render "$T/dh.sh" "$DB" "http://127.0.0.1:$CLOSED/api/healthz" true
expect "closed port: gitea:health (two tries)" bash -c "bash '$T/dh.sh' 2>/dev/null | grep -q '^gitea:health|'"

echo "== read-only open"
# An abandoned WAL (the writer died without closing): a read-write connection would
# checkpoint it and delete the -wal/-shm files on close. mode=ro must leave every byte.
DB="$T/w.db"; rm -f "$DB"*
python3 -I - "$DB" <<'PY'
import os, sqlite3, sys
c = sqlite3.connect(sys.argv[1], isolation_level=None)
c.execute("PRAGMA journal_mode=wal")
c.execute("PRAGMA wal_autocheckpoint=0")
c.execute("CREATE TABLE action_run_job (id INTEGER PRIMARY KEY, status INTEGER, started INTEGER, stopped INTEGER, updated INTEGER, is_reusable_caller INTEGER NOT NULL DEFAULT 0)")
c.execute("CREATE TABLE action_runner (id INTEGER PRIMARY KEY, name TEXT, last_online INTEGER, last_active INTEGER, deleted INTEGER, is_disabled INTEGER NOT NULL DEFAULT 0)")
c.execute("INSERT INTO action_runner(name,last_online,deleted) VALUES('r', 1, NULL)")
os._exit(0)
PY
render "$T/dw.sh" "$DB" "$OKURL" true
snap() { ( cd "$T" && sha256sum w.db w.db-wal 2>/dev/null; find . -maxdepth 1 -name 'w.db*' -printf '%s %f\n' | sort ); }
before=$(snap)
res=$(bash "$T/dw.sh" 2>/dev/null || true)
expect "abandoned WAL: the data is still read (stale runner reported)" grep -q '^ci:runner-offline|' <<<"$res"
expect "abandoned WAL: database, -wal and -shm are byte-for-byte unchanged" test "$before" = "$(snap)"

echo "== locked database"
for mode in delete wal; do
  DB="$T/l-$mode.db"; fixture "$DB" 28 "$mode"
  N=$(now)
  sql "$DB" "INSERT INTO action_runner(name,last_online,deleted) VALUES('r',$((N - 3000)),NULL)"
  render "$T/dl.sh" "$DB" "$OKURL" true
  # A writer holds its lock (journal mode $mode) for the whole probe.
  python3 -I - "$DB" "$T/locked" <<'PY' &
import sqlite3, sys, time
c = sqlite3.connect(sys.argv[1], isolation_level=None)
c.execute("BEGIN IMMEDIATE")
c.execute("INSERT INTO action_run_job(status,updated) VALUES(6,1)")
open(sys.argv[2], "w").close()
time.sleep(30)
PY
  LOCKER=$!
  for _ in $(seq 1 50); do [ -e "$T/locked" ] && break; sleep 0.1; done
  before=$(find "$T" -maxdepth 1 -name "l-$mode.db*" -printf '%f %s\n' | sort | tr '\n' ' ')
  start=$SECONDS; res=$(bash "$T/dl.sh" 2>/dev/null || true); took=$((SECONDS - start))
  after=$(find "$T" -maxdepth 1 -name "l-$mode.db*" -printf '%f %s\n' | sort | tr '\n' ' ')
  kill "$LOCKER" 2>/dev/null || true; wait "$LOCKER" 2>/dev/null || true; rm -f "$T/locked"
  expect "[$mode] write lock held by another connection: still reads the data (took ${took}s)" grep -q '^ci:runner-offline|' <<<"$res"
  expect "[$mode] reading under the lock does not wait (took ${took}s)" test "$took" -le 4
  expect "[$mode] the probe wrote nothing to the database files" test "$before" = "$after"
done
# An exclusive lock (a writer in its commit) blocks readers of a rollback-journal database:
# the probe must give up in seconds and say so, not hang.
DB="$T/x.db"; fixture "$DB" 28 delete
render "$T/dx.sh" "$DB" "$OKURL" true
python3 -I - "$DB" "$T/locked" <<'PY' &
import sqlite3, sys, time
c = sqlite3.connect(sys.argv[1], isolation_level=None)
c.execute("BEGIN EXCLUSIVE")
open(sys.argv[2], "w").close()
time.sleep(30)
PY
LOCKER=$!
for _ in $(seq 1 50); do [ -e "$T/locked" ] && break; sleep 0.1; done
start=$SECONDS; res=$(bash "$T/dx.sh" 2>/dev/null || true); took=$((SECONDS - start))
kill "$LOCKER" 2>/dev/null || true; wait "$LOCKER" 2>/dev/null || true
expect "exclusive lock: gives up within seconds (took ${took}s)" test "$took" -le 6
expect "exclusive lock: says gitea:probe" grep -q '^gitea:probe|' <<<"$res"

echo "---"; echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
