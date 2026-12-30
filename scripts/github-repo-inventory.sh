#!/usr/bin/env bash
# Read-only inventory of GitHub repositories before they are migrated to Gitea (plan Phase 1.1,
# docs/runbooks/gitea-migration.md). Planned, not yet run against GitHub.
#
# The token is typed on a hidden prompt (or piped with --token-stdin), kept in a shell
# variable only, and handed to curl as a config on stdin: it never appears in argv, an
# environment variable or a file. The result is written 0600 to a git-ignored path.
set -Eeuo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
default_api=https://api.github.com
api_base=${GITHUB_API_URL:-$default_api}
api_base=${api_base%/}
out="$root/inventory/github-inventory.json"
list_file=""
token_stdin=false
allow_host=false
max_pages=20
repos=()

usage() {
  cat <<'EOF'
Usage: scripts/github-repo-inventory.sh [--list FILE] [--out FILE] [--token-stdin]
                                        [--allow-host] [--max-pages N] [owner/name ...]

Reads, for every repository: visibility, size (KiB), default branch, branch/tag/release
counts, LFS use (filter=lfs in the root .gitattributes), submodules (.gitmodules), workflow
file names, NAMES of Actions secrets and variables, webhook host names, deploy key titles,
rulesets, branch protection of the default branch, open pull request and issue counts, and
whether the wiki is enabled. It prints a table and the backup budget figure R (sum of the
sizes; above 2 GB the backup design changes, plan 1.7). Nothing is written to GitHub.

Input: owner/name arguments and/or --list FILE (one owner/name per line, # comments).
Output: JSON, mode 0600, default inventory/github-inventory.json. The path must be
git-ignored (checked with git check-ignore); the file lists private repositories and the
names of secrets, so it never belongs in the public repository.

Token: asked on a hidden prompt from the terminal. Without a terminal the script refuses,
unless --token-stdin (first line of stdin) is given. It is never an argument or an
environment variable. Create a fine-grained token in GitHub (Settings, Developer settings),
resource owner = the account, only the repositories listed, expiry 1 day, with these
Repository permissions, all Read-only:
  Metadata, Contents, Actions, Secrets, Webhooks, Administration
(Metadata is mandatory. Administration is needed for deploy keys, rulesets and branch
protection; Secrets for the secret names; Webhooks for webhooks; Actions for variables.)
A section the token may not read is reported as "no permission" and the run continues.
Revoke the token in GitHub when the run is done.

Options:
  --max-pages N   pages of 100 per list (default 20); a longer list is marked truncated
  --allow-host    accept a GITHUB_API_URL that is not loopback (testing or GitHub
                  Enterprise; the token is sent to that host). Without it only the real
                  https://api.github.com and loopback hosts are accepted.
Environment: GITHUB_API_URL (default https://api.github.com) for the offline test.
EOF
}

die() { printf 'error: %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case $1 in
    -h | --help) usage; exit 0 ;;
    --list) [ $# -ge 2 ] || die "--list needs a file"; list_file=$2; shift 2 ;;
    --out) [ $# -ge 2 ] || die "--out needs a path"; out=$2; shift 2 ;;
    --max-pages) [ $# -ge 2 ] || die "--max-pages needs a number"; max_pages=$2; shift 2 ;;
    --token-stdin) token_stdin=true; shift ;;
    --allow-host) allow_host=true; shift ;;
    --) shift; repos+=("$@"); break ;;
    -*) die "unknown option $1 (see --help)" ;;
    *) repos+=("$1"); shift ;;
  esac
done

for tool in curl jq git; do command -v "$tool" >/dev/null || die "$tool is required"; done
[[ $max_pages =~ ^[1-9][0-9]{0,2}$ ]] || die "--max-pages must be 1 to 999"

if [ -n "$list_file" ]; then
  [ -r "$list_file" ] || die "cannot read $list_file"
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%%#*}
    line=${line//[[:space:]]/}
    [ -z "$line" ] || repos+=("$line")
  done <"$list_file"
fi
[ "${#repos[@]}" -gt 0 ] || die "no repositories: give owner/name arguments or --list FILE"
declare -A seen=()
unique=()
for r in "${repos[@]}"; do
  [[ $r =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "not an owner/name: '$r'"
  [ -n "${seen[$r]:-}" ] || { seen[$r]=1; unique+=("$r"); }
done
repos=("${unique[@]}")

# Where the token goes: the real API over https, or a loopback host (the offline test).
# Anything else needs --allow-host, because the token is sent there.
if [ "$api_base" != "$default_api" ]; then
  [[ $api_base =~ ^(https?)://([^/:@]+|\[::1\])(:[0-9]+)?(/.*)?$ ]] || die "GITHUB_API_URL is not a plain http(s) URL"
  scheme=${BASH_REMATCH[1]}
  host=${BASH_REMATCH[2]}
  case $host in
    127.0.0.1 | localhost | '[::1]') ;;
    *)
      $allow_host || die "GITHUB_API_URL host '$host' is not loopback: refusing to send a token there without --allow-host"
      [ "$scheme" = https ] || die "a non-loopback API host must use https"
      printf 'warning: the token will be sent to %s\n' "$host" >&2
      ;;
  esac
fi

# --- the token: prompt or stdin, never argv or environment ----------------------------------
token=""
if $token_stdin; then
  IFS= read -r token || true
else
  [ -t 0 ] && [ -r /dev/tty ] || die "no terminal for the hidden prompt (use --token-stdin to pipe the token)"
  IFS= read -rs -p "GitHub token (input hidden): " token </dev/tty
  printf '\n' >&2
fi
[[ $token =~ ^[A-Za-z0-9_-]{10,255}$ ]] || die "the token is empty or has an unexpected shape"

# --- the output path must be git-ignored ----------------------------------------------------
out_dir=$(dirname "$out")
mkdir -p "$out_dir"
out_abs="$(cd "$out_dir" && pwd)/$(basename "$out")"
case $out_abs in
  "$root"/*)
    git -C "$root" check-ignore -q -- "$out_abs" \
      || die "$out_abs is not git-ignored: add 'inventory/github-inventory*.json' to .gitignore first (the file names private repositories and secrets)"
    ;;
  *) printf 'note: %s is outside the repository, so it cannot be committed\n' "$out_abs" >&2 ;;
esac

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
umask 077

# --- one API call ---------------------------------------------------------------------------
# The token reaches curl as a config on stdin (printf is a shell builtin, so it is not an
# argument of any process). Redirects are not followed: a redirect must not carry the token
# to another host.
HTTP_CODE=000
api() {
  local url=$1 accept=${2:-application/vnd.github+json} proto='=https'
  [ "$scheme_loopback" = true ] && proto='=http,https'
  HTTP_CODE=$(printf 'header = "Authorization: Bearer %s"\n' "$token" \
    | curl --silent --show-error --config - --max-time 60 --proto "$proto" \
      --output "$tmp/body" --write-out '%{http_code}' \
      -H "Accept: $accept" -H 'X-GitHub-Api-Version: 2022-11-28' "$url" 2>"$tmp/curl.err") || HTTP_CODE=000
}
scheme_loopback=false
[[ $api_base =~ ^http://(127\.0\.0\.1|localhost|\[::1\]) ]] && scheme_loopback=true

# Reads a list endpoint page by page. $2 is a jq expression that prints one element per line.
# Sets SEC (ok, "no permission", "not found", "error (HTTP n)", "ok, truncated") and leaves the
# elements, one JSON value per line, in $tmp/acc.
SEC=ok
fetch_list() {
  local path=$1 expr=$2 page=1 sep='?' before after
  case $path in *\?*) sep='&' ;; esac
  : >"$tmp/acc"
  SEC=ok
  while :; do
    api "$api_base$path${sep}per_page=100&page=$page"
    case $HTTP_CODE in
      200) ;;
      401 | 403) SEC="no permission"; : >"$tmp/acc"; return 0 ;;
      404) SEC="not found"; : >"$tmp/acc"; return 0 ;;
      *) SEC="error (HTTP $HTTP_CODE)"; : >"$tmp/acc"; return 0 ;;
    esac
    before=$(wc -l <"$tmp/acc")
    jq -c "$expr" "$tmp/body" >>"$tmp/acc" 2>/dev/null || { SEC="error (bad JSON)"; : >"$tmp/acc"; return 0; }
    after=$(wc -l <"$tmp/acc")
    [ $((after - before)) -ge 100 ] || return 0
    if [ "$page" -ge "$max_pages" ]; then SEC="ok, truncated"; return 0; fi
    page=$((page + 1))
  done
}

# Reads one file on the default branch (raw). Sets SEC and leaves the text in $tmp/body.
fetch_file() {
  api "$api_base/repos/$1/contents/$2?ref=$3" 'application/vnd.github.raw+json'
  case $HTTP_CODE in
    200) SEC=ok ;;
    401 | 403) SEC="no permission" ;;
    404) SEC="absent" ;;
    *) SEC="error (HTTP $HTTP_CODE)" ;;
  esac
}

repo_json="$tmp/repo.json"
put() { jq --arg k "$1" --argjson v "$2" '.[$k] = $v' "$repo_json" >"$repo_json.new" && mv "$repo_json.new" "$repo_json"; }
note() { jq --arg k "$1" --arg v "$2" '.access[$k] = $v' "$repo_json" >"$repo_json.new" && mv "$repo_json.new" "$repo_json"; }
# Stores the lines of $tmp/acc as a JSON array under key $1, or null when the section was not read.
put_list() {
  if [ "$SEC" = ok ] || [ "$SEC" = "ok, truncated" ]; then
    put "$1" "$(jq -s '.' "$tmp/acc")"
  else
    put "$1" null
  fi
  [ "$SEC" = ok ] || note "$1" "$SEC"
}
put_count() {
  if [ "$SEC" = ok ] || [ "$SEC" = "ok, truncated" ]; then
    put "$1" "$(wc -l <"$tmp/acc" | tr -d ' ')"
  else
    put "$1" null
  fi
  [ "$SEC" = ok ] || note "$1" "$SEC"
}

inventory_one() {
  local full=$1 branch
  printf '  reading %s\n' "$full" >&2
  api "$api_base/repos/$full"
  case $HTTP_CODE in
    200) ;;
    404) jq -n --arg n "$full" '{full_name:$n, error:"not found, or the token cannot see this repository"}' >"$repo_json"; return 0 ;;
    401 | 403) jq -n --arg n "$full" '{full_name:$n, error:"no permission to read the repository (check the token)"}' >"$repo_json"; return 0 ;;
    *) jq -n --arg n "$full" --arg c "$HTTP_CODE" '{full_name:$n, error:("HTTP " + $c)}' >"$repo_json"; return 0 ;;
  esac
  jq '{full_name, visibility: (.visibility // (if .private then "private" else "public" end)), private,
       size_kib: .size, default_branch, archived, fork, wiki_enabled: .has_wiki,
       open_issues_and_prs: .open_issues_count, access: {}}' "$tmp/body" >"$repo_json"
  branch=$(jq -r '.default_branch // ""' "$repo_json")

  fetch_list "/repos/$full/branches" '.[].name'; put_count branches
  fetch_list "/repos/$full/tags" '.[].name'; put_count tags
  fetch_list "/repos/$full/releases" '.[].id'; put_count releases
  fetch_list "/repos/$full/pulls?state=open" '.[].number'; put_count open_prs
  if [ "$(jq -r '.open_prs' "$repo_json")" != null ]; then
    put open_issues "$(jq '[.open_issues_and_prs - .open_prs, 0] | max' "$repo_json")"
  else
    put open_issues null
  fi

  if [ -n "$branch" ]; then
    fetch_file "$full" .gitattributes "$branch"
    case $SEC in
      ok) if grep -q 'filter=lfs' "$tmp/body"; then put lfs true; else put lfs false; fi ;;
      absent) put lfs false ;;
      *) put lfs null; note lfs "$SEC" ;;
    esac
    fetch_file "$full" .gitmodules "$branch"
    case $SEC in
      ok) put submodules true ;;
      absent) put submodules false ;;
      *) put submodules null; note submodules "$SEC" ;;
    esac
    fetch_list "/repos/$full/contents/.github/workflows?ref=$branch" '.[] | select(.type == "file") | .name'
    [ "$SEC" != "not found" ] || { SEC=ok; : >"$tmp/acc"; }
    put_list workflows
  else
    put lfs null; put submodules null; put workflows null
    note lfs "empty repository"
  fi

  fetch_list "/repos/$full/actions/secrets" '.secrets[]? | .name'; put_list actions_secret_names
  fetch_list "/repos/$full/actions/variables" '.variables[]? | .name'; put_list actions_variable_names
  fetch_list "/repos/$full/hooks" '.[] | {host: ((.config.url // "") | sub("^[a-z]+://"; "") | split("/")[0] | split("@")[-1]), active: .active}'; put_list webhooks
  fetch_list "/repos/$full/keys" '.[] | {title: .title, read_only: .read_only}'; put_list deploy_keys
  fetch_list "/repos/$full/rulesets" '.[] | {name: .name, target: .target, enforcement: .enforcement}'; put_list rulesets

  if [ -n "$branch" ]; then
    api "$api_base/repos/$full/branches/$branch/protection"
    case $HTTP_CODE in
      200) put branch_protection "$(jq '{protected: true,
              required_reviews: (.required_pull_request_reviews.required_approving_review_count // 0),
              required_status_checks: ((.required_status_checks.contexts // []) | length),
              enforce_admins: (.enforce_admins.enabled // false),
              allow_force_pushes: (.allow_force_pushes.enabled // false),
              required_signatures: (.required_signatures.enabled // false)}' "$tmp/body")" ;;
      404) put branch_protection '{"protected": false}' ;;
      401 | 403) put branch_protection null; note branch_protection "no permission" ;;
      *) put branch_protection null; note branch_protection "error (HTTP $HTTP_CODE)" ;;
    esac
  else
    put branch_protection null
  fi
}

printf 'Inventory of %d repositories from %s\n' "${#repos[@]}" "$api_base" >&2
: >"$tmp/all.ndjson"
for r in "${repos[@]}"; do
  inventory_one "$r"
  jq -c '.' "$repo_json" >>"$tmp/all.ndjson"
done

total=$(jq -s '[.[].size_kib // 0] | add' "$tmp/all.ndjson")
limit_kib=$((2 * 1024 * 1024))
jq -s --arg gen "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg api "$api_base" --argjson total "$total" --argjson limit "$limit_kib" '
  {generated_at: $gen, github_api: $api,
   budget: {sum_size_kib: $total, sum_size_gib: (($total / 1048576 * 100 | round) / 100), threshold_gib: 2,
            over_threshold: ($total > $limit),
            note: "GitHub size excludes LFS objects and release assets; they add to the Gitea dump"},
   repositories: .}' "$tmp/all.ndjson" >"$tmp/result.json"

# The file is created 0600 (umask above), then moved into place.
chmod 600 "$tmp/result.json"
mv "$tmp/result.json" "$out_abs"
[ "$(stat -c %a "$out_abs")" = 600 ] || die "$out_abs is not mode 0600"

# --- table ----------------------------------------------------------------------------------
printf '\n%-28s %-8s %9s %5s %5s %5s %-4s %-4s %4s %5s %5s %5s %5s\n' repository visib 'size KiB' brch tags rels lfs subm wf secr hooks keys rules
jq -r '.repositories[] |
  if .error then [.full_name, "ERROR", .error] else
  [.full_name, .visibility, .size_kib, .branches, .tags, .releases,
   (.lfs | if . == null then "?" elif . then "yes" else "no" end),
   (.submodules | if . == null then "?" elif . then "yes" else "no" end),
   (.workflows | if . == null then "?" else length end),
   (.actions_secret_names | if . == null then "?" else length end),
   (.webhooks | if . == null then "?" else length end),
   (.deploy_keys | if . == null then "?" else length end),
   (.rulesets | if . == null then "?" else length end)] end | map(. // "?" | tostring) | join("\t")' "$out_abs" \
  | while IFS=$'\t' read -r name vis size b t rl l s w sc h k ru; do
    if [ "$vis" = ERROR ]; then
      printf '%-28.28s %s\n' "$name" "$size"
    else
      printf '%-28.28s %-8s %9s %5s %5s %5s %-4s %-4s %4s %5s %5s %5s %5s\n' "$name" "$vis" "$size" "$b" "$t" "$rl" "$l" "$s" "$w" "$sc" "$h" "$k" "$ru"
    fi
  done

jq -r '.repositories[] | select(.access and (.access | length > 0)) | "  \(.full_name): " + ([.access | to_entries[] | "\(.key) = \(.value)"] | join("; "))' "$out_abs" \
  | { first=true; while IFS= read -r l; do if $first; then printf '\nSections that could not be read (no permission, absent or error):\n'; first=false; fi; printf '%s\n' "$l"; done; }

printf '\nBudget figure R (sum of GitHub sizes): %s KiB = %s GiB\n' "$total" "$(jq -r '.budget.sum_size_gib' "$out_abs")"
if [ "$total" -gt "$limit_kib" ]; then
  printf 'R is above 2 GB: the backup design changes (git clone --mirror on node4 plus a small database dump, plan 1.7). Decide before migrating.\n'
else
  printf 'R is within 2 GB: the nightly Gitea dump design stays. Add LFS objects and release assets, which GitHub size does not count.\n'
fi
printf 'Written (mode 0600): %s\nRevoke the token in GitHub now.\n' "$out_abs"
