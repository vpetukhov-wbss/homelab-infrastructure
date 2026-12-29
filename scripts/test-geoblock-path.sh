#!/usr/bin/env bash
# Test the geoblock along the packet's path, on THIS host (as root; from the controller:
#   ansible <host> -b -m script -a scripts/test-geoblock-path.sh).
#
# A network namespace joined to the host by a veth pair sends ICMP echoes from test source
# addresses to the host. A source that is on a list gets one echo and must be dropped: nothing
# answers and the table's counters rise by exactly one. A source just outside a list, and the
# documentation addresses that no list holds, get up to three echoes and must be answered, with
# the counters still. That reads the kernel's
# own table through a real interface, not the file the role wrote.
#
# The defaults are the edges of the networks added on 2026-12-29 (the Cato ranges the guide lists in
# its per-PoP table and the ones its autonomous systems announce) and one of the older ranges.
# Give your own with  --drop ADDRESS  and  --pass ADDRESS  (repeat them); a --drop address must also be
# a member of the set cato_v4 or il_v4, which `nft get element` is asked.
#
# Nothing stays behind: the namespace, the veth pair and the routes go on exit. The 10.250.250.0/30
# link needs to be free on the host; the script stops if it is not. The counters keep the test
# packets (a few more than the real ones): say so when a counter is read as "someone tried".
set -Eeuo pipefail
trap 'echo "test-geoblock-path: stopped at line $LINENO" >&2' ERR

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 2; }

table=homelab_geoblock
hostip=10.250.250.1
nsip=10.250.250.2
ns="gbtest$$"
vh="gbh$$"
vn="gbn$$"

drop=()
pass=()
while [ $# -gt 0 ]; do
  case $1 in
    --drop) [ $# -ge 2 ] || fail "--drop needs an address"; drop+=("$2"); shift 2 ;;
    --pass) [ $# -ge 2 ] || fail "--pass needs an address"; pass+=("$2"); shift 2 ;;
    *) fail "usage: $0 [--drop ADDRESS]... [--pass ADDRESS]..." ;;
  esac
done
want=any   # "cato": every --drop address must be a member of cato_v4 itself (the default ones are)
if [ ${#drop[@]} -eq 0 ] && [ ${#pass[@]} -eq 0 ]; then
  want=cato
  # inside the networks that were added: a /29 of the guide's per-PoP table in the Philippines and
  # in Mexico, a single address of it, three of the announced /24s (one inside a /23), and an old range
  drop=(124.105.152.64 124.105.152.71 189.206.87.104 189.206.87.111 185.127.10.132
        118.94.83.7 118.94.85.9 118.95.141.250 135.84.0.200 45.62.176.9)
  # one step outside each of them, and addresses nobody lists
  pass=(124.105.152.63 124.105.152.72 189.206.87.103 189.206.87.112
        118.94.82.250 118.94.86.5 118.95.140.5 135.84.1.1
        198.51.100.7 203.0.113.9)
fi

[ "$(id -u)" -eq 0 ] || fail "run as root"
command -v nft >/dev/null || fail "no nft"
command -v ip >/dev/null || fail "no ip"
nft list table inet "$table" >/dev/null 2>&1 || fail "the table inet $table is not loaded: nothing to test"
if ip -o addr show | grep -q ' 10\.250\.250\.' || ip route show | grep -q '^10\.250\.250\.'; then
  fail "10.250.250.0/30 is in use on this host"
fi

cleanup() {
  ip netns del "$ns" >/dev/null 2>&1 || true
  ip link del "$vh" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# The sum of the packets that the table's drop rules have counted.
dropped() {
  nft list table inet "$table" | awk '/counter packets/ { for (i = 1; i < NF; i++) if ($i == "packets") s += $(i + 1) } END { print s + 0 }'
}
# 0 if the address is an element of an IPv4 set: cato_v4 only when $2 is "cato", else either set.
listed() {
  nft get element inet "$table" cato_v4 "{ $1 }" >/dev/null 2>&1 && return 0
  [ "${2:-}" = cato ] && return 1
  nft get element inet "$table" il_v4 "{ $1 }" >/dev/null 2>&1
}

ip netns add "$ns"
ip link add "$vh" type veth peer name "$vn"
ip link set "$vn" netns "$ns"
ip addr add "$hostip/30" dev "$vh"
ip link set "$vh" up
ip netns exec "$ns" ip addr add "$nsip/30" dev "$vn"
ip netns exec "$ns" ip link set lo up
ip netns exec "$ns" ip link set "$vn" up

bad=0
tries=0
probe() { # probe ADDRESS [TRIES]: 0 if the host answered an echo that came from ADDRESS, within TRIES echoes
  # The host needs a route back to the source (the reverse-path filter), the namespace needs the address.
  ip route replace "$1/32" dev "$vh"
  ip netns exec "$ns" ip addr add "$1/32" dev "$vn" 2>/dev/null || true
  # A source that must be answered gets three echoes, one at a time: right after a reload, a two-core
  # node sometimes let a single echo go unanswered with no drop counted (node3 and node1, 2026-12-29).
  # A source that must be dropped gets exactly one, so that its counter has to rise by exactly one.
  tries=0
  while [ "$tries" -lt "${2:-1}" ]; do
    tries=$((tries + 1))
    ip netns exec "$ns" ping -c 1 -W 2 -I "$1" "$hostip" >/dev/null 2>&1 && return 0
  done
  return 1
}

for a in "${drop[@]}"; do
  before=$(dropped)
  if probe "$a"; then
    echo "FAIL: $a was answered, it should have been dropped"; bad=1; continue
  fi
  after=$(dropped)
  if [ $((after - before)) -ne 1 ]; then
    echo "FAIL: $a got no reply, but the counters rose by $((after - before)), not by one"; bad=1; continue
  fi
  if listed "$a" "$want"; then
    echo "ok:   $a dropped (counter +1, member of a set)"
  else
    echo "FAIL: $a was dropped, but is not a member of the set it should be in"; bad=1
  fi
done
for a in "${pass[@]}"; do
  before=$(dropped)
  if ! probe "$a" 3; then
    echo "FAIL: $a got no reply to $tries echoes (the counters rose by $(($(dropped) - before)))"; bad=1; continue
  fi
  after=$(dropped)
  if [ "$after" -ne "$before" ]; then
    echo "FAIL: $a was answered, but a drop counter rose"; bad=1; continue
  fi
  if listed "$a"; then
    echo "FAIL: $a is on a list, but was answered"; bad=1
  elif [ "$tries" -gt 1 ]; then
    echo "ok:   $a answered at echo $tries (counters still; the earlier echoes were lost without a drop)"
  else
    echo "ok:   $a answered (counters still)"
  fi
done

if [ $bad -eq 0 ]; then
  echo "geoblock path: all ${#drop[@]} listed sources dropped, all ${#pass[@]} others answered, on $(hostname)"
else
  echo "geoblock path: FAILED on $(hostname)" >&2
  exit 1
fi
