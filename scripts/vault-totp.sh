#!/usr/bin/env bash
# Add a second factor (TOTP, for example Microsoft Authenticator) to the owner's Vault login
# `vpetukhov`. It:
# - logs in with the password, which the owner pastes at a hidden prompt;
# - makes a TOTP secret for that login and shows it once, as a QR code;
# - enforces it for password logins only (the backup's AppRole is not affected), then asks
#   for a code from the phone. Without a code that works, the enforcement is removed again,
#   so a failed setup cannot lock the owner out.
# A lost phone: a root token made with the unseal key removes the enforcement
# (docs/runbooks/vault-init.md, "Second factor"). What the owner reads is in Bulgarian, and
# nothing typed is echoed. Run it on node4 in a terminal of its own, never in Claude Code's.
#   bash scripts/vault-totp.sh
set -Eeuo pipefail
case ${1:-} in -h | --help) sed -n '2,13p' "$0"; exit 0 ;; esac

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=SCRIPTDIR/vault/common.sh
. "$here/vault/common.sh"
command -v jq >/dev/null || fail "jq is not installed"
command -v qrencode >/dev/null || fail "qrencode is not installed (ansible-playbook playbooks/controller.yml)"
method_name=owner-totp
enforcement=identity/mfa/login-enforcement/owner-totp

# Secrets travel on standard input only. The first line in the container is the token.
as_owner() { # as_owner <vault arguments>
  printf '%s\n' "$token" |
    node1 "docker exec -i $env_args $container sh -c 'read -r VAULT_TOKEN; export VAULT_TOKEN; exec vault $*'"
}
login() { printf '%s' "$password" |
  node1 "docker exec -i $env_args $container vault write -format=json auth/userpass/login/vpetukhov password=-"; }
ask() { # ask <variable> <text>
  printf '\n%s\n' "$2"
  IFS= read -rs "$1" || fail "no input"
}
wipe_screen() {
  clear
  printf '\033[3J'
  if [ -n "${TMUX_PANE:-}" ]; then tmux clear-history -t "$TMUX_PANE"; fi
}

rc=0
node1 "docker exec $env_args $container vault status" </dev/null >/dev/null 2>&1 || rc=$?
case $rc in
  0) ;;
  2) fail "Vault е запечатан. Първо: sh scripts/vault-unseal.sh" ;;
  *) fail "Vault on node1 does not answer (vault status exited $rc)." ;;
esac

ask password "Постави ПАРОЛАТА за vpetukhov (от Bitwarden) и натисни Enter. Няма да се вижда нищо."
password=${password//$'\e[200~'/}
password=${password//$'\e[201~'/}
password=${password//[[:space:][:cntrl:]]/}
answer=$(login) || fail "Vault не прие паролата. Копирай ПАРОЛАТА (не ключа) от най-новия запис."
[ "$(printf '%s' "$answer" | jq -r '.auth.mfa_requirement // empty')" = "" ] ||
  fail "TOTP вече е включен за този вход. Нищо не е променено."
token=$(printf '%s' "$answer" | jq -r .auth.client_token)
entity=$(printf '%s' "$answer" | jq -r .auth.entity_id)
unset answer
[ -n "$token" ] && [ "$token" != null ] && [ -n "$entity" ] && [ "$entity" != null ] || fail "the login gave no token"

verified=false
created=false
cleanup() {
  if [ "$created" = true ] && [ "$verified" = false ]; then
    as_owner "delete $enforcement" >/dev/null 2>&1 &&
      printf '\nTOTP НЕ е включен; входът е както преди, само с парола.\n' ||
      printf '\nERROR: the enforcement was not removed. Tell Claude.\n' >&2
  fi
  as_owner "token revoke -self" >/dev/null 2>&1 || true
}
trap cleanup EXIT
trap 'exit 130' INT TERM

accessor=$(as_owner "auth list -format=json" | jq -r '."userpass/".accessor')
[ -n "$accessor" ] && [ "$accessor" != null ] || fail "cannot read the userpass accessor"

# One method, reused if an earlier run made it.
method=""
for id in $(as_owner "list -format=json identity/mfa/method/totp" 2>/dev/null | jq -r '.[]?' || true); do
  name=$(as_owner "read -format=json identity/mfa/method/totp/$id" | jq -r '.data.name // .data.method_name // empty')
  if [ "$name" = "$method_name" ]; then method=$id; fi
done
if [ -z "$method" ]; then
  method=$(as_owner "write -format=json identity/mfa/method/totp method_name=$method_name issuer=HomeLab-Vault period=30 digits=6 algorithm=SHA1 key_size=20" |
    jq -r .data.method_id)
fi
[ -n "$method" ] && [ "$method" != null ] || fail "cannot create the TOTP method"

# A new secret each time: an older one that was never confirmed is destroyed.
as_owner "write identity/mfa/method/totp/admin-destroy method_id=$method entity_id=$entity" >/dev/null 2>&1 || true
url=$(as_owner "write -format=json identity/mfa/method/totp/admin-generate method_id=$method entity_id=$entity" |
  jq -r .data.url)
secret=$(printf '%s' "$url" | sed -n 's/.*[?&]secret=\([A-Z2-7]*\).*/\1/p')
[ -n "$secret" ] || fail "Vault gave no TOTP secret"

wipe_screen
cat <<EOT
СТЪПКА 1 от 2: добави го в Microsoft Authenticator.
В телефона: отвори Authenticator, натисни +, избери "Друг акаунт" (Other account)
и сканирай този код:
EOT
printf '%s' "$url" | qrencode -t ANSIUTF8 -m 2
cat <<EOT
Ако не се сканира: "Въвеждане на кода ръчно", име HomeLab Vault, таен ключ:
     $secret
Не снимай екрана и не копирай нищо оттук в чата с Claude.
EOT
ask _ "Когато акаунтът се появи в телефона, натисни Enter."
unset url secret
wipe_screen

as_owner "write $enforcement mfa_method_ids=$method auth_method_accessors=$accessor" >/dev/null ||
  fail "cannot turn the enforcement on"
created=true

echo "СТЪПКА 2 от 2: проверка с код от телефона."
for attempt in 1 2 3 4 5; do
  ask code "Напиши 6-те цифри, които Authenticator показва сега за HomeLab-Vault, и натисни Enter."
  code=${code//[^0-9]/}
  request=$(login 2>/dev/null | jq -r '.auth.mfa_requirement.mfa_request_id // empty')
  [ -n "$request" ] || fail "Vault did not ask for a code"
  result=$(jq -cn --arg r "$request" --arg m "$method" --arg c "$code" '{mfa_request_id: $r, mfa_payload: {($m): [$c]}}' |
    node1 "docker exec -i $env_args $container vault write -format=json sys/mfa/validate -" 2>&1) || true
  second=$(printf '%s' "$result" | jq -r '.auth.client_token // empty' 2>/dev/null) || second=""
  if [ -n "$second" ]; then
    printf '%s\n' "$second" |
      node1 "docker exec -i $env_args $container sh -c 'read -r VAULT_TOKEN; export VAULT_TOKEN; exec vault token revoke -self'" >/dev/null || true
    unset second result
    verified=true
    break
  fi
  # Vault's own reason: a wrong code, a code already used, or too many tries in one period.
  if printf '%s' "$result" | grep -q 'maximum TOTP validation attempts'; then
    echo "    Твърде много опити наведнъж. Изчакай 1 минута и напиши новите цифри."
  else
    echo "    Кодът не беше приет (опит $attempt от 5). Изчакай новите цифри в телефона."
  fi
done
[ "$verified" = true ] || fail "няма приет код"
unset password

printf '\nГОТОВО. Отсега входът във Vault иска парола и код от телефона.\n'
