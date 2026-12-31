#!/bin/bash
# Offline test of tasks/hidepid.yml and tasks/os_gate.yml: the real tasks are run on localhost with
# a stubbed findmnt and ps (and a faked os-release answer), so that the assertions are what is
# tested. A mount without hidepid, a process of another uid visible to the account, a wrong OS,
# or a restricted user namespace must each stop the play.
# Usage: tests/test-hidepid-os.sh   (needs ansible-playbook and python3 with yaml on PATH)
# shellcheck disable=SC2034
set -Eeuo pipefail
[ "${1:-}" != "--help" ] || { sed -n '2,8p' "$0"; exit 0; }
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"
printf '#!/bin/sh\ncat "%s/mount"\n' "$work" > "$work/bin/findmnt"
printf '#!/bin/sh\ncat "%s/ps"\n' "$work" > "$work/bin/ps"
chmod +x "$work/bin/"*
# the build of the plays: hidepid.yml without the steps that change the host, os_gate.yml with
# its probe replaced by a faked answer (the assert is the subject)
python3 -I - "$here" "$work" "${MUTATE:-}" <<'PY'
import sys, yaml
here, work, mutate = sys.argv[1:4]
hp = yaml.safe_load(open(here + "/tasks/hidepid.yml"))
keep = ("Read the options /proc is mounted with now", "Read the options /proc is mounted with after that",
        "List the processes the account can see", "Assert the kernel hides")
hp = [t for t in hp if t["name"].startswith(keep)]
if mutate == "noassert":
    hp = [t for t in hp if not t["name"].startswith("Assert")]
for t in hp:
    t.pop("when", None)
    t.pop("check_mode", None)
common = {"hosts": "localhost", "gather_facts": False, "connection": "local"}
vars_ = {"ci_docker_user": "ci", "ci_docker_as_ci": ["env"],
         "ci_docker_subid_start": 165536, "ci_docker_subid_count": 65536}
yaml.safe_dump([dict(common, vars=vars_, tasks=hp)], open(work + "/hidepid.yml", "w"))
og = yaml.safe_load(open(here + "/tasks/os_gate.yml"))
assertion = [t for t in og if t["name"].startswith("Assert a distribution")][0]
for case, out in {"u2204": "ubuntu|22.04|absent", "u2404_restricted": "ubuntu|24.04|1",
                  "u2404_open": "ubuntu|24.04|0", "u2604_absent": "ubuntu|26.04|absent",
                  "u2604_restricted": "ubuntu|26.04|1", "debian": "debian|12|absent",
                  "u2004": "ubuntu|20.04|absent", "garbage": "x"}.items():
    yaml.safe_dump([dict(common, vars={"ci_docker_os_raw": {"stdout": out}}, tasks=[assertion])],
                   open("%s/os-%s.yml" % (work, case), "w"))
PY
fail=0
play() { PATH="$work/bin:$PATH" ansible-playbook -i localhost, "$1" >/dev/null 2>&1; }
want() {  # name, expected (0 = play passes, 1 = play fails), playbook
  local rc=0; play "$3" || rc=1
  if [ "$rc" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1 (rc=$rc, wanted $2)"; fail=1; fi
}
echo "rw,nosuid,nodev,noexec,relatime,hidepid=2" > "$work/mount"; echo "1234 ci" > "$work/ps"
want "hidepid on, the account sees only itself" 0 "$work/hidepid.yml"
echo "rw,nosuid,nodev,noexec,relatime,hidepid=invisible" > "$work/mount"
want "newer kernel spelling is accepted" 0 "$work/hidepid.yml"
echo "rw,nosuid,nodev,noexec,relatime,hidepid=2,gid=999" > "$work/mount"
want "hidepid with a gid exemption is accepted" 0 "$work/hidepid.yml"
echo "rw,nosuid,nodev,noexec,relatime" > "$work/mount"
want "no hidepid in the mount options stops the play" 1 "$work/hidepid.yml"
echo "rw,relatime,hidepid=1" > "$work/mount"
want "hidepid=1 (names visible) is not enough" 1 "$work/hidepid.yml"
echo "rw,relatime,hidepid=2" > "$work/mount"; printf '1234 ci\n 1 root\n' > "$work/ps"
want "the mount says hidepid but the account sees root: stops" 1 "$work/hidepid.yml"
printf '1234 ci\n 2 165536\n 3 231071\n' > "$work/ps"
want "processes of the account's own subordinate uids are its own" 0 "$work/hidepid.yml"
printf '1234 ci\n 2 165535\n' > "$work/ps"
want "a uid below the subordinate range stops" 1 "$work/hidepid.yml"
printf '1234 ci\n 2 231072\n' > "$work/ps"
want "a uid above the subordinate range stops" 1 "$work/hidepid.yml"
: > "$work/ps"
want "an empty process list is a failed probe, not a pass" 1 "$work/hidepid.yml"
for c in u2204 u2404_open u2604_absent; do want "OS gate passes: $c" 0 "$work/os-$c.yml"; done
for c in u2404_restricted u2604_restricted debian u2004 garbage; do want "OS gate refuses: $c" 1 "$work/os-$c.yml"; done
exit "$fail"
