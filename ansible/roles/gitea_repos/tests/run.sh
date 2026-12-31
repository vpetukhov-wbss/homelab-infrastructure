#!/usr/bin/env bash
# Offline test of the gitea_repos migrate stage (playbooks/gitea-migrate.yml) against a Python
# stub of the Gitea API, local bare repositories standing in for GitHub and Gitea, and a docker
# shim that runs the container commands on a scratch directory. Fake tokens only. Touches no host,
# no network beyond loopback, no real vault. Usage: ansible/roles/gitea_repos/tests/run.sh
set -Eeuo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../../.." && pwd)
export PATH="$HOME/homelab/.venv/bin:$PATH"
work=$(mktemp -d)
pids=()
cleanup() { for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done; rm -rf "$work"; }
trap cleanup EXIT

GH_TOKEN=github_pat_FAKE0000TOKEN0000aaaa
PROV=$(printf 'a%.0s' {1..40})
DEPL=$(printf 'b%.0s' {1..40})
GH_B64=$(printf 'x-access-token:%s' "$GH_TOKEN" | base64 -w0)
# The needles go in a file: a grep with the token as an argument would itself show in ps.
printf '%s\n%s\n' "$GH_TOKEN" "$GH_B64" >"$work/needles"
printf '%s' "$GH_TOKEN" >"$work/token"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
mkdir -p "$work"/{gh/example,data/git/repositories,data/gitea,out,bin}

# --- GitHub fixtures: one bare repository per scenario, branches main and dev, two tags -------
names=(r-fresh r-existing r-empty r-timeout r-409 r-422 r-500 r-prot r-patch r-refs r-remote r-trace r-rel r-noperm r-wiki r-wikitrace r-wikiok)
git init -q -b main "$work/seed"
git -C "$work/seed" commit -q --allow-empty -m one
git -C "$work/seed" tag -a v1 -m v1
git -C "$work/seed" commit -q --allow-empty -m two
git -C "$work/seed" tag v2
git -C "$work/seed" branch dev
for n in "${names[@]}"; do git clone -q --bare "$work/seed" "$work/gh/example/$n.git"; done
git clone -q --bare "$work/seed" "$work/gh/example/Fresh-Source.git"   # name mapping: GitHub name differs from Gitea's
head -c 4096 /dev/urandom >"$work/data/gitea/gitea.db"

# --- configuration of the stub and of the play ------------------------------------------------
cat >"$work/stub.json" <<EOF
{"provisioner": "$PROV", "github_token": "$GH_TOKEN", "org": "example-org", "gh_root": "$work/gh",
 "gitea_root": "$work/data/git/repositories", "port_file": "$work/port"}
EOF
echo '{}' >"$work/ctl.json"
python3 "$here/stub_gitea.py" "$work/stub.json" "$work/ctl.json" "$work/requests.jsonl" &
pids+=($!)
for _ in $(seq 50); do [ -s "$work/port" ] && break; sleep 0.1; done
port=$(cat "$work/port")

repos_json=$(python3 - "${names[@]}" <<'PY'
import json, sys
out = []
for n in sys.argv[1:]:
    out.append({"name": n, "github": "example/" + n, "private": True, "branches": ["main", "dev"]})
out[0]["github"] = "example/Fresh-Source"
print(json.dumps(out))
PY
)
umask 077
cat >"$work/vars.json" <<EOF
{"gitea_org": "example-org", "wg_overlay_ip": "127.0.0.1", "ansible_become": false,
 "gitea_repos_api": "http://127.0.0.1:$port/api/v1",
 "gitea_repos_github_api": "http://127.0.0.1:$port/gh",
 "gitea_repos_github_ls_base": "file://$work/gh",
 "gitea_repos_git_base": "file://$work/data/git/repositories",
 "gitea_repos_allow_test_endpoints": true, "gitea_repos_owner_user": "example-owner",
 "gitea_repos_list": $repos_json,
 "github_migration_token": "$GH_TOKEN", "vault_gitea_provisioner_token": "$PROV", "vault_gitea_deployer_token": "$DEPL"}
EOF
cat >"$work/inventory.ini" <<EOF
[data_replica]
node3-test ansible_connection=local ansible_python_interpreter=$(command -v python3)
EOF
cat >"$work/ansible.cfg" <<EOF
[defaults]
roles_path = $repo/ansible/roles
inventory = $work/inventory.ini
host_key_checking = False
retry_files_enabled = False
interpreter_python = auto_silent
deprecation_warnings = False
[ssh_connection]
EOF
cat >"$work/role-only.yml" <<EOF
- hosts: data_replica
  gather_facts: false
  roles: [gitea_repos]
EOF
export ANSIBLE_CONFIG="$work/ansible.cfg"

# --- shims: docker runs the command locally on the scratch /data; git records argv/environment --
real_git=$(command -v git)
cat >"$work/bin/docker" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$work/docker-argv.log"
[ "\$1" = exec ] || { echo "fake docker: only exec is supported" >&2; exit 125; }
shift
while [ "\$#" -gt 0 ]; do
  case \$1 in -i | -t) shift ;; -u) shift 2 ;; *) break ;; esac
done
[ "\$1" = gitea ] || { echo "fake docker: unknown container \$1" >&2; exit 125; }
shift
args=()
for a in "\$@"; do case \$a in /data/*) args+=("$work/data/\${a#/data/}") ;; *) args+=("\$a") ;; esac; done
exec "\${args[@]}"
SH
cat >"$work/bin/git" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$work/git-argv.log"
env_dump=\$(tr '\0' '\n' </proc/\$\$/environ)
case \$env_dump in *'$GH_TOKEN'* | *'$GH_B64'*) echo leak >>"$work/git-env-leak.log" ;; esac
exec "$real_git" "\$@"
SH
chmod +x "$work/bin/docker" "$work/bin/git"
export PATH="$work/bin:$PATH"

# --- a process watcher: any argv or environment of any process that holds the token ------------
cat >"$work/watch.py" <<PY
import glob, sys, time
needles = [b"$GH_TOKEN", b"$GH_B64"]
hits = open("$work/watch-hits.log", "a")
while True:
    for kind in ("cmdline", "environ"):
        for f in glob.glob("/proc/[0-9]*/" + kind):
            try:
                data = open(f, "rb").read()
            except OSError:
                continue
            if any(n in data for n in needles):
                hits.write(f + "\n"); hits.flush()
    time.sleep(0.01)
PY
python3 "$work/watch.py" &
pids+=($!)

# Positive control: the watcher must see a token in an argv, or "no hit" below proves nothing.
bash -c 'sleep 0.6; :' "$GH_TOKEN" &
sleep 0.45
[ -s "$work/watch-hits.log" ] || { echo "NOT OK  the process watcher is blind" >&2; exit 1; }
wait $! || true
: >"$work/watch-hits.log"

n=0
ok() { n=$((n + 1)); printf 'ok %d  %s\n' "$n" "$1"; }
bad() { printf 'NOT OK  %s\n' "$1" >&2; [ -z "${last_out:-}" ] || tail -25 "$last_out" >&2; exit 1; }
ctl() { printf '%s\n' "$1" >"$work/ctl.json"; }
mark() { wc -l <"$work/requests.jsonl"; }
since() { tail -n +"$(($1 + 1))" "$work/requests.jsonl"; }
# Number of requests since a mark that match a jq condition on the record (.method, .path, .body).
count() { since "$1" | jq -s "[.[] | select($2)] | length"; }
changed() { grep -o 'changed=[0-9]*' "$last_out" | tail -1 | cut -d= -f2; }
runs=0
pb() { # pb <label> <only> [extra ansible-playbook args]
  local label=$1 only=$2
  shift 2
  runs=$((runs + 1))
  last_out="$work/out/$runs-$label.txt"
  (cd "$repo/ansible" && ansible-playbook playbooks/gitea-migrate.yml -e @"$work/vars.json" -e "gitea_repos_only=$only" "$@") >"$last_out" 2>&1 && rc=0 || rc=$?
}
has() { grep -qF -- "$1" "$last_out"; }

# 1. stage none is inert --------------------------------------------------------------------------
m=$(mark)
(cd "$repo/ansible" && ansible-playbook "$work/role-only.yml" -e @"$work/vars.json") >"$work/out/none.txt" 2>&1 || bad "stage none failed"
last_out=$work/out/none.txt
[ "$(mark)" = "$m" ] || bad "stage none made a request"
has "nothing is done" || bad "stage none did not say so"
ok "stage none: one message, no request"

# 2. selection guards -----------------------------------------------------------------------------
m=$(mark)
pb noonly "" ; [ "$rc" -ne 0 ] || bad "an empty selection must fail"
pb all all ; [ "$rc" -ne 0 ] || bad "'all' without confirmation must fail"
has "confirm_all" || bad "'all' refusal does not name gitea_repos_confirm_all"
pb unknown r-nope ; [ "$rc" -ne 0 ] || bad "an unknown name must fail"
pb four "r-fresh,r-existing,r-empty,r-timeout" ; [ "$rc" -ne 0 ] || bad "a batch above three must fail"
pb noowner r-fresh -e gitea_repos_owner_user= ; [ "$rc" -ne 0 ] || bad "a missing owner user must fail"
[ "$(count "$m" '.method != "GET"')" = 0 ] || bad "a refused selection wrote something"
ok "selection guards: empty, 'all', unknown, batch of four, missing owner all refused before any write"

# 3. check mode on a fresh repository: reads only --------------------------------------------------
m=$(mark)
pb check r-fresh --check ; [ "$rc" -eq 0 ] || bad "check mode failed"
[ "$(count "$m" '.method != "GET"')" = 0 ] || bad "check mode wrote"
has "would be migrated" || bad "check mode did not announce the migration"
ok "--check: GETs only, no write, the migration is announced"

# 4. fresh run: migrate, switch off, protect, verify --------------------------------------------------
ctl '{}'
m=$(mark)
pb fresh r-fresh ; [ "$rc" -eq 0 ] || bad "fresh run failed (rc=$rc)"
mig=$(since "$m" | jq -c 'select(.method=="POST" and (.path|endswith("/repos/migrate")))')
[ "$(printf '%s\n' "$mig" | grep -c .)" = 1 ] || bad "expected exactly one migrate request"
printf '%s' "$mig" | jq -e --rawfile t "$work/token" '.body | fromjson | .service=="github" and .repo_name=="r-fresh" and .repo_owner=="example-org"
  and .clone_addr=="https://github.com/example/Fresh-Source.git" and .auth_token==$t and .private==true and .lfs==false
  and .releases==true and .wiki==true and .mirror==false and .issues==false and .pull_requests==false and .labels==false and .milestones==false' >/dev/null \
  || bad "the migrate body is not as specified"
patch=$(since "$m" | jq -c 'select(.method=="PATCH") | .body | fromjson')
[ "$patch" = '{"has_actions":false,"has_issues":false,"has_pull_requests":false}' ] || bad "PATCH body is wrong: $patch"
[ "$(count "$m" '.method=="POST" and (.path|endswith("/branch_protections"))')" = 2 ] || bad "expected protection for main and dev"
since "$m" | jq -e 'select(.method=="POST" and (.path|endswith("/branch_protections"))) | .body | fromjson
  | select(.rule_name=="main") | .enable_push and .enable_push_whitelist and .push_whitelist_usernames==["example-owner"] and (.enable_force_push==false)' >/dev/null \
  || bad "the protection body is wrong"
has "revoke the github token" || has "Revoke the GitHub token" || bad "the revoke reminder is missing"
ok "fresh run: one migrate request as specified, units switched off, main and dev protected, verified"

# 5. the token is in the migrate body and the GitHub release request only --------------------------------
other=$(jq -c --rawfile t "$work/token" 'select(((.body | contains($t)) or (.auth | contains($t))) and (.path | endswith("/repos/migrate") | not) and (.path | startswith("/gh/") | not))' "$work/requests.jsonl")
[ -z "$other" ] || bad "the GitHub token reached the Gitea API outside the migrate body"
ok "GitHub token only in the migrate body and the GitHub release request"

# 6. second run changes nothing -------------------------------------------------------------------------
m=$(mark)
pb again r-fresh ; [ "$rc" -eq 0 ] || bad "second run failed"
[ "$(count "$m" '.method != "GET"')" = 0 ] || bad "second run wrote"
[ "$(changed)" = 0 ] || bad "second run reports changed=$(changed)"
ok "second run: no write request, changed=0"

# 7. an existing complete repository is skipped; protection and verification still run ------------------------
ctl '{"existing": ["r-existing"]}'
m=$(mark)
pb unack r-existing ; [ "$rc" -ne 0 ] || bad "an existing repository with units on must fail without an acknowledgement"
has "gitea_repos_keep_units=true" || bad "the keep_units instruction is missing"
has "gitea_repos_enforce_units=true" || bad "the enforce_units instruction is missing"
[ "$(count "$m" '.method != "GET"')" = 0 ] || bad "the unacknowledged existing repository case wrote"
m=$(mark)
pb existing r-existing -e gitea_repos_keep_units=true ; [ "$rc" -eq 0 ] || bad "existing repository run failed"
[ "$(count "$m" '.path|endswith("/repos/migrate")')" = 0 ] || bad "an existing repository was migrated again"
[ "$(count "$m" '.method=="PATCH"')" = 0 ] || bad "an existing repository was patched without the flag"
[ "$(count "$m" '.method=="POST" and (.path|endswith("/branch_protections"))')" = 2 ] || bad "protection did not run on the existing repository"
has "migration skipped" || bad "the skip message is missing"
has "left alone" || bad "the units notice is missing"
ok "existing repository with units on: fails unless acknowledged; with keep_units the migration is skipped, units left alone, protection and verification ran"
m=$(mark)
pb enforce r-existing -e gitea_repos_enforce_units=true ; [ "$rc" -eq 0 ] || bad "enforce run failed"
[ "$(count "$m" '.method=="PATCH"')" = 1 ] || bad "enforce did not patch"
ok "gitea_repos_enforce_units switches an existing repository's units off, verified by GET"

# 8. an empty existing repository fails with the instruction; nothing is written -----------------------------
ctl '{"empty": ["r-empty"]}'
m=$(mark)
pb empty r-empty ; [ "$rc" -ne 0 ] || bad "an empty repository must fail"
has "Delete it in the Gitea UI" || bad "the instruction is missing"
[ "$(count "$m" '.method != "GET"')" = 0 ] || bad "the empty repository case wrote"
ok "existing empty repository: fails with the UI instruction, nothing written, nothing deleted"

# 9. failure statuses: a fixed message, the token nowhere in it ----------------------------------------------
for code in 409 422 500; do
  ctl "{\"migrate\": {\"r-$code\": \"$code\"}}"
  m=$(mark)
  pb "s$code" "r-$code" ; [ "$rc" -ne 0 ] || bad "HTTP $code must fail"
  has "answered HTTP $code" || bad "the message for $code is missing"
  [ "$(count "$m" '.method=="PATCH" or (.path|endswith("/branch_protections") and .method=="POST")')" = 0 ] || bad "a failed migration went on to patch or protect"
done
ok "409, 422 and 500: failure with the fixed message, nothing after it"

# 10. a hung migration respects the timeout, then the rerun finds the repository and does not repeat the POST ---------
ctl '{"migrate": {"r-timeout": "delay:8"}}'
m=$(mark)
start=$(date +%s)
pb timeout r-timeout -e gitea_repos_migrate_timeout=3 ; [ "$rc" -ne 0 ] || bad "a hung migration must fail"
took=$(($(date +%s) - start))
[ "$took" -lt 30 ] || bad "the timeout variable was not honoured (took ${took}s)"
has "-1: no answer within 3 s" || bad "the timeout message is missing"
sleep 8
m=$(mark)
pb retry r-timeout ; [ "$rc" -ne 0 ] || bad "the rerun after the timeout must not finish green with the units on"
[ "$(count "$m" '.path|endswith("/repos/migrate")')" = 0 ] || bad "the rerun repeated the migrate request"
has "gitea_repos_enforce_units=true" || bad "the enforce instruction is missing after the interrupted run"
pb retry2 r-timeout -e gitea_repos_enforce_units=true ; [ "$rc" -eq 0 ] || bad "enforce after the timeout failed"
ok "hung migrate: honours the timeout (${took}s), the rerun skips the POST and fails until the units are fixed by enforce"

# 11. protection that differs is never edited -------------------------------------------------------------------
ctl '{"existing": ["r-prot"], "protections": {"r-prot": [{"rule_name": "main", "enable_push": true, "enable_push_whitelist": true, "push_whitelist_usernames": ["someone-else"], "enable_force_push": false}]}}'
m=$(mark)
pb prot r-prot -e gitea_repos_enforce_units=true ; [ "$rc" -ne 0 ] || bad "a differing protection must fail"
has "does not edit an existing rule" || bad "the instruction is missing"
[ "$(count "$m" '(.path|endswith("/branch_protections")) and .method != "GET"')" = 0 ] || bad "a protection was written over an existing one"
ok "differing protection: fails with the instruction, no write to branch_protections"

# 12. a PATCH that Gitea ignores is caught by the read-back ------------------------------------------------------
ctl '{"existing": ["r-patch"], "ignore_patch": ["r-patch"]}'
pb nopatch r-patch -e gitea_repos_enforce_units=true ; [ "$rc" -ne 0 ] || bad "an ignored PATCH must fail"
has "still on after the switch-off" || bad "the read-back message is missing"
ok "PATCH verified by GET: an ignored PATCH fails the run"

# 13. verification compares refs, not counts -------------------------------------------------------------------------
ctl '{"existing": ["r-refs"]}'
pb refs1 r-refs -e gitea_repos_enforce_units=true ; [ "$rc" -eq 0 ] || bad "baseline run for the refs test failed"
bare="$work/data/git/repositories/example-org/r-refs.git"
git -C "$bare" tag -d v2 >/dev/null
pb refs2 r-refs ; [ "$rc" -ne 0 ] || bad "a missing tag must fail"
has "refs/tags/v2" || bad "the first differing ref is not named"
git -C "$bare" tag v2 "$(git -C "$bare" rev-parse v2^{} 2>/dev/null || git -C "$bare" rev-parse main)" 2>/dev/null || true
git -C "$bare" update-ref refs/heads/dev "$(git -C "$bare" rev-parse main~1)"
pb refs3 r-refs ; [ "$rc" -ne 0 ] || bad "a moved branch must fail"
has "refs/heads/dev" || bad "the moved branch is not named"
ok "refs compared one by one: a deleted tag and a moved branch are each named"

# 14. releases are compared ----------------------------------------------------------------------------------------------
ctl '{"existing": ["r-rel"], "drop_releases": {"r-rel": ["v2"]}}'
pb rel r-rel -e gitea_repos_enforce_units=true ; [ "$rc" -ne 0 ] || bad "a missing release must fail"
has "published releases" || bad "the release message is missing"
ok "releases compared by tag (drafts ignored): a missing release fails"

# 15. a remote left in the bare repository's config fails -------------------------------------------------------------------
ctl '{"migrate": {"r-remote": "leave_remote"}}'
pb remote r-remote ; [ "$rc" -ne 0 ] || bad "a remote in the config must fail"
has "has a remote" || bad "the remote message is missing"
ok "a remote.* entry in the bare repository's config fails the run"

# 15b. the wiki is checked too -------------------------------------------------------------------------------------------
ctl '{"migrate": {"r-wiki": "wiki_remote", "r-wikitrace": "wiki_trace", "r-wikiok": "wiki"}}'
pb wikiok r-wikiok ; [ "$rc" -eq 0 ] || bad "a clean wiki repository must pass"
pb wiki r-wiki ; [ "$rc" -ne 0 ] || bad "a remote in the wiki's config must fail"
has "has a remote" || bad "the remote message is missing for the wiki"
has "r-wiki.wiki.git" || bad "the wiki directory is not named"
pb wikitrace r-wikitrace ; [ "$rc" -ne 0 ] || bad "a token prefix in the wiki repository must fail"
has "prefix was found" || bad "the trace message is missing for the wiki"
ok "the wiki repository is checked: clean passes, a remote in its config and a token prefix in its files each fail"

# 15c. no protection rule before the owner has write access ----------------------------------------------------------------
for perm in read none absent; do
  ctl "{\"existing\": [\"r-noperm\"], \"permission\": {\"r-noperm\": \"$perm\"}}"
  m=$(mark)
  pb noperm r-noperm -e gitea_repos_keep_units=true ; [ "$rc" -ne 0 ] || bad "an owner without write access must fail ($perm)"
  has "has no write access" || bad "the write access message is missing ($perm)"
  [ "$(count "$m" '(.path|endswith("/branch_protections")) and .method != "GET"')" = 0 ] || bad "a rule was created for an owner without write access ($perm)"
done
ok "owner without write access (read, none, not a collaborator): fails before any protection rule is created"

# 16. a trace of the token in the Gitea database fails -----------------------------------------------------------------------
ctl '{"existing": ["r-trace"]}'
printf 'junk%sjunk' "$(printf '%s' "$GH_TOKEN" | sed 's/^github_pat_//' | cut -c1-8)" >>"$work/data/gitea/gitea.db"
pb trace r-trace -e gitea_repos_enforce_units=true ; [ "$rc" -ne 0 ] || bad "a trace of the token must fail"
has "prefix was found" || bad "the trace message is missing"
head -c 4096 /dev/urandom >"$work/data/gitea/gitea.db"   # remove the planted bytes again
ok "the token's prefix in the Gitea database fails the run (searched through docker exec, prefix on stdin)"

# 17. the token appeared nowhere it must not ------------------------------------------------------------------------------------
pb vvv r-fresh -vvv ; [ "$rc" -eq 0 ] || bad "-vvv run failed"
for f in "$work"/out/*.txt; do
  if grep -qFf "$work/needles" "$f"; then last_out=""; bad "the token is in the output $f"; fi
done
ok "no output, -vvv included, holds the token or its base64 form ($(find "$work/out" -type f | wc -l) outputs scanned)"
[ ! -s "$work/watch-hits.log" ] || bad "a process held the token in argv or environment: $(sort -u "$work/watch-hits.log" | head -3)"
[ ! -e "$work/git-env-leak.log" ] || bad "git ran with the token in its environment"
! grep -qFf "$work/needles" "$work/git-argv.log" "$work/docker-argv.log" || bad "the token is in the argv of git or docker"
[ "$(grep -c . "$work/git-argv.log")" -gt 10 ] || bad "the git shim saw too few calls: the check proves nothing"
ok "no process argv or environment held the token ($(grep -c . "$work/git-argv.log") git and $(grep -c . "$work/docker-argv.log") docker calls recorded)"
[ -z "$(find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'gitea-verify.*' -newer "$work/vars.json" 2>/dev/null)" ] || bad "the controller's temporary directory was not removed"
ok "the controller's temporary credential directory was removed"

printf 'all %d checks passed\n' "$n"
