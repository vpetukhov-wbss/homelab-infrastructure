#!/usr/bin/env bash
# Initialise Vault on node1: once, or again after an empty Vault was reset
# (docs/runbooks/vault-init.md). It:
# - stops unless Vault answers and is NOT initialised yet (otherwise someone already did);
# - makes one unseal key and shows it once, until it is on paper and in Bitwarden;
# - wipes it from the screen and the tmux history, asks for it back from paper and says
#   which group differs, so a wrong copy shows now and not at the next restart;
# - unseals Vault with it and runs scripts/vault-bootstrap.sh, which creates the owner's
#   login and revokes the root token. The root token is never shown.
#
# Showing the key is the point of this script, so run it only on node4, in a tmux window
# of its own (Ctrl-b c), never in Claude Code's. Never paste the key into any chat.
#   bash scripts/vault-init.sh
set -Eeuo pipefail
case ${1:-} in -h | --help) sed -n '2,13p' "$0"; exit 0 ;; esac

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=SCRIPTDIR/vault/common.sh
. "$here/vault/common.sh"
command -v jq >/dev/null || fail "jq is not installed"
[ -r "$here/vault-bootstrap.sh" ] || fail "missing: $here/vault-bootstrap.sh"

say() { printf '%s\n' "$*"; }
wipe_screen() {
  clear
  # tmux keeps a cleared screen in its history (scroll-on-clear), so drop that as well.
  if [ -n "${TMUX_PANE:-}" ]; then tmux clear-history -t "$TMUX_PANE"; fi
}

say "1/5 Vault on node1 must answer and must not be initialised yet"
rc=0
# </dev/null: ssh would otherwise swallow standard input meant for the prompts below.
status=$(node1 "docker exec $env_args $container vault status -format=json" </dev/null 2>/dev/null) || rc=$?
case $rc in 0 | 2) ;; *) fail "Vault on node1 does not answer (vault status exited $rc)." ;; esac
[ "$(printf '%s' "$status" | jq -r .initialized)" = false ] ||
  fail "Vault is already initialised. If you did not just do it, someone else did: stop here and tell Claude."

say "2/5 Initialising, with one unseal key"
init=$(node1 "docker exec $env_args $container vault operator init -key-shares=1 -key-threshold=1 -format=json" </dev/null) ||
  fail "init failed. Vault may be initialised with a key nobody saw; tell Claude, an empty Vault is reset in minutes."
key=$(printf '%s' "$init" | jq -r '.unseal_keys_b64[0] // empty')
token=$(printf '%s' "$init" | jq -r '.root_token // empty')
unset init
[ -n "$key" ] && [ -n "$token" ] ||
  fail "init gave no key or no root token. Tell Claude: an empty Vault is reset in minutes."

groups=$(((${#key} + 3) / 4))
show_key() {
  wipe_screen
  cat <<EOF
==============================================================================
 YOUR VAULT UNSEAL KEY. It is shown here, now, and nowhere else, ever.

     $(printf '%s' "$key" | sed 's/.\{4\}/& /g')

 1. Write it on paper exactly. Upper and lower case differ; 0 is zero and
    O is the letter; 1, l and I are three different characters. The spaces
    only make it easier to copy; they are not part of the key.
 2. Save it in Bitwarden as well.
 Never paste it into Claude or any chat.
==============================================================================
EOF
  read -rp "Press Enter when it is on paper AND in Bitwarden: " _ || fail "no input"
  wipe_screen
}
show_key

say "3/5 Checking your paper copy"
while :; do
  read -rsp "Type the key from your paper (hidden; spaces do not matter): " typed || fail "no input"
  echo
  typed=${typed//[[:space:]]/}
  [ "$typed" = "$key" ] && break
  i=0
  while [ "$i" -lt "${#key}" ] && [ "${typed:i:1}" = "${key:i:1}" ]; do i=$((i + 1)); done
  if [ "$i" -ge "${#key}" ]; then
    say "    It does not match: what you typed is longer than the key ($groups groups)."
  else
    say "    It does not match: the first difference is in group $((i / 4 + 1)) of $groups."
  fi
  read -rp "    Enter to type it again, or 'show' to see the key once more: " answer || fail "no input"
  if [ "$answer" = show ]; then show_key; fi
done
unset typed
say "    your paper copy is right"

say "4/5 Unsealing Vault with it"
# `vault operator unseal` reads the key only from a terminal; sys/unseal takes it on
# standard input, which keeps it off every command line.
printf '%s\n' "$key" | node1 "docker exec -i $env_args $container vault write sys/unseal key=-" >/dev/null ||
  fail "Vault did not take the key. Tell Claude."
unset key
rc=0
node1 "docker exec $env_args $container vault status" </dev/null >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 0 ] || fail "Vault is still sealed (vault status exited $rc). Tell Claude."
say "    unsealed"

say "5/5 Your login and the backup's role (scripts/vault-bootstrap.sh)"
until HL_VAULT_ROOT_TOKEN=$token bash "$here/vault-bootstrap.sh"; do
  read -rp "The setup stopped (see above). Enter tries again, 'stop' ends here: " answer || answer=stop
  [ "$answer" != stop ] || fail "stopped: Vault is unsealed but not set up. Tell Claude."
done
unset token

cat <<'EOF'

Done. Keep the paper and the Bitwarden entry: the key unseals Vault after every
restart of node1, and it is the only way back in if you forget the password.
Type exit, then tell Claude: готово
EOF
