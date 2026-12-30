#!/bin/bash
# Offline test of prep.yml's account assertion against a fake getent result (the real value is
# [x, uid, gid, gecos, home, shell]): a good account passes, a wrong home or shell fails.
# Usage: tests/test-prep-assert.sh   (needs ansible-playbook and python3 with yaml on PATH)
set -Eeuo pipefail
[ "${1:-}" != "--help" ] || { sed -n '2,4p' "$0"; exit 0; }
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
python3 -I - "$here" "$work" <<'PY'
import sys, yaml
here, work = sys.argv[1:3]
tasks = yaml.safe_load(open(here + "/tasks/prep.yml"))
task = next(t for t in tasks if t.get("name", "").startswith("Assert the account is what"))
task.pop("when", None)
for case, entry in {
    "good": ["x", "1200", "1200", "CI rootless Docker", "/var/lib/ci-docker", "/usr/sbin/nologin"],
    "badhome": ["x", "1200", "1200", "", "/home/ci", "/usr/sbin/nologin"],
    "badshell": ["x", "1200", "1200", "", "/var/lib/ci-docker", "/bin/bash"],
    "baduid": ["x", "1201", "1200", "", "/var/lib/ci-docker", "/usr/sbin/nologin"],
}.items():
    play = [{"hosts": "localhost", "gather_facts": False, "connection": "local",
             "vars": {"ci_docker_user": "ci", "ci_docker_uid": 1200, "ci_docker_home": "/var/lib/ci-docker",
                      "ci_docker_getent": {"ansible_facts": {"getent_passwd": {"ci": entry}}}},
             "tasks": [task]}]
    yaml.safe_dump(play, open("%s/%s.yml" % (work, case), "w"))
PY
fail=0
for c in good badhome badshell baduid; do
  if ansible-playbook -i localhost, "$work/$c.yml" >/dev/null 2>&1; then rc=0; else rc=1; fi
  want=1; [ "$c" = good ] && want=0
  if [ "$rc" = "$want" ]; then echo "ok   account assertion, case $c"; else echo "FAIL account assertion, case $c (rc=$rc)"; fail=1; fi
done
exit "$fail"
