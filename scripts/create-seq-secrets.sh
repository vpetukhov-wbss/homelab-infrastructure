#!/usr/bin/env bash
# Make Seq's secrets and keep them in ansible-vault. Nothing is printed.
#
# Usage: sudo scripts/create-seq-secrets.sh [--help]    (on node4, once, before playbooks/seq.yml)
#
# Writes inventory/group_vars/homelab/seq.yml, encrypted with the homelab password: the
# admin password and its hash, Seq's storage key, and one API token for each key that
# roles/seq creates (ansible, backup, and one per log source). The hash and the key come
# from Seq's own image, so it needs root: node4's docker does. The file goes to the owner
# of the repository. A seq.yml that exists is never replaced, because a new storage key
# cannot open the data of a Seq that runs on the old one. Read the passwords afterwards
# with scripts/show-passwords.sh.
set -Eeuo pipefail

if [ "${1:-}" = -h ] || [ "${1:-}" = --help ]; then
  sed -n '2,12s/^# \{0,1\}//p' "$0"
  exit 0
fi
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[ $# -eq 0 ] || { echo "usage: $0 [--help]" >&2; exit 2; }
[ "$(id -u)" -eq 0 ] || fail "run it with sudo: it needs docker"

repo=$(cd "$(dirname "$0")/.." && pwd)
owner=$(stat -c %U "$repo")
[ "$owner" != root ] || fail "$repo belongs to root; run it from the owner's checkout"
home=$(getent passwd "$owner" | cut -d: -f6)
vault=$home/homelab/.venv/bin/ansible-vault
passfile=$home/.homelab_vault_pass
[ -x "$vault" ] || fail "no ansible-vault at $vault"
[ -r "$passfile" ] || fail "no vault password at $passfile"

cd "$repo"
# In a worktree this directory is a link to the main checkout's, where the vault files are.
dest_dir=$(realpath inventory/group_vars/homelab) || fail "no inventory/group_vars/homelab here"
dest=$dest_dir/seq.yml
runuser -u "$owner" -- git -C "$dest_dir" check-ignore -q seq.yml ||
  fail "git does not ignore $dest; nothing was made"
[ ! -e "$dest" ] ||
  fail "$dest exists. A new storage key cannot open the data of the Seq that runs; to start from nothing, move the file away and empty /opt/homelab/seq/data first"
grep -q '^seq_accept_eula: true' inventory/group_vars/all/seq.yml ||
  fail "seq_accept_eula is not true in inventory/group_vars/all/seq.yml: Seq's licence is the owner's to accept"

image=$(awk -F'"' '/^image_seq:/ {print $2}' inventory/group_vars/all/images.yml)
[[ $image =~ ^[a-z0-9./_-]+:[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}$ ]] ||
  fail "no pinned image_seq in inventory/group_vars/all/images.yml"

# The helper containers see the password and make the key: no network, nothing writable, and the one
# capability that the server binary's own file capability needs (without it the exec fails).
helper=(docker run --rm --network none --cap-drop ALL --cap-add NET_BIND_SERVICE
        --security-opt no-new-privileges:true --read-only
        --tmpfs "/tmp:rw,noexec,nosuid,size=16m" --user 10001:10001 -e ACCEPT_EULA=Y)

admin_password=$(python3 -I -c 'import secrets, string; print("".join(secrets.choice(string.ascii_letters + string.digits) for _ in range(24)), end="")')
[ "${#admin_password}" -eq 24 ] || fail "no admin password was made"
# The password goes to the image through stdin, without a trailing newline: the form the
# probes of 2026-12-15 proved to log in.
admin_hash=$(printf %s "$admin_password" |
  "${helper[@]}" -i --entrypoint seqsvr "$image" config hash 2>/dev/null | tail -1 | tr -d '\r\n')
[[ $admin_hash =~ ^[A-Za-z0-9+/=]{100,120}$ ]] || fail "Seq made no password hash"
storage_key=$("${helper[@]}" --entrypoint seqsvr "$image" show-key --generate 2>/dev/null |
  tail -1 | tr -d '\r\n')
[[ $storage_key =~ ^[A-Za-z0-9+/]{43}=$ ]] || fail "Seq made no storage key"

# The keys that roles/seq creates: ansible, backup and seq_sources (roles/seq/defaults).
# The role refuses a vault map that lacks one of these names, so a drift stops the deploy.
key_names=(ansible backup homelab pulse company cunningbears)
declare -A token_of
prefixes=" "
for name in "${key_names[@]}"; do
  while :; do
    token=$(openssl rand -hex 16)
    # Seq lists a key by the first 4 characters of its token: they must tell the keys apart.
    case $prefixes in *" ${token:0:4} "*) continue ;; esac
    break
  done
  prefixes+="${token:0:4} "
  token_of[$name]=$token
done

umask 077
tmp=$dest_dir/.seq.yml.new
trap 'rm -f "$tmp"' EXIT
rm -f "$tmp"
out=$({
  printf -- '---\n'
  printf '# Seq (role seq), made by scripts/create-seq-secrets.sh on %s.\n' "$(date -u +%F)"
  printf 'vault_seq_admin_password: "%s"\n' "$admin_password"
  printf 'vault_seq_admin_password_hash: "%s"\n' "$admin_hash"
  printf 'vault_seq_secret_key: "%s"\n' "$storage_key"
  printf 'vault_seq_api_tokens:\n'
  for name in "${key_names[@]}"; do
    printf '  %s: "%s"\n' "$name" "${token_of[$name]}"
  done
} | "$vault" encrypt --vault-password-file "$passfile" --output "$tmp" 2>&1) ||
  fail "ansible-vault could not encrypt the file: $out"

# shellcheck disable=SC2016  # '$ANSIBLE_VAULT' is the literal file header
grep -q '^\$ANSIBLE_VAULT' "$tmp" || fail "$tmp is not encrypted"
tokens_back=$("$vault" view --vault-password-file "$passfile" "$tmp" | grep -c '^  [a-z]*: "[0-9a-f]\{32\}"$') || tokens_back=0
[ "$tokens_back" -eq "${#key_names[@]}" ] || fail "the encrypted file holds $tokens_back tokens, not ${#key_names[@]}"
chown "$owner:$(id -gn "$owner")" "$tmp"
chmod 600 "$tmp"
mv -n "$tmp" "$dest"
# mv -n leaves the new file where it is when someone made seq.yml in the meantime.
[ ! -e "$tmp" ] || fail "$dest appeared in the meantime; nothing was replaced"
trap - EXIT
printf 'Written: %s (encrypted, owned by %s, mode 600).\nNothing was shown. Read the passwords with scripts/show-passwords.sh.\n' "$dest" "$owner"
