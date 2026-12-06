# Sourced by scripts/vault-init.sh and scripts/vault-bootstrap.sh on node4; not run
# directly. The defaults are node1's Vault; the HL_VAULT_* overrides exist for a test
# against a throwaway one.
# shellcheck shell=bash disable=SC2034  # the variables are used by the scripts that source it
container=${HL_VAULT_CONTAINER:-vault}
addr=${HL_VAULT_ADDR:-https://127.0.0.1:8200}
cacert=${HL_VAULT_CACERT-/vault/tls/vault.crt}

env_args="-e VAULT_ADDR=$addr"
if [ -n "$cacert" ]; then env_args="$env_args -e VAULT_CACERT=$cacert"; fi

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

node1() {
  ssh -i "$HOME/.ssh/homelab-controller" -o HostKeyAlias=node1-gateway -o BatchMode=yes \
    -p 2222 "$(id -un)@192.168.0.101" "$@"
}
