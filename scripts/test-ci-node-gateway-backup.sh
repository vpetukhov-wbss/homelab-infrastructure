#!/bin/bash
# Offline test of ansible/playbooks/files/ci-node-gateway-backup.sh, the guard that must hold before
# the old gateway is cleaned: stubbed systemctl and mountpoint, real files in a temporary directory.
# Usage: scripts/test-ci-node-gateway-backup.sh
# shellcheck disable=SC2016  # the stubs' bodies are single-quoted on purpose
set -Eeuo pipefail
[ "${1:-}" != "--help" ] || { sed -n '2,4p' "$0"; exit 0; }
repo=$(cd "$(dirname "$0")/.." && pwd)
guard=$repo/ansible/playbooks/files/ci-node-gateway-backup.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work"/{bin,backups,stick/archives}
printf '#!/bin/sh\ncase "$3" in Result) cat %s/result ;; ExecMainStartTimestamp) cat %s/start ;; ExecMainExitTimestamp) cat %s/end ;; esac\n' \
  "$work" "$work" "$work" > "$work/bin/systemctl"
printf '#!/bin/sh\n[ -e %s/mounted ]\n' "$work" > "$work/bin/mountpoint"
chmod +x "$work/bin/"*
export PATH="$work/bin:$PATH" TZ=UTC
fail=0
stamp() { date -u -d "$1" '+%a %Y-%m-%d %H:%M:%S UTC'; }
archive() { echo x > "$work/backups/$1"; touch -d "$2" "$work/backups/$1"; }
reset() {
  rm -f "$work"/backups/* "$work"/stick/archives/*; : > "$work/mounted"
  echo success > "$work/result"; stamp '3 hours ago' > "$work/start"; stamp '170 minutes ago' > "$work/end"
  archive homelab-20261229-190000.tar.gz.enc '8 hours ago'      # copied from the old machine by the move
  archive homelab-20261230-000000.tar.gz.enc '175 minutes ago'  # the nightly run
  cp "$work"/backups/* "$work/stick/archives/"
}
run() { bash -s -- "$work/backups" "$work/stick/archives" "${1:-homelab-20261229-190000.tar.gz.enc}" < "$guard"; }
passes() { local out; if out=$(run "${3:-}" 2>&1) && [ "$out" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1: $out"; fail=1; fi; }
refuses() { local out; if out=$(run "${3:-}" 2>&1); then echo "FAIL $1: passed with $out"; fail=1
  elif grep -q "$2" <<<"$out"; then echo "ok   $1"; else echo "FAIL $1: $out"; fail=1; fi; }

reset; passes "a whole nightly run after the move, on the stick" homelab-20261230-000000.tar.gz.enc
reset; : > "$work/start"; : > "$work/end"; refuses "a unit that never ran reads success and is refused" "has not run"
reset; echo exit-code > "$work/result"; refuses "a failed run" "did not succeed"
reset; archive homelab-20261230-090000.tar.gz.enc '1 minute ago'
passes "a later direct run (maybe incomplete) does not replace the unit's archive" homelab-20261230-000000.tar.gz.enc
reset; rm "$work/backups/homelab-20261230-000000.tar.gz.enc"; archive homelab-20261230-090000.tar.gz.enc '1 minute ago'
refuses "only a direct run's archive" "no archive"
reset; refuses "nothing newer than the old machine's" "not newer" homelab-20261230-000000.tar.gz.enc
reset; rm "$work/stick/archives/homelab-20261230-000000.tar.gz.enc"; refuses "not yet on the stick" "not on the stick"
reset; rm "$work/mounted"; refuses "stick not mounted" "not mounted"
reset; stamp '3 days ago' > "$work/start"; stamp '71 hours ago' > "$work/end"
archive homelab-20261230-000000.tar.gz.enc '4300 minutes ago'; refuses "a run older than two days" "two days"
reset; passes "an old machine without archives" homelab-20261230-000000.tar.gz.enc -
exit "$fail"
