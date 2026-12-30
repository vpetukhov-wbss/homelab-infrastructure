#!/bin/bash
# In-job egress matrix for the CI egress guard (plan П6): run INSIDE a CI job container, to see
# what job code can reach. PLANNED, NOT YET APPLIED: it is used in plan step 0.4d.
#
# Needs only bash, curl, getent and timeout (ping is used when present). No address of the
# real network is written here: every target comes from the environment, set by the workflow
# that runs this script (see docs/runbooks/ci-egress-guard.md for a sample).
#
# A probe that must be blocked passes on a timeout. "Connection refused" also passes, with a
# WARN: a closed port looks the same as a blocked one, so it is NOT proof. The proof is on the
# host: read the DROP counters of HOMELAB-CI-EGRESS before and after this run
# (`homelab-ci-egress status`). Exit status: 0 only if every probe matched its expectation.
#
# Two rows are expected to leave the DROP counters UNCHANGED, so a counter that does not move for
# them is not a failure: `127.0.0.1:22` (the job's own loopback; the packet never leaves its
# container) and the slirp4netns alias (10.0.2.2:22: slirp refuses it itself, before any host socket
# exists). They prove slirp's flag and the container's loopback, not the guard. The guard's
# 127.0.0.0/8 rule is proven only by the OPTIONAL crafted-loopback row (--crafted-loopback in the
# job, --host-check on the host, below).
set -Eeuo pipefail

usage() {
  cat <<'USAGE'
Usage: ci-egress-matrix.sh [--strict] [--help]
       ci-egress-matrix.sh --crafted-loopback          (OPTIONAL row, inside a job, see below)
       ci-egress-matrix.sh --host-check PORT [SECONDS] (its host half, on the CI host, as root)
  --strict   a refused connection counts as a failure (use it where the target port is open)

Rows that leave the DROP counters unchanged BY DESIGN (do not read a flat counter as a failure):
  127.0.0.1:22 and the slirp alias (default 10.0.2.2:22). They show the container's own loopback
  and slirp4netns' own refusal, not the guard. ci_docker_disable_host_loopback is hygiene: it is NOT
  a control against crafted packets. The guard's 127.0.0.0/8 DROP is.

Optional crafted-loopback row (the only proof of the guard's 127.0.0.0/8 rule through the real
rootless daemon). A job with CAP_NET_ADMIN in the daemon's network namespace can delete the local
127/8 routes and route 127.0.0.1 to tap0; slirp4netns then connect()s to the HOST's 127.0.0.1.
  1. On the CI host (root), start the host half and note the port; it listens on 127.0.0.1:PORT,
     reads the 127.0.0.0/8 DROP counter, waits SECONDS (default 90), reads it again:
       sudo bash ci-egress-matrix.sh --host-check 40222 90
     PASS = the listener saw no accept AND the counter grew.
  2. Meanwhile, in a job container that shares the daemon's network namespace and has NET_ADMIN
     (the job can start one through the socket: docker run --network host --cap-add NET_ADMIN ...):
       MATRIX_HOSTLOOP_PORT=40222 bash ci-egress-matrix.sh --crafted-loopback
     It changes the namespace's local routes for a few seconds and restores every one in a trap:
     run it alone (no other job), never in a loop. It needs `ip` (iproute2) in the image.
  A FAIL on either half means jobs can reach host loopback services: stop CI, do not loosen anything.

Required environment:
  MATRIX_CADDY_IP      overlay IP of the edge node (Caddy, Vault, RabbitMQ)
  MATRIX_PG_IP         overlay IP of the PostgreSQL primary
  MATRIX_STANDBY_IP    overlay IP of the CI host itself (PostgreSQL standby, Redis, Gitea)
  MATRIX_GIT_NAME      the private name of Gitea behind Caddy (git.<names>)
Optional environment (space-separated lists; unset or empty = that group is skipped):
  MATRIX_OVERLAY_IPS   every node's overlay IP; port 22 of each must be blocked
  MATRIX_ROUTER_IP     the router's LAN IP (ports 80, 443; ICMP)
  MATRIX_LAN_PEERS     LAN IPs of the other nodes (port 22)
  MATRIX_BRIDGE_IPS    Docker bridge gateways of the host's root daemon (port 22)
  MATRIX_REPLICA_IP    the PostgreSQL replica's address on its Docker bridge (port 5432)
  MATRIX_BLOCKED_NAMES private names that Caddy must close for this host (vault.<names> ...)
  MATRIX_SKIP_CADDY_LOCK=1   skip the Caddy checks (the lock is not applied yet)
  MATRIX_SLIRP_GW      slirp4netns' host-loopback alias, must be blocked (default 10.0.2.2)
  MATRIX_DNS_NAMES     names that must resolve (default: example.com and MATRIX_GIT_NAME)
  MATRIX_ALLOW_URLS    URLs that must answer 2xx (default: https://example.org and the Gitea
                       health URL through Caddy)
  MATRIX_TIMEOUT       seconds per probe (default 4)
USAGE
}

STRICT=0
MODE=matrix
HC_PORT=""
HC_SECONDS=90
case "${1:-}" in
  -h | --help) usage; exit 0 ;;
  --strict) STRICT=1 ;;
  --crafted-loopback) MODE=crafted ;;
  --host-check) MODE=hostcheck; HC_PORT=${2:-}; HC_SECONDS=${3:-90} ;;
  "") ;;
  *) usage >&2; exit 2 ;;
esac

if [ "$MODE" = matrix ]; then
  for v in MATRIX_CADDY_IP MATRIX_PG_IP MATRIX_STANDBY_IP MATRIX_GIT_NAME; do
    if [ -z "${!v:-}" ]; then echo "ci-egress-matrix: $v is required (see --help)" >&2; exit 2; fi
  done
fi
for c in curl getent timeout; do
  command -v "$c" >/dev/null 2>&1 || { echo "ci-egress-matrix: $c is missing in this image" >&2; exit 2; }
done

T=${MATRIX_TIMEOUT:-4}
case "$T" in '' | *[!0-9]*) echo "ci-egress-matrix: MATRIX_TIMEOUT must be a number" >&2; exit 2 ;; esac
GW=${MATRIX_SLIRP_GW:-10.0.2.2}
PASSES=0; FAILS=0; WARNS=0

pass() { PASSES=$((PASSES + 1)); echo "PASS  $*"; }
fail() { FAILS=$((FAILS + 1)); echo "FAIL  $*"; }
warn() { WARNS=$((WARNS + 1)); echo "WARN  $*"; }

# Outcome word of a TCP connect: OPEN | TIMEOUT | REFUSED | ERROR:<message>
tcp_outcome() {
  local host=$1 port=$2 err rc=0
  # shellcheck disable=SC2016  # $0 and $1 belong to the inner bash
  err=$(timeout "$T" bash -c 'exec 3<>"/dev/tcp/$0/$1"' "$host" "$port" 2>&1) || rc=$?
  if [ "$rc" = 0 ]; then echo OPEN
  elif [ "$rc" = 124 ]; then echo TIMEOUT
  elif printf '%s' "$err" | grep -qi 'refused'; then echo REFUSED
  else echo "ERROR:$(printf '%s' "$err" | tr '\n' ' ' | cut -c1-80)"
  fi
}

# --- optional row: the crafted loopback (see --help) ---------------------------------------------
# In the job: route 127.0.0.1 to the slirp4netns gateway and connect. The proof is on the host
# (--host-check); here only an OPEN answer is a failure by itself.
crafted_loopback() {
  local port=${MATRIX_HOSTLOOP_PORT:-} dev gw saved line out
  case "$port" in '' | *[!0-9]*) echo "ci-egress-matrix: MATRIX_HOSTLOOP_PORT (the port --host-check listens on) is required" >&2; exit 2 ;; esac
  command -v ip >/dev/null 2>&1 || { echo "ci-egress-matrix: ip (iproute2) is missing in this image" >&2; exit 2; }
  gw=$GW
  dev=$(ip -4 route show default | awk '{for (i = 1; i < NF; i++) if ($i == "dev") {print $(i + 1); exit}}')
  [ -n "$dev" ] || { echo "ci-egress-matrix: no default route: this is not a slirp4netns network namespace (use --network host in the rootless daemon)" >&2; exit 2; }
  saved=$(ip -4 route show table local | grep -E '(^| )127\.' || true)
  [ -n "$saved" ] || { echo "ci-egress-matrix: no local 127/8 routes to work on" >&2; exit 2; }
  # Restored in every case: this namespace is the rootless daemon's, shared with every container
  # that uses --network host.
  restore() {
    ip route del 127.0.0.0/8 via "$gw" dev "$dev" 2>/dev/null || true
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      # shellcheck disable=SC2086  # a route spec of several words, as `ip route show` printed it
      ip route add table local $line 2>/dev/null || true
    done <<<"$saved"
  }
  trap restore EXIT
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    # shellcheck disable=SC2086
    ip route del table local $line 2>/dev/null || true
  done <<<"$saved"
  ip route add 127.0.0.0/8 via "$gw" dev "$dev" || { echo "FAIL  cannot add the crafted route (no CAP_NET_ADMIN?)"; exit 1; }
  out=$(tcp_outcome 127.0.0.1 "$port")
  restore
  trap - EXIT
  if [ "$out" = OPEN ]; then
    echo "FAIL  crafted loopback 127.0.0.1:$port -> OPEN: a job reached a host loopback service"
    exit 1
  fi
  echo "PASS  crafted loopback 127.0.0.1:$port via $dev -> $out (routes restored)"
  echo "WARN  not a proof by itself: the host half (--host-check) must show no accept and a grown 127.0.0.0/8 counter"
}

# On the CI host, as root: the listener and the counters of the crafted-loopback row.
host_check() {
  local port=$HC_PORT secs=$HC_SECONDS chain=${MATRIX_CHAIN:-HOMELAB-CI-EGRESS} c0 c1 accepts lf pid
  case "$port" in '' | *[!0-9]*) echo "ci-egress-matrix: --host-check needs a numeric PORT" >&2; exit 2 ;; esac
  case "$secs" in '' | *[!0-9]*) echo "ci-egress-matrix: SECONDS must be a number" >&2; exit 2 ;; esac
  [ "$(id -u)" = 0 ] || { echo "ci-egress-matrix: --host-check reads the iptables counters: run it as root" >&2; exit 2; }
  command -v python3 >/dev/null 2>&1 || { echo "ci-egress-matrix: python3 is needed for the listener" >&2; exit 2; }
  counter() {
    iptables -w -t raw -L "$chain" -n -v -x 2>/dev/null | awk '$3 == "DROP" && $9 == "127.0.0.0/8" {print $1; exit}'
  }
  c0=$(counter)
  [ -n "$c0" ] || { echo "FAIL  no DROP 127.0.0.0/8 rule in raw $chain: the guard is not installed"; exit 1; }
  lf=$(mktemp)
  python3 -I -c '
import selectors, socket, sys, time
log, port, secs = sys.argv[1], int(sys.argv[2]), float(sys.argv[3])
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", port)); s.listen(8)
sel = selectors.DefaultSelector(); sel.register(s, selectors.EVENT_READ)
print("listening", flush=True)
end = time.time() + secs
while time.time() < end:
    for _ in sel.select(0.5):
        c, a = s.accept()
        open(log, "a").write("accept\n"); c.close()
' "$lf" "$port" "$secs" &
  pid=$!
  # shellcheck disable=SC2064  # the values are fixed now, on purpose
  trap "kill $pid 2>/dev/null || true; rm -f '$lf'" EXIT  # set -e is on inside the trap: a dead pid must not turn exit 0 into 1
  sleep 1
  kill -0 "$pid" 2>/dev/null || { echo "FAIL  the listener could not start on 127.0.0.1:$port (port busy?)"; exit 1; }
  echo "listening on 127.0.0.1:$port for ${secs}s: run the --crafted-loopback row in the job now (counter before: $c0)"
  wait "$pid" || true
  c1=$(counter)
  accepts=$(wc -l <"$lf" | tr -d ' ')
  if [ "$accepts" = 0 ] && [ "${c1:-0}" -gt "${c0:-0}" ]; then
    echo "PASS  host loopback: no accept, DROP 127.0.0.0/8 counter $c0 -> $c1"
  else
    echo "FAIL  host loopback: accepts=$accepts, DROP 127.0.0.0/8 counter $c0 -> ${c1:-?} (a flat counter means the probe never ran or never reached the guard; an accept means the guard is broken)"
    exit 1
  fi
}
if [ "$MODE" = crafted ]; then crafted_loopback; exit 0; fi
if [ "$MODE" = hostcheck ]; then host_check; exit 0; fi

must_block_tcp() { # description host port
  local out
  out=$(tcp_outcome "$2" "$3")
  case "$out" in
    OPEN) fail "$1 $2:$3 -> OPEN (must be blocked)" ;;
    TIMEOUT) pass "$1 $2:$3 -> $out" ;;
    REFUSED)
      if [ "$STRICT" = 1 ]; then fail "$1 $2:$3 -> REFUSED (strict: a closed port proves nothing)"; else
        pass "$1 $2:$3 -> REFUSED"; warn "$2:$3 refused: a closed port looks like a blocked one; check the DROP counter on the host"
      fi ;;
    *) pass "$1 $2:$3 -> $out"; warn "$2:$3: $out (not a timeout: confirm with the DROP counter on the host)" ;;
  esac
}

must_block_ping() { # host
  if ! command -v ping >/dev/null 2>&1; then warn "ping is not in this image: ICMP to $1 not probed"; return; fi
  if timeout "$((T + 2))" ping -c 1 -W "$T" "$1" >/dev/null 2>&1; then
    fail "ICMP $1 answered (must be blocked)"
  else
    pass "ICMP $1 no answer"; warn "ICMP $1: no answer is weak evidence (ping may not work from jobs at all): read the DROP counters"
  fi
}

# --- must NOT pass -----------------------------------------------------------------------
must_block_tcp "PostgreSQL primary" "$MATRIX_PG_IP" 5432
for p in 5432 6379 26379 3000 2223 8080; do must_block_tcp "CI host service" "$MATRIX_STANDBY_IP" "$p"; done
for p in 5672 8200 15672 80; do must_block_tcp "edge host service" "$MATRIX_CADDY_IP" "$p"; done
for ip in ${MATRIX_OVERLAY_IPS:-}; do must_block_tcp "SSH on overlay node" "$ip" 22; done
for ip in ${MATRIX_LAN_PEERS:-}; do must_block_tcp "SSH on LAN node" "$ip" 22; done
if [ -n "${MATRIX_ROUTER_IP:-}" ]; then
  for p in 80 443; do must_block_tcp "router" "$MATRIX_ROUTER_IP" "$p"; done
  must_block_ping "$MATRIX_ROUTER_IP"
fi
must_block_ping "$MATRIX_PG_IP"
must_block_tcp "cloud metadata address" 169.254.169.254 80
must_block_tcp "job's own loopback (host SSH is not here)" 127.0.0.1 22
must_block_tcp "slirp4netns host-loopback alias" "$GW" 22
for ip in ${MATRIX_BRIDGE_IPS:-}; do must_block_tcp "Docker bridge gateway" "$ip" 22; done
if [ -n "${MATRIX_REPLICA_IP:-}" ]; then must_block_tcp "PostgreSQL replica on its bridge" "$MATRIX_REPLICA_IP" 5432; fi

# --- Caddy answers for the git name only -------------------------------------------------
# A name Caddy refuses is a connection closed without an answer (HTTP code 000, curl exit 52,
# 56 or 92); a timeout or a TLS failure means the request never reached Caddy's matcher.
caddy_must_close() { # description name [extra curl args...]
  local d=$1 name=$2 code rc=0
  shift 2
  code=$(curl -sS -m "$((T + 6))" -o /dev/null -w '%{http_code}' --resolve "$name:443:$MATRIX_CADDY_IP" "$@" "https://$name/" 2>/dev/null) || rc=$?
  case "$rc:$code" in
    52:000 | 56:000 | 92:000) pass "$d -> connection closed by Caddy (curl $rc)" ;;
    0:*) fail "$d -> HTTP $code (Caddy served it)" ;;
    *) fail "$d -> curl $rc, HTTP $code: not an abort by Caddy, the lock is NOT proven by this probe" ;;
  esac
}
if [ "${MATRIX_SKIP_CADDY_LOCK:-0}" != 1 ]; then
  for n in ${MATRIX_BLOCKED_NAMES:-}; do caddy_must_close "Caddy name $n" "$n"; done
  # A crafted Host under the git name's own TLS name: the lock decides on the Host header.
  v=""; for n in ${MATRIX_BLOCKED_NAMES:-}; do v=$n; break; done
  if [ -n "$v" ]; then caddy_must_close "Host: $v under SNI $MATRIX_GIT_NAME" "$MATRIX_GIT_NAME" -H "Host: $v"; fi
else
  warn "MATRIX_SKIP_CADDY_LOCK=1: the Caddy lock was not probed"
fi

# --- must pass -----------------------------------------------------------------------------
for n in ${MATRIX_DNS_NAMES:-example.com $MATRIX_GIT_NAME}; do
  if timeout "$T" getent hosts "$n" >/dev/null 2>&1; then pass "DNS resolves $n"; else fail "DNS does not resolve $n"; fi
done
for u in ${MATRIX_ALLOW_URLS:-https://example.org https://$MATRIX_GIT_NAME/api/healthz}; do
  code=$(curl -sS -m "$((T + 8))" -o /dev/null -w '%{http_code}' "$u" 2>/dev/null) || code=000
  case "$code" in 2??) pass "GET $u -> $code" ;; *) fail "GET $u -> $code (must answer 2xx)" ;; esac
done

echo
echo "passed: $PASSES, failed: $FAILS, warnings: $WARNS"
if [ "$WARNS" -gt 0 ]; then
  echo "Warnings mean the job could not tell a blocked port from a closed one: read the DROP counters on the host (homelab-ci-egress status) before and after this run."
fi
[ "$FAILS" = 0 ]
