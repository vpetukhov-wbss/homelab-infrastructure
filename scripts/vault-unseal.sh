#!/bin/sh
# Unseal Vault on node1. Vault re-seals whenever its container or node1 restarts, and
# serves nothing until it is unsealed with the key that the owner keeps on paper.
#
# Run it on node4 in a tmux window of its own (Ctrl-b c), never in the one that runs
# Claude Code. It asks for the unseal key at a hidden prompt; the status it prints
# afterwards should say "Sealed  false". It prints nothing secret.
#   sh scripts/vault-unseal.sh
set -eu
case ${1:-} in -h | --help) sed -n '2,8p' "$0"; exit 0 ;; esac
tls="-address=https://127.0.0.1:8200 -ca-cert=/vault/tls/vault.crt"
ssh -t -i "$HOME/.ssh/homelab-controller" -o HostKeyAlias=node1-gateway -p 2222 \
  "$(id -un)@192.168.0.101" "docker exec -it vault vault operator unseal $tls"
