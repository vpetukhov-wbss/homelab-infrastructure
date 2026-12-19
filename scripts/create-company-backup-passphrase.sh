#!/usr/bin/env bash
# Make the separate passphrase of the copies that leave node4 with a 14-day limit: the
# company site's database, TheBulgariaWeLost and Seq's configuration (decided 2026-12-19).
# node1 faces the Internet and holds the nightly archive's passphrase; it also has these
# copies on its USB stick, so they need one it does not know.
#
# It shows the passphrase once, to be saved in Bitwarden, asks for it back, and writes it
# into ansible-vault. It refuses to replace an existing one: the copies already made would
# no longer open. What the owner reads is in Bulgarian, and nothing typed is echoed.
# Run it on node4 in a terminal of its own, never in Claude Code's.
#   bash scripts/create-company-backup-passphrase.sh
set -Eeuo pipefail
case ${1:-} in -h | --help) sed -n '2,13p' "$0"; exit 0 ;; esac

repo=$(cd "$(dirname "$0")/.." && pwd)
vars=${HL_COMPANY_PASS_VARS:-$repo/inventory/group_vars/homelab/company_backup.yml}
vault_pass=${ANSIBLE_VAULT_PASSWORD_FILE:-$HOME/.homelab_vault_pass}
ansible_vault=${HL_ANSIBLE_VAULT:-$HOME/homelab/.venv/bin/ansible-vault}

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[ -r "$vault_pass" ] || fail "missing: $vault_pass"
[ -x "$ansible_vault" ] || fail "missing: $ansible_vault"
[ -d "$(dirname "$vars")" ] || fail "missing directory: $(dirname "$vars")"
[ ! -e "$vars" ] || fail "паролата вече съществува ($vars). Нищо не е променено."

wipe_screen() {
  clear
  printf '\033[3J'
  if [ -n "${TMUX_PANE:-}" ]; then tmux clear-history -t "$TMUX_PANE"; fi
}
ask() { # ask <variable> <text>
  printf '\n%s\n' "$2"
  IFS= read -rs "$1" || fail "no input"
}

pass=$(head -c 512 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-40 | head -n 1)
[ "${#pass}" -eq 40 ] || fail "could not make a passphrase"

show() {
  wipe_screen
  cat <<EOT
==============================================================
 СТЪПКА 1 от 2: запази тази парола в Bitwarden.
 Нов запис, например "Бекъпи - фирма и Bulgaria".

     $pass

 Без нея тези бекъпи не могат да се отворят, ако node4 умре.
 Копиране: маркираш с мишката и натискаш десен бутон.
 НЕ натискай Ctrl+C. Не я поставяй в чата с Claude.
==============================================================
EOT
  ask _ "Когато е записана, натисни Enter."
  wipe_screen
}
show

echo "СТЪПКА 2 от 2: проверка, че паролата е записана вярно."
ask typed "Копирай паролата от Bitwarden, постави я тук (десен бутон) и натисни Enter.
Няма да се вижда нищо - така трябва."
while :; do
  typed=${typed//$'\e[200~'/}
  typed=${typed//$'\e[201~'/}
  typed=${typed//[[:space:][:cntrl:]]/}
  [ "$typed" = "$pass" ] && break
  if [ -z "$typed" ]; then
    show
    ask typed "Постави паролата тук и натисни Enter."
  else
    ask typed "Не съвпада. Копирай я пак от Bitwarden и постави.
Само Enter я показва още веднъж."
  fi
done
unset typed

umask 077
tmp=$(mktemp /dev/shm/hl-company-pass.XXXXXX)
trap 'rm -f "$tmp"' EXIT
printf 'vault_company_backup_passphrase: "%s"\n' "$pass" >"$tmp"
unset pass
# From /, so that no ansible.cfg in the current directory adds a second password source.
av() { (cd / && "$ansible_vault" "$@" --vault-password-file "$vault_pass"); }
av encrypt --encrypt-vault-id default --output "$vars" "$tmp" >/dev/null
[ "$(av view "$vars" | grep -c '^vault_company_backup_passphrase: ')" -eq 1 ] ||
  fail "the ansible-vault file does not read back"

printf '\nГОТОВО. Затвори този прозорец и напиши на Claude: готово\n'
