#!/usr/bin/env bash
# Show the services' passwords in this terminal, for the owner to copy into Bitwarden.
#
# Usage: scripts/show-passwords.sh [--help]     (on node4)
#
# Reads the ansible-vault file with the key in ~/.homelab_vault_pass (ansible.cfg). It
# refuses to print anywhere but a terminal, so a pipe, a log or a captured command gets
# nothing. The screen is cleared when Enter is pressed.
set -Eeuo pipefail

if [ "${1:-}" = -h ] || [ "${1:-}" = --help ]; then
  sed -n '2,8s/^# \{0,1\}//p' "$0"
  exit 0
fi
[ $# -eq 0 ] || { echo "usage: $0 [--help]" >&2; exit 2; }
[ -t 1 ] || { echo "refusing: the output is not a terminal" >&2; exit 1; }

repo=$(cd "$(dirname "$0")/.." && pwd)
cd "$repo/ansible"

clear
printf 'Паролите на услугите. Запиши ги в Bitwarden и НЕ ги поствай в чата.\n'
printf 'Адресите: docs/connect.md\n\n'
"$HOME/homelab/.venv/bin/ansible-vault" view ../inventory/group_vars/homelab/db_secrets.yml |
  awk '
    /^vault_pg_password:/       { label = "PostgreSQL, потребител postgres:" }
    /^vault_redis_password:/    { label = "Redis и Sentinel, без потребител:" }
    /^vault_rabbitmq_password:/ { label = "RabbitMQ, потребител homelab:" }
    label {
      value = $0
      sub(/^[^:]*:[ ]*/, "", value)
      gsub(/^["\047]|["\047]$/, "", value)
      printf "  %-36s %s\n", label, value
      label = ""
    }'
# Seq's file exists once scripts/create-seq-secrets.sh has run. Its two machine keys
# (ansible, backup) are not for the owner; the other keys each belong to one log source.
seq_secrets=../inventory/group_vars/homelab/seq.yml
if [ -f "$seq_secrets" ]; then
  "$HOME/homelab/.venv/bin/ansible-vault" view "$seq_secrets" |
    awk '
      /^vault_seq_admin_password:/ { label = "Seq, потребител admin:" }
      /^[^ #]/                     { in_tokens = ($0 ~ /^vault_seq_api_tokens:/) }
      in_tokens && /^  [a-z]+:/ {
        name = $1
        sub(/:$/, "", name)
        if (name != "ansible" && name != "backup") label = "Seq, ключ за " name ":"
      }
      label {
        value = $0
        sub(/^[^:]*:[ ]*/, "", value)
        gsub(/^["\047]|["\047]$/, "", value)
        printf "  %-36s %s\n", label, value
        label = ""
      }'
  printf '\nSeq: http://10.44.0.4:8097, само през WireGuard (името seq.homelab.<домейна> чака edge.yml). Ключът за един източник е само за него.\n'
fi
printf '\nSFTP: без парола, с ключа на лаптопа ти.\n'
printf 'Vault: твоята парола от инициализацията (не е записана на node4).\n\n'
read -rp 'Натисни Enter, когато си готов: прозорецът се изчиства и затваря. ' _
clear
