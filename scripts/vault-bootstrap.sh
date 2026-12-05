#!/usr/bin/env bash
# Set Vault up for use, once, after it is unsealed (roadmap M7). It:
# - writes the policies `admin` (the owner) and `backup-snapshot` (the nightly job);
# - creates the owner's login (userpass `vpetukhov`), the backup's AppRole, and a kv-v2
#   store at secret/;
# - checks that the new password logs in as admin, that the AppRole can take a Raft
#   snapshot, and that generate-root answers without a token (the paper key's way in);
# - stores the AppRole's credentials in ansible-vault, then revokes the root token.
#
# Run it on node4 in a tmux window of its own (Ctrl-b c), never in Claude Code's. It asks
# for the root token from paper and a new password, at hidden prompts, and prints nothing
# secret. A re-run needs a root token made with the paper key (docs/runbooks/vault-init.md).
#   bash scripts/vault-bootstrap.sh
set -Eeuo pipefail
case ${1:-} in -h | --help) sed -n '2,13p' "$0"; exit 0 ;; esac

here=$(cd "$(dirname "$0")" && pwd)
repo=$(dirname "$here")
# The defaults are node1's Vault; the overrides exist for a test against a throwaway one.
container=${HL_VAULT_CONTAINER:-vault}
addr=${HL_VAULT_ADDR:-https://127.0.0.1:8200}
cacert=${HL_VAULT_CACERT-/vault/tls/vault.crt}
vars=${HL_VAULT_APPROLE_VARS:-$repo/inventory/group_vars/homelab/vault_approle.yml}
vault_pass=${ANSIBLE_VAULT_PASSWORD_FILE:-$HOME/.homelab_vault_pass}
ansible_vault=${HL_ANSIBLE_VAULT:-$HOME/homelab/.venv/bin/ansible-vault}

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
for f in "$here/vault/admin.hcl" "$here/vault/backup-snapshot.hcl" \
  "$here/vault/bootstrap-in-container.sh" "$vault_pass" "$ansible_vault"; do
  [ -r "$f" ] || fail "missing: $f"
done
[ -d "$(dirname "$vars")" ] || fail "missing directory: $(dirname "$vars")"

env_args="-e VAULT_ADDR=$addr"
[ -n "$cacert" ] && env_args="$env_args -e VAULT_CACERT=$cacert"
node1() {
  ssh -i "$HOME/.ssh/homelab-controller" -o HostKeyAlias=node1-gateway -o BatchMode=yes \
    -p 2222 "$(id -un)@192.168.0.101" "$@"
}
# Secrets travel on standard input only, never on a command line: the first two lines are
# read into T and P, and the rest is the program.
in_vault() {
  node1 "docker exec -i $env_args $container sh -c 'read -r T; read -r P; export T P; eval \"\$(cat)\"'"
}

rc=0
# </dev/null: ssh would otherwise swallow standard input meant for the prompts below.
node1 "docker exec $env_args $container vault status" </dev/null >/dev/null 2>&1 || rc=$?
case $rc in
  0) ;;
  2) fail "Vault is sealed. Unseal it first: sh scripts/vault-unseal.sh" ;;
  *) fail "Vault on node1 does not answer (vault status exited $rc)." ;;
esac

read -rsp "Root token, from paper (hidden): " token || fail "no input"; echo
[ -n "$token" ] || fail "no token given"
read -rsp "New Vault password for vpetukhov (hidden, 12 characters or more): " pw1 || fail "no input"; echo
read -rsp "The same password again (hidden): " pw2 || fail "no input"; echo
[ "$pw1" = "$pw2" ] || fail "the two passwords differ"
[ "${#pw1}" -ge 12 ] || fail "the password is shorter than 12 characters"

program() {
  local admin snapshot
  admin=$(<"$here/vault/admin.hcl")
  snapshot=$(<"$here/vault/backup-snapshot.hcl")
  cat <<EOF
admin_policy=\$(cat <<'HCL'
$admin
HCL
)
snapshot_policy=\$(cat <<'HCL'
$snapshot
HCL
)
EOF
  cat "$here/vault/bootstrap-in-container.sh"
}

rc=0
out=$({ printf '%s\n%s\n' "$token" "$pw1"; program; } | in_vault) || rc=$?
unset pw1 pw2
printf '%s\n' "$out" | grep -v '^SECRET ' || true
[ "$rc" -eq 0 ] || fail "the setup stopped; nothing was revoked (see the lines above)"
role_id=$(printf '%s\n' "$out" | sed -n 's/^SECRET role_id=//p')
secret_id=$(printf '%s\n' "$out" | sed -n 's/^SECRET secret_id=//p')
[ -n "$role_id" ] && [ -n "$secret_id" ] || fail "Vault returned no AppRole credentials"

echo "Saving the backup's credentials in ansible-vault"
# From /, so that no ansible.cfg in the current directory adds a second password source.
av() { (cd / && "$ansible_vault" "$@" --vault-password-file "$vault_pass"); }
umask 077
tmp=$(mktemp /dev/shm/hl-approle.XXXXXX)
trap 'rm -f "$tmp"' EXIT
printf 'vault_backup_role_id: "%s"\nvault_backup_secret_id: "%s"\n' "$role_id" "$secret_id" >"$tmp"
unset out role_id secret_id
av encrypt --encrypt-vault-id default --output "$vars" "$tmp" >/dev/null
rm -f "$tmp"
[ "$(av view "$vars" | grep -c '^vault_backup_')" -eq 2 ] ||
  fail "the ansible-vault file does not read back; the root token was NOT revoked"
echo "    $vars"

echo "Revoking the root token"
# shellcheck disable=SC2016  # expanded inside the container, on purpose
revoke='set -eu
export VAULT_TOKEN="$T"
(unset VAULT_TOKEN; vault operator generate-root -status >/dev/null)
vault token revoke -self >/dev/null
if vault token lookup >/dev/null 2>&1; then echo "ERROR: the root token still works" >&2; exit 1; fi
echo "    revoked; a new one is made with the paper key only when needed"'
{ printf '%s\n\n' "$token"; printf '%s\n' "$revoke"; } | in_vault ||
  fail "the root token was not revoked"
unset token

echo
echo "OK. Vault is set up. From now on log in with your new password:"
echo "    https://10.44.0.1:8200/ui  (over WireGuard), method Username, user vpetukhov"
