#!/usr/bin/env bash
# Store node4's GitHub token in ansible-vault. The owner pastes it; it is never shown.
#
# Usage: scripts/set-github-token.sh [--help]    (on node4, in the owner's own terminal)
#
# A fine-grained token with Actions read-only on the two repositories that node4 deploys
# after a merge (deploy_company_repo and deploy_homelab_repo in inventory/hosts.yml). The
# deployer only asks whether a commit's workflows passed. The script checks the token
# against GitHub's API on both repositories, then encrypts it into
# inventory/group_vars/homelab/github.yml as vault_github_actions_token. Run it again to
# replace a token.
set -Eeuo pipefail

if [ "${1:-}" = -h ] || [ "${1:-}" = --help ]; then
  sed -n '2,11s/^# \{0,1\}//p' "$0"
  exit 0
fi
fail() { printf '\nГРЕШКА: %s\n' "$*" >&2; exit 1; }
[ $# -eq 0 ] || { echo "usage: $0 [--help]" >&2; exit 2; }
[ -t 0 ] || fail "пусни го в терминал: чете токена от клавиатурата"

repo=$(cd "$(dirname "$0")/.." && pwd)
dest=inventory/group_vars/homelab/github.yml
vault=$HOME/homelab/.venv/bin/ansible-vault
cd "$repo"
git check-ignore -q "$dest" || fail "$dest не е в .gitignore; нищо не е записано"
company=$(awk '/^ *deploy_company_repo:/ {print $2; exit}' inventory/hosts.yml)
homelab=$(awk '/^ *deploy_homelab_repo:/ {print $2; exit}' inventory/hosts.yml)
[ -n "$company" ] && [ -n "$homelab" ] || fail "няма deploy_company_repo или deploy_homelab_repo в inventory/hosts.yml"

# runs OWNER/NAME: HTTP status of the repository's workflow runs, read with the token. The
# token goes in through stdin, never argv. The expiry header is kept in $headers.
headers=$(mktemp)
trap 'rm -f "$headers"' EXIT
runs() {
  printf 'Authorization: Bearer %s\n' "$token" |
    curl -sS --max-time 20 -o /dev/null -D "$headers" -w '%{http_code}' -H @- \
      -H 'Accept: application/vnd.github+json' -H 'X-GitHub-Api-Version: 2022-11-28' \
      "https://api.github.com/repos/$1/actions/runs?per_page=1"
}

# Three tries: a paste that did not arrive is the usual mistake, not a wrong token.
for try in 1 2 3; do
  read -rsp "Постави токена от GitHub (не се вижда) и натисни Enter: " token
  echo
  token=${token//[[:space:]]/}
  [[ $token =~ ^github_pat_[A-Za-z0-9_]{70,}$ ]] && break
  if [ -z "$token" ]; then
    echo "  Нищо не пристигна. Копирай токена в GitHub (иконата до него), после десен бутон тук,"
    echo "  или Shift+Insert, или Ctrl+Shift+V. Опит $try от 3."
  else
    echo "  Пристигнаха ${#token} знака, но не започват с github_pat_. Опит $try от 3."
  fi
  token=''
done
[ -n "$token" ] || fail "токенът не пристигна (3 опита)"

for r in "$company" "$homelab"; do
  code=$(runs "$r") || fail "GitHub не отговори"
  [ "$code" = 200 ] || fail "токенът не може да чете Actions на $r (HTTP $code): дай му Actions: Read-only там"
done
expires=$(awk -F': ' 'tolower($1) == "github-authentication-token-expiration" {sub(/\r$/, "", $2); print $2}' "$headers")

umask 077
printf -- '---\n# GitHub fine-grained token: Actions read-only on %s and %s (M9).\nvault_github_actions_token: "%s"\ngithub_actions_token_expires: "%s"\n' \
  "$company" "$homelab" "$token" "${expires:-never}" | "$vault" encrypt --output "$dest" >/dev/null
unset token
# shellcheck disable=SC2016  # '$ANSIBLE_VAULT' is the literal file header
grep -q '^\$ANSIBLE_VAULT' "$dest" || fail "$dest не е криптиран"
printf '\nГотово: токенът чете Actions и на двете repo-та и е записан криптиран в %s.\n' "$dest"
printf 'Изтича: %s\n' "${expires:-никога}"
