#!/bin/bash
# Restore drill for Vault with the paper key (docs/runbooks/vault-init.md, "Restore drill").
# Runs as root on node1, sent there by Ansible from node4:
#   step 1  cd ansible && ansible edge -b -m script -a ../scripts/vault/restore-drill-prepare.sh
#   step 2  the owner, in a tmux window of their own: sh scripts/vault-unseal.sh vault-drill
#   step 3  cd ansible && ansible edge -b -m script -a "../scripts/vault/restore-drill-prepare.sh --check"
#
# Step 1 starts a throwaway Vault, `vault-drill`: no network, its data only in RAM
# (tmpfs), the live Vault's image and TLS certificate. It initialises it with a throwaway
# key, restores the Raft snapshot from the newest nightly archive into it, and checks that
# the throwaway key no longer opens it: only the paper key does. Step 3 compares the
# unsealed drill Vault's cluster ID with the live one's, then removes it.
# The throwaway key and token never leave this script's variables, and stop working at
# the restore. The decrypted snapshot goes from the archive straight into RAM.
set -Eeuo pipefail
case ${1:-} in -h | --help) sed -n '2,14p' "$0"; exit 0 ;; esac

name=vault-drill
tls_env=(-e VAULT_ADDR=https://127.0.0.1:8200 -e VAULT_CACERT=/vault/tls/vault.crt)
fail() { printf 'FAIL: %s\n' "$*"; exit 1; }
v() { docker exec -i "${tls_env[@]}" "$name" vault "$@"; }
# status_of <container> <field>: from `vault status`, which exits 2 while sealed.
status_of() {
  { docker exec "${tls_env[@]}" "$1" vault status -format=json 2>/dev/null || true; } |
    python3 -Ic 'import json, sys
try: print(str(json.load(sys.stdin).get(sys.argv[1], "")).lower())
except ValueError: print("")' "$2"
}

if [ "${1:-}" = --check ]; then
  live=$(status_of vault cluster_id)
  sealed=$(status_of "$name" sealed)
  restored=$(status_of "$name" cluster_id)
  # A check before the owner's unseal must not end the drill: keep it while either is sealed.
  [ "$sealed" = false ] || fail "$name is still sealed: step 2 first. It is kept."
  [ -n "$live" ] || fail "the live Vault reports no cluster ID (sealed?). $name is kept."
  docker rm -f "$name" >/dev/null
  echo "removed $name and its RAM-only data"
  [ "$restored" = "$live" ] || fail "cluster ID '$restored', the live Vault has '$live'"
  echo "PASS: the paper key unsealed the restored snapshot; its cluster ID is the live Vault's ($live)"
  exit 0
fi

dest=$(sed -n 's/^DEST="\(.*\)"$/\1/p' /etc/homelab/backup.sh)
archive=$(find "$dest" -maxdepth 1 -name 'homelab-*.tar.gz.enc' | sort | tail -n 1)
[ -n "$archive" ] || fail "no archive in '$dest'"
decrypt() { openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass file:/etc/homelab/backup.pass -in "$archive"; }
members=$(decrypt | tar -tzf -)
grep -qx './vault.snap' <<<"$members" || fail "$(basename "$archive") has no vault.snap"

image=$(docker inspect vault --format '{{.Config.Image}}')
tls=$(docker inspect vault --format '{{range .Mounts}}{{if eq .Destination "/vault/tls"}}{{.Source}}{{end}}{{end}}')
api=$(docker exec vault sed -n 's/^api_addr *= *"\(.*\)"$/\1/p' /vault/config/vault.hcl)
cluster=$(docker exec vault sed -n 's/^cluster_addr *= *"\(.*\)"$/\1/p' /vault/config/vault.hcl)
[ -n "$image" ] && [ -n "$tls" ] && [ -n "$api" ] && [ -n "$cluster" ] || fail "cannot read the live Vault's settings"

docker rm -f "$name" >/dev/null 2>&1 || true
# The live node's ID and addresses, so that the restored Raft configuration names this
# node as its only voter.
config="disable_mlock = true
storage \"raft\" {
  path    = \"/vault/data\"
  node_id = \"node1\"
}
listener \"tcp\" {
  address                  = \"0.0.0.0:8200\"
  tls_cert_file            = \"/vault/tls/vault.crt\"
  tls_key_file             = \"/vault/tls/vault.key\"
  tls_disable_client_certs = \"true\"
}
api_addr     = \"$api\"
cluster_addr = \"$cluster\""
# shellcheck disable=SC2016  # $DRILL_CONFIG is expanded inside the container
DRILL_CONFIG=$config docker run -d --name "$name" --network none -e DRILL_CONFIG \
  --mount type=tmpfs,destination=/vault/data,tmpfs-mode=1777 \
  --mount type=tmpfs,destination=/drill,tmpfs-mode=1777 \
  -v "$tls:/vault/tls:ro" --entrypoint sh "$image" \
  -c 'printf "%s\n" "$DRILL_CONFIG" > /drill/vault.hcl && exec vault server -config=/drill/vault.hcl' >/dev/null

for _ in $(seq 30); do [ -n "$(status_of "$name" initialized)" ] && break; sleep 1; done
[ "$(status_of "$name" initialized)" = false ] || fail "$name did not start (docker logs $name)"

init=$(v operator init -key-shares=1 -key-threshold=1 -format=json)
key=$(python3 -Ic 'import json, sys; print(json.load(sys.stdin)["unseal_keys_b64"][0])' <<<"$init")
token=$(python3 -Ic 'import json, sys; print(json.load(sys.stdin)["root_token"])' <<<"$init")
unset init
printf '%s\n' "$key" | v write sys/unseal key=- >/dev/null
for _ in $(seq 30); do [ "$(status_of "$name" sealed)" = false ] && break; sleep 1; done
sleep 3   # an unsealed node still needs a moment to become the active one

decrypt | tar -xzOf - ./vault.snap | docker exec -i "$name" sh -c 'cat > /drill/restore.snap'
VAULT_TOKEN=$token docker exec -e VAULT_TOKEN "${tls_env[@]}" "$name" \
  vault operator raft snapshot restore -force /drill/restore.snap
docker exec "$name" rm -f /drill/restore.snap
sleep 3

# The restore brought the live Vault's keyring: the throwaway key must no longer open it.
printf '%s\n' "$key" | v write sys/unseal key=- >/dev/null 2>&1 || true
unset key token
[ "$(status_of "$name" sealed)" = true ] || { docker rm -f "$name" >/dev/null; fail "after the restore, $name is not sealed"; }
echo "ready: $name holds the snapshot from $(basename "$archive"), sealed; only the paper key opens it"
