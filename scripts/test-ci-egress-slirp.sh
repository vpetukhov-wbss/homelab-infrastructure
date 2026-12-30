#!/bin/bash
# Offline topology test of the CI egress guard with a real slirp4netns (plan step 0.4: the
# owner match for the sockets slirp4netns opens on behalf of a job).
#
# Production, in miniature, all inside throwaway network namespaces:
#   HOST-SIM namespace  : the host (lo with the private "overlay" addresses and a loopback
#                         service) with the REAL guard script applied for uid 65534 (nobody)
#   slirp4netns         : runs as uid 65534, like the rootless daemon's slirp4netns as uid ci;
#                         its host-side connect()s are therefore owned by that uid
#   GUEST namespace     : the job's network namespace, attached to slirp4netns by tap0
#
# What it proves (and what the plain namespace test cannot):
#   1. a job's connection to a private address leaves as a socket of the guarded uid, so the
#      owner match applies to it: Internet passes, 10.0.0.0/8 is dropped (counter proves it);
#   2. the crafted-loopback property: a job that holds CAP_NET_ADMIN in its own namespace can
#      route 127.0.0.0/8 to tap0, and slirp4netns then connect()s to the HOST's 127.0.0.1. Only
#      the guard's 127.0.0.0/8 DROP stops that (--disable-host-loopback only refuses the 10.0.2.2
#      alias). Phase A (no guard) must show the host listener accepting, so the test can fail;
#      phase B (guard) must show no accept and the 127.0.0.0/8 counter growing;
#   3. the 10.0.2.2 alias is refused by slirp itself and moves no DROP counter (it proves
#      slirp's flag, not the guard).
#
# Versions: it runs on whatever slirp4netns this host has (node4: 1.3.3; node3 will run 1.0.1).
# It is evidence, not proof for node3: plan step 0.4d repeats the properties there with the real
# rootless daemon (ci-egress-matrix.sh --crafted-loopback). Skipped, with a message and exit 0,
# when slirp4netns, setpriv, nsenter or network namespaces are not available.
#
# Run as root. From the controller:
#   ansible controller -b -m ansible.builtin.shell -a 'bash <repo>/scripts/test-ci-egress-slirp.sh'
# shellcheck disable=SC2015  # pass() cannot fail, so `A && pass || fail` is an if-then-else here
set -Eeuo pipefail

usage() {
  cat <<'USAGE'
Usage: sudo bash scripts/test-ci-egress-slirp.sh [--keep]
  Runs slirp4netns under the guarded uid between a host-sim and a guest network namespace
  (names ci-egress-slirp-host-<pid>) and checks the owner match and the crafted-loopback property.
  --keep   do not delete the namespaces and the scratch directory (debugging)
Exit status 0 if every check passed or the test was skipped (missing tool): a skip says so.
USAGE
}
KEEP=0
case "${1:-}" in
  -h | --help) usage; exit 0 ;;
  --keep) KEEP=1 ;;
  "") ;;
  *) usage >&2; exit 2 ;;
esac

SELF=$(readlink -f "${BASH_SOURCE[0]}")
REPO=$(cd "$(dirname "$SELF")/.." && pwd)
if [ "$(id -u)" != 0 ]; then
  echo "This test needs root (network namespaces, iptables). Run it as:" >&2
  echo "  ansible controller -b -m ansible.builtin.shell -a 'bash $SELF'" >&2
  exit 1
fi
for c in slirp4netns setpriv nsenter ip iptables unshare python3; do
  command -v "$c" >/dev/null 2>&1 || { echo "SKIP  $c is not installed: the slirp topology test did not run"; exit 0; }
done
if ! ip netns list >/dev/null 2>&1; then echo "SKIP  network namespaces are not usable here"; exit 0; fi

TDIR="$REPO/ansible/roles/ci_egress/templates"
DEFAULTS="$REPO/ansible/roles/ci_egress/defaults/main.yml"
[ -f "$TDIR/homelab-ci-egress.sh.j2" ] && [ -f "$DEFAULTS" ] || { echo "role files not found under $REPO" >&2; exit 1; }

H="ci-egress-slirp-host-$$"
TUID=65534
TUSER=nobody
CHAIN=HOMELAB-CI-EGRESS
LOOPPORT=40222                 # a "host service" that only the host's loopback can reach
WORK=$(mktemp -d /tmp/ci-egress-slirp.XXXXXX)
chmod 0755 "$WORK"
export HOMELAB_CI_EGRESS_LOCK="$WORK/guard.lock"
PIDS=()
PASSES=0
FAILS=0

cleanup() {
  local rc=$?
  set +e
  local p
  for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; done
  if ip netns list 2>/dev/null | grep -q "^$H"; then
    ip netns pids "$H" 2>/dev/null | xargs -r kill 2>/dev/null
    sleep 0.3
    if [ "$KEEP" = 1 ]; then echo "kept: namespace $H, scratch $WORK"; else ip netns delete "$H" 2>/dev/null; fi
  fi
  [ "$KEEP" = 1 ] || rm -rf "$WORK"
  exit "$rc"
}
trap cleanup EXIT

pass() { PASSES=$((PASSES + 1)); echo "PASS  $*"; }
fail() { FAILS=$((FAILS + 1)); echo "FAIL  $*"; }
hx() { ip netns exec "$H" "$@"; }

echo "slirp4netns: $(slirp4netns --version | head -n 1) (node3 will run 1.0.1: evidence, not proof for node3)"

# --- render the real guard from the template with the SHIPPED defaults ----------------------
PY=${HOMELAB_PYTHON:-}
if [ -z "$PY" ]; then
  for c in python3 /home/*/homelab/.venv/bin/python; do
    if "$c" -c 'import jinja2, yaml' 2>/dev/null; then PY=$c; break; fi
  done
fi
[ -n "$PY" ] || { echo "SKIP  no python with jinja2 and yaml: the slirp topology test did not run"; exit 0; }
"$PY" -I -c '
import sys, jinja2, yaml
tdir, defaults, out, uid, user, state = sys.argv[1:7]
d = yaml.safe_load(open(defaults))
env = jinja2.Environment(loader=jinja2.FileSystemLoader(tdir), trim_blocks=True,
                         keep_trailing_newline=True, undefined=jinja2.StrictUndefined)
v = {k: val for k, val in d.items() if k.startswith("ci_egress_") and "{{" not in str(val)}
v.update({"ci_egress_user": user, "ci_egress_uid": int(uid), "ci_egress_chain": "HOMELAB-CI-EGRESS",
          "ci_egress_script": "/usr/local/sbin/homelab-ci-egress", "ci_egress_unit": "homelab-ci-egress.service",
          "ci_egress_state_dir": state,
          "ci_egress_allow_tcp": [{"ip": "10.44.0.1", "port": 443, "comment": "Caddy"}]})
open(out, "w").write(env.get_template("homelab-ci-egress.sh.j2").render(**v))
' "$TDIR" "$DEFAULTS" "$WORK/homelab-ci-egress" "$TUID" "$TUSER" "$WORK/state"
chmod 0755 "$WORK/homelab-ci-egress"
bash -n "$WORK/homelab-ci-egress"

# --- host-sim namespace (proven separate before any firewall command) ------------------------
ip netns add "$H"
if [ "$(readlink /proc/1/ns/net)" = "$(hx readlink /proc/self/ns/net)" ]; then
  echo "ABORT: $H is not a separate network namespace; no firewall command was run" >&2; exit 1
fi
if ps -e -o uid=,comm= | awk -v u="$TUID" '$1 == u {f = 1} END {exit !f}'; then
  echo "ABORT: a process of uid $TUID already runs on this host; pick another test account" >&2; exit 1
fi
hx ip link set lo up
for a in 10.44.0.2 192.0.2.10 127.0.0.53; do hx ip addr add "$a/32" dev lo; done

# Listeners in the host-sim: a private DB, an Internet stand-in, a host-loopback service. Every
# accept is logged: "the listener saw no accept" is the test's evidence that nothing got through.
cat >"$WORK/listen.py" <<'EOF'
import selectors, socket, sys, time
log = sys.argv[1]
sel = selectors.DefaultSelector()
for host, port in [("10.44.0.2", 5432), ("192.0.2.10", 8080), ("127.0.0.1", int(sys.argv[2]))]:
    s = socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind((host, port)); s.listen(8)
    sel.register(s, selectors.EVENT_READ)
print("ready", flush=True)
end = time.time() + 300
while time.time() < end:
    for key, _ in sel.select(1):
        c, a = key.fileobj.accept()
        with open(log, "a") as f:
            f.write("accepted on %s:%s\n" % key.fileobj.getsockname())
        c.send(b"x"); c.close()
EOF
: >"$WORK/accepts.log"
hx python3 -I "$WORK/listen.py" "$WORK/accepts.log" "$LOOPPORT" >"$WORK/listen.out" 2>&1 &
PIDS+=($!)
for _ in $(seq 1 50); do grep -q ready "$WORK/listen.out" && break; sleep 0.1; done
grep -q ready "$WORK/listen.out" || { echo "listeners did not start:"; cat "$WORK/listen.out"; exit 1; }

# --- guest namespace (the job's) and slirp4netns under the guarded uid -------------------------
hx unshare -n sh -c "echo \$\$ >'$WORK/guest.pid'; exec sleep 300" &
PIDS+=($!)
for _ in $(seq 1 50); do [ -s "$WORK/guest.pid" ] && break; sleep 0.1; done
GPID=$(cat "$WORK/guest.pid")
[ -n "$GPID" ] || { echo "no guest namespace" >&2; exit 1; }
gx() { nsenter -t "$GPID" -n "$@"; }
if [ "$(readlink "/proc/$GPID/ns/net")" = "$(hx readlink /proc/self/ns/net)" ]; then
  echo "ABORT: the guest shares the host-sim namespace" >&2; exit 1
fi
# Just enough capabilities to enter the guest namespace; every socket it opens stays uid 65534.
hx setpriv --reuid="$TUID" --regid="$TUID" --clear-groups \
  --inh-caps=+sys_admin,+sys_ptrace,+net_admin,+net_raw,+setpcap --ambient-caps=+sys_admin,+sys_ptrace,+net_admin,+net_raw \
  slirp4netns --configure --mtu=65520 --disable-host-loopback "$GPID" tap0 >"$WORK/slirp.log" 2>&1 &
PIDS+=($!)
for _ in $(seq 1 60); do gx ip -br addr show tap0 2>/dev/null | grep -q '10\.0\.2\.' && break; sleep 0.2; done
gx ip -br addr show tap0 2>/dev/null | grep -q '10\.0\.2\.' || { echo "slirp4netns did not configure tap0:"; cat "$WORK/slirp.log"; exit 1; }
# Only OUR slirp4netns: another one (a real rootless daemon on this host) is not the subject.
slirp_uids=$(ps -o uid= -p "$(pgrep -U "$TUID" -x slirp4netns | tr '\n' ',' | sed 's/,$//')" 2>/dev/null | sort -u | tr -d ' \n')
if [ "$slirp_uids" = "$TUID" ]; then pass "slirp4netns runs as uid $TUID (its host-side sockets are owned by the guarded uid)"; else fail "slirp4netns uid(s): $slirp_uids"; fi

probe() { # host port -> OPEN | TIMEOUT | REFUSED | ERROR (run in the guest)
  gx timeout 8 python3 -I -c '
import socket, sys
s = socket.socket(); s.settimeout(3)
try:
    s.connect((sys.argv[1], int(sys.argv[2]))); s.recv(1); print("OPEN")
except socket.timeout: print("TIMEOUT")
except ConnectionRefusedError: print("REFUSED")
except OSError as e: print("ERROR", e.errno)
' "$@" 2>/dev/null || echo ERROR
}
counter() { # dest cidr -> packets of its DROP rule
  hx iptables -w -t raw -L "$CHAIN" -n -v -x 2>/dev/null | awk -v d="$1" '$3 == "DROP" && $9 == d {print $1; exit}'
}
accepts() { wc -l <"$WORK/accepts.log" | tr -d ' '; }

# The job's crafted route: delete the guest's own 127/8 routes and send 127.0.0.0/8 out of tap0.
# (A job with CAP_NET_ADMIN in its netns can do this; routes are all it takes: measured without
# any sysctl. The guest is a throwaway here. ci-egress-matrix.sh --crafted-loopback does the same.)
craft_loopback() {
  local r
  for r in "local 127.0.0.0/8 dev lo" "local 127.0.0.1 dev lo" "broadcast 127.255.255.255 dev lo"; do
    # shellcheck disable=SC2086  # $r is a route spec of several words on purpose
    gx ip route del $r table local 2>/dev/null || true
  done
  gx ip route add 127.0.0.0/8 via 10.0.2.2 dev tap0
}

# --- phase A: no guard. The control that makes the later "blocked" mean something -------------
r=$(probe 192.0.2.10 8080); [ "$r" = OPEN ] && pass "A (no guard): the job reaches the Internet stand-in through slirp4netns" || fail "A: Internet stand-in: $r"
r=$(probe 10.44.0.2 5432); [ "$r" = OPEN ] && pass "A (no guard): the job reaches the private 10.44.0.2:5432 (so the guard has something to stop)" || fail "A: private address: $r"
n0=$(accepts)
r=$(probe 10.0.2.2 "$LOOPPORT"); [ "$r" != OPEN ] && [ "$(accepts)" = "$n0" ] && pass "A: the 10.0.2.2 host-loopback alias is refused by slirp4netns itself ($r) and nothing was accepted" || fail "A: 10.0.2.2 alias: $r"
craft_loopback
n0=$(accepts)
r=$(probe 127.0.0.1 "$LOOPPORT")
sleep 0.5
# The evidence is the host listener's ACCEPT, not the job's read: the reply may not find its way back.
if [ "$(accepts)" -gt "$n0" ]; then
  pass "A (no guard): with 127/8 routed to tap0 slirp4netns DOES connect to the host's 127.0.0.1:$LOOPPORT (listener accepts $n0 -> $(accepts), probe: $r): the crafted path is real; only the guard stops it"
else
  fail "A: the crafted-loopback control did not reach the host listener ($r, accepts $n0 -> $(accepts)): this slirp4netns does not allow it, or the topology is wrong; phase B would prove nothing"
fi

# --- phase B: the real guard, applied in the host-sim namespace ------------------------------
if PATH="$WORK:$PATH" hx "$WORK/homelab-ci-egress" apply >"$WORK/apply.out" 2>&1; then pass "the guard script applied in the host-sim namespace"; else fail "apply: $(cat "$WORK/apply.out")"; fi
r=$(probe 192.0.2.10 8080); [ "$r" = OPEN ] && pass "B: the Internet stand-in is still reachable" || fail "B: Internet stand-in: $r"
c0=$(counter 10.0.0.0/8)
r=$(probe 10.44.0.2 5432); c1=$(counter 10.0.0.0/8)
if [ "$r" != OPEN ] && [ "${c1:-0}" -gt "${c0:-0}" ]; then pass "B: the private 10.44.0.2:5432 is dropped by the owner match on slirp4netns' socket ($r; 10.0.0.0/8 counter $c0 -> $c1)"; else fail "B: private address: $r (counter $c0 -> $c1)"; fi
# Before the crafted probe: the host-side socket of an earlier dropped connect keeps retrying its
# SYN, and each retry moves the counter, which would blur this one.
sleep 1
n0=$(accepts); c0=$(counter 127.0.0.0/8)
r=$(probe 10.0.2.2 "$LOOPPORT"); c1=$(counter 127.0.0.0/8)
if [ "$r" != OPEN ] && [ "$c1" = "$c0" ]; then
  pass "B: the 10.0.2.2 alias is refused by slirp4netns and leaves the DROP counter unchanged ($c0): it proves slirp's flag, not the guard"
else
  fail "B: 10.0.2.2 alias: $r, counter $c0 -> $c1"
fi
sleep 1
c0=$(counter 127.0.0.0/8)
r=$(probe 127.0.0.1 "$LOOPPORT"); c1=$(counter 127.0.0.0/8)
if [ "$r" != OPEN ] && [ "$(accepts)" = "$n0" ] && [ "${c1:-0}" -gt "${c0:-0}" ]; then
  pass "B: the crafted-loopback probe is dropped by the guard (no accept; 127.0.0.0/8 counter $c0 -> $c1)"
else
  fail "B: crafted loopback: $r, accepts $n0 -> $(accepts), 127.0.0.0/8 counter $c0 -> $c1"
fi
[ "$(accepts)" = "$n0" ] && pass "the host listener saw no accept in phase B" || fail "the host listener accepted in phase B"

# --- the shipped matrix rows (ci-egress-matrix.sh) against the same topology ---------------------
# The guest's routes go back to normal first: the matrix row crafts them itself and restores them.
gx ip route del 127.0.0.0/8 via 10.0.2.2 dev tap0
gx ip route add table local local 127.0.0.0/8 dev lo
gx ip route add table local local 127.0.0.1 dev lo
gx ip route add table local broadcast 127.255.255.255 dev lo
ROWPORT=40223
MATRIX="$REPO/scripts/ci-egress-matrix.sh"
hx bash "$MATRIX" --host-check "$ROWPORT" 10 >"$WORK/hostcheck.out" 2>&1 &
HC=$!
PIDS+=("$HC")
for _ in $(seq 1 30); do grep -q listening "$WORK/hostcheck.out" && break; sleep 0.2; done
MATRIX_HOSTLOOP_PORT=$ROWPORT MATRIX_TIMEOUT=3 gx bash "$MATRIX" --crafted-loopback >"$WORK/crafted.out" 2>&1 || true
wait "$HC" && hc_rc=0 || hc_rc=$?
if [ "$hc_rc" = 0 ]; then pass "matrix --host-check: $(grep '^PASS' "$WORK/hostcheck.out" | cut -c7-)"; else fail "matrix --host-check (exit $hc_rc): $(tr '\n' ' ' <"$WORK/hostcheck.out")"; fi
if grep -q '^PASS  crafted loopback' "$WORK/crafted.out"; then pass "matrix --crafted-loopback ran and reported no OPEN"; else fail "matrix --crafted-loopback: $(tr '\n' ' ' <"$WORK/crafted.out")"; fi
if [ "$(gx ip -4 route show table local | grep -c '127\.')" -ge 3 ] && ! gx ip route show | grep -q '^127\.0\.0\.0/8'; then
  pass "matrix --crafted-loopback restored the guest's routes"
else
  fail "matrix --crafted-loopback left the routes changed: $(gx ip route show | tr '\n' ';')"
fi

echo
echo "NOTE  slirp4netns $(slirp4netns --version | head -n 1 | tr -d '\n'): not node3's 1.0.1. The owner match and the crafted path must be repeated on node3 (plan step 0.4d)."
echo "passed: $PASSES, failed: $FAILS"
[ "$FAILS" = 0 ]
