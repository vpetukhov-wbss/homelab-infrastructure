#!/usr/bin/env bash
# Initialise Vault on node1: once, or again after an empty Vault was reset
# (docs/runbooks/vault-init.md). It:
# - stops unless Vault answers and is NOT initialised yet (otherwise someone already did);
# - makes one unseal key and the password of the login `vpetukhov`, and shows both once,
#   to be saved in Bitwarden;
# - wipes the screen and asks for the key back, so a wrong copy shows now and not at the
#   next restart;
# - unseals Vault and runs scripts/vault-bootstrap.sh, which creates that login and revokes
#   the root token. The root token is never shown.
#
# What the owner reads is in Bulgarian. Nothing typed or pasted is ever echoed: on 2026-12-19
# a key pasted at a visible prompt ended up in a chat with the rest of the terminal.
# Run it on node4 in a terminal of its own, never in Claude Code's.
#   bash scripts/vault-init.sh
set -Eeuo pipefail
case ${1:-} in -h | --help) sed -n '2,15p' "$0"; exit 0 ;; esac

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=SCRIPTDIR/vault/common.sh
. "$here/vault/common.sh"
command -v jq >/dev/null || fail "jq is not installed"
[ -r "$here/vault-bootstrap.sh" ] || fail "missing: $here/vault-bootstrap.sh"

say() { printf '%s\n' "$*"; }
wipe_screen() {
  clear
  printf '\033[3J' # the scrollback too
  # tmux keeps a cleared screen in its history (scroll-on-clear), so drop that as well.
  if [ -n "${TMUX_PANE:-}" ]; then tmux clear-history -t "$TMUX_PANE"; fi
}
# Every answer is read without echo, so a secret pasted at the wrong moment stays unseen.
ask() { # ask <variable> <text>
  printf '\n%s\n' "$2"
  IFS= read -rs "$1" || fail "no input"
}

say "Проверявам Vault на node1..."
rc=0
# </dev/null: ssh would otherwise swallow standard input meant for the prompts below.
status=$(node1 "docker exec $env_args $container vault status -format=json" </dev/null 2>/dev/null) || rc=$?
case $rc in 0 | 2) ;; *) fail "Vault on node1 does not answer (vault status exited $rc)." ;; esac
[ "$(printf '%s' "$status" | jq -r .initialized)" = false ] ||
  fail "Vault is already initialised. If you did not just do it, someone else did: stop here and tell Claude."

init=$(node1 "docker exec $env_args $container vault operator init -key-shares=1 -key-threshold=1 -format=json" </dev/null) ||
  fail "init failed. Vault may be initialised with a key nobody saw; tell Claude, an empty Vault is reset in minutes."
key=$(printf '%s' "$init" | jq -r '.unseal_keys_b64[0] // empty')
token=$(printf '%s' "$init" | jq -r '.root_token // empty')
unset init
[ -n "$key" ] && [ -n "$token" ] ||
  fail "init gave no key or no root token. Tell Claude: an empty Vault is reset in minutes."
password=$(head -c 512 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-20 | head -n 1)
[ "${#password}" -eq 20 ] || fail "could not make a password. Tell Claude."

show_secrets() {
  wipe_screen
  cat <<EOF
==============================================================
 СТЪПКА 1 от 2: запази тези ДВЕ неща в Bitwarden.
 Направи НОВ запис, например "Vault нов". Старите не важат.

 КЛЮЧ (отключва Vault):

     $key

 ПАРОЛА (за потребител vpetukhov):

     $password

 Копиране: маркираш с мишката и натискаш десен бутон.
 НЕ натискай Ctrl+C - това спира скрипта.
 Не копирай нищо от този екран в чата с Claude.
==============================================================
EOF
  ask _ "Когато и двете са записани, натисни Enter."
  wipe_screen
}
show_secrets

say "СТЪПКА 2 от 2: проверка, че КЛЮЧЪТ е записан вярно."
ask typed "Копирай КЛЮЧА от Bitwarden, постави го тук (десен бутон) и натисни Enter.
Няма да се вижда нищо - така трябва."
while :; do
  typed=${typed//$'\e[200~'/}
  typed=${typed//$'\e[201~'/}
  typed=${typed//[[:space:][:cntrl:]]/}
  [ "$typed" = "$key" ] && break
  if [ -z "$typed" ]; then
    show_secrets
    ask typed "Постави КЛЮЧА тук и натисни Enter."
  else
    ask typed "Това не е ключът. Копирай от Bitwarden КЛЮЧА (не паролата) и постави пак.
Само Enter показва ключа и паролата още веднъж."
  fi
done
unset typed
say "Ключът е верен. Настройвам Vault, изчакай около минута..."

# `vault operator unseal` reads the key only from a terminal; sys/unseal takes it on
# standard input, which keeps it off every command line.
printf '%s\n' "$key" | node1 "docker exec -i $env_args $container vault write sys/unseal key=-" >/dev/null ||
  fail "Vault did not take the key. Tell Claude."
unset key
rc=0
node1 "docker exec $env_args $container vault status" </dev/null >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 0 ] || fail "Vault is still sealed (vault status exited $rc). Tell Claude."

# The login and the backup's role. The password goes in on standard input, twice.
until printf '%s\n%s\n' "$password" "$password" |
  HL_VAULT_ROOT_TOKEN=$token bash "$here/vault-bootstrap.sh"; do
  ask answer "Настройката спря. Кажи на Claude. Enter опитва пак, Ctrl+C спира."
done
unset token password

printf '\nГОТОВО. Затвори този прозорец и напиши на Claude: готово\n'
