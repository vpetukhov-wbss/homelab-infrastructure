#!/usr/bin/env bash
# The busctl wrapper of the rootless daemon, rendered and run against a fake busctl. Offline.
set -uo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
pass=0
fail=0
check() {
  if [ "$2" = "$3" ]; then pass=$((pass + 1)); else
    fail=$((fail + 1))
    printf 'FAIL %s: got %q, want %q\n' "$1" "$2" "$3"
  fi
}

sed -e "s#{{ ci_docker_uid }}#1200#" -e "s#^real=.*#real=$work/busctl#" \
  "$here/../templates/ci-busctl.sh.j2" >"$work/wrapper"
cat >"$work/busctl" <<'FAKE'
#!/bin/sh
[ -z "${FAKE_FAIL:-}" ] || exit 3
printf '%s\n' "${FAKE_OUT:-args=$*}"
FAKE
chmod 0755 "$work/busctl" "$work/wrapper"

check 'the missing line is added' \
  "$(FAKE_OUT='PID=7' "$work/wrapper" --user --no-pager status)" $'PID=7\nOwnerUID=1200'
check 'a real OwnerUID stays alone' \
  "$(FAKE_OUT='OwnerUID=5' "$work/wrapper" --user --no-pager status)" 'OwnerUID=5'
check 'any other call passes through' "$("$work/wrapper" --user list)" 'args=--user list'
FAKE_FAIL=1 "$work/wrapper" --user --no-pager status >/dev/null 2>&1
check 'a failing busctl still fails' "$?" 3

printf 'passed %d, failed %d\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
