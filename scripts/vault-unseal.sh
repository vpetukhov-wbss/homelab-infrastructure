#!/usr/bin/env bash
# Unseal Vault on node1. Vault re-seals whenever its container or node1 restarts, and
# serves nothing until it is unsealed with the key that the owner keeps on paper.
#
# Run it on node4 in a terminal of its own, never in the one that runs Claude Code, and
# never paste the key into a chat. It asks for the key at a hidden prompt; spaces do not
# matter. It prints nothing secret. What it says is in Bulgarian; it ends with "ГОТОВО".
#   sh scripts/vault-unseal.sh
# For the restore drill, name the throwaway container (docs/runbooks/vault-init.md):
#   sh scripts/vault-unseal.sh vault-drill
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
set -euo pipefail
case ${1:-} in -h | --help) sed -n '2,11p' "$0"; exit 0 ;; esac

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=SCRIPTDIR/vault/common.sh
. "$here/vault/common.sh"
case ${1:-} in
  "") ;;
  vault | vault-drill) container=$1 ;;
  *) fail "unknown container: $1" ;;
esac

# `vault operator unseal` sends what was typed as it is, so the spaces between the groups
# on paper made it refuse the key. Read it here, clean it, check its shape, and only then
# send it on standard input, which keeps it off every command line.
echo "Отключване на Vault. Трябва ти КЛЮЧЪТ от Bitwarden (записа от последната настройка)."
while :; do
  read -rsp "Постави КЛЮЧА тук (десен бутон) и натисни Enter. Няма да се вижда нищо: " key || fail "no input"
  echo
  key=${key//$'\e[200~'/}
  key=${key//$'\e[201~'/}
  key=${key//[[:space:][:cntrl:]]/}
  other=${key//[A-Za-z0-9+\/=]/}
  if [ -z "$key" ]; then
    echo "    Не пристигна нищо. Опитай да поставиш с десен бутон или Shift+Insert."
  elif [ -n "$other" ]; then
    echo "    Това не е ключът: има знаци, които не могат да са в него. Копирай КЛЮЧА, не паролата."
  elif ! [[ $key =~ ^[A-Za-z0-9+/]{43}=$ ]]; then
    echo "    Това не е ключът: пристигнаха ${#key} знака, а той е 44 и завършва с =."
  else
    break
  fi
done

printf '%s\n' "$key" | node1 "docker exec -i $env_args $container vault write sys/unseal key=-" >/dev/null ||
  fail "Vault не прие ключа. Най-вероятно е стар ключ: копирай от най-новия запис в Bitwarden."
unset key
rc=0
node1 "docker exec $env_args $container vault status" </dev/null >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 0 ] || fail "Vault is still sealed (vault status exited $rc)."
echo "ГОТОВО: Vault е отключен."
