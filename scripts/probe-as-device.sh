#!/usr/bin/env bash
# Probe every overlay service from the owner's devices' range, with no device at hand.
#
# Usage: scripts/probe-as-device.sh        (on node4, the controller; asks for nothing)
#
# A throwaway "device" at 10.44.1.250, with a fresh key, lives in a network namespace on
# node4 and reaches the servers over wg1 the way the owner's laptop does. Only the
# endpoint differs: the servers' own address, not the router's forwarded ports. Every
# node takes the throwaway key as a runtime-only peer (wg1.conf has no SaveConfig, so a
# restart of wg1 would forget it too). scripts/probe-services.py then runs inside the
# namespace, with --names for the private names when the inventory sets homelab_domain.
# On exit, whatever happened, the peers, the namespace and the key go away, and the
# script checks that they did.
#
# The wg tool's AppArmor profile reads keys only under /etc/wireguard, so the key stays
# there for the minute the probe takes.
set -Eeuo pipefail

if [ "${1:-}" = -h ] || [ "${1:-}" = --help ]; then
  sed -n '2,16s/^# \{0,1\}//p' "$0"
  exit 0
fi
[ $# -eq 0 ] || { echo "usage: $0 [--help]" >&2; exit 2; }

repo=$(cd "$(dirname "$0")/.." && pwd)
ansible=${HL_ANSIBLE:-$HOME/homelab/.venv/bin/ansible}
nodes=homelab
controller=node4-laptop
addr=10.44.1.250
key=/etc/wireguard/probe-device.key
ns=hl-probe

cd "$repo/ansible"

domain=$("$(dirname "$ansible")/ansible-inventory" --host "$controller" 2>/dev/null |
  python3 -c 'import json, sys; print(json.load(sys.stdin).get("homelab_domain", ""))') || domain=
names=${domain:+homelab.$domain}

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# run HOSTS ARGS...: one ad-hoc call as root; ansible's own output only if it fails.
run() {
  local out
  out=$("$ansible" "$1" -b "${@:2}" 2>&1) || { printf '%s\n' "$out" >&2; return 1; }
  printf '%s\n' "$out"
}

pub=
node_part=$(mktemp)
cleanup() {
  local rc=$? left
  set +e
  [ -n "$pub" ] && "$ansible" "$nodes" -b -m command -a "wg set wg1 peer $pub remove" >/dev/null 2>&1
  "$ansible" "$controller" -b -m shell \
    -a "ip netns del $ns 2>/dev/null; ip link del $ns 2>/dev/null; rm -f $key; true" >/dev/null 2>&1
  rm -f "$node_part"
  if [ -n "$pub" ]; then
    left=$("$ansible" "$nodes" -b -m shell -a "wg show wg1 peers | grep -cF '$pub' || true" 2>&1 |
      awk '/\| CHANGED/ {h=$1; next} h && /^[0-9]+$/ {if ($1 > 0) print h; h=""}')
    [ -z "$left" ] || { printf 'ERROR: the throwaway peer is still on: %s\n' "$left" >&2; rc=1; }
  fi
  exit "$rc"
}
trap cleanup EXIT

# Adding a peer for an address takes the address away from the peer that had it.
run "$nodes" -m shell -a "! wg show wg1 allowed-ips | grep -qF ' $addr/32'" >/dev/null ||
  fail "a real peer already has $addr on some node; pick another test address"

pub=$(run "$controller" -m shell -a "umask 077; wg genkey > $key; wg pubkey < $key" | tail -1)
[[ $pub =~ ^[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]=$ ]] || { pub=; fail "no throwaway key was made"; }

run "$nodes" -m command -a "wg set wg1 peer $pub allowed-ips $addr/32" >/dev/null

cat > "$node_part" <<'EOF'
#!/bin/sh
# Run as root on the controller by probe-as-device.sh. Args: probe script, address, key, ns,
# and the names' suffix (may be empty).
set -eu
probe=$1 addr=$2 key=$3 ns=$4 names=${5:-}
ip netns add "$ns"
ip link add "$ns" type wireguard      # made here, so its UDP socket stays in this namespace
wg set "$ns" private-key "$key"
# The other nodes, as wg1 knows them, then this node itself.
wg show wg1 dump | awk 'NR > 1 && $4 ~ /^10\.44\.0\.[0-9]+\/32$/ {print $1, $3, $4}' |
  while read -r peer endpoint ips; do
    wg set "$ns" peer "$peer" endpoint "$endpoint" allowed-ips "$ips"
  done
self=$(ip -4 -o addr show wg1 | awk '{split($4, a, "/"); print a[1]}')
wg set "$ns" peer "$(wg show wg1 public-key)" endpoint "127.0.0.1:$(wg show wg1 listen-port)" \
  allowed-ips "$self/32"
ip link set "$ns" netns "$ns"
ip -n "$ns" addr add "$addr/32" dev "$ns"
ip -n "$ns" link set lo up
ip -n "$ns" link set "$ns" up
ip -n "$ns" route add 10.44.0.0/24 dev "$ns"
echo "From $addr (the owner's devices' range), over wg1:"
exec ip netns exec "$ns" python3 "$probe" ${names:+--names "$names"}
EOF

ANSIBLE_LOAD_CALLBACK_PLUGINS=1 ANSIBLE_STDOUT_CALLBACK=ansible.builtin.json \
  "$ansible" "$controller" -b -m script \
  -a "$node_part $repo/scripts/probe-services.py $addr $key $ns $names" 2>/dev/null |
  python3 -c '
import json, sys
result = json.load(sys.stdin)["plays"][0]["tasks"][0]["hosts"]
for host in result.values():
    print(host.get("stdout", "").rstrip())
    if host.get("rc", 1):
        err = host.get("stderr", "").strip().splitlines()
        print("\n".join(line for line in err if "assword" not in line), file=sys.stderr)
        sys.exit(1)
'
