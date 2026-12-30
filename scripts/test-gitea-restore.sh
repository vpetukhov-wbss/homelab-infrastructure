#!/bin/bash
# Offline test of the Gitea backup chain on a throwaway Gitea (needs docker, run as root):
# a source Gitea gets two repositories; the REAL rendered node_exports script dumps it
# (through a docker wrapper that points its container name at the throwaway); the set is
# restored with scripts/gitea-restore.sh into a second throwaway and verified; then the
# restore drill's Gitea and SSH steps run on the same set. Containers are named wp-E-*,
# bound to 127.0.0.1, 512 MB, and removed in every case. All credentials are fake.
# shellcheck disable=SC2016  # generated helper text is expanded by the child shell
set -Eeuo pipefail
usage() { cat <<'USAGE'
Usage: sudo scripts/test-gitea-restore.sh --image IMAGE --workdir DIR
  IMAGE: the pinned gitea image (gitea_image). DIR: a fresh scratch directory.
  Needs ansible on PATH for rendering the templates. Exit 0 = all checks passed.
USAGE
}
IMAGE="" W=""
while [ $# -gt 0 ]; do case "$1" in
  --image) IMAGE="${2:?}"; shift 2 ;; --workdir) W="${2:?}"; shift 2 ;;
  -h|--help) usage; exit 0 ;; *) usage >&2; exit 2 ;; esac; done
[ -n "$IMAGE" ] && [ -n "$W" ] || { usage >&2; exit 2; }
[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 2; }
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mkdir -p "$W"; W="$(cd "$W" && pwd)"
SRC=wp-E-src DST=wp-E-dst
cleanup() { docker rm -fv "$SRC" "$DST" >/dev/null 2>&1 || true; }
trap cleanup EXIT
cleanup
PASS=0
ok() { PASS=$((PASS + 1)); echo "ok    $*"; }
bad() { echo "FAIL  $*"; exit 1; }
render() {  # ansible.cfg of the repo would want the vault password file, which root does not have  # render <template> <dest> <json vars>
  ( cd "$REPO/ansible" && ANSIBLE_CONFIG="$W/empty.cfg" ansible localhost -i localhost, -c local -m ansible.builtin.template -a "src=$1 dest=$2 mode=0700" -e "$3" >/dev/null )
}
start() {   # start <name> <datadir> : prints the host port
  docker run -d --name "$1" --memory 512m -p 127.0.0.1::3000 -v "$2:/data" \
    -e USER_UID=1000 -e USER_GID=1000 -e GITEA__database__DB_TYPE=sqlite3 -e GITEA__security__INSTALL_LOCK=true \
    -e GITEA__server__ROOT_URL=http://127.0.0.1:3000/ -e GITEA__server__DISABLE_SSH=false \
    "$IMAGE" >/dev/null
  for _ in $(seq 1 120); do docker exec "$1" curl -fsS http://127.0.0.1:3000/api/healthz >/dev/null 2>&1 && return 0; sleep 1; done
  docker logs "$1" 2>&1 | tail -5; bad "$1 did not become healthy"
}
api() {     # api <method> <path> [json]; the token only ever goes through a config on stdin
  printf 'header = "Authorization: token %s"\n' "$TOKEN" | curl -fsS -K - -X "$1" -H 'Content-Type: application/json' \
    ${3:+-d "$3"} "http://127.0.0.1:$PORT/api/v1$2" >/dev/null
}

# ---- source Gitea with content ----
: > "$W/empty.cfg"
mkdir -p "$W/src" "$W/dst" "$W/exports/data/exports" "$W/exports/data/backups" "$W/exports/store" "$W/exports/sqlite" "$W/bin"
chown 1000:1000 "$W/src"
start "$SRC" "$W/src"
PORT="$(docker port "$SRC" 3000/tcp | head -n 1 | sed 's/.*://')"
docker exec -u git "$SRC" gitea admin user create --admin --username tester --password 'FAKE-PASSWORD-0000' --email tester@example.com --must-change-password=false >/dev/null
TOKEN="$(docker exec -u git "$SRC" gitea admin user generate-access-token --username tester --token-name fake --scopes all --raw)"
api POST /user/repos '{"name":"alpha","auto_init":true,"default_branch":"main"}'
api POST /repos/tester/alpha/contents/hello.txt '{"content":"aGVsbG8K","message":"second commit"}'
api POST /user/repos '{"name":"empty"}'
ok "source Gitea has 2 repositories and an API token"

# ---- the real exports script, pointed at the throwaway ----
cat > "$W/bin/docker" <<WRAP
#!/bin/bash
[ "\$1" = ps ] && { echo gitea; exit 0; }
args=()
for a in "\$@"; do case "\$a" in gitea) a="$SRC" ;; gitea:*) a="$SRC:\${a#gitea:}" ;; esac; args+=("\$a"); done
exec "$(command -v docker)" "\${args[@]}"
WRAP
chmod +x "$W/bin/docker"
render "$REPO/ansible/roles/node_exports/templates/homelab-exports.sh.j2" "$W/exports.sh" \
  "{\"inventory_hostname\":\"test\",\"sync_data_dir\":\"$W/exports/data\",\"sync_user\":\"root\",\"exports_sqlite_dir\":\"$W/exports/sqlite\",\"exports_backup_store\":\"$W/exports/store\",\"exports_backup_copies_keep_min\":14,\"exports_backup_copies_keep_days\":30,\"exports_gitea_dump_timeout_s\":600}"
PATH="$W/bin:$PATH" bash "$W/exports.sh" >"$W/exports.log" 2>&1 || { cat "$W/exports.log"; bad "the exports script failed"; }
SET="$W/exports/data/exports/current"
for f in gitea-dump.zip gitea-refs.txt gitea-ssh.tar EXPORT_STATS; do [ -s "$SET/$f" ] || bad "set lacks $f"; done
[ ! -e "$SET/FAILED_AT" ] || bad "unexpected FAILED_AT"
grep -q ' repo alpha' "$SET/gitea-refs.txt" 2>/dev/null || grep -q ' repo tester/alpha.git ' "$SET/gitea-refs.txt" || bad "refs lack the repository"
grep -qE '^(before|after) repo tester/empty.git - refs/heads/main$' "$SET/gitea-refs.txt" || bad "refs lack the empty repository"
ok "real dump with --skip-log --skip-index --skip-package-data: set complete ($(grep '^gitea_zip_bytes' "$SET/EXPORT_STATS"))"
# the dump must exclude what the flags say
python3 -I -c 'import sys,zipfile; n=zipfile.ZipFile(sys.argv[1]).namelist(); sys.exit(any(x.startswith(("log/","data/indexers/","data/packages/")) and not x.endswith("/") for x in n))' "$SET/gitea-dump.zip" || bad "the dump holds log/index/package data"
ok "dump holds no log, index or package files"
FPR_BEFORE="$(docker exec -u 0 "$SRC" sh -c 'cat /data/ssh/*.pub' | sha256sum)"
docker rm -fv "$SRC" >/dev/null

# ---- restore: dry run, refusal, apply ----
R="$REPO/scripts/gitea-restore.sh"
"$R" restore --exports-dir "$SET" --data-dir "$W/dst" >"$W/dry.log" 2>&1 || { cat "$W/dry.log"; bad "dry run failed"; }
grep -q 'DRY RUN' "$W/dry.log" && [ -z "$(ls -A "$W/dst")" ] && ok "dry run wrote nothing"
echo x > "$W/dst/occupied"
if "$R" restore --exports-dir "$SET" --data-dir "$W/dst" --apply >/dev/null 2>&1; then bad "restore into a non-empty directory was not refused"; fi
ok "a non-empty data directory is refused without --replace-existing-data"
"$R" restore --exports-dir "$SET" --data-dir "$W/dst" --apply --replace-existing-data >"$W/apply.log" 2>&1 || { cat "$W/apply.log"; bad "apply failed"; }
ls -d "$W"/dst.pre-restore-* >/dev/null || bad "the old directory was not moved aside"
grep -q 'access_token revoked 1 row' "$W/apply.log" || bad "the resurrected API token was not revoked"
[ "$(stat -c '%U %a' "$W/dst/ssh")" = "root 700" ] || bad "ssh dir mode"
ok "applied: old data moved aside, token revoked, ssh dir root 0700"
start "$DST" "$W/dst"
"$R" verify --exports-dir "$SET" --data-dir "$W/dst" --container "$DST" --min-repos 2 >"$W/verify.log" 2>&1 || { cat "$W/verify.log"; bad "verify failed"; }
FPR_AFTER="$(docker exec -u 0 "$DST" sh -c 'cat /data/ssh/*.pub' | sha256sum)"
[ "$FPR_BEFORE" = "$FPR_AFTER" ] || bad "SSH host keys changed through the restore"
ok "verify passed; SSH host keys identical to the source"
# the revoked token must not work
PORT2="$(docker port "$DST" 3000/tcp | head -n 1 | sed 's/.*://')"
code="$(printf 'header = "Authorization: token %s"\n' "$TOKEN" | curl -s -o /dev/null -w '%{http_code}' -K - "http://127.0.0.1:$PORT2/api/v1/user")"
[ "$code" = 401 ] || bad "the old token still works (HTTP $code)"
ok "the old API token answers 401 after the restore"
# verify must be able to fail: corrupt the HEAD in the refs and expect a refusal
cp -r "$SET" "$W/badset"; sed -i 's/ repo tester\/alpha.git [0-9a-f]\{40\}/ repo tester\/alpha.git 0000000000000000000000000000000000000000/' "$W/badset/gitea-refs.txt"
if "$R" verify --exports-dir "$W/badset" --data-dir "$W/dst" --container "$DST" >/dev/null 2>&1; then bad "verify accepted a wrong HEAD"; fi
ok "verify fails on a HEAD that is not in gitea-refs.txt"

# ---- the set-consistency guard (MUT-2): a tampered or swapped set must be refused ----
cp -r "$SET" "$W/tamper"
sed -i 's/^gitea_zip_bytes=.*/gitea_zip_bytes=1/' "$W/tamper/EXPORT_STATS"
if "$R" restore --exports-dir "$W/tamper" --data-dir "$W/tamp-dst" >"$W/tamper.log" 2>&1; then bad "a set whose EXPORT_STATS gitea_zip_bytes is wrong was accepted"; fi
grep -q 'the set is not the one that was exported' "$W/tamper.log" || { cat "$W/tamper.log"; bad "wrong refusal message for a tampered EXPORT_STATS"; }
ok "restore refuses a set whose EXPORT_STATS zip size is wrong"
cp -r "$SET" "$W/swap"
python3 -I - "$W/swap/gitea-dump.zip" <<'PY'
import sys, zipfile
z = zipfile.ZipFile(sys.argv[1], "w")
z.writestr("app.ini", "[x]\n"); z.writestr("gitea-db.sql", "select 1;\n")   # a different but valid zip
z.close()
PY
if "$R" restore --exports-dir "$W/swap" --data-dir "$W/swap-dst" >"$W/swap.log" 2>&1; then bad "a swapped zip was accepted"; fi
grep -q 'the set is not the one that was exported' "$W/swap.log" || { cat "$W/swap.log"; bad "wrong refusal message for a swapped zip"; }
ok "restore refuses a different valid zip next to the original EXPORT_STATS"

# ---- fixture set: deploy-key revocation (secrets-F4) and rollback after a failed load (secrets-F6) ----
mkfix() {   # mkfix <dir> <sql>: a minimal consistent set with fake content
  mkdir -p "$1/ssh" "$1/zipsrc/data/x"
  : > "$1/ssh/ssh_host_ed25519_key"; echo FAKE > "$1/ssh/ssh_host_ed25519_key"
  tar -C "$1" -cf "$1/gitea-ssh.tar" ssh
  printf '%s\n' "$2" > "$1/zipsrc/gitea-db.sql"; echo '[x]' > "$1/zipsrc/app.ini"
  ( cd "$1/zipsrc" && python3 -I -m zipfile -c "$1/gitea-dump.zip" app.ini gitea-db.sql data )
  echo "before repo o/r.git 0000000000000000000000000000000000000000" > "$1/gitea-refs.txt"
  echo "gitea_zip_bytes=$(stat -c %s "$1/gitea-dump.zip")" > "$1/EXPORT_STATS"; echo "gitea_dump_seconds=1" >> "$1/EXPORT_STATS"
}
mkfix "$W/fix-ok" "create table user (id integer, type integer); create table repository (id integer);
create table public_key (id integer, type integer); create table deploy_key (id integer, key_id integer);
insert into public_key values (1, 1), (2, 2), (3, 2); insert into deploy_key values (1, 2), (2, 3);"
"$R" restore --exports-dir "$W/fix-ok" --data-dir "$W/fix-ok-dst" --apply >"$W/fix-ok.log" 2>&1 || { cat "$W/fix-ok.log"; bad "fixture restore failed"; }
grep -q 'public_key (deploy type) revoked 2 row' "$W/fix-ok.log" || { cat "$W/fix-ok.log"; bad "the deploy-type public_key rows were not revoked"; }
left="$(python3 -I -c 'import sqlite3,sys; print(sqlite3.connect(sys.argv[1]).execute("select group_concat(id) from public_key").fetchone()[0])' "$W/fix-ok-dst/gitea/gitea.db")"
[ "$left" = 1 ] || bad "public_key rows left: $left (only the user key, id 1, may remain)"
ok "deploy keys revoked together with their public_key rows (type 2); the user key stays"
mkfix "$W/fix-bad" "this is not sql;"
mkdir -p "$W/bad-dst"; echo precious > "$W/bad-dst/marker"
if "$R" restore --exports-dir "$W/fix-bad" --data-dir "$W/bad-dst" --apply --replace-existing-data >"$W/fix-bad.log" 2>&1; then bad "a restore with a broken SQL dump succeeded"; fi
grep -q 'ROLLBACK DONE' "$W/fix-bad.log" || { cat "$W/fix-bad.log"; bad "no rollback message"; }
[ "$(cat "$W/bad-dst/marker" 2>/dev/null)" = precious ] || bad "the old data directory was not put back"
ls -d "$W"/bad-dst.pre-restore-* >/dev/null 2>&1 && bad "the aside copy is still there after the rollback"
ls -d "$W"/bad-dst.restore.* >/dev/null 2>&1 && bad "the temporary directory was left behind"
ok "a failed SQL load puts the old data directory back and says so"

# ---- the drill's Gitea and SSH steps on the same set ----
docker rm -fv "$DST" >/dev/null
render "$REPO/ansible/roles/restore_drill/templates/restore-drill.sh.j2" "$W/drill.sh" \
  "{\"restore_drill_mount\":\"$W/mnt\",\"restore_drill_mount_base_mib\":1200,\"restore_drill_ram_reserve_mib\":1536,\"restore_drill_max_age_hours\":26,\"restore_drill_gitea_uid\":\"1000\",\"restore_drill_sftp_uid\":\"1001\",\"restore_drill_wg_peer\":\"10.44.0.1\",\"restore_drill_vault\":false,\"restore_drill_mongodb\":false,\"restore_drill_fsck_timeout_s\":1800,\"restore_drill_gitea_min_repos\":2,\"restore_drill_gitea_extra_users\":0,\"restore_drill_gitea_start_timeout_s\":120,\"restore_drill_gitea_memory\":\"512m\",\"restore_drill_gitea_extended\":true,\"gitea_image\":\"$IMAGE\",\"image_postgres\":\"x\",\"image_redis\":\"x\",\"rabbitmq_image\":\"x\",\"restore_drill_mount_size\":\"1200m\"}"
# Run only the Gitea and SSH steps: extract the helpers and the two step functions.
mkdir -p "$W/mnt/archive/node3-exports"; cp -r "$SET/." "$W/mnt/archive/node3-exports/"
{ echo 'set -uo pipefail; umask 077; export LC_ALL=C; W="'"$W"'/mnt"; A="$W/archive"; EXPORTS="$A/node3-exports"'
  for fn in fail empty run dexec dexec_long wait_for drill_gitea drill_ssh; do sed -n "/^$fn() {/,/^}/p" "$W/drill.sh"; done
  echo 'out="$(drill_gitea)" || { echo "gitea: $out"; exit 1; }; echo "gitea: $out"; out="$(drill_ssh)" || { echo "ssh: $out"; exit 1; }; echo "ssh: $out"'
} > "$W/steps.sh"
bash "$W/steps.sh" 2>"$W/steps.err" | tee "$W/steps.out" || { cat "$W/steps.err"; bad "the drill steps failed"; }
grep -q '2 repository(ies)' "$W/steps.out" || bad "drill did not see 2 repositories"
grep -q 'host key pair' "$W/steps.out" || bad "drill did not check the SSH keys"
ok "drill steps pass on the real set (2 repositories incl. an empty one; SSH key pairs)"
docker rm -fv drill-gitea >/dev/null 2>&1 || true
# the drill's check must be able to fail: a refs file without the repositories
: > "$W/mnt/archive/node3-exports/gitea-refs.txt"
rm -rf "$W/mnt/archive/node3-exports/gitea-dump.zip"; cp "$SET/gitea-dump.zip" "$W/mnt/archive/node3-exports/"
rm -rf "$W/mnt/gitea" "$W/mnt/gitea-dump"
if bash "$W/steps.sh" >/dev/null 2>&1; then bad "the drill passed with empty refs"; fi
docker rm -fv drill-gitea >/dev/null 2>&1 || true
ok "drill fails when gitea-refs.txt does not list the repositories (not vacuous)"
echo "PASSED: $PASS checks"
