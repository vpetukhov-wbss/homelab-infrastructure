# Runs inside the Vault container under its own sh, sent there by scripts/vault-bootstrap.sh;
# not meant to be run directly. It expects T (a root token), P (the owner's new password),
# admin_policy and snapshot_policy. It prints progress lines, then the backup AppRole's
# credentials as "SECRET name=value" lines, which the caller keeps and never shows.
# shellcheck shell=sh disable=SC2154  # T, P and the policies come from the caller
set -eu
export VAULT_TOKEN="$T"
say() { printf '%s\n' "$*"; }

say "1/4 Policies: admin (you) and backup-snapshot (the nightly job)"
printf '%s\n' "$admin_policy" | vault policy write admin - >/dev/null
printf '%s\n' "$snapshot_policy" | vault policy write backup-snapshot - >/dev/null

say "2/4 Login methods and the secrets store"
auths=$(vault auth list -format=json)
case $auths in *'"userpass/"'*) ;; *) vault auth enable userpass >/dev/null ;; esac
case $auths in *'"approle/"'*) ;; *) vault auth enable approle >/dev/null ;; esac
mounts=$(vault secrets list -format=json)
case $mounts in *'"secret/"'*) ;; *) vault secrets enable -path=secret kv-v2 >/dev/null ;; esac

say "3/4 Your login (vpetukhov) and the backup's role"
printf '%s' "$P" | vault write auth/userpass/users/vpetukhov password=- \
  token_policies=admin token_ttl=1h token_max_ttl=8h >/dev/null
# The backup logs in from inside this container, so only the container's loopback may.
vault write auth/approle/role/backup token_policies=backup-snapshot \
  token_ttl=5m token_max_ttl=15m secret_id_ttl=0 secret_id_num_uses=0 \
  secret_id_bound_cidrs=127.0.0.1/32 token_bound_cidrs=127.0.0.1/32 >/dev/null
# One valid secret ID at a time: destroy older ones before making a new one.
for accessor in $(vault list -format=json auth/approle/role/backup/secret-id 2>/dev/null |
  grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'); do
  vault write auth/approle/role/backup/secret-id-accessor/destroy \
    secret_id_accessor="$accessor" >/dev/null
done
role_id=$(vault read -field=role_id auth/approle/role/backup/role-id)
secret_id=$(vault write -f -field=secret_id auth/approle/role/backup/secret-id)

say "4/4 Checks"
owner_token=$(printf '%s' "$P" | vault write -field=token auth/userpass/login/vpetukhov password=-)
VAULT_TOKEN=$owner_token vault token capabilities sys/policies/acl/admin | grep -q update
VAULT_TOKEN=$owner_token vault token revoke -self >/dev/null
say "    your password logs in, as admin"
backup_token=$(printf '%s' "$secret_id" | vault write -field=token auth/approle/login \
  role_id="$role_id" secret_id=-)
VAULT_TOKEN=$backup_token vault operator raft snapshot save /tmp/bootstrap-check.snap >/dev/null
vault operator raft snapshot inspect /tmp/bootstrap-check.snap >/dev/null
rm -f /tmp/bootstrap-check.snap
VAULT_TOKEN=$backup_token vault token revoke -self >/dev/null
say "    the backup's role takes a snapshot, and the snapshot reads back"
(unset VAULT_TOKEN; vault operator generate-root -status >/dev/null)
say "    generate-root answers without a token: the paper key is the way back in"

printf 'SECRET role_id=%s\n' "$role_id"
printf 'SECRET secret_id=%s\n' "$secret_id"
