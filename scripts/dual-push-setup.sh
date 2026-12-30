#!/usr/bin/env bash
# Set up "dual push" in ONE working copy: fetch from GitHub, push to GitHub first and Gitea second.
# PLANNED, not applied (Phase 1.5 of the Gitea migration). Dry run by default.
#
# Why the order matters: git pushes the push URLs in the order they are configured and an unreachable
# URL is fatal for the rest. Gitea is reachable only over WireGuard, so GitHub first means a failed
# GitHub push leaves Gitea untouched ("Gitea never holds a commit GitHub lacks"). scripts/test-dual-push.sh
# proves this with the installed git; it is git-version behaviour, not a documented guarantee.
#
# Never touches branches, refs or the network. Never writes ~/.ssh/config (it prints a snippet).
set -Eeuo pipefail

usage() {
  cat <<'USAGE'
Usage: dual-push-setup.sh --repo PATH --github URL --gitea URL [--remote NAME] [--apply | --check]
                          [--allow-http] [--help]

  --repo PATH    working copy (must be a git work tree)
  --github URL   GitHub URL: stays the fetch URL and the FIRST push URL
  --gitea URL    Gitea push URL, SSH form with an explicit port:
                 ssh://git@<host>:<port>/<org>/<repo>.git   (placeholders: example-org/example-repo)
  --remote NAME  remote to configure (default: origin; it must already exist)
  --apply        write the configuration (default is a dry run that changes nothing)
  --check        verify an existing setup only; one line per finding, exit 0 = all good, 1 = not
  --allow-http   accept an http(s) Gitea URL (not recommended: no SSH host-key pin)

Refuses: not a work tree, missing remote, credentials embedded in a URL, identical URLs, http(s) Gitea
URL without --allow-http, values starting with "-". Exit 2 = refused, 1 = check failed, 0 = ok.
USAGE
}

die() { printf 'error: %s\n' "$*" >&2; exit 2; }

repo="" github="" gitea="" remote="origin" mode="dry" allow_http=0
while [ $# -gt 0 ]; do
  case "$1" in
    --repo)       [ $# -ge 2 ] || die "--repo needs a value"; repo=$2; shift 2 ;;
    --github)     [ $# -ge 2 ] || die "--github needs a value"; github=$2; shift 2 ;;
    --gitea)      [ $# -ge 2 ] || die "--gitea needs a value"; gitea=$2; shift 2 ;;
    --remote)     [ $# -ge 2 ] || die "--remote needs a value"; remote=$2; shift 2 ;;
    --apply)      [ "$mode" = dry ] || die "--apply and --check are mutually exclusive"; mode=apply; shift ;;
    --check)      [ "$mode" = dry ] || die "--apply and --check are mutually exclusive"; mode=check; shift ;;
    --allow-http) allow_http=1; shift ;;
    -h|--help)    usage; exit 0 ;;
    *)            usage >&2; die "unknown argument: $1" ;;
  esac
done

[ -n "$repo" ]   || { usage >&2; die "--repo is required"; }
[ -n "$github" ] || { usage >&2; die "--github is required"; }
[ -n "$gitea" ]  || { usage >&2; die "--gitea is required"; }

# Values that start with "-" could be read as options by git.
for v in "$repo" "$github" "$gitea" "$remote"; do
  case "$v" in -*) die "values must not start with '-'" ;; esac
done
[[ "$remote" =~ ^[A-Za-z0-9._][A-Za-z0-9._-]*$ ]] || die "invalid remote name"

# Embedded credentials: any userinfo with a password, or any userinfo at all on http(s).
# A URL is never printed in an error, because it may contain the secret.
has_credentials() {
  local u=$1 auth ui
  case "$u" in
    *://*) auth=${u#*://}; auth=${auth%%/*} ;;
    *) return 1 ;;   # scp-like "git@host:path" has no password syntax
  esac
  case "$auth" in
    *@*)
      ui=${auth%@*}
      case "$u" in http://*|https://*) return 0 ;; esac
      case "$ui" in *:*) return 0 ;; esac ;;
  esac
  return 1
}

if has_credentials "$github"; then die "the GitHub URL contains credentials; use an SSH key"; fi
if has_credentials "$gitea"; then die "the Gitea URL contains credentials; use an SSH key"; fi
[ "$github" != "$gitea" ] || die "the GitHub and Gitea URLs are identical"

case "$gitea" in
  http://*|https://*)
    [ "$allow_http" -eq 1 ] || die "the Gitea URL is http(s); use ssh://git@<host>:<port>/<org>/<repo>.git or pass --allow-http" ;;
esac

ssh_re='^ssh://git@([^/:@]+):([0-9]{1,5})/[^/]+/[^/]+\.git$'
gitea_host="" gitea_port=""
if [[ "$gitea" =~ $ssh_re ]]; then
  gitea_host=${BASH_REMATCH[1]}; gitea_port=${BASH_REMATCH[2]}
  if [ $((10#$gitea_port)) -lt 1 ] || [ $((10#$gitea_port)) -gt 65535 ]; then
    die "port out of range in the Gitea URL: $gitea_port"
  fi
elif [ "$allow_http" -eq 0 ]; then
  die "the Gitea URL must look like ssh://git@<host>:<port>/<org>/<repo>.git (explicit port, user git)"
fi

[ -d "$repo" ] || die "not a directory: $repo"
[ "$(git -C "$repo" rev-parse --is-inside-work-tree 2>/dev/null || true)" = true ] || die "not a git work tree: $repo"
git -C "$repo" config --get-all "remote.$remote.url" >/dev/null 2>&1 || die "remote '$remote' does not exist in $repo"

g() { git -C "$repo" "$@"; }

read_list() { g config --get-all "$1" 2>/dev/null || true; }

show_current() {
  local line n=0
  echo "configuration of remote '$remote' in $repo:"
  while IFS= read -r line; do
    [ -n "$line" ] && echo "  url      = $line"
  done < <(read_list "remote.$remote.url")
  while IFS= read -r line; do
    if [ -n "$line" ]; then echo "  pushurl  = $line"; n=1; fi
  done < <(read_list "remote.$remote.pushurl")
  if [ "$n" -eq 0 ]; then echo "  pushurl  = (none: pushes go to url)"; fi
  return 0
}

print_ssh_guidance() {
  [ -n "$gitea_host" ] || return 0
  cat <<GUIDE

Recommended ~/.ssh/config entry (this script does NOT write it; add it yourself):

  Host $gitea_host
    HostName $gitea_host
    Port $gitea_port
    User git
    ConnectTimeout 5
    StrictHostKeyChecking yes
    IdentitiesOnly yes
    # IdentityFile ~/.ssh/<your-key-for-gitea>

ConnectTimeout 5 matters: with WireGuard down, a push would otherwise wait for a TCP timeout.
Pin the host key WITHOUT accept-new:
  1. On the Gitea node read the fingerprint yourself:  ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
  2. From your side:  ssh-keyscan -p $gitea_port -t ed25519 $gitea_host > gitea-hostkey
     ssh-keygen -lf gitea-hostkey      (the two fingerprints must be identical)
  3. Only then add the line to ~/.ssh/known_hosts.
(If Gitea's own built-in SSH server answers on that port, its host key is a different one: compare that.)
GUIDE
}

do_check() {
  local rc=0 fetch line u cred=0
  local pushes=()
  while IFS= read -r line; do
    if [ -n "$line" ]; then pushes+=("$line"); fi
  done < <(read_list "remote.$remote.pushurl")
  fetch=$(read_list "remote.$remote.url" | head -n1)

  if [ "$fetch" = "$github" ]; then echo "OK   fetch url is the GitHub URL"
  else echo "FAIL fetch url is not the GitHub URL"; rc=1; fi

  for u in "$fetch" ${pushes[@]+"${pushes[@]}"}; do
    if has_credentials "$u"; then cred=1; fi
  done
  if [ "$cred" -eq 0 ]; then echo "OK   no credentials embedded in any URL"
  else echo "FAIL a URL embeds credentials"; rc=1; fi

  if [ "${#pushes[@]}" -eq 0 ]; then
    echo "FAIL no pushurl set: pushes go to the fetch URL only"; rc=1
  elif [ "${#pushes[@]}" -eq 1 ]; then
    echo "FAIL only one pushurl is set (the second URL is missing)"; rc=1
  elif [ "${#pushes[@]}" -gt 2 ]; then
    echo "FAIL ${#pushes[@]} pushurls are set, expected exactly 2"; rc=1
  elif [ "${pushes[0]}" = "$github" ] && [ "${pushes[1]}" = "$gitea" ]; then
    echo "OK   pushurl order: GitHub first, Gitea second"
  elif [ "${pushes[0]}" = "$gitea" ] && [ "${pushes[1]}" = "$github" ]; then
    echo "FAIL wrong order: Gitea is listed before GitHub"; rc=1
  else
    echo "FAIL the pushurls are not exactly the given GitHub URL, then the given Gitea URL"; rc=1
  fi

  if [ -n "$gitea_host" ]; then
    echo "OK   Gitea URL is SSH form, user git, host $gitea_host, port $gitea_port"
  else
    echo "WARN Gitea URL is not the SSH form (allowed only with --allow-http)"
  fi
  return "$rc"
}

q() { printf '%q' "$1"; }

case "$mode" in
  check)
    do_check
    ;;
  dry)
    echo "DRY RUN: nothing is changed. Re-run with --apply to write the configuration."
    show_current
    echo
    echo "plan: fetch stays GitHub; push goes to GitHub first, then Gitea; the result is read back and the order asserted."
    echo "commands that --apply would run:"
    echo "  git -C $(q "$repo") config remote.$remote.url $(q "$github")"
    echo "  git -C $(q "$repo") config --unset-all remote.$remote.pushurl   # exit 5 = was not set, fine"
    echo "  git -C $(q "$repo") config --add remote.$remote.pushurl $(q "$github")   # first: GitHub"
    echo "  git -C $(q "$repo") config --add remote.$remote.pushurl $(q "$gitea")   # second: Gitea"
    print_ssh_guidance
    ;;
  apply)
    show_current
    echo
    g config "remote.$remote.url" "$github"
    rc=0; g config --unset-all "remote.$remote.pushurl" || rc=$?
    if [ "$rc" -ne 0 ] && [ "$rc" -ne 5 ]; then die "could not clear remote.$remote.pushurl (git exit $rc)"; fi
    g config --add "remote.$remote.pushurl" "$github"
    g config --add "remote.$remote.pushurl" "$gitea"
    echo "written; reading back:"
    show_current
    if do_check; then
      echo "applied. Test with a throwaway branch: docs/runbooks/dual-push.md"
      print_ssh_guidance
    else
      echo "error: the configuration read back is not what was written" >&2
      exit 1
    fi
    ;;
esac
