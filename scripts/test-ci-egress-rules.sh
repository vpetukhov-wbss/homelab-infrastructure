#!/bin/bash
# Test of the CI egress guard (ansible/roles/ci_egress) in a THROWAWAY network namespace.
#
# It renders the real guard script from the role's template, applies it inside the
# namespace for an unprivileged uid and probes from that uid: what must pass, what must be
# blocked (and that a DROP counter, not a closed port, did it), that root is unaffected, that
# apply is idempotent and atomic, that check/recheck notice tampering and that remove
# refuses while the account is in use. It never touches the host's firewall: the very first
# firewall command runs only after the namespace is proven not to be the initial one.
#
# Run as root. From the controller:
#   ansible controller -b -m ansible.builtin.shell -a 'bash /path/to/scripts/test-ci-egress-rules.sh'
# The static checks (the role's defaults against the plan, the removal playbook's task list) need
# no root: `bash scripts/test-ci-egress-rules.sh --static` as the login user (it needs the
# ansible-playbook of the controller's virtualenv for the task list).
#
# Needs: ip (iproute2), iptables (nft backend), setpriv, ping, python3 with jinja2 (the
# controller's system python has it; HOMELAB_PYTHON may point at another interpreter).
# Cannot be tested honestly here: see the "NOTE" lines at the end of a run.
# shellcheck disable=SC2015  # pass() cannot fail, so `A && pass || fail` is an if-then-else here
set -Eeuo pipefail

usage() {
  cat <<'USAGE'
Usage: sudo bash scripts/test-ci-egress-rules.sh [--keep]
       bash scripts/test-ci-egress-rules.sh --static
  Runs the CI egress guard test in a disposable network namespace (ci-egress-test-<pid>).
  --keep    do not delete the namespace and the scratch directory at the end (debugging)
  --static  only the checks that need neither root nor a namespace: the role's defaults equal
            the plan's rule set, and the removal playbook selects tasks
  --help   this text
Exit status 0 only if every check passed.
USAGE
}

KEEP=0
STATIC=0
case "${1:-}" in
  -h | --help) usage; exit 0 ;;
  --keep) KEEP=1 ;;
  --static) STATIC=1 ;;
  "") ;;
  *) usage >&2; exit 2 ;;
esac

SELF=$(readlink -f "${BASH_SOURCE[0]}")
REPO=$(cd "$(dirname "$SELF")/.." && pwd)

# --- static checks: no root, no namespace ------------------------------------------------
# The rule set below the namespace test is rendered from hand-copied values on purpose (an
# independent statement of the plan); these checks compare the SHIPPED defaults to the same plan,
# so that a dropped range or a changed port in defaults/main.yml cannot ship unnoticed.
S_PASS=0
S_FAIL=0
spass() { S_PASS=$((S_PASS + 1)); echo "PASS  $*"; }
sfail() { S_FAIL=$((S_FAIL + 1)); echo "FAIL  $*"; }
NOTES=()
note() { NOTES+=("$*"); }

static_defaults() {
  local out
  if out=$(python3 -I - "$REPO/ansible/roles/ci_egress/defaults/main.yml" 2>&1 <<'PY'
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
plan = ["127.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16",
        "169.254.0.0/16", "100.64.0.0/10", "0.0.0.0/8", "224.0.0.0/3"]
errors = []
if d.get("ci_egress_drop_cidrs") != plan:
    errors.append("ci_egress_drop_cidrs %r != the plan's eight ranges, in order %r" % (d.get("ci_egress_drop_cidrs"), plan))
if d.get("ci_egress_dns_stub") != "127.0.0.53":
    errors.append("ci_egress_dns_stub is %r, the plan allows 127.0.0.53 only" % d.get("ci_egress_dns_stub"))
allow = d.get("ci_egress_allow_tcp")
if not isinstance(allow, list) or [e.get("port") for e in allow] != [443] or "wg_overlay_ip" not in str(allow[0].get("ip")):
    errors.append("ci_egress_allow_tcp must be exactly one entry: the edge node's overlay IP, port 443 (got %r)" % (allow,))
udp = d.get("ci_egress_allow_udp")
if not isinstance(udp, list) or [e.get("port") for e in udp] != [51821] or "ansible_host" not in str(udp[0].get("ip")):
    errors.append("ci_egress_allow_udp must be exactly one entry: the edge node's LAN address, the wg1 port 51821 (got %r)" % (udp,))
if d.get("ci_egress_allow_without_caddy_lock") is not False:
    errors.append("ci_egress_allow_without_caddy_lock must default to false")
if errors:
    print("\n".join(errors)); sys.exit(1)
PY
  ); then spass "role defaults equal the plan: eight DROP ranges, 127.0.0.53 the only loopback exception, one allow entry (edge:443) and wg1's packets to it (udp 51821)"
  else sfail "role defaults drifted from the plan: $out"; fi
}

static_playbook() {
  local ap out
  ap=$(command -v ansible-playbook || true)
  if [ -z "$ap" ]; then
    for c in /home/*/homelab/.venv/bin/ansible-playbook; do [ -x "$c" ] && ap=$c && break; done
  fi
  if [ -z "$ap" ] || [ "$(id -u)" = 0 ]; then
    note "removal playbook task list NOT checked here (needs ansible-playbook as the login user): run  bash $SELF --static"
    return
  fi
  if out=$(cd "$REPO/ansible" && "$ap" --list-tasks playbooks/ci-egress-remove.yml 2>&1); then
    # Reachable AND honest: the removal's own tasks are listed, and the refusal comes first.
    if printf '%s\n' "$out" | grep -q 'Remove the rules' &&
       [ "$(printf '%s\n' "$out" | grep -m1 -o 'Refuse unless confirmed')" = "Refuse unless confirmed" ] &&
       [ "$(printf '%s\n' "$out" | grep -c 'ci_egress :')" -ge 5 ]; then
      spass "ci-egress-remove.yml selects the removal tasks, the confirmation refusal among them"
    else sfail "ci-egress-remove.yml lists no removal tasks (the documented command would end green having done nothing): $out"; fi
  else sfail "ansible-playbook --list-tasks failed: $out"; fi
}

static_defaults
if [ "$STATIC" = 1 ]; then
  static_playbook
  echo
  for n in "${NOTES[@]}"; do echo "NOTE  $n"; done
  echo "passed: $S_PASS, failed: $S_FAIL"
  [ "$S_FAIL" = 0 ]
  exit
fi

if [ "$(id -u)" != 0 ]; then
  echo "This test needs root (network namespaces, iptables). Run it as:" >&2
  echo "  ansible controller -b -m ansible.builtin.shell -a 'bash $SELF'" >&2
  exit 1
fi

TDIR="$REPO/ansible/roles/ci_egress/templates"
[ -f "$TDIR/homelab-ci-egress.sh.j2" ] || { echo "template not found under $TDIR" >&2; exit 1; }

# --- fixtures -------------------------------------------------------------------------
NS="ci-egress-test-$$"
TUID=65534                       # the account under test: nobody
TUSER=nobody
OTHER_UID=1                      # another unprivileged uid: the guard is by uid, not by "unprivileged"
CHAIN=HOMELAB-CI-EGRESS
WORK=$(mktemp -d /tmp/ci-egress-test.XXXXXX)
chmod 0755 "$WORK"
mkdir -p "$WORK/state" "$WORK/bin"
export HOMELAB_CI_EGRESS_LOCK="$WORK/guard.lock"

PASSES=$S_PASS
FAILS=$S_FAIL
LISTENER_PID=""

cleanup() {
  local rc=$?
  set +e
  [ -n "$LISTENER_PID" ] && kill "$LISTENER_PID" 2>/dev/null
  # Anything still running inside the namespace would keep it alive.
  if ip netns list 2>/dev/null | grep -q "^$NS"; then
    ip netns pids "$NS" 2>/dev/null | xargs -r kill 2>/dev/null
    if [ "$KEEP" = 1 ]; then
      echo "kept: namespace $NS, scratch $WORK"
    else
      ip netns delete "$NS" 2>/dev/null
    fi
  fi
  [ "$KEEP" = 1 ] || rm -rf "$WORK"
  exit "$rc"
}
trap cleanup EXIT

pass() { PASSES=$((PASSES + 1)); echo "PASS  $*"; }
fail() { FAILS=$((FAILS + 1)); echo "FAIL  $*"; }
expect() { # description command...  (command succeeds = pass)
  local d=$1; shift
  if "$@" >/dev/null 2>&1; then pass "$d"; else fail "$d"; fi
}

nsx() { ip netns exec "$NS" "$@"; }
as_uid() { local u=$1; shift; nsx setpriv --reuid="$u" --regid="$u" --clear-groups "$@"; }
guard() { PATH="$WORK/bin:$PATH" nsx "$WORK/homelab-ci-egress" "$@"; }

# --- rendering (the real template, not a copy) -----------------------------------------
PY=${HOMELAB_PYTHON:-}
if [ -z "$PY" ]; then
  for c in python3 /home/*/homelab/.venv/bin/python; do
    if "$c" -c 'import jinja2' 2>/dev/null; then PY=$c; break; fi
  done
fi
[ -n "$PY" ] || { echo "no python with jinja2 found (set HOMELAB_PYTHON)" >&2; exit 1; }

render() { # template output uid
  "$PY" -I -c '
import json, sys, jinja2
tdir, name, out, uid, user, state, alert = sys.argv[1:8]
env = jinja2.Environment(loader=jinja2.FileSystemLoader(tdir), trim_blocks=True,
                         keep_trailing_newline=True, undefined=jinja2.StrictUndefined)
v = {
    "ci_egress_user": user, "ci_egress_uid": int(uid), "ci_egress_chain": "HOMELAB-CI-EGRESS",
    "ci_egress_script": "/usr/local/sbin/homelab-ci-egress", "ci_egress_unit": "homelab-ci-egress.service",
    "ci_egress_state_dir": state, "ci_egress_alert_command": alert, "ci_egress_alert_min_interval": 900,
    "ci_egress_dns_stub": "127.0.0.53",
    "ci_egress_allow_tcp": [{"ip": "10.44.0.1", "port": 443, "comment": "Caddy"}],
    "ci_egress_allow_udp": [{"ip": "192.168.0.101", "port": 51821, "comment": "wg1"}],
    # Hand-copied from the plan (П1) as an independent statement of it; the shipped defaults are
    # compared to the plan by the static checks above.
    "ci_egress_drop_cidrs": ["127.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16",
                             "169.254.0.0/16", "100.64.0.0/10", "0.0.0.0/8", "224.0.0.0/3"],
}
open(out, "w").write(env.get_template(name).render(**v))
' "$TDIR" "$1" "$2" "$3" "$TUSER" "$WORK/state" "$WORK/bin/alert"
}

render homelab-ci-egress.sh.j2 "$WORK/homelab-ci-egress" "$TUID"
render homelab-ci-egress.sh.j2 "$WORK/homelab-ci-egress-wronguid" 65533
chmod 0755 "$WORK/homelab-ci-egress" "$WORK/homelab-ci-egress-wronguid"
bash -n "$WORK/homelab-ci-egress" || { echo "rendered script does not parse" >&2; exit 1; }

# Stubs that only exist on the script's PATH: an alert recorder, and a systemctl that says
# the guard unit is active (there is no such unit in the namespace test).
cat >"$WORK/bin/alert" <<EOF
#!/bin/sh
echo "\$1|\$3" >>"$WORK/alerts.log"
EOF
# The user manager answers `active` while the file $WORK/user-active exists.
cat >"$WORK/bin/systemctl" <<EOF
#!/bin/sh
if [ "\$*" = "is-active --quiet homelab-ci-egress.service" ]; then exit 0; fi
if [ "\$*" = "is-active --quiet user@$TUID.service" ] && [ -e "$WORK/user-active" ]; then exit 0; fi
exec /usr/bin/systemctl "\$@"
EOF
chmod 0755 "$WORK/bin/alert" "$WORK/bin/systemctl"
: >"$WORK/alerts.log"

cat >"$WORK/probe.py" <<'EOF'
# probe.py tcp|udp HOST PORT   -> prints OPEN | TIMEOUT | REFUSED | ERROR <errno>
import socket, sys
kind, host, port = sys.argv[1], sys.argv[2], int(sys.argv[3])
fam = socket.AF_INET6 if ":" in host else socket.AF_INET
try:
    if kind == "tcp":
        s = socket.socket(fam, socket.SOCK_STREAM)
        s.settimeout(2.0)
        s.connect((host, port))
        s.recv(1)
        print("OPEN")
    else:
        s = socket.socket(fam, socket.SOCK_DGRAM)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        s.settimeout(1.5)
        s.sendto(b"x", (host, port))
        s.recv(8)
        print("OPEN")
except socket.timeout:
    print("TIMEOUT")
except ConnectionRefusedError:
    print("REFUSED")
except OSError as e:
    print("ERROR", e.errno)
EOF

cat >"$WORK/listen.py" <<'EOF'
# One process, many listeners (TCP: send a byte and close; UDP: echo), run as root in the namespace.
import selectors, socket, sys
spec = [l.split() for l in open(sys.argv[1]).read().splitlines() if l.strip()]
sel = selectors.DefaultSelector()
for proto, host, port in spec:
    fam = socket.AF_INET6 if ":" in host else socket.AF_INET
    s = socket.socket(fam, socket.SOCK_STREAM if proto == "tcp" else socket.SOCK_DGRAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind((host, int(port)))
    if proto == "tcp":
        s.listen(16)
    sel.register(s, selectors.EVENT_READ, proto)
print("ready", flush=True)
while True:
    for key, _ in sel.select():
        s, proto = key.fileobj, key.data
        if proto == "tcp":
            c, _ = s.accept()
            c.send(b"x")
            c.close()
        else:
            data, addr = s.recvfrom(64)
            s.sendto(data, addr)
EOF

# --- namespace, and proof that it is not the initial one --------------------------------
ip netns add "$NS"
host_ns=$(readlink /proc/1/ns/net)
inner_ns=$(nsx readlink /proc/self/ns/net)
if [ -z "$inner_ns" ] || [ "$inner_ns" = "$host_ns" ]; then
  echo "ABORT: $NS is not a separate network namespace; no firewall command was run" >&2
  exit 1
fi
if ! nsx iptables -w -t raw -S | grep -qx -e '-P OUTPUT ACCEPT'; then
  echo "ABORT: unexpected raw table in $NS" >&2; exit 1
fi
if [ "$(nsx iptables -w -t raw -S | grep -c -e '-A')" != 0 ]; then
  echo "ABORT: the new namespace has raw rules already" >&2; exit 1
fi
pass "namespace $NS is separate from the initial one ($inner_ns vs $host_ns), raw table empty"

# A process of the test uid anywhere on the host would make `remove` refuse for the wrong reason.
if ps -e -o uid= | awk -v u="$TUID" '$1 == u {f = 1} END {exit !f}'; then
  echo "ABORT: a process of uid $TUID already runs on this host; pick another test account" >&2; exit 1
fi

# Addresses: the protected ranges, the Internet stand-in (TEST-NET), the DNS stub, IPv6.
nsx ip link set lo up
nsx ip link add dummy0 type dummy
nsx ip link set dummy0 up multicast on
for a in 10.44.0.1 10.44.0.2 10.44.0.3 172.17.0.1 172.20.0.2 192.168.77.1 169.254.169.254 \
         100.64.0.1 192.0.2.10 127.0.0.53; do
  if [ "$a" = 127.0.0.53 ]; then nsx ip addr add "$a/32" dev lo; else nsx ip addr add "$a/32" dev dummy0; fi
done
nsx sysctl -qw net.ipv6.conf.all.disable_ipv6=0
nsx ip -6 addr add 2001:db8::1/128 dev dummy0 nodad
nsx ip route add 224.0.0.0/4 dev dummy0
# Jobs ping through ICMP datagram sockets (the host's default is 0 2147483647; a new namespace starts at 1 0).
nsx sysctl -qw net.ipv4.ping_group_range="0 2147483647"

cat >"$WORK/listeners" <<'EOF'
tcp 192.0.2.10 80
udp 192.0.2.10 80
tcp 127.0.0.53 53
udp 127.0.0.53 53
tcp 127.0.0.53 8053
tcp 127.0.0.1 22
tcp 127.0.0.1 5432
tcp 10.44.0.1 443
udp 10.44.0.1 443
tcp 10.44.0.1 80
tcp 10.44.0.1 5672
tcp 10.44.0.1 8200
tcp 10.44.0.1 22
tcp 10.44.0.2 5432
tcp 10.44.0.2 443
tcp 10.44.0.3 5432
tcp 10.44.0.3 6379
tcp 10.44.0.3 3000
tcp 10.44.0.3 2223
udp 10.44.0.3 5432
tcp 172.17.0.1 22
tcp 172.20.0.2 5432
tcp 192.168.77.1 80
tcp 169.254.169.254 80
tcp 100.64.0.1 80
tcp 2001:db8::1 8080
tcp ::1 8080
EOF
nsx python3 -I "$WORK/listen.py" "$WORK/listeners" >"$WORK/listen.out" 2>&1 &
LISTENER_PID=$!
disown "$LISTENER_PID"   # no "Terminated" job notices when the cleanup kills it
for _ in $(seq 1 50); do grep -q ready "$WORK/listen.out" && break; sleep 0.1; done
grep -q ready "$WORK/listen.out" || { echo "listeners did not start:"; cat "$WORK/listen.out"; exit 1; }

# --- helpers over the namespace ---------------------------------------------------------
probe() { # uid kind host port -> prints the outcome word(s)
  local u=$1; shift
  if [ "$u" = 0 ]; then nsx python3 -I "$WORK/probe.py" "$@"; else as_uid "$u" python3 -I "$WORK/probe.py" "$@"; fi
}
ping_as() { # uid host
  local u=$1 h=$2
  if [ "$u" = 0 ]; then nsx ping -c1 -W1 "$h" >/dev/null 2>&1; else as_uid "$u" ping -c1 -W1 "$h" >/dev/null 2>&1; fi
}
# Packets counted by the first rule of the chain that has this target and destination (and, when
# given, a text such as "dpt:53" in the rule's remainder).
counter() { # target dest [extra]
  nsx iptables -w -t raw -L "$CHAIN" -n -v -x 2>/dev/null |
    awk -v t="$1" -v d="$2" -v x="${3:-}" '$3 == t && $9 == d && (x == "" || index($0, x)) {print $1; exit}'
}
ok_open() { # desc uid kind host port
  local d=$1 u=$2 r
  r=$(probe "$u" "${@:3}")
  if [ "$r" = OPEN ]; then pass "$d"; else fail "$d (got: $r)"; fi
}
# Blocked = not OPEN, AND the DROP rule that must have done it counted packets (a closed port
# looks the same as a dropped one: the counter is the proof).
blocked() { # desc uid kind host port dest-cidr
  local d=$1 u=$2 cidr=$6 before after r
  before=$(counter DROP "$cidr")
  r=$(probe "$u" "$3" "$4" "$5")
  after=$(counter DROP "$cidr")
  if [ "$r" != OPEN ] && [ "${after:-0}" -gt "${before:-0}" ]; then
    pass "$d ($r, DROP $cidr: $before -> $after)"
  else
    fail "$d (got: $r, DROP $cidr counter $before -> $after)"
  fi
}
blocked_ping() { # desc uid host dest-cidr
  local before after
  before=$(counter DROP "$4")
  if ping_as "$2" "$3"; then
    fail "$1 (ping answered)"; return
  fi
  after=$(counter DROP "$4")
  if [ "${after:-0}" -gt "${before:-0}" ]; then pass "$1 (DROP $4: $before -> $after)"; else fail "$1 (counter $before -> $after)"; fi
}

# --- 1. control: before the guard everything is reachable (so a later block is the guard's) ---
r=$(probe "$TUID" tcp 10.44.0.2 5432); [ "$r" = OPEN ] && pass "control: before apply, uid $TUID reaches 10.44.0.2:5432" || fail "control TCP ($r)"
r=$(probe "$TUID" udp 10.44.0.3 5432); [ "$r" = OPEN ] && pass "control: before apply, UDP echo works" || fail "control UDP ($r)"
r=$(probe "$TUID" tcp 2001:db8::1 8080); [ "$r" = OPEN ] && pass "control: before apply, IPv6 works" || fail "control IPv6 ($r)"
r=$(probe "$TUID" tcp 127.0.0.1 22); [ "$r" = OPEN ] && pass "control: before apply, loopback service works" || fail "control loopback ($r)"
ping_as "$TUID" 10.44.0.2 && pass "control: before apply, ICMP works through ping sockets" || fail "control ICMP"

# --- 2. apply -------------------------------------------------------------------------------
if guard apply >"$WORK/apply1.out" 2>&1; then pass "apply exits 0"; else fail "apply failed: $(cat "$WORK/apply1.out")"; fi
expect "check passes after apply" guard check
chain_now=$(nsx iptables -w -t raw -S "$CHAIN")
[ "$(printf '%s\n' "$chain_now" | wc -l)" = 14 ] && pass "chain has 14 lines (-N + 13 rules, plan order)" || fail "chain has $(printf '%s\n' "$chain_now" | wc -l) lines"
# The plan's order, written out by hand (independent of the template):
expected_text=$(cat <<'EOF'
-N HOMELAB-CI-EGRESS
-A HOMELAB-CI-EGRESS -d 127.0.0.53/32 -p udp -m udp --dport 53 -j RETURN
-A HOMELAB-CI-EGRESS -d 127.0.0.53/32 -p tcp -m tcp --dport 53 -j RETURN
-A HOMELAB-CI-EGRESS -d 10.44.0.1/32 -p tcp -m tcp --dport 443 -j RETURN
-A HOMELAB-CI-EGRESS -d 192.168.0.101/32 -p udp -m udp --dport 51821 -j RETURN
-A HOMELAB-CI-EGRESS -d 127.0.0.0/8 -j DROP
-A HOMELAB-CI-EGRESS -d 10.0.0.0/8 -j DROP
-A HOMELAB-CI-EGRESS -d 172.16.0.0/12 -j DROP
-A HOMELAB-CI-EGRESS -d 192.168.0.0/16 -j DROP
-A HOMELAB-CI-EGRESS -d 169.254.0.0/16 -j DROP
-A HOMELAB-CI-EGRESS -d 100.64.0.0/10 -j DROP
-A HOMELAB-CI-EGRESS -d 0.0.0.0/8 -j DROP
-A HOMELAB-CI-EGRESS -d 224.0.0.0/3 -j DROP
-A HOMELAB-CI-EGRESS -j RETURN
EOF
)
[ "$chain_now" = "$expected_text" ] && pass "live chain equals the plan's rules text for text" || fail "live chain differs from the plan: $chain_now"
first4=$(nsx iptables -w -t raw -S OUTPUT | awk '/^-A / {print; exit}')
[ "$first4" = "-A OUTPUT -m owner --uid-owner $TUID -j $CHAIN" ] && pass "v4 jump is rule 1 of raw OUTPUT" || fail "v4 jump: $first4"
first6=$(nsx ip6tables -w -t raw -S OUTPUT | awk '/^-A / {print; exit}')
[ "$first6" = "-A OUTPUT -m owner --uid-owner $TUID -j DROP" ] && pass "v6 DROP is rule 1 of raw OUTPUT" || fail "v6 rule: $first6"

# --- 3. what must work ----------------------------------------------------------------------
ok_open "Internet stand-in 192.0.2.10:80 TCP reachable" "$TUID" tcp 192.0.2.10 80
ok_open "Internet stand-in 192.0.2.10:80 UDP reachable" "$TUID" udp 192.0.2.10 80
ping_as "$TUID" 192.0.2.10 && pass "Internet stand-in ICMP reachable" || fail "Internet stand-in ICMP"
ok_open "DNS stub 127.0.0.53:53 UDP reachable" "$TUID" udp 127.0.0.53 53
ok_open "DNS stub 127.0.0.53:53 TCP reachable" "$TUID" tcp 127.0.0.53 53
ok_open "Caddy 10.44.0.1:443 TCP reachable" "$TUID" tcp 10.44.0.1 443

# --- 4. what must be blocked, each proven by its DROP counter ---------------------------------
blocked "DNS stub on another port (127.0.0.53:8053)" "$TUID" tcp 127.0.0.53 8053 127.0.0.0/8
blocked "loopback service 127.0.0.1:22" "$TUID" tcp 127.0.0.1 22 127.0.0.0/8
blocked "loopback service 127.0.0.1:5432" "$TUID" tcp 127.0.0.1 5432 127.0.0.0/8
blocked "0.0.0.0 (the kernel turns it into loopback)" "$TUID" tcp 0.0.0.0 22 127.0.0.0/8
blocked "Caddy host, port 80" "$TUID" tcp 10.44.0.1 80 10.0.0.0/8
blocked "Caddy host, UDP 443 (the allow rule is tcp only)" "$TUID" udp 10.44.0.1 443 10.0.0.0/8
blocked "RabbitMQ 10.44.0.1:5672" "$TUID" tcp 10.44.0.1 5672 10.0.0.0/8
blocked "Vault 10.44.0.1:8200" "$TUID" tcp 10.44.0.1 8200 10.0.0.0/8
blocked "SSH 10.44.0.1:22" "$TUID" tcp 10.44.0.1 22 10.0.0.0/8
blocked "PostgreSQL 10.44.0.2:5432" "$TUID" tcp 10.44.0.2 5432 10.0.0.0/8
blocked "another port of the Caddy IP's neighbour 10.44.0.2:443" "$TUID" tcp 10.44.0.2 443 10.0.0.0/8
blocked "PostgreSQL standby 10.44.0.3:5432" "$TUID" tcp 10.44.0.3 5432 10.0.0.0/8
blocked "Redis 10.44.0.3:6379" "$TUID" tcp 10.44.0.3 6379 10.0.0.0/8
blocked "Gitea direct 10.44.0.3:3000" "$TUID" tcp 10.44.0.3 3000 10.0.0.0/8
blocked "Gitea SSH 10.44.0.3:2223" "$TUID" tcp 10.44.0.3 2223 10.0.0.0/8
blocked "UDP to 10.44.0.3:5432" "$TUID" udp 10.44.0.3 5432 10.0.0.0/8
blocked "Docker bridge 172.17.0.1:22" "$TUID" tcp 172.17.0.1 22 172.16.0.0/12
blocked "Docker bridge container 172.20.0.2:5432" "$TUID" tcp 172.20.0.2 5432 172.16.0.0/12
blocked "LAN 192.168.77.1:80" "$TUID" tcp 192.168.77.1 80 192.168.0.0/16
blocked "link-local 169.254.169.254:80 (metadata)" "$TUID" tcp 169.254.169.254 80 169.254.0.0/16
blocked "CGNAT 100.64.0.1:80" "$TUID" tcp 100.64.0.1 80 100.64.0.0/10
blocked "multicast 224.0.0.251 UDP 5353" "$TUID" udp 224.0.0.251 5353 224.0.0.0/3
blocked "multicast 239.255.255.250 UDP 1900" "$TUID" udp 239.255.255.250 1900 224.0.0.0/3
blocked_ping "ICMP to 10.44.0.2" "$TUID" 10.44.0.2 10.0.0.0/8
blocked_ping "ICMP to 192.168.77.1" "$TUID" 192.168.77.1 192.168.0.0/16
blocked_ping "ICMP to 172.17.0.1" "$TUID" 172.17.0.1 172.16.0.0/12
blocked_ping "ICMP to 127.0.0.1" "$TUID" 127.0.0.1 127.0.0.0/8

# IPv6: a plain DROP for the uid; the counter lives on the rule in raw OUTPUT.
c6_before=$(nsx ip6tables -w -t raw -L OUTPUT -n -v -x | awk '$3 == "DROP" {print $1; exit}')
r=$(probe "$TUID" tcp 2001:db8::1 8080)
r2=$(probe "$TUID" tcp ::1 8080)
c6_after=$(nsx ip6tables -w -t raw -L OUTPUT -n -v -x | awk '$3 == "DROP" {print $1; exit}')
if [ "$r" != OPEN ] && [ "$r2" != OPEN ] && [ "${c6_after:-0}" -gt "${c6_before:-0}" ]; then
  pass "IPv6 (global and ::1) blocked (v6 DROP counter $c6_before -> $c6_after)"
else
  fail "IPv6 not blocked: $r / $r2 (counter $c6_before -> $c6_after)"
fi

# The allow rules must have counted too (the traffic took the allow path, not the final RETURN).
for spec in "RETURN 127.0.0.53 dpt:53" "RETURN 10.44.0.1 dpt:443"; do
  # shellcheck disable=SC2086
  c=$(counter $spec)
  [ "${c:-0}" -gt 0 ] && pass "allow rule [$spec] counted packets ($c)" || fail "allow rule [$spec] did not count"
done
c=$(counter RETURN 0.0.0.0/0)
[ "${c:-0}" -gt 0 ] && pass "final RETURN (Internet) counted packets ($c)" || fail "final RETURN did not count"

# --- 5. who is NOT affected --------------------------------------------------------------------
ok_open "root reaches 10.44.0.2:5432 (the guard is by uid)" 0 tcp 10.44.0.2 5432
ok_open "root reaches 127.0.0.1:22" 0 tcp 127.0.0.1 22
ok_open "root reaches IPv6 ::1:8080" 0 tcp ::1 8080
ping_as 0 10.44.0.2 && pass "root ICMP to 10.44.0.2 works" || fail "root ICMP blocked"
ok_open "another unprivileged uid ($OTHER_UID) reaches 10.44.0.2:5432 (documented limit: only the CI uid is filtered)" "$OTHER_UID" tcp 10.44.0.2 5432

# --- 6. idempotency: nothing changes, counters survive ------------------------------------------------
save_before=$(nsx iptables -w -t raw -S; nsx ip6tables -w -t raw -S)
cnt_before=$(counter DROP 10.0.0.0/8)
if guard apply >"$WORK/apply2.out" 2>&1 && grep -q 'nothing changed' "$WORK/apply2.out"; then pass "second apply reports nothing changed"; else fail "second apply: $(cat "$WORK/apply2.out")"; fi
save_after=$(nsx iptables -w -t raw -S; nsx ip6tables -w -t raw -S)
[ "$save_before" = "$save_after" ] && pass "rules identical after the second apply" || fail "rules changed on the second apply"
[ "$(counter DROP 10.0.0.0/8)" = "$cnt_before" ] && pass "counters kept (the chain was not rewritten)" || fail "counters reset by a no-op apply"
n=$(nsx iptables -w -t raw -S | grep -c -e " -j $CHAIN\$" || true)
[ "$n" = 1 ] && pass "exactly one v4 jump" || fail "$n v4 jumps"

# --- 7. wrong uid: apply refuses before touching anything ---------------------------------------
if PATH="$WORK/bin:$PATH" nsx "$WORK/homelab-ci-egress-wronguid" apply >"$WORK/wrong.out" 2>&1; then
  fail "apply with a uid that does not match the account succeeded"
else
  grep -q 'uid is not' "$WORK/wrong.out" && pass "apply refuses when the account does not have the configured uid" || fail "wrong-uid message: $(cat "$WORK/wrong.out")"
fi
[ "$(nsx iptables -w -t raw -S)" = "$(printf '%s\n' "$save_after" | head -n "$(nsx iptables -w -t raw -S | wc -l)")" ] || true
expect "rules untouched by the refused apply" guard check

# --- 8. check notices tampering; apply repairs it ------------------------------------------------
tamper() { # description, then the iptables-ish command to run in the namespace
  local d=$1; shift
  nsx "$@" >/dev/null 2>&1 || { fail "tamper step failed: $d"; return; }
  if guard check >"$WORK/check.out" 2>&1; then fail "check passed after: $d"; else pass "check fails after: $d ($(cat "$WORK/check.out"))"; fi
  if guard apply >"$WORK/repair.out" 2>&1 && guard check; then pass "apply repaired: $d"; else fail "apply did not repair: $d ($(cat "$WORK/repair.out"))"; fi
}
tamper "one rule deleted by hand" iptables -w -t raw -D "$CHAIN" 3
tamper "a hole inserted at the top of the chain" iptables -w -t raw -I "$CHAIN" 1 -j RETURN
tamper "the v4 jump deleted" iptables -w -t raw -D OUTPUT 1
tamper "the v6 DROP deleted" ip6tables -w -t raw -D OUTPUT 1
tamper "a duplicate v4 jump" iptables -w -t raw -I OUTPUT 1 -m owner --uid-owner "$TUID" -j "$CHAIN"
nsx iptables -w -t raw -I OUTPUT 1 -j ACCEPT
if guard check >/dev/null 2>&1; then fail "check passed with a foreign rule above the jump"; else pass "check fails with a foreign rule above the jump"; fi
guard apply >/dev/null 2>&1 || true
first4=$(nsx iptables -w -t raw -S OUTPUT | awk '/^-A / {print; exit}')
[ "$first4" = "-A OUTPUT -m owner --uid-owner $TUID -j $CHAIN" ] && pass "apply moved the jump back to rule 1" || fail "jump not first: $first4"
nsx iptables -w -t raw -D OUTPUT -j ACCEPT
expect "check passes again" guard check
# After every repair the traffic is blocked again.
r=$(probe "$TUID" tcp 10.44.0.2 5432); [ "$r" != OPEN ] && pass "after the repairs 10.44.0.2:5432 is blocked again" || fail "still reachable after repairs"

# With the jump gone the traffic IS unfiltered: this is the window the one-minute recheck closes.
nsx iptables -w -t raw -D OUTPUT 1
r=$(probe "$TUID" tcp 10.44.0.2 5432); [ "$r" = OPEN ] && pass "documented window: with the jump deleted the uid is unfiltered ($r)" || fail "no window? got $r"
guard apply >/dev/null 2>&1

# --- 9. recheck: repairs, alerts once, never floods, fails loud ---------------------------------------
: >"$WORK/alerts.log"
rm -f "$WORK"/state/guard-last-alert-* "$WORK/state/guard-incident"
nsx iptables -w -t raw -D OUTPUT 1
if guard recheck >/dev/null 2>&1 && guard check; then pass "recheck repaired a deleted jump"; else fail "recheck did not repair"; fi
[ "$(wc -l <"$WORK/alerts.log")" = 1 ] && pass "recheck sent exactly one alert" || fail "alerts after the first repair: $(cat "$WORK/alerts.log")"
nsx iptables -w -t raw -D "$CHAIN" 5
guard recheck >/dev/null 2>&1 || true
[ "$(wc -l <"$WORK/alerts.log")" = 1 ] && pass "a second break within the interval is repaired without a second alert" || fail "alert flood: $(cat "$WORK/alerts.log")"
expect "and it was repaired" guard check
guard recheck >/dev/null 2>&1 || true
[ "$(wc -l <"$WORK/alerts.log")" = 1 ] && pass "recheck of a healthy guard is silent" || fail "alert on a healthy guard"

# A repair that fails: the old chain stays, recheck exits non-zero, one urgent alert, incident recorded.
cat >"$WORK/bin/iptables-restore" <<'EOF'
#!/bin/sh
cat >/dev/null
exit 1
EOF
chmod 0755 "$WORK/bin/iptables-restore"
# The stamp of the earlier "re-applied" notice is deliberately left: the urgent message has its
# own stamp and must not be swallowed by it.
nsx iptables -w -t raw -D "$CHAIN" 5
lines_before=$(nsx iptables -w -t raw -S "$CHAIN" | wc -l)
if guard apply >/dev/null 2>&1; then fail "apply succeeded although iptables-restore fails"; else pass "apply fails closed when iptables-restore fails"; fi
[ "$(nsx iptables -w -t raw -S "$CHAIN" | wc -l)" = "$lines_before" ] && pass "failed apply left the previous chain untouched (atomic)" || fail "chain changed by a failed apply"
if guard recheck >/dev/null 2>&1; then fail "recheck exited 0 although it could not repair"; else pass "recheck exits non-zero when it cannot repair"; fi
grep -q '|urgent' "$WORK/alerts.log" && pass "an urgent alert was sent for the failed repair, within the interval of the earlier notice" || fail "no urgent alert: $(cat "$WORK/alerts.log")"
[ -e "$WORK/state/guard-incident" ] && pass "incident recorded (no repeat alerts while it lasts)" || fail "no incident file"
rm -f "$WORK/bin/iptables-restore"
guard recheck >/dev/null 2>&1 || true
expect "once the cause is gone recheck repairs" guard check
[ ! -e "$WORK/state/guard-incident" ] && pass "incident cleared after the repair" || fail "incident file left"

# The sleeper is started by the shell function in a subshell: kill it by uid, not by pid.
# Disowned and silenced: no job-control "Terminated" lines in the output.
start_sleeper() { as_uid "${1:-$TUID}" sleep 120 >/dev/null 2>&1 & disown; }
stop_sleeper() { pkill -U "${1:-$TUID}" -x sleep 2>/dev/null || true; sleep 0.3; }

# --- 10. remove refuses while the account is in use ------------------------------------------------
start_sleeper
sleep 0.5
if guard remove >"$WORK/rm1.out" 2>&1; then fail "remove succeeded while a process of the uid runs"; else
  grep -q 'refusing' "$WORK/rm1.out" && pass "remove refuses while a process of uid $TUID runs" || fail "remove message: $(cat "$WORK/rm1.out")"
fi
expect "rules intact after the refused remove" guard check
stop_sleeper
# The override exists, is loudly named, and works.
start_sleeper
sleep 0.5
if guard remove --force-remove-while-ci-is-running >"$WORK/rm2.out" 2>&1 && grep -q WARNING "$WORK/rm2.out"; then pass "the override removes with a warning"; else fail "override: $(cat "$WORK/rm2.out")"; fi
stop_sleeper
guard apply >/dev/null 2>&1 && pass "re-apply after the override" || fail "re-apply failed"
# And a clean remove, with nothing running.
if guard remove >"$WORK/rm3.out" 2>&1; then pass "remove succeeds with nothing running"; else fail "remove: $(cat "$WORK/rm3.out")"; fi
if nsx iptables -w -t raw -S | grep -q "$CHAIN"; then fail "the v4 chain or jump is still there"; else pass "v4 chain and jump are gone"; fi
if nsx ip6tables -w -t raw -S | grep -q -e '--uid-owner'; then fail "the v6 rule is still there"; else pass "v6 rule is gone"; fi
r=$(probe "$TUID" tcp 10.44.0.2 5432); [ "$r" = OPEN ] && pass "after remove the uid is unfiltered (as expected)" || fail "still blocked after remove ($r)"
guard apply >/dev/null 2>&1 && guard check && pass "apply after a remove rebuilds everything" || fail "apply after remove"

# --- 10b. the other halves of remove's busy guard (each was an unkilled mutant of the first review) ---
# (a) user@<uid>.service active, no process of the uid: the stub answers `active` for that unit.
: >"$WORK/user-active"
if guard remove >"$WORK/rm4.out" 2>&1; then fail "remove succeeded while user@$TUID.service is active"; else
  grep -q "user@$TUID.service is active" "$WORK/rm4.out" && pass "remove refuses while user@$TUID.service is active (no process of the uid)" || fail "user@ refusal message: $(cat "$WORK/rm4.out")"
fi
expect "rules intact after the user@ refusal" guard check
rm -f "$WORK/user-active"

# (b) a process in the account's subordinate-id range (a job container's processes), through a fake
# subuid file: first=700000, count=1000. uid first+1 must count, uid first+count (one past the range) must not.
printf '%s:700000:1000\n' "$TUSER" >"$WORK/subuid"
export_subuid() { HOMELAB_CI_EGRESS_SUBUID_FILE="$WORK/subuid" guard "$@"; }
start_sleeper 700001
sleep 0.5
if export_subuid remove >"$WORK/rm5.out" 2>&1; then
  fail "remove succeeded while a process runs at subuid first+1"
else
  grep -q 'subuid range' "$WORK/rm5.out" && pass "remove refuses while a process runs in the subuid range (uid 700001)" || fail "subuid refusal message: $(cat "$WORK/rm5.out")"
fi
expect "rules intact after the subuid refusal" guard check
stop_sleeper 700001
start_sleeper 701000
sleep 0.5
if export_subuid remove >"$WORK/rm6.out" 2>&1; then
  pass "a process one past the subuid range (uid 701000) does not block remove"
else
  fail "remove refused for a uid outside the range: $(cat "$WORK/rm6.out")"
fi
stop_sleeper 701000
guard apply >/dev/null 2>&1 && guard check && pass "apply after that remove rebuilds everything" || fail "apply after the range test"

# (c) a duplicate jump whose delete fails: apply must fail with the placement diagnostic. (Without
# the `|| return 1` the final verification still fails apply, but later and with another message.)
real_iptables=$(command -v iptables)
cat >"$WORK/bin/iptables" <<EOF
#!/bin/sh
case "\$*" in *"-t raw -D OUTPUT"*) exit 1 ;; esac
exec $real_iptables "\$@"
EOF
chmod 0755 "$WORK/bin/iptables"
nsx iptables -w -t raw -I OUTPUT 1 -m owner --uid-owner "$TUID" -j "$CHAIN"
if guard apply >"$WORK/dup.out" 2>&1; then fail "apply succeeded although the duplicate jump could not be deleted"; else
  grep -q 'cannot place the v4 jump' "$WORK/dup.out" && pass "apply fails with the placement diagnostic when a duplicate jump cannot be deleted" || fail "duplicate-delete diagnostic: $(cat "$WORK/dup.out")"
fi
rm -f "$WORK/bin/iptables"
guard apply >/dev/null 2>&1 && guard check && pass "apply repairs the duplicate once the delete works again" || fail "duplicate not repaired"

# --- 11. the host was not touched ---------------------------------------------------------------------
if iptables -w -t raw -S 2>/dev/null | grep -q "$CHAIN"; then fail "the host's raw table has $CHAIN: the test leaked"; else pass "the host's raw table has no $CHAIN"; fi

note "0.0.0.0/8 (other than 0.0.0.0 itself) and 240.0.0.0/4 or 255.255.255.255: the kernel refuses these before the OUTPUT hook (network unreachable), so no packet reaches the rule and its counter cannot be shown; the rules are in the chain, and the text comparison proves they are there."
note "The owner match for sockets made by slirp4netns is tested separately by scripts/test-ci-egress-slirp.sh (a slirp4netns process under the guarded uid, in namespaces). Not tested anywhere offline: the real rootless daemon (plan step 0.4d), boot order (reboot), the host's real ufw/Docker rules, and iptables 1.8.7 on Ubuntu 22.04 (this host runs a newer iptables-nft)."
echo
for n in "${NOTES[@]}"; do echo "NOTE  $n"; done
echo
echo "passed: $PASSES, failed: $FAILS"
[ "$FAILS" = 0 ]
