#!/usr/bin/env bash
# Store the Cloudflare API token in ansible-vault. The owner pastes it; it is never shown.
#
# Usage: scripts/set-cloudflare-token.sh [--help]    (on node4, in the owner's own terminal)
#
# The token needs Zone / DNS / Edit and Zone / Zone / Read, on the homelab's zone only
# (homelab_domain in inventory/hosts.yml). The script checks it against Cloudflare's API,
# then encrypts it into inventory/group_vars/homelab/cloudflare.yml as
# vault_cloudflare_api_token. Run it again to replace a token.
set -Eeuo pipefail

if [ "${1:-}" = -h ] || [ "${1:-}" = --help ]; then
  sed -n '2,9s/^# \{0,1\}//p' "$0"
  exit 0
fi
fail() { printf '\nГРЕШКА: %s\n' "$*" >&2; exit 1; }
[ $# -eq 0 ] || { echo "usage: $0 [--help]" >&2; exit 2; }
[ -t 0 ] || fail "пусни го в терминал: чете токена от клавиатурата"

repo=$(cd "$(dirname "$0")/.." && pwd)
dest=inventory/group_vars/homelab/cloudflare.yml
vault=$HOME/homelab/.venv/bin/ansible-vault
cd "$repo"
git check-ignore -q "$dest" || fail "$dest не е в .gitignore; нищо не е записано"
domain=$(awk '/^ *homelab_domain:/ {print $2; exit}' inventory/hosts.yml)
[ -n "$domain" ] || fail "няма homelab_domain в inventory/hosts.yml"

# api PATH: a Cloudflare API call with the token, which goes in through stdin, never argv.
api() {
  printf 'Authorization: Bearer %s\n' "$token" |
    curl -sS --max-time 20 -H @- "https://api.cloudflare.com/client/v4/$1"
}
field() { python3 -I -c "import json, sys; d = json.load(sys.stdin); print($1)"; }

read -rsp "Постави токена от Cloudflare (не се вижда) и натисни Enter: " token
echo
[[ $token =~ ^[A-Za-z0-9_-]{35,}$ ]] || fail "това не прилича на API токен на Cloudflare"

status=$(api user/tokens/verify | field 'd["result"]["status"] if d.get("success") else "invalid"') ||
  fail "Cloudflare не отговори"
[ "$status" = active ] || fail "Cloudflare казва, че токенът е: $status"
zones=$(api "zones?name=$domain" | field 'len(d.get("result") or [])') || fail "Cloudflare не отговори"
[ "$zones" = 1 ] || fail "токенът не вижда $domain: дай му Zone / Zone / Read за тази зона"

umask 077
printf -- '---\n# Cloudflare API token: Zone / DNS / Edit and Zone / Zone / Read on %s.\nvault_cloudflare_api_token: "%s"\n' \
  "$domain" "$token" | "$vault" encrypt --output "$dest" >/dev/null
unset token
# shellcheck disable=SC2016  # '$ANSIBLE_VAULT' is the literal file header
grep -q '^\$ANSIBLE_VAULT' "$dest" || fail "$dest не е криптиран"
printf '\nГотово: токенът е проверен в Cloudflare и записан криптиран в %s.\n' "$dest"
