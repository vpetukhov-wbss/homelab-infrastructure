#!/usr/bin/env bash
# Offline test of scripts/gitea-new-token.sh: fake ansible and ansible-vault on PATH-style
# overrides, a throwaway git repository, fake token values only. Touches no host and no real
# vault. Usage: scripts/test-gitea-new-token.sh
set -Eeuo pipefail
src=$(cd "$(dirname "$0")" && pwd)/gitea-new-token.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
FAKE=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa   # the fake "issued" token

mkdir -p "$work/repo/scripts" "$work/bin"
cp "$src" "$work/repo/scripts/"
git -C "$work/repo" init -q
printf 'inventory/group_vars/homelab/\n' >"$work/repo/.gitignore"

# Fake ansible ad-hoc: prints what the real one would for the three commands the script uses.
# Its argv goes to a log, which must never contain the token.
cat >"$work/bin/ansible" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_LOG"
args=${*: -1}
echo 'node3-data | CHANGED | rc=0 >>'
case $args in
  *"docker ps"*) printf '%s\n' "${FAKE_PS:-123456789abc}" ;;
  *" list"*) printf 'ID   Username            Email  IsActive IsAdmin 2FA   Type\n1    homelab-provisioner x@gitea.invalid true     false   false User\n' ;;
  *generate-access-token*) echo "$FAKE_TOKEN" ;;
esac
SH
# Fake vault: "encryption" is a header line, so the test can read the result.
cat >"$work/bin/ansible-vault" <<'SH'
#!/usr/bin/env bash
case $1 in
  view) tail -n +2 "$2" ;;
  encrypt) if [ -n "${FAKE_VAULT_PLAIN:-}" ]; then cat >"$3"; else { echo '$ANSIBLE_VAULT;1.1;FAKE'; cat; } >"$3"; fi ;;
esac
SH
chmod +x "$work/bin/ansible" "$work/bin/ansible-vault"
export FAKE_LOG="$work/argv.log" FAKE_TOKEN=$FAKE
export ANSIBLE_BIN="$work/bin/ansible" ANSIBLE_VAULT_BIN="$work/bin/ansible-vault"
tool="$work/repo/scripts/gitea-new-token.sh"
dest="$work/repo/inventory/group_vars/homelab/gitea.yml"
scopes='write:organization,write:repository'
args=(homelab-provisioner vault_gitea_provisioner_token "$scopes")

n=0
ok() { n=$((n + 1)); printf 'ok %d  %s\n' "$n" "$1"; }
bad() { printf 'NOT OK  %s\n' "$1" >&2; exit 1; }
run() { out=$("$tool" "$@" 2>&1) && rc=0 || rc=$?; }

run "${args[@]}" --dry-run
[ "$rc" -eq 0 ] && [ ! -e "$dest" ] || bad "dry-run must succeed and write nothing"
ok "dry-run writes nothing"

run "${args[@]}"
[ "$rc" -eq 0 ] || bad "first run failed: $out"
grep -q "^vault_gitea_provisioner_token: \"$FAKE\"" "$dest" || bad "token not stored"
grep -q '^gitea_provisioner_token_expires: "[0-9-]*"' "$dest" || bad "expiry not stored"
[ "$(stat -c %a "$dest")" = 600 ] || bad "mode is not 0600"
case $out$(cat "$FAKE_LOG") in *"$FAKE"*) bad "the token leaked into output or argv" ;; esac
ok "first run stores token and expiry, mode 0600, no leak in output or argv"

printf 'other_var: "keep"\n' >>"$dest"
before=$(cat "$dest")
run "${args[@]}"
[ "$rc" -ne 0 ] && [ "$(cat "$dest")" = "$before" ] || bad "an existing variable must be refused without --rotate"
ok "refuses to overwrite without --rotate"

FAKE_TOKEN=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb run "${args[@]}" --rotate --expires-days 30
[ "$rc" -eq 0 ] || bad "rotate failed: $out"
[ "$(grep -c '^vault_gitea_provisioner_token:' "$dest")" -eq 1 ] || bad "duplicate variable after rotate"
grep -q 'bbbbbbbb' "$dest" || bad "rotate lost the new token"
grep -q '^other_var: "keep"' "$dest" || bad "rotate lost another variable"
[ "$(grep -c '^---$' "$dest")" -eq 1 ] || bad "document start repeated"
# Every key exactly once: a leftover *_expires would be a duplicate YAML key, silently won
# by the last one, and the old deadline would survive.
[ -z "$(sed -n 's/^\([a-z_]*\):.*/\1/p' "$dest" | sort | uniq -d)" ] || bad "a key appears twice after rotate"
[ "$(grep -c '^gitea_provisioner_token_expires:' "$dest")" -eq 1 ] || bad "the old expiry line survived the rotation"
ok "--rotate replaces one variable and keeps the others"

# Refusals must leave the stored file untouched and no temp file behind.
before=$(cat "$dest")
refused() { # <description>: the last run failed, dest unchanged, nothing left beside it
  [ "$rc" -ne 0 ] || bad "$1: must be refused"
  [ "$(cat "$dest")" = "$before" ] || bad "$1: the stored file changed"
  [ -z "$(find "$(dirname "$dest")" -name 'gitea.yml.*')" ] || bad "$1: a temp file was left"
}
FAKE_VAULT_PLAIN=1 run "${args[@]}" --rotate
refused "a vault that returns plaintext"
ok "refuses output that is not ansible-vault ciphertext (nothing moved into place)"
FAKE_PS=$'123456789abc\n23456789abcd' run "${args[@]}" --rotate
refused "two hosts with a gitea container"
ok "refuses when two hosts answer for the Gitea container"
FAKE_TOKEN=${FAKE:0:39} run "${args[@]}" --rotate
refused "a 39-character token"
FAKE_TOKEN=${FAKE}${FAKE:0:24} run "${args[@]}" --rotate
refused "a 64-character token"
FAKE_TOKEN=gggggggggggggggggggggggggggggggggggggggg run "${args[@]}" --rotate
refused "a non-hex token"
ok "refuses a token that is not exactly 40 hex characters"

run homelab-nobody vault_x write:organization
[ "$rc" -ne 0 ] || bad "unknown account must fail"
ok "refuses a user that does not exist in Gitea"

run homelab-provisioner vault_x write:admin
[ "$rc" -ne 0 ] || bad "admin scope must be refused"
run homelab-provisioner vault_x all
[ "$rc" -ne 0 ] || bad "scope all must be refused"
run 'Bad User' vault_x read:repository
[ "$rc" -ne 0 ] || bad "bad user name must be refused"
run homelab-provisioner notvault read:repository
[ "$rc" -ne 0 ] || bad "bad variable name must be refused"
ok "refuses admin/all scopes, bad names"

printf '' >"$work/repo/.gitignore"
rm -f "$dest"
run "${args[@]}"
[ "$rc" -ne 0 ] && [ ! -e "$dest" ] || bad "a destination that is not git-ignored must be refused"
ok "refuses a destination that is not git-ignored"
printf 'all %d checks passed\n' "$n"
