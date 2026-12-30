#!/bin/bash
# Offline test of the ci-docker homelab-check drop-in: renders the template (no host is
# contacted: connection local, destination in a temp dir) and runs it against fake /proc, cgroup,
# state and stubbed ss/ps/docker. Usage: tests/test-ci-docker-dropin.sh   (needs ansible on PATH)
set -Eeuo pipefail
[ "${1:-}" != "--help" ] || { sed -n '2,5p' "$0"; exit 0; }
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work"/{bin,proc/pressure,cg,state,data,out,slice}

cat > "$work/render.yml" <<YML
---
- hosts: localhost
  gather_facts: false
  connection: local
  vars:
    ci_docker_stage: runner
    ci_docker_cgroup: $work/cg
    ci_docker_state_dir: $work/state
    ci_docker_data_root: $work/data
    homelab_names: example.com
  tasks:
    - ansible.builtin.include_vars: {file: $here/defaults/main.yml}
    - ansible.builtin.include_vars: {file: $here/vars/main.yml}
    - ansible.builtin.template: {src: $here/templates/ci-docker.sh.j2, dest: $work/out/dropin.sh}
YML
extra=(-e ci_docker_stage=runner -e ci_docker_cgroup="$work/cg" -e ci_docker_state_dir="$work/state" -e ci_docker_data_root="$work/data" -e ci_docker_slice_dropin_dir="$work/slice")
# Without GitHub runners the drop-in must not ask docker about them at all.
ansible-playbook -i localhost, "$work/render.yml" "${extra[@]}" >/dev/null
! grep -q 'gh-runner' "$work/out/dropin.sh" || { echo "FAIL a drop-in without GitHub runners mentions them"; exit 1; }
ansible-playbook -i localhost, "$work/render.yml" "${extra[@]}" \
  -e '{"ci_docker_github_runners": [{"name": "site", "url": "https://github.com/o/r"}]}' >/dev/null
sed -i "s#^PATH=.*#PATH=$work/bin:/usr/sbin:/usr/bin:/sbin:/bin#; s#^PROC=.*#PROC=$work/proc#" "$work/out/dropin.sh"
bash -n "$work/out/dropin.sh"

# --- stubs and fixtures ---------------------------------------------------------------
printf '#!/bin/sh\ncat %s/ss.out\n' "$work" > "$work/bin/ss"
printf '#!/bin/sh\ncat %s/ps.out\n' "$work" > "$work/bin/ps"
cat > "$work/bin/docker" <<STUB
#!/bin/sh
if [ "\$1" = ps ]; then cat "$work/gh.out"; exit \$(cat "$work/gh.rc"); fi
cat "$work/docker.out"; exit \$(cat "$work/docker.rc")
STUB
# stat -L answers with the device numbers of the configured disk (hex major minor: 8:0 = sda);
# everything else (the marker's mtime) goes to the real stat.
cat > "$work/bin/stat" <<STUB
#!/bin/sh
case "\$*" in *-L*) [ -e "$work/devgone" ] && exit 1; echo "\$(cat "$work/devnum")"; exit 0 ;; esac
exec /usr/bin/stat "\$@"
STUB
chmod +x "$work/bin/"*
healthy() {
  printf 'IOReadBandwidthMax=/dev/disk/by-id/ata-FAKE 30M\nIOWriteBandwidthMax=/dev/disk/by-id/ata-FAKE 20M\n' > "$work/slice/50-ci.conf"
  echo "8 0" > "$work/devnum"; rm -f "$work/devgone"
  echo "8:0 rbps=83886080 wbps=62914560 riops=max wiops=max" > "$work/cg/io.max"
  printf 'some avg10=0.00 avg60=0.00 avg300=1.00 total=0\nfull avg10=0.00 avg60=0.00 avg300=0.10 total=0\n' > "$work/proc/pressure/io"
  printf 'some avg10=0.00 avg60=0.00 avg300=1.00 total=0\nfull avg10=0.00 avg60=0.00 avg300=0.00 total=0\n' > "$work/proc/pressure/memory"
  echo "1000.00 900.00" > "$work/proc/uptime"
  echo "oom_kill 0" > "$work/cg/memory.events"
  : > "$work/ss.out"; : > "$work/ps.out"
  echo "true false" > "$work/docker.out"; echo 0 > "$work/docker.rc"
  echo "gh-runner-site running" > "$work/gh.out"; echo 0 > "$work/gh.rc"
  echo "$(date +%s) 1000000" > "$work/state/ci-disk"
  touch -d '1 hour ago' "$work/state/ci-disk.installed"
  rm -f "$work/state/ci-oom"
}
run() { bash "$work/out/dropin.sh"; }
fail=0
expect() {  # name, expected key (or NONE), actual output
  local name=$1 key=$2 out=$3
  if [ "$key" = NONE ]; then
    if [ -z "$out" ]; then echo "ok   $name"; else echo "FAIL $name: unexpected output: $out"; fail=1; fi
  else
    case "$out" in "$key|"*) echo "ok   $name" ;; *) echo "FAIL $name: wanted $key, got: ${out:-nothing}"; fail=1 ;; esac
  fi
}

healthy; expect "healthy host prints nothing" NONE "$(run)"

healthy; printf 'some avg10=0 avg60=0 avg300=1.0 total=0\nfull avg10=0 avg60=0 avg300=16.0 total=0\n' > "$work/proc/pressure/io"
expect "io full over 15" ci:psi-io "$(run)"
healthy; printf 'some avg10=0 avg60=0 avg300=41.0 total=0\nfull avg10=0 avg60=0 avg300=0 total=0\n' > "$work/proc/pressure/io"
expect "io some over 40" ci:psi-io "$(run)"
healthy; printf 'some avg10=0 avg60=0 avg300=11.0 total=0\nfull avg10=0 avg60=0 avg300=0 total=0\n' > "$work/proc/pressure/memory"
expect "memory some over 10" ci:psi-mem "$(run)"
healthy; rm "$work/proc/pressure/io"
expect "missing PSI file is a probe, never silence" ci:probe "$(run)"

healthy; run >/dev/null; echo "oom_kill 1" > "$work/cg/memory.events"
expect "oom counter grew" ci:oom "$(run)"
healthy; echo "5 $(( $(date +%s) - 200000 ))" > "$work/state/ci-oom"; echo "oom_kill 5" > "$work/cg/memory.events"
expect "old oom kill does not alert" NONE "$(run)"
healthy; rm "$work/cg/memory.events"
expect "no cgroup is a probe" ci:probe "$(run)"

healthy; echo "$(date +%s) $(( 26 * 1073741824 ))" > "$work/state/ci-disk"
expect "disk over 25 GB" ci:disk "$(run)"
healthy; echo "$(( $(date +%s) - 100000 )) 1000" > "$work/state/ci-disk"
out=$(run); expect "stale disk reading is a probe" ci:probe "$out"
# No reading at all: silence only while the marker is young (the timer has not had its turn).
healthy; rm "$work/state/ci-disk"
expect "no reading yet, monitoring installed an hour ago: quiet" NONE "$(run)"
healthy; rm "$work/state/ci-disk"; touch -d '2 days ago' "$work/state/ci-disk.installed"
expect "no reading for two days is a probe, never silence" ci:probe "$(run)"
healthy; rm "$work/state/ci-disk" "$work/state/ci-disk.installed"
expect "no reading and no marker is a probe" ci:probe "$(run)"
# The check must not start anything of its own: homelab-check is a oneshot unit and systemd
# kills what is left in its cgroup (the earlier background du never survived).
if grep -Eq 'setsid|flock|ionice|[[:space:]]du[[:space:]]|&[[:space:]]*\)' "$work/out/dropin.sh"; then echo "FAIL drop-in starts background work"; fail=1; else echo "ok   drop-in starts no background work"; fi

# ci:limits: io.max must name the configured disk at the configured rates.
healthy; echo "8:16 rbps=83886080 wbps=62914560 riops=max wiops=max" > "$work/cg/io.max"
expect "io.max names another device (a stick took the old kernel name)" ci:limits "$(run)"
healthy; : > "$work/cg/io.max"
expect "io.max empty: the throttle is gone" ci:limits "$(run)"
healthy; echo "8:0 rbps=max wbps=62914560 riops=max wiops=max" > "$work/cg/io.max"
expect "io.max with another rate" ci:limits "$(run)"
healthy; touch "$work/devgone"
expect "configured device vanished" ci:limits "$(run)"
healthy; : > "$work/slice/50-ci.conf"
expect "no configured device is a probe, never silence" ci:probe "$(run)"

# A counter that drops (slice recreated) and then grows before the next look: those kills count.
healthy; echo "5 $(( $(date +%s) - 200000 ))" > "$work/state/ci-oom"; echo "oom_kill 2" > "$work/cg/memory.events"
expect "oom counter reset but above zero is a recent kill" ci:oom "$(run)"
healthy; echo "5 $(( $(date +%s) - 200000 ))" > "$work/state/ci-oom"; echo "oom_kill 0" > "$work/cg/memory.events"
expect "oom counter reset to zero stays quiet" NONE "$(run)"

healthy; echo "LISTEN 0 4096 0.0.0.0:8080 0.0.0.0:* uid:1200 ino:1 sk:1" > "$work/ss.out"
expect "listener of the uid" ci:foreign "$(run)"
healthy; echo "LISTEN 0 4096 0.0.0.0:22 0.0.0.0:* uid:0 ino:1 sk:1" > "$work/ss.out"
expect "listener of root is ignored" NONE "$(run)"

healthy; mkdir -p "$work/proc/111" "$work/proc/222" "$work/proc/333"
echo "0::/user.slice/user-1200.slice/user@1200.service/app.slice/ci-docker.service" > "$work/proc/111/cgroup"
echo "0::/user.slice/user-1200.slice/user@1200.service/user.slice/docker-$(printf 'a%.0s' {1..64}).scope" > "$work/proc/222/cgroup"
echo "0::/user.slice/user-1200.slice/user@1200.service/app.slice/ci-docker-cleanup.service" > "$work/proc/333/cgroup"
printf ' 111 1200 1200 dockerd\n 222 1200 1200 node\n 333 1200 1200 docker\n 444 0 0 sshd\n' > "$work/ps.out"
expect "daemon stack, a container process and the cleanup service are allowed" NONE "$(run)"
healthy; mkdir -p "$work/proc/555"; echo "0::/user.slice/user-1200.slice/user@1200.service/app.slice/run-u1.service" > "$work/proc/555/cgroup"
printf ' 555 1200 1200 bash\n' > "$work/ps.out"
expect "a shell outside a container is foreign" ci:foreign "$(run)"

# The role's own client calls run in a scope of root directly under system.slice: not foreign.
# Anything else of the uid stays foreign, including a look-alike unit of the account's manager, and a
# marker-less or stale state cannot silence it (there is no marker).
healthy; mkdir -p "$work/proc/666" "$work/proc/667"
echo "0::/system.slice/run-p1234-i1235.scope" > "$work/proc/666/cgroup"
printf ' 666 1200 1200 docker\n' > "$work/ps.out"
expect "a client call of the role in a system scope is not foreign" NONE "$(run)"
echo "0::/user.slice/user-1200.slice/user@1200.service/app.slice/run-p1234-i1235.scope" > "$work/proc/667/cgroup"
printf ' 667 1200 1200 docker\n' > "$work/ps.out"
expect "the same name inside the account's own manager is foreign" ci:foreign "$(run)"
echo "0::/system.slice/run-p1234-i1235.scope/evil" > "$work/proc/667/cgroup"
expect "a nested path under the scope is foreign" ci:foreign "$(run)"
echo "0::/system.slice/ssh.service" > "$work/proc/667/cgroup"
expect "another system unit is foreign" ci:foreign "$(run)"

healthy; echo "false false" > "$work/docker.out"
expect "runner stopped" ci:runner-container "$(run)"
healthy; echo "true true" > "$work/docker.out"
expect "runner restarting" ci:runner-container "$(run)"
healthy; echo "Error response from daemon: No such object: ci-runner" > "$work/docker.out"; echo 1 > "$work/docker.rc"
expect "runner missing" ci:runner-container "$(run)"
healthy; echo "failed to connect to the docker API" > "$work/docker.out"; echo 1 > "$work/docker.rc"
expect "daemon unreachable" ci:runner-container "$(run)"

healthy; echo "gh-runner-site restarting" > "$work/gh.out"
expect "a GitHub runner that keeps restarting" ci:gh-runner-site "$(run)"
healthy; echo "gh-runner-site exited" > "$work/gh.out"
expect "a stopped GitHub runner" ci:gh-runner-site "$(run)"
healthy; : > "$work/gh.out"
expect "no GitHub runner container yet (not registered) is quiet" NONE "$(run)"
healthy; echo 1 > "$work/gh.rc"
expect "cannot list the GitHub runners is a probe" ci:probe "$(run)"

# Every line must be KEY|MESSAGE with a valid key and at most 300 characters.
healthy; echo "false false" > "$work/docker.out"; printf 'some avg10=0 avg60=0 avg300=99 total=0\nfull avg10=0 avg60=0 avg300=99 total=0\n' > "$work/proc/pressure/io"
if run | grep -Evq '^[A-Za-z0-9._:@-]{1,64}\|.{1,300}$'; then echo "FAIL output format"; fail=1; else echo "ok   output format"; fi
exit "$fail"
