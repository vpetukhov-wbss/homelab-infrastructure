#!/usr/bin/env bash
# Release Content Studio: put a commit signed with the release key on top of the private
# repository's main, so that node4's deployer (homelab-deploy@studio) may deploy it.
#
# Usage:  scripts/studio-release.sh setup            once: the write key and its ssh alias
#         scripts/studio-release.sh release [--yes]  sign and push the tip of main
#         (on node4, as the owner, in the owner's own terminal)
#
# Why: the deployer takes only a commit signed by the release key, and a merge made in
# GitHub's page is signed by GitHub (docs/runbooks/deploy-after-merge.md). The release
# commit has the tree of main's tip and main's tip as its parent: it changes no file, it
# only carries the signature. CI then runs again on it and the deployer waits for that.
#
# setup    makes ~/.ssh/github-studio-release (ed25519, no passphrase, like the other keys of
#          this account), adds the host alias github-studio-release to ~/.ssh/config, and
#          prints the PUBLIC half. The owner adds it in the browser, at the repository's
#          Settings > Deploy keys, with "Allow write access". The private half is never shown.
# release  fetches main, refuses anything that is not a descendant of the commit running,
#          shows what would go live, asks, signs, checks the signature against the deployer's
#          own allowed_signers file, and pushes without force. A push that main has moved
#          past is refused: run it again.
#
# The repository comes from the deployer's own settings (/etc/homelab-deploy/studio.conf), so
# its name is in no file of this repository. STUDIO_RELEASE_* variables are for tests only.
set -Eeuo pipefail
trap 'echo "studio-release: прекъсна на ред $LINENO" >&2' ERR

fail() { printf '\nГРЕШКА: %s\n' "$*" >&2; exit 1; }

CONF=${STUDIO_RELEASE_CONF:-/etc/homelab-deploy/studio.conf}
STATE=${STUDIO_RELEASE_STATE:-/var/lib/homelab-deploy/studio}
SIGNERS=${STUDIO_RELEASE_SIGNERS:-/etc/homelab-deploy/allowed_signers}
SIGN_KEY=${STUDIO_RELEASE_SIGN_KEY:-$HOME/.ssh/homelab-release.pub}
PUSH_KEY=${STUDIO_RELEASE_PUSH_KEY:-$HOME/.ssh/github-studio-release}
ALIAS=${STUDIO_RELEASE_ALIAS:-github-studio-release}
GITDIR=${STUDIO_RELEASE_GITDIR:-$HOME/.cache/studio-release.git}
SSH_CONFIG=${STUDIO_RELEASE_SSH_CONFIG:-$HOME/.ssh/config}
ROOT=$(cd "$(dirname "$0")/.." && pwd)

if [ "${1:-}" = -h ] || [ "${1:-}" = --help ] || [ $# -eq 0 ]; then
  sed -n '2,22s/^# \{0,1\}//p' "$0"
  exit 0
fi
cmd=$1
shift

# conf_value KEY: the value of KEY= in the deployer's settings, read, never sourced.
conf_value() { sed -n "s/^$1=//p" "$CONF" | head -n 1 | tr -d "'\""; }

repository() {
  [ -r "$CONF" ] || fail "не мога да чета $CONF: това се пуска на node4"
  local repo
  repo=$(conf_value GITHUB_REPO)
  [[ $repo =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || fail "$CONF няма годно GITHUB_REPO"
  echo "$repo"
}

setup() {
  [ $# -eq 0 ] || fail "setup не взема аргументи"
  local repo keydir
  repo=$(repository)
  keydir=$(dirname "$PUSH_KEY")
  [ -d "$keydir" ] || { mkdir -p "$keydir"; chmod 0700 "$keydir"; }
  if [ -e "$PUSH_KEY" ]; then
    echo "Ключът $PUSH_KEY вече има; не го пипам."
  else
    ssh-keygen -q -t ed25519 -N '' -C "homelab studio release (write)" -f "$PUSH_KEY"
    echo "Направих $PUSH_KEY (частната половина не се показва)."
  fi
  if grep -qs "^Host $ALIAS\$" "$SSH_CONFIG"; then
    echo "Псевдонимът $ALIAS вече е в $SSH_CONFIG."
  else
    [ ! -s "$SSH_CONFIG" ] || [ -z "$(tail -c1 "$SSH_CONFIG")" ] || echo >> "$SSH_CONFIG"
    cat >> "$SSH_CONFIG" <<EOF

Host $ALIAS
  HostName github.com
  User git
  IdentityFile $PUSH_KEY
  IdentitiesOnly yes
  StrictHostKeyChecking yes
EOF
    chmod 0600 "$SSH_CONFIG"
    echo "Добавих $ALIAS в $SSH_CONFIG."
  fi
  cat <<EOF

Остава една стъпка, В БРАУЗЪРА (не в терминала):
  1. Отвори https://github.com/$repo/settings/keys/new
  2. Title: homelab studio release
  3. Key: целия ред по-долу
  4. Сложи отметка "Allow write access", после "Add key"

$(cat "$PUSH_KEY.pub")

После: scripts/studio-release.sh release
EOF
}

release() {
  local yes=0
  case "${1:-}" in
    --yes) yes=1; shift ;;
  esac
  [ $# -eq 0 ] || fail "usage: $0 release [--yes]"
  local repo branch remote deployed tip c n
  repo=$(repository)
  branch=$(conf_value BRANCH)
  [[ $branch =~ ^[A-Za-z0-9._/-]+$ ]] || fail "$CONF няма годен BRANCH"
  remote=${STUDIO_RELEASE_REMOTE:-git@$ALIAS:$repo.git}
  [ -r "${SIGN_KEY%.pub}" ] || fail "няма ключ за подпис ${SIGN_KEY%.pub}: това се пуска от собственика на node4"
  [ -r "$SIGNERS" ] || fail "не мога да чета $SIGNERS"
  if [ -z "${STUDIO_RELEASE_REMOTE:-}" ]; then
    [ -r "$PUSH_KEY" ] || fail "няма $PUSH_KEY: първо scripts/studio-release.sh setup"
    grep -qs "^Host $ALIAS\$" "$SSH_CONFIG" || fail "няма псевдоним $ALIAS в $SSH_CONFIG: първо scripts/studio-release.sh setup"
  fi
  deployed=$(cat "$STATE/deployed" 2>/dev/null || true)
  [[ $deployed =~ ^[0-9a-f]{40}$ ]] || fail "не знам кой комит работи ($STATE/deployed)"

  local name email
  name=$(git -C "$ROOT" config user.name || true)
  email=$(git -C "$ROOT" config user.email || true)
  [ -n "$name" ] && [ -n "$email" ] || fail "няма user.name/user.email в git на $ROOT"

  [ -d "$GITDIR" ] || git init -q --bare "$GITDIR"
  git -C "$GITDIR" remote remove origin 2>/dev/null || true
  git -C "$GITDIR" remote add origin "$remote"
  git -C "$GITDIR" fetch -q --no-tags origin "+refs/heads/$branch:refs/remotes/origin/$branch" ||
    fail "не мога да изтегля $branch. Ключът добавен ли е в GitHub (Deploy keys)? Достъпът е през псевдонима $ALIAS"
  tip=$(git -C "$GITDIR" rev-parse "refs/remotes/origin/$branch")

  if [ "$tip" = "$deployed" ]; then
    echo "Няма какво да се пуска: върхът на $branch ($tip) е това, което работи."
    return 0
  fi
  git -C "$GITDIR" cat-file -e "$deployed^{commit}" 2>/dev/null ||
    fail "комитът, който работи ($deployed), го няма в историята на $branch: деплойърът ще откаже"
  git -C "$GITDIR" merge-base --is-ancestor "$deployed" "$tip" ||
    fail "върхът на $branch не произлиза от комита, който работи: деплойърът ще откаже"

  n=$(git -C "$GITDIR" rev-list --count "$deployed..$tip")
  echo "Ще тръгнат $n комита (от ${deployed:0:7} до ${tip:0:7}):"
  git -C "$GITDIR" log --format='  %h %an  %s' "$deployed..$tip" | head -n 30
  [ "$n" -le 30 ] || echo "  ... и още $((n - 30))"
  git -C "$GITDIR" diff --stat "$deployed..$tip" | tail -n 3

  if git -C "$GITDIR" -c gpg.format=ssh -c "gpg.ssh.allowedSignersFile=$SIGNERS" verify-commit "$tip" >/dev/null 2>&1; then
    echo "Върхът вече е подписан с ключа за пускане: деплойърът чака само CI."
    return 0
  fi
  if [ "$yes" -ne 1 ]; then
    [ -t 0 ] || fail "пусни го в терминал или с --yes"
    read -r -p "Да подпиша и пусна ли ги? [y/N] " answer
    [ "$answer" = y ] || [ "$answer" = Y ] || { echo "Отказано, нищо не е пуснато."; return 0; }
  fi

  c=$(GIT_AUTHOR_NAME=$name GIT_AUTHOR_EMAIL=$email GIT_COMMITTER_NAME=$name GIT_COMMITTER_EMAIL=$email \
    git -C "$GITDIR" -c gpg.format=ssh -c "user.signingkey=$SIGN_KEY" commit-tree -S -p "$tip" \
      -m "release: $branch at ${tip:0:7}" "$tip^{tree}")
  [ "$(git -C "$GITDIR" rev-parse "$c^{tree}")" = "$(git -C "$GITDIR" rev-parse "$tip^{tree}")" ] ||
    fail "подписаният комит няма дървото на върха: не пускам"
  git -C "$GITDIR" -c gpg.format=ssh -c "gpg.ssh.allowedSignersFile=$SIGNERS" verify-commit "$c" 2>&1 |
    grep -q '^Good "git" signature' || fail "подписът не минава срещу $SIGNERS: не пускам"
  git -C "$GITDIR" push -q origin "$c:refs/heads/$branch" ||
    fail "пускането беше отказано (върхът на $branch може да се е преместил): пусни пак"

  cat <<EOF

Пуснат: ${c:0:7} върху ${tip:0:7}. GitHub пуска CI за него; деплойърът го взима, когато е зелен
(поглежда на 5 минути, после ~6 минути строи образа на node4).
  systemctl list-timers 'homelab-deploy@studio*'
  journalctl -u homelab-deploy@studio -n 20 --no-pager
  cat $STATE/status
EOF
}

case $cmd in
  setup) setup "$@" ;;
  release) release "$@" ;;
  *) fail "непозната команда: $cmd (setup или release)" ;;
esac
