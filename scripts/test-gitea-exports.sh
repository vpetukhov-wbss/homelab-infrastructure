#!/bin/bash
# Offline test of the node_exports script (role node_exports): renders the template and
# runs it against stub `docker`/`sqlite3` commands in a temporary directory. It proves the
# publication policy: a failed Gitea dump neither rotates `current` into `previous` nor
# loses the last good zip (also after two failures in a row), sets FAILED_AT, exits
# non-zero, and a later success clears the marker. Touches nothing outside the temp dir.
# shellcheck disable=SC2016  # the single-quoted bash -c bodies expand their own $0..$3
set -Eeuo pipefail

usage() {
  cat <<'USAGE'
Usage: scripts/test-gitea-exports.sh [--keep]
  Needs ansible (for the template rendering) on PATH, python3, rsync-free. --keep leaves
  the temp directory for inspection. Exit 0 = every case passed.
USAGE
}
KEEP=0
case "${1:-}" in -h|--help) usage; exit 0 ;; --keep) KEEP=1 ;; '') ;; *) usage >&2; exit 2 ;; esac

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"
cleanup() { if [ "$KEEP" -eq 1 ]; then echo "kept: $T"; else rm -rf "$T"; fi; }
trap cleanup EXIT

mkdir -p "$T/data/exports" "$T/sqlite" "$T/store" "$T/bin" "$T/fx" "$T/data/backups"
ME="$(id -un)"

# Fixture: a real (tiny) dump zip and the answers the stubs give.
( cd "$T/fx" && mkdir -p z && printf '[server]\n' > z/app.ini && printf 'CREATE TABLE t(a);\n' > z/gitea-db.sql \
  && python3 -I -c 'import sys,zipfile; z=zipfile.ZipFile("dump-good.zip","w"); [z.write("z/"+n,n) for n in ("app.ini","gitea-db.sql")]; z.close()' )
# Bad dumps the validity check must refuse: no database inside, and a flipped content byte
# (members are stored uncompressed, so the byte is in the data and the CRC no longer fits).
( cd "$T/fx" && python3 -I - <<'PY'
import zipfile
with zipfile.ZipFile("dump-noapp.zip", "w") as z:
    z.write("z/app.ini", "app.ini")
with zipfile.ZipFile("dump-nodb.zip", "w") as z:
    z.write("z/gitea-db.sql", "gitea-db.sql")
data = open("dump-good.zip", "rb").read()
at = data.index(b"CREATE TABLE")
open("dump-flip.zip", "wb").write(data[:at] + b"X" + data[at + 1:])
PY
)
printf 'ssh/ssh_host_ed25519_key\n' > "$T/fx/ssh.list"
mkdir -p "$T/fx/sshroot/ssh" && : > "$T/fx/sshroot/ssh/ssh_host_ed25519_key"
tar -C "$T/fx/sshroot" -cf "$T/fx/ssh.tar" ssh

# Stub docker. STUB_DUMP=ok|fail|badzip, STUB_SSH=ok|fail, STUB_REFS=ok|fail control the answers.
cat > "$T/bin/docker" <<'STUB'
#!/bin/bash
set -u
case "$1" in
  ps) echo gitea ;;
  cp) cp "$STUB_FX/dump-${STUB_DUMP_FILE:-good}.zip" "$3" ;;
  exec)
    args="$*"
    case "$args" in
      *"gitea dump"*) [ "${STUB_DUMP:-ok}" = ok ] || { echo "[F] simulated dump failure"; exit 1; } ;;
      *"rm -f /tmp/gitea-dump.zip"*) : ;;
      *"tar -C /data"*) [ "${STUB_SSH:-ok}" = ok ] || exit 1; cat "$STUB_FX/ssh.tar" ;;
      *"sh -s"*)
        [ "${STUB_REFS:-ok}" = ok ] || { echo "git failed" >&2; exit 1; }
        phase="${*: -1}"; cat >/dev/null
        echo "$phase repo o/r.git ${STUB_HEAD:-aaa} refs/heads/main"
        echo "$phase ref o/r.git ${STUB_HEAD:-aaa} refs/heads/main" ;;
    esac ;;
esac
STUB
printf '#!/bin/sh\nexit 0\n' > "$T/bin/sqlite3"
# Stub df: STUB_AVAIL=<bytes> fakes the free space of the exports volume, else the real df.
cat > "$T/bin/df" <<'STUB'
#!/bin/bash
if [ -n "${STUB_AVAIL:-}" ]; then printf 'Avail\n%s\n' "$STUB_AVAIL"; else exec /usr/bin/df "$@"; fi
STUB
chmod +x "$T/bin/docker" "$T/bin/sqlite3" "$T/bin/df"

# Render the real template with the test paths (no host is contacted).
( cd "$REPO/ansible" && ansible localhost -c local -m ansible.builtin.template \
    -a "src=$REPO/ansible/roles/node_exports/templates/homelab-exports.sh.j2 dest=$T/exports.sh mode=0700" \
    -e "{\"inventory_hostname\":\"test\",\"sync_data_dir\":\"$T/data\",\"sync_user\":\"$ME\",\"exports_sqlite_dir\":\"$T/sqlite\",\"exports_backup_store\":\"$T/store\",\"exports_backup_copies_keep_min\":14,\"exports_backup_copies_keep_days\":30,\"exports_gitea_dump_timeout_s\":1500}" \
    >/dev/null )
bash -n "$T/exports.sh"

PASS=0
check() {   # check <description> <command...>
  local d="$1"; shift
  if "$@"; then PASS=$((PASS + 1)); echo "ok    $d"; else echo "FAIL  $d"; exit 1; fi
}
run() { STUB_FX="$T/fx" PATH="$T/bin:$PATH" bash "$T/exports.sh" >"$T/last.log" 2>&1; }
E="$T/data/exports"
zsum() { sha256sum "$E/$1/gitea-dump.zip" | cut -d' ' -f1; }

# 1. A good night.
check "night 1 (good): exit 0" run
check "night 1: set complete" test -s "$E/current/gitea-dump.zip" -a -s "$E/current/gitea-refs.txt" -a -s "$E/current/gitea-ssh.tar" -a -s "$E/current/EXPORT_STATS"
check "night 1: no marker" test ! -e "$E/current/FAILED_AT"
check "night 1: stats record the zip size" grep -qE '^gitea_zip_bytes=[0-9]+$' "$E/current/EXPORT_STATS"
check "night 1: files are private (0600)" test "$(stat -c %a "$E/current/gitea-ssh.tar")" = 600 -a "$(stat -c %a "$E/current/gitea-dump.zip")" = 600
GOOD1="$(zsum current)"
echo "marker-old" > "$E/current/NIGHT"    # identifies this set later

# 2. A good night 2: rotation works.
check "night 2 (good): exit 0" run
check "night 2: night 1 is now previous" test -e "$E/previous/NIGHT"
check "night 2: marker absent" test ! -e "$E/current/FAILED_AT"
echo "night2" > "$E/current/NIGHT"
GOOD2="$(zsum current)"

# 3. The dump fails: no rotation, marker, non-zero, last good zip intact.
check "night 3 (dump fails): exit non-zero" bash -c '! STUB_DUMP=fail STUB_FX="$0" PATH="$1:$PATH" bash "$2" >"$3" 2>&1' "$T/fx" "$T/bin" "$T/exports.sh" "$T/last.log"
check "night 3: previous untouched (still night 1)" test -e "$E/previous/NIGHT" -a "$(zsum previous)" = "$GOOD1"
check "night 3: current still holds night 2's zip" test "$(zsum current)" = "$GOOD2"
check "night 3: FAILED_AT written with a reason" grep -q '^reason=.*simulated dump failure' "$E/current/FAILED_AT"
check "night 3: stats say failed and keep the carried zip size" bash -c "grep -q '^gitea_dump_result=failed' '$E/current/EXPORT_STATS' && grep -qE '^gitea_zip_bytes=[0-9]+' '$E/current/EXPORT_STATS'"
check "night 3: the carried ssh keys and refs are there" test -s "$E/current/gitea-ssh.tar" -a -s "$E/current/gitea-refs.txt"

# 4. A second failure in a row: the last good zip survives again.
check "night 4 (dump fails again): exit non-zero" bash -c '! STUB_DUMP=badzip STUB_DUMP_FILE=bad STUB_FX="$0" PATH="$1:$PATH" bash "$2" >"$3" 2>&1' "$T/fx" "$T/bin" "$T/exports.sh" "$T/last.log"
check "night 4: current still holds night 2's zip" test "$(zsum current)" = "$GOOD2"
check "night 4: previous still night 1's zip" test "$(zsum previous)" = "$GOOD1"
check "night 4: marker present" test -e "$E/current/FAILED_AT"

# 5. A zip that is damaged counts as a failure too (cp of a missing fixture).
printf 'not a zip' > "$T/fx/dump-bad.zip"
check "night 5 (damaged zip): exit non-zero, nothing rotated" bash -c '! STUB_DUMP_FILE=bad STUB_FX="$0" PATH="$1:$PATH" bash "$2" >"$3" 2>&1' "$T/fx" "$T/bin" "$T/exports.sh" "$T/last.log"
check "night 5: current still night 2's zip" test "$(zsum current)" = "$GOOD2"

# 5b. A zip that opens but lacks a required member, or has a damaged member, must not be
#     published as good: each member alone is enough to make the set unrestorable.
for bad in noapp nodb flip; do
  check "night 5b ($bad zip): exit non-zero" bash -c '! STUB_DUMP_FILE=$4 STUB_FX="$0" PATH="$1:$PATH" bash "$2" >"$3" 2>&1' "$T/fx" "$T/bin" "$T/exports.sh" "$T/last.log" "$bad"
  check "night 5b ($bad zip): marker says damaged or incomplete" grep -q 'damaged or incomplete' "$E/current/FAILED_AT"
  check "night 5b ($bad zip): current still night 2's zip, not rotated" test "$(zsum current)" = "$GOOD2" -a "$(zsum previous)" = "$GOOD1" -a -e "$E/previous/NIGHT"
done

# 6. SSH keys fail but the zip is fine: the new zip is published (rotates), the old keys
#    are carried, the marker says why.
check "night 6 (ssh tar fails): exit non-zero" bash -c '! STUB_SSH=fail STUB_FX="$0" PATH="$1:$PATH" bash "$2" >"$3" 2>&1' "$T/fx" "$T/bin" "$T/exports.sh" "$T/last.log"
check "night 6: marker names the SSH keys" grep -q 'SSH host keys' "$E/current/FAILED_AT"
check "night 6: old SSH keys carried" test -s "$E/current/gitea-ssh.tar"

# 7. Recovery: a clean run removes the marker and rotates.
check "night 7 (good): exit 0" run
check "night 7: marker gone" test ! -e "$E/current/FAILED_AT"
check "night 7: stats ok" grep -q '^gitea_dump_result=ok' "$E/current/EXPORT_STATS"

# 8. Refs failing publishes the zip but no half-pair, with a marker.
check "night 8 (refs fail): exit non-zero" bash -c '! STUB_REFS=fail STUB_FX="$0" PATH="$1:$PATH" bash "$2" >"$3" 2>&1' "$T/fx" "$T/bin" "$T/exports.sh" "$T/last.log"
check "night 8: no gitea-refs.txt in the set, marker present" bash -c "test ! -e '$E/current/gitea-refs.txt' -a -e '$E/current/FAILED_AT'"

# 9. The free-disk guard: need = 3 x the last zip + 1 GiB. The last zip size is faked
#    large so that the sizing by it matters; a fixed 1 GiB would let the 2 GB case through.
inode() { stat -c %i "$E/$1"; }
sed -i 's/^gitea_zip_bytes=.*/gitea_zip_bytes=1000000000/' "$E/current/EXPORT_STATS"
PREV_INODE="$(inode previous)"; CUR_ZIP="$(zsum current)"
check "disk (2 GB free, 4.07 GB needed): exit non-zero" bash -c '! STUB_AVAIL=2000000000 STUB_FX="$0" PATH="$1:$PATH" bash "$2" >"$3" 2>&1' "$T/fx" "$T/bin" "$T/exports.sh" "$T/last.log"
check "disk: reason names the free disk" grep -q 'not enough free disk' "$E/current/FAILED_AT"
check "disk: no new set published (previous untouched, zip carried, result failed)" bash -c "test '$(inode previous)' = '$PREV_INODE' -a '$(zsum current)' = '$CUR_ZIP' && grep -q '^gitea_dump_result=failed' '$E/current/EXPORT_STATS'"
check "disk: the carried zip size is kept (sizing input survives)" grep -q '^gitea_zip_bytes=1000000000$' "$E/current/EXPORT_STATS"
check "disk (1 byte free, small zip): exit non-zero" bash -c '! STUB_AVAIL=1 STUB_FX="$0" PATH="$1:$PATH" bash "$2" >"$3" 2>&1' "$T/fx" "$T/bin" "$T/exports.sh" "$T/last.log"
check "disk (5 GB free): enough, publishes and rotates" bash -c 'STUB_AVAIL=5000000000 STUB_FX="$0" PATH="$1:$PATH" bash "$2" >"$3" 2>&1' "$T/fx" "$T/bin" "$T/exports.sh" "$T/last.log"
check "disk (5 GB free): marker gone" test ! -e "$E/current/FAILED_AT"

# 10. No stage directories are left behind.
check "no .stage leftovers" bash -c "! ls -A '$E' | grep -q '^.stage'"
echo "PASSED: $PASS checks"
