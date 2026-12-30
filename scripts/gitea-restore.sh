#!/bin/bash
# Restore Gitea from a decrypted node3 export set (zip, refs, SSH host keys) and verify it.
# Planned, not applied: see docs/runbooks/gitea-restore.md for the whole procedure (this
# script is steps 3, 4 and 8 of it; tokens, runner, deploy key pins and missing commits
# are decisions a person makes).
#
#   gitea-restore.sh restore --exports-dir DIR --data-dir DIR [options]    dry run
#   gitea-restore.sh restore ... --apply                                   writes
#   gitea-restore.sh verify  --exports-dir DIR --data-dir DIR --container NAME
#
# Never prints a secret: only names, counts and sizes. Run as root (the SSH host keys are
# root-only and so is the restored directory).
set -Eeuo pipefail
umask 077

usage() {
  cat <<'USAGE'
Usage:
  gitea-restore.sh restore --exports-dir DIR --data-dir DIR [--container NAME] [--uid N]
                           [--apply] [--replace-existing-data] [--keep-credentials]
  gitea-restore.sh verify  --exports-dir DIR --data-dir DIR --container NAME [--min-repos N]
                           [--fsck-timeout SECONDS]

  DIR for --exports-dir is the decrypted node3-exports directory: gitea-dump.zip,
  gitea-refs.txt, gitea-ssh.tar, EXPORT_STATS. --data-dir is Gitea's data volume on the
  host (the directory mounted at /data in the container), for example
  ~/stacks/gitea/gitea-data.

restore is a DRY RUN unless --apply is given: it validates the set and prints what it
would do. With --apply it:
  - refuses while the container is running, and refuses a data directory that is not
    empty unless --replace-existing-data (then the old directory is MOVED aside to
    <data-dir>.pre-restore-<time>, not deleted: that is the rollback);
  - unpacks the dump (repositories, data, app.ini), loads the SQL dump into a fresh
    SQLite database and checks its integrity, restores /data/ssh from gitea-ssh.tar
    (root:root 0700);
  - REVOKES every resurrected credential in the database before Gitea ever starts:
    API access tokens, runner registration tokens, runner credentials, deploy keys
    (a dump brings back what was revoked after it). --keep-credentials skips this;
    do that only to inspect, never to go live.
Then start Gitea (docker compose up -d) and run `verify`.

verify is read-only. It checks the running container: health, every repository passes
`git fsck --full`, its HEAD is a commit seen before or after the dump (gitea-refs.txt),
at least one branch, the repository count equals the database's, and the host keys in
/data/ssh are the archived ones.

Options:
  --container NAME        Gitea container (default: gitea)
  --uid N                 owner of the restored files (default: 1000, the image's git user)
  --min-repos N           verify: fail with fewer repositories (default 0 before the
                          migration, 5 after; planned)
  --fsck-timeout SECONDS  verify: limit per repository (default 1800)
  -h, --help              this text
USAGE
}

die() { echo "ERROR: $*" >&2; exit 1; }
say() { echo "$*"; }

[ $# -ge 1 ] || { usage; exit 2; }
case "$1" in -h|--help) usage; exit 0 ;; restore|verify) MODE="$1"; shift ;; *) usage >&2; exit 2 ;; esac

EXPORTS="" DATA="" CONTAINER=gitea UID_G=1000 APPLY=0 REPLACE=0 KEEP_CRED=0 MIN_REPOS=0 FSCK_TIMEOUT=1800
while [ $# -gt 0 ]; do
  case "$1" in
    --exports-dir) EXPORTS="${2:?}"; shift 2 ;;
    --data-dir) DATA="${2:?}"; shift 2 ;;
    --container) CONTAINER="${2:?}"; shift 2 ;;
    --uid) UID_G="${2:?}"; shift 2 ;;
    --min-repos) MIN_REPOS="${2:?}"; shift 2 ;;
    --fsck-timeout) FSCK_TIMEOUT="${2:?}"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    --replace-existing-data) REPLACE=1; shift ;;
    --keep-credentials) KEEP_CRED=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
done
[ -n "$EXPORTS" ] && [ -d "$EXPORTS" ] || die "--exports-dir must be an existing directory"
[ -n "$DATA" ] || die "--data-dir is required"
case "$UID_G$MIN_REPOS$FSCK_TIMEOUT" in *[!0-9]*) die "--uid, --min-repos and --fsck-timeout are numbers" ;; esac
case "$CONTAINER" in *[!A-Za-z0-9_.-]*|'') die "invalid container name" ;; esac
DATA="${DATA%/}"
[ "$DATA" != "" ] && [ "$DATA" != "/" ] || die "refusing --data-dir /"
ZIP="$EXPORTS/gitea-dump.zip" REFS="$EXPORTS/gitea-refs.txt" SSHTAR="$EXPORTS/gitea-ssh.tar" STATS="$EXPORTS/EXPORT_STATS"

# ---------- checks shared by both modes: the set itself -----------------------------
check_set() {
  local f zb sb
  for f in "$ZIP" "$REFS" "$SSHTAR" "$STATS"; do [ -s "$f" ] || die "missing or empty: $f"; done
  if [ -e "$EXPORTS/FAILED_AT" ]; then
    say "WARNING: the export set carries FAILED_AT: the zip is the last good one, older than the last night"
  fi
  zb="$(stat -c %s "$ZIP")"
  sb="$(sed -n 's/^gitea_zip_bytes=//p' "$STATS" | head -n 1)"
  [ "$zb" = "$sb" ] || die "EXPORT_STATS says a zip of ${sb:-?} bytes, the file is $zb bytes: the set is not the one that was exported"
  python3 -I - "$ZIP" <<'PY' || die "the zip is damaged or lacks app.ini / gitea-db.sql"
import sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
if z.testzip() is not None:
    sys.exit(1)
if {"app.ini", "gitea-db.sql"} - set(z.namelist()):
    sys.exit(1)
PY
  tar -tf "$SSHTAR" | grep -qE '^ssh/ssh_host_[a-z0-9_]+_key$' || die "gitea-ssh.tar holds no SSH host key"
  say "set ok: zip $zb bytes (matches EXPORT_STATS), refs $(grep -c ' repo ' "$REFS" || true) repo line(s), ssh keys present"
}

container_running() {
  command -v docker >/dev/null 2>&1 || return 1
  [ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null || true)" = true ]
}

tmp="" aside="" moved=0   # globals: the EXIT trap reads them after the function has returned
# ---------- restore -----------------------------------------------------------------
do_restore() {
  local need avail
  check_set
  if container_running; then die "the container $CONTAINER is running: stop it first (docker compose stop)"; fi
  if [ -e "$DATA" ] && [ -n "$(ls -A "$DATA" 2>/dev/null)" ]; then
    [ "$REPLACE" -eq 1 ] || die "$DATA is not empty. Gitea data exists there; pass --replace-existing-data to MOVE it aside and restore (the old directory is kept)"
    aside="$DATA.pre-restore-$(date +%Y%m%d-%H%M%S)"
    say "plan: move the existing $DATA to $aside (rollback: move it back)"
  fi
  need=$(( $(stat -c %s "$ZIP") * 2 + 268435456 ))
  avail="$(df -B1 --output=avail "$(dirname "$DATA")" | tail -n 1 | tr -d ' ')"
  [ "$avail" -ge "$need" ] || die "not enough free disk next to $DATA: $avail bytes free, about $need needed"
  say "plan: unpack repositories, data and app.ini; load gitea-db.sql into a fresh SQLite database; restore ssh/ (root:root 0700); chown the rest to $UID_G"
  if [ "$KEEP_CRED" -eq 1 ]; then say "plan: KEEP the resurrected credentials (--keep-credentials): do not go live like this"
  else say "plan: revoke access tokens, runner registration tokens, runner credentials and deploy keys in the restored database"; fi
  if [ "$APPLY" -ne 1 ]; then say "DRY RUN: nothing was written. Add --apply to restore."; return 0; fi
  [ "$(id -u)" -eq 0 ] || die "--apply must run as root (root-only SSH host keys)"

  # Everything is unpacked into $tmp first; the old directory is moved aside only after the
  # zip has unpacked. If anything later fails, the trap puts the old directory back (the
  # half-built new one is removed) and says so; the aside copy is plaintext (app.ini, SSH
  # host keys): after a successful restore it must be deleted by hand (runbook).
  tmp="$(mktemp -d "$DATA.restore.XXXXXX")"
  restore_cleanup() {
    local rc=$?
    [ -z "$tmp" ] || rm -rf "$tmp"
    if [ "$moved" -eq 1 ] && [ "$rc" -ne 0 ]; then
      rm -rf "$DATA"
      if mv "$aside" "$DATA"; then echo "ROLLBACK DONE: the old $DATA is back in place (the restore failed)" >&2
      else echo "ROLLBACK FAILED: run: mv '$aside' '$DATA'" >&2; fi
    fi
  }
  trap restore_cleanup EXIT
  python3 -I -m zipfile -e "$ZIP" "$tmp" || die "unpacking the zip failed"
  [ -d "$tmp/data" ] || die "the dump holds no data/ directory"
  if [ -n "${aside:-}" ]; then mv "$DATA" "$aside"; moved=1; fi
  mkdir -p "$DATA/git" "$DATA/gitea/conf"
  rmdir "$DATA/gitea/conf" "$DATA/gitea"
  mv "$tmp/data" "$DATA/gitea"
  mkdir -p "$DATA/gitea/conf"
  cp "$tmp/app.ini" "$DATA/gitea/conf/app.ini"
  if [ -d "$tmp/repos" ]; then mv "$tmp/repos" "$DATA/git/repositories"; else mkdir "$DATA/git/repositories"; fi
  # The database comes from the SQL dump; the copied gitea.db was taken while in use.
  rm -f "$DATA"/gitea/gitea.db*
  python3 -I - "$DATA/gitea/gitea.db" "$tmp/gitea-db.sql" "$KEEP_CRED" <<'PY' || die "loading the SQL dump failed"
import sqlite3, sys
path, sql, keep = sys.argv[1], sys.argv[2], sys.argv[3] == "1"
db = sqlite3.connect(path)
db.executescript(open(sql, encoding="utf-8").read())
if db.execute("pragma integrity_check").fetchone()[0] != "ok":
    sys.exit("integrity check failed")
have = {r[0] for r in db.execute("select name from sqlite_master where type = 'table'")}
print("database: %d user(s), %d repository(ies)" % (
    db.execute("select count(*) from user where type = 0").fetchone()[0],
    db.execute("select count(*) from repository").fetchone()[0]))
if not keep:
    # A dump resurrects credentials revoked after it was taken. Table names checked for
    # 1.22.6 and 28.4.0 by the runbook's gate; a missing one is reported, never ignored.
    for table in ("access_token", "action_runner_token", "action_runner", "deploy_key",
                  "oauth2_application", "oauth2_grant", "oauth2_authorization_code"):
        if table not in have:
            print("credentials: table %s does not exist in this schema" % table)
            continue
        if table == "deploy_key" and "public_key" in have:
            # A deploy key is a deploy_key row plus a public_key row of type 2 (KeyTypeDeploy);
            # the orphan would block adding the same key again ("Key already exists").
            k = db.execute("delete from public_key where type = 2").rowcount
            print("credentials: public_key (deploy type) revoked %d row(s)" % k)
        n = db.execute("delete from %s" % table).rowcount
        print("credentials: %s revoked %d row(s)" % (table, n))
    db.commit()
    print("credentials NOT touched: webhook secrets, Actions secrets/variables, 2FA/WebAuthn, sessions: review them (runbook step 6)")
db.close()
PY
  tar -C "$DATA" -xpf "$SSHTAR" --numeric-owner
  chown root:root "$DATA/ssh"; chmod 0700 "$DATA/ssh"
  find "$DATA/ssh" -type f -name 'ssh_host_*_key' -exec chmod 0600 {} +
  # python's zipfile drops the mode bits: hooks must be executable or git ignores them.
  find "$DATA/git/repositories" -path '*/hooks/*' -type f -exec chmod 0755 {} +
  chown -R "$UID_G:$UID_G" "$DATA/git" "$DATA/gitea"
  chown "$UID_G:$UID_G" "$DATA"; chmod 0755 "$DATA"
  moved=0
  [ -z "${aside:-}" ] || say "the old data is kept, unencrypted, at $aside: delete it once the restore is verified (rollback until then: mv it back)"
  say "restored into $DATA. Next: docker compose up -d, then 'verify'; then rotate the rest (runbook steps 4-7)."
}

# ---------- verify (the drill's checks, on the live restore) -------------------------
do_verify() {
  local repos=0 repos_db rel head br branches missing dir n_ssh=0 key
  check_set
  container_running || die "the container $CONTAINER is not running"
  # shellcheck disable=SC2016  # the URL is expanded inside the container
  docker exec "$CONTAINER" sh -c 'curl -fsS http://127.0.0.1:3000/api/healthz >/dev/null' || die "Gitea is not healthy"
  say "ok    healthy"
  repos_db="$(python3 -I - "$DATA/gitea/gitea.db" <<'PY'
import sqlite3, sys
db = sqlite3.connect("file:%s?mode=ro" % sys.argv[1], uri=True, timeout=10)
print(db.execute("select count(*) from repository").fetchone()[0])
PY
)" || die "cannot read the repository count from the database"
  while IFS= read -r rel; do
    timeout -k 5 "$FSCK_TIMEOUT" docker exec -u git "$CONTAINER" git -C "/data/git/repositories/$rel" fsck --full >/dev/null 2>&1 \
      || die "repository damaged or fsck timed out: $rel"
    read -r head br branches < <(docker exec -u git "$CONTAINER" sh -c 'cd "/data/git/repositories/$1" &&
      h=$(git rev-parse --verify -q HEAD); rc=$?; [ "$rc" -le 1 ] || exit 3; [ -n "$h" ] || h=-;
      b=$(git symbolic-ref -q HEAD || echo -); n=$(git for-each-ref refs/heads | wc -l); echo "$h $b $n"' _ "$rel") \
      || die "cannot read the refs of $rel"
    [ -n "$head" ] || die "cannot read the refs of $rel"
    awk -v r="$rel" -v h="$head" '$2 == "repo" && $3 == r && $4 == h {f = 1} END {exit !f}' "$REFS" \
      || die "$rel: HEAD ${head:0:12} is neither before nor after the dump in gitea-refs.txt"
    if [ "$head" != "-" ]; then
      [ "$branches" -ge 1 ] || die "$rel: no branch"
      [ "$br" != "-" ] || die "$rel: HEAD does not name a branch"
    fi
    repos=$((repos + 1))
  done < <(docker exec -u git "$CONTAINER" find /data/git/repositories -mindepth 2 -maxdepth 2 -type d -name '*.git' ! -name '*.wiki.git' | sort | sed 's#^/data/git/repositories/##')
  [ "$repos" = "$repos_db" ] || die "$repos repositories on disk, $repos_db in the database"
  [ "$repos" -ge "$MIN_REPOS" ] || die "$repos repositories, at least $MIN_REPOS expected"
  missing="$(awk '$2 == "repo" {c[$3] += ($1 == "before") ? 1 : 2} END {for (r in c) if (c[r] == 3) print r}' "$REFS" \
    | while IFS= read -r rel; do docker exec -u git "$CONTAINER" test -d "/data/git/repositories/$rel" || echo "$rel"; done | tr '\n' ' ')"
  [ -z "$missing" ] || die "present before and after the dump, missing now: $missing"
  say "ok    $repos repository(ies): fsck, HEAD against gitea-refs.txt, branches, count equals the database"
  dir="$(mktemp -d)"
  # shellcheck disable=SC2064
  trap "rm -rf '$dir'" EXIT
  tar -C "$dir" -xf "$SSHTAR"
  for key in "$dir"/ssh/ssh_host_*_key.pub; do
    [ -f "$key" ] || continue
    docker exec -u 0 "$CONTAINER" cat "/data/ssh/$(basename "$key")" | cmp -s - "$key" \
      || die "the host key $(basename "$key") differs from the archived one: pinned keys will break"
    n_ssh=$((n_ssh + 1))
  done
  [ "$n_ssh" -ge 1 ] || die "no archived host key to compare"
  say "ok    $n_ssh SSH host key(s) are the archived ones"
  say "RESULT: verified. Still to do by hand: runbook steps 4-7 (tokens, runner, deployer pin, missing commits)."
}

case "$MODE" in
  restore) do_restore ;;
  verify) do_verify ;;
esac
