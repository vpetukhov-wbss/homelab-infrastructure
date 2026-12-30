#!/bin/bash
# Offline test of backup.sh's part check (section 4e): the section is cut out of the real
# template, rendered with jinja2, and run against a fake work directory. The rest of
# backup.sh needs live services. Cases: old-format export set (no EXPORT_STATS) is green
# with one WARNING; new-format set missing a part is red; marker present and complete is
# green. Needs jinja2 (the Ansible venv). No root, no network, fake data only.
set -Eeuo pipefail
usage() { echo "Usage: scripts/test-backup-parts.sh [--template FILE]  (exit 0 = all checks passed)"; }
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TPL="$REPO/ansible/roles/backup/templates/backup.sh.j2"
while [ $# -gt 0 ]; do case "$1" in
  --template) TPL="${2:?}"; shift 2 ;; -h|--help) usage; exit 0 ;; *) usage >&2; exit 2 ;; esac; done
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
PY="python3"; command -v "$HOME/homelab/.venv/bin/python3" >/dev/null && PY="$HOME/homelab/.venv/bin/python3"
"$PY" -I - "$TPL" "$W/section.sh" <<'PYEOF'
import sys, jinja2
s = open(sys.argv[1]).read()
a = s.index("# --- 4e."); b = s.index("# --- 5.")
sec = s[a:b]
env = jinja2.Environment(keep_trailing_newline=True)
env.filters['bool'] = bool
sec = env.from_string(sec).render(backup_mongodb_enabled=False, backup_vault_enabled=False)
open(sys.argv[2], "w").write(sec)
PYEOF
PASS=0
ok() { PASS=$((PASS + 1)); echo "ok    $*"; }
bad() { echo "FAIL  $*"; exit 1; }
# run <dir>: prints the section's log, sets RC (0 green) and STATUS semantics via the exit code
run() {
  bash -c 'TMP="$1"; STATUS=0; log() { echo "LOG $*"; }; missing() { log "ERROR: $*"; STATUS=1; }
           . "$2"; exit "$STATUS"' _ "$1" "$W/section.sh"
}
mkset() {  # mkset <dir> [new]
  local d="$1"; mkdir -p "$d/postgres" "$d/node3-exports"
  for f in postgres-globals.sql redis.rdb rabbitmq-definitions.json sftp-tree.tar etc-wireguard.tar postgres/databases.txt \
           node3-exports/EXPORTED_AT node3-exports/gitea-dump.zip; do echo x > "$d/$f"; done
  echo app > "$d/postgres/databases.txt"; echo x > "$d/postgres/app.dump"
  if [ "${2:-}" = new ]; then for f in gitea-refs.txt gitea-ssh.tar EXPORT_STATS; do echo x > "$d/node3-exports/$f"; done; fi
}
mkset "$W/old"
rc=0; out="$(run "$W/old")" || rc=$?
[ "$rc" -eq 0 ] || bad "old-format set must be green: $out"
[ "$(printf '%s\n' "$out" | grep -c 'WARNING: node3 still delivers the old export format')" -eq 1 ] || bad "old-format set needs exactly one WARNING: $out"
printf '%s\n' "$out" | grep -q 'sftp-mirror.yml --limit node3-data' || bad "warning must name what to apply"
if printf '%s\n' "$out" | grep -q ERROR; then bad "old-format set must not report an error"; fi
ok "old-format set: green with one warning"
mkset "$W/new" new
rc=0; out="$(run "$W/new")" || rc=$?
if [ "$rc" -ne 0 ] || printf '%s\n' "$out" | grep -q WARNING; then bad "complete new-format set must be green and silent: $out"; fi
ok "marker present and complete: green"
for part in gitea-refs.txt gitea-ssh.tar; do
  mkset "$W/m-$part" new; rm "$W/m-$part/node3-exports/$part"
  rc=0; out="$(run "$W/m-$part")" || rc=$?
  if [ "$rc" -eq 0 ] || ! printf '%s\n' "$out" | grep -q "the archive lacks node3-exports/$part"; then bad "new-format set missing $part must be red: $out"; fi
  ok "new-format set missing $part: red"
done
mkset "$W/nz" new; : > "$W/nz/node3-exports/EXPORT_STATS"   # empty marker: exists but unusable
rc=0; out="$(run "$W/nz")" || rc=$?
[ "$rc" -ne 0 ] || bad "an empty EXPORT_STATS must be red"
ok "empty EXPORT_STATS: red"
mkset "$W/zip" ; rm "$W/zip/node3-exports/gitea-dump.zip"
rc=0; run "$W/zip" >/dev/null || rc=$?
[ "$rc" -ne 0 ] || bad "old-format set without the zip must stay red"
ok "old-format set without the zip: red"
echo "PASSED: $PASS checks"
