#!/usr/bin/env bash
# Issue a Gitea access token for a machine account and store it ansible-vault-encrypted.
# Run it in your own terminal on node4; the token is never shown (planned, not yet applied).
#
# Usage: scripts/gitea-new-token.sh <gitea-user> <vault-variable> <scopes> [--rotate]
#                                   [--expires-days N] [--dry-run] [--help]
#   scripts/gitea-new-token.sh homelab-provisioner vault_gitea_provisioner_token write:organization,write:repository
#   scripts/gitea-new-token.sh homelab-deployer vault_gitea_deployer_token read:repository
#
# The token is created with the Gitea CLI on the Gitea host (found through the inventory
# group data_replica; override with GITEA_HOST_PATTERN, GITEA_CONTAINER) and written as
# <vault-variable> into inventory/group_vars/homelab/gitea.yml, with <name>_expires beside
# it (the variable without "vault_" plus _expires). Gitea does not expire CLI tokens: the
# date is only your rotation deadline. An existing variable is kept unless --rotate;
# rotation does not revoke the old token (docs/runbooks/gitea-repos.md). --dry-run does
# everything except create a real token and write the file.
set -Eeuo pipefail
umask 077

if [ "${1:-}" = -h ] || [ "${1:-}" = --help ]; then
  sed -n '2,17s/^# \{0,1\}//p' "$0"
  exit 0
fi
fail() { printf '\nГРЕШКА: %s\n' "$*" >&2; exit 1; }
usage() { echo "usage: $0 <gitea-user> <vault-variable> <scopes> [--rotate] [--expires-days N] [--dry-run]" >&2; exit 2; }

rotate=0 dry=0 days=180 pos=()
while [ $# -gt 0 ]; do
  case $1 in
    --rotate) rotate=1 ;;
    --dry-run) dry=1 ;;
    --expires-days) [ $# -ge 2 ] || usage; days=$2; shift ;;
    -*) usage ;;
    *) pos+=("$1") ;;
  esac
  shift
done
[ ${#pos[@]} -eq 3 ] || usage
user=${pos[0]} var=${pos[1]} scopes=${pos[2]}
[[ $user =~ ^[a-z0-9]([a-z0-9._-]{0,38}[a-z0-9])?$ ]] || fail "неподходящо потребителско име"
[[ $var =~ ^vault_[a-z0-9_]+$ ]] || fail "променливата трябва да е от вида vault_<име> (малки букви, цифри, _)"
[[ $scopes =~ ^[a-z]+:[a-z-]+(,[a-z]+:[a-z-]+)*$ ]] || fail "обхватите са от вида read:repository,write:organization"
# Least privilege: a token with site-admin reach must not exist (that is why the accounts are
# created by CLI), and "all" would be the same thing.
case $scopes in *admin*|*all*) fail "обхват admin/all не се издава от този скрипт" ;; esac
[[ $days =~ ^[0-9]{1,4}$ ]] && [ "$days" -ge 1 ] || fail "--expires-days иска число от 1 до 9999"

repo=$(cd "$(dirname "$0")/.." && pwd)
dest=inventory/group_vars/homelab/gitea.yml
ansible=${ANSIBLE_BIN:-$HOME/homelab/.venv/bin/ansible}
vault=${ANSIBLE_VAULT_BIN:-$HOME/homelab/.venv/bin/ansible-vault}
pattern=${GITEA_HOST_PATTERN:-data_replica}
container=${GITEA_CONTAINER:-gitea}
[[ $container =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || fail "неподходящо име на контейнер"
[[ $pattern =~ ^[A-Za-z0-9_.:,-]+$ ]] || fail "неподходящ шаблон на хоста"
exp_var="${var#vault_}_expires"
cd "$repo"
# ansible.cfg lives in ansible/: it names the inventory, the vault password file and the
# become settings, and is not found from the repository root.
export ANSIBLE_CONFIG=${ANSIBLE_CONFIG:-$repo/ansible/ansible.cfg}

git check-ignore -q "$dest" || fail "$dest не е в .gitignore; нищо не е записано"

# The current file, decrypted into a shell variable only (no temp file with a secret).
current=''
if [ -e "$dest" ]; then
  current=$("$vault" view "$dest") || fail "$dest не може да се отвори с паролата на хранилището"
fi
if printf '%s\n' "$current" | grep -q "^${var}:"; then
  [ "$rotate" -eq 1 ] || fail "$var вече е записана; с --rotate се издава нов токен (старият остава жив, виж runbook-а)"
fi

# The token name must be unique per user: Gitea refuses a repeat.
token_name="ansible-$(date -u +%Y%m%dT%H%M%S)"
expires=$(date -u -d "+${days} days" +%F)

# Nothing but ansible ad-hoc against the real inventory: no address in this script.
gitea_cli=(docker exec -u git "$container" gitea --config /data/gitea/conf/app.ini admin user)
run_cli() { "$ansible" "$pattern" -b -m ansible.builtin.command -a "$*" 2>&1; }

# Preflight (also in --dry-run): exactly one host, reachable, container running, user exists.
# "ps -q" prints the container id; --format would put Jinja braces into the ad-hoc argument.
out=$(run_cli docker ps -q --filter "name=^${container}\$" --filter status=running) || fail "Gitea хостът не отговаря"
[ "$(printf '%s\n' "$out" | grep -c -E '^[0-9a-f]{12}$')" -eq 1 ] || fail "очаквам точно един хост с работещ контейнер $container (шаблон $pattern)"
out=$(run_cli "${gitea_cli[@]}" list) || fail "gitea admin user list не успя"
printf '%s\n' "$out" | awk -v u="$user" '$2 == u {f=1} END {exit !f}' || fail "потребител $user не съществува в Gitea: първо ролята gitea_repos (таг gitea_repos_accounts)"

# The merge below keeps only one-line `key: "value"` entries: it drops every blank line and
# every `---` line, so a multi-line block scalar in gitea.yml would be corrupted on rotation.
merge() { # $1 = token; prints the new plaintext file
  printf '%s\n' "$current" | grep -v -e "^${var}:" -e "^${exp_var}:" -e '^---$' -e '^$' || true
}
build() { # $1 = token
  {
    echo '---'
    echo '# Written by scripts/gitea-new-token.sh. Gitea does not expire CLI tokens: *_expires is a rotation deadline.'
    merge | grep -v '^# Written by scripts/gitea-new-token.sh' || true
    printf '%s: "%s"\n' "$var" "$1"
    printf '%s: "%s"\n' "$exp_var" "$expires"
  }
}

if [ "$dry" -eq 1 ]; then
  # Same merge and the same encrypt call, with a placeholder and an output that is thrown away.
  scratch=$(mktemp -d)
  trap 'rm -rf "$scratch"' EXIT
  build 'DRY-RUN-NOT-A-TOKEN' | "$vault" encrypt --output "$scratch/out" - >/dev/null || fail "шифроването не успя"
  # shellcheck disable=SC2016  # '$ANSIBLE_VAULT' is the literal file header
  grep -q '^\$ANSIBLE_VAULT' "$scratch/out" || fail "изходът не е криптиран"
  printf 'Проба: всичко е наред. Би се издал токен за %s (обхвати: %s), записан като %s в %s, изтича %s. Нищо не е записано.\n' \
    "$user" "$scopes" "$var" "$dest" "$expires"
  exit 0
fi

out=$(run_cli "${gitea_cli[@]}" generate-access-token --username "$user" --token-name "$token_name" --scopes "$scopes" --raw) ||
  fail "Gitea не издаде токен: $(printf '%s' "$out" | tail -n 2 | tr -d '\r' | sed -E 's/[0-9a-f]{40}/<redacted>/g' | cut -c1-200)"
token=$(printf '%s\n' "$out" | tr -d '\r' | grep -E '^[0-9a-f]{40}$' || true)
unset out
[ "$(printf '%s\n' "$token" | grep -c .)" -eq 1 ] || { unset token; fail "не получих точно един токен (ако е издаден, виж Applications на $user)"; }

mkdir -p "$(dirname "$dest")"
tmp=$(mktemp "$dest.XXXXXX")   # ciphertext only, same directory so the final mv is atomic
trap 'rm -f "$tmp"' EXIT
build "$token" | "$vault" encrypt --output "$tmp" - >/dev/null || { unset token; fail "шифроването не успя; токенът $token_name е издаден, но не е записан (отмени го ръчно)"; }
unset token
# shellcheck disable=SC2016  # '$ANSIBLE_VAULT' is the literal file header
grep -q '^\$ANSIBLE_VAULT' "$tmp" || fail "изходът не е криптиран; нищо не е записано"
mv -f "$tmp" "$dest"
printf '\nГотово: токенът за %s е записан криптиран като %s в %s.\n' "$user" "$var" "$dest"
printf 'Срок за подмяна: %s (Gitea не го налага сам).\n' "$expires"
[ "$rotate" -eq 0 ] || printf 'Старият токен е още жив: отмени го по runbook-а (docs/runbooks/gitea-repos.md).\n'
