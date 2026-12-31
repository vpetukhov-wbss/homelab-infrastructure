#!/bin/bash
# Run on the NEW gateway by playbooks/ci-node-clean.yml (fed to `bash -s`): proves that the nightly
# backup has made a whole archive after the move and that the stick holds it, and prints its name.
# `Result` alone proves nothing: it reads "success" for a unit that never ran, and backup.sh keeps an
# archive even when a part is missing (only the unit's run fails then).
# Usage: ci-node-gateway-backup.sh <backup dir> <stick archives dir> <newest name on the old machine|->
set -euo pipefail
dir=$1 stick=$2 old=$3
unit=homelab-backup.service
export TZ=UTC  # systemctl prints local time, and `date -d` does not know every zone's name
fail() { echo "$*" >&2; exit 1; }
prop() { systemctl show -p "$1" --value "$unit"; }

[ "$(prop Result)" = success ] || fail "the last run of $unit did not succeed"
started=$(prop ExecMainStartTimestamp)
ended=$(prop ExecMainExitTimestamp)
{ [ -n "$started" ] && [ -n "$ended" ] && [ "$started" != n/a ] && [ "$ended" != n/a ]; } || fail "$unit has not run since this machine booted: wait for the nightly run"
from=$(date -d "$started" +%s)
to=$(date -d "$ended" +%s)
# The archive that run wrote (the timestamps are cut to seconds, hence the margin).
name=$(find "$dir" -maxdepth 1 -name 'homelab-*.tar.gz.enc' -newermt "@$((from - 1))" ! -newermt "@$((to + 1))" -printf '%f\n' | sort | tail -n 1)
[ -n "$name" ] || fail "no archive in $dir was written by the last run of $unit ($started)"
# The name carries the time (homelab-YYYYMMDD-HHMMSS), so it sorts by age.
[ "$old" = - ] || [[ "$name" > "$old" ]] || fail "$name is not newer than the old machine's $old"
[ $(($(date +%s) - to)) -lt 172800 ] || fail "the last run of $unit is more than two days old"
mountpoint -q "$(dirname "$stick")" || fail "the backup stick is not mounted at $(dirname "$stick")"
[ -s "$stick/$name" ] || fail "$name is not on the stick yet (homelab-usb-backup)"
echo "$name"
