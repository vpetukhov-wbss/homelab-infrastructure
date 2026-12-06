#!/bin/sh
# Unseal Vault on node1. Vault re-seals whenever its container or node1 restarts, and
# serves nothing until it is unsealed with the key that the owner keeps on paper.
#
# Run it on node4 in a tmux window of its own (Ctrl-b c), never in the one that runs
# Claude Code. It asks for the unseal key at a hidden prompt; the status it prints
# afterwards should say "Sealed  false". It prints nothing secret.
#   sh scripts/vault-unseal.sh
# For the restore drill, name the throwaway container (docs/runbooks/vault-init.md):
#   sh scripts/vault-unseal.sh vault-drill
set -eu
case ${1:-} in -h | --help) sed -n '2,10p' "$0"; exit 0 ;; esac
container=${1:-vault}
case $container in vault | vault-drill) ;; *) echo "ERROR: unknown container: $container" >&2; exit 1 ;; esac
tls="-address=https://127.0.0.1:8200 -ca-cert=/vault/tls/vault.crt"
ssh -t -i "$HOME/.ssh/homelab-controller" -o HostKeyAlias=node1-gateway -p 2222 \
  "$(id -un)@192.168.0.101" "docker exec -it $container vault operator unseal $tls"
