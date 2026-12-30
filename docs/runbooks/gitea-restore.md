# Runbook: restore Gitea

**Status: planned, not applied.** The script and these steps were tested against throwaway
Gitea 28.4.0 containers on node4 with a synthetic dump (two repositories, one empty). They
have not been run against node3, and the new export files (`gitea-refs.txt`, `gitea-ssh.tar`,
`EXPORT_STATS`) do not exist there until the new `node_exports` role is applied.

Replication is not a backup, and the Gitea dump is the only copy of the repositories until
GitHub stops being the second copy. The general backup layout is in
[backup-restore](backup-restore.md); this page is the Gitea-specific order of operations.

## Before you start

- Gitea's address is `10.44.0.3` (HTTP through Caddy on node1, SSH on `10.44.0.3:2223`).
  The overlay address and `/data/ssh` belong to node3. **Open decision for the owner:** if
  node3's hardware is lost, which host accepts the restore? HTTP can follow Caddy's upstream;
  the SSH URL used by the deployer and the clone URLs cannot, so they change with the host.
  Until the owner decides, this runbook assumes node3 is rebuilt.
- Know the RPO: up to 24 h. The code itself is recoverable beyond that from GitHub (while it
  is the second copy) or a node4 mirror (if one exists): step 7.
- The restore overwrites Gitea's state. The script moves an existing data directory aside
  instead of deleting it; keep that until step 8 passes.

## Steps

1. **Decrypt the newest archive on node1**, as in [backup-restore](backup-restore.md#decrypt),
   into a directory only root can read. The Gitea files are in `node3-exports/`. If node1's
   copy is lost, node3's `/srv/homelab-backups/` holds one (root only). Move the
   `node3-exports/` directory to node3 over the overlay with `rsync`, mode 0600, as root.
   Check `node3-exports/FAILED_AT`: if it exists, the zip is the last good one and older
   than the archive's date.
2. **If node3's disk is lost**, rebuild the host with Ansible first (installer, then
   `site.yml`). Only the rebuilt node3 holds `10.44.0.3`. The role creates a fresh, empty
   Gitea; stop it: `docker compose stop` in `~/stacks/gitea`.
3. **Restore the data**, dry run first (the default):
   ~~~bash
   sudo scripts/gitea-restore.sh restore --exports-dir /root/restore/node3-exports \
     --data-dir ~/stacks/gitea/gitea-data
   ~~~
   It checks that the zip is intact, that its size equals `EXPORT_STATS`, that the SSH
   archive holds host keys, that nothing is running and that the data directory is empty,
   and says what it would do. A fresh rebuild leaves a non-empty directory; add
   `--replace-existing-data` and the old one is moved to `<data-dir>.pre-restore-<time>`.
   Then repeat with `--apply`. It unpacks the dump, loads the SQL into a fresh SQLite
   database, restores `/data/ssh` (root:root 0700) so the host keys do not change, and
   **revokes every credential the dump resurrects** in the database before Gitea starts:
   API access tokens, runner registration tokens, runner credentials, deploy keys.
   Start Gitea: `docker compose up -d`.
4. **Rotate every other secret** the dump brought back; the script cannot judge these:
   - the Gitea tokens the platform uses (`homelab-provisioner`, `homelab-deployer`:
     `vault_gitea_provisioner_token`, `vault_gitea_deployer_token`): create new ones, put
     them in ansible-vault, and re-run the roles that use them;
   - the runner registration token and the runner's credential (the script already deleted
     the rows; the runner re-registers in step 5);
   - deploy keys (deleted by the script): the provisioning role creates them again;
   - webhook secrets, Actions secrets and variables, OAuth applications, users' own access
     tokens and SSH or GPG keys are data of the instance: list them and ask the owner which
     to rotate. UNVERIFIED (gate: the first real restore) whether these cover every
     credential table in the 28.4.0 schema.
5. **Re-register the runner**, if it was registered after the dump (the script removed all
   runner rows either way): the CI role's `runner` stage does it.
6. **Pin the host key again only if it changed.** With `gitea-ssh.tar` restored it must not
   have: step 8 compares the archived keys with the live ones. If they differ (the SSH
   archive was missing or older), the deployer's pinned key and the devices' `known_hosts`
   need the new key.
7. **Fetch missing commits.** Anything pushed after the dump is not in it. Compare each
   repository's heads with GitHub (or the node4 mirror) and push what is missing; `gitea-refs.txt`
   lists the heads the dump saw.
8. **Run the checks on the live restore** (read-only):
   ~~~bash
   sudo scripts/gitea-restore.sh verify --exports-dir /root/restore/node3-exports \
     --data-dir ~/stacks/gitea/gitea-data --container gitea --min-repos 5
   ~~~
   Health, `git fsck --full` of every repository, HEAD against `gitea-refs.txt`, at least
   one branch, repository count equal to the database's, and the archived SSH host keys
   equal to the live ones. `--min-repos 5` applies after the migration (planned); before it,
   use 0.

Delete the decrypted directory when done. Do not delete `<data-dir>.pre-restore-*` until
you are sure; it is an unencrypted copy of the old data (`app.ini`, SSH host keys), so delete
it once the restore is accepted.

The credential revocation removes the `deploy_key` rows together with their `public_key`
rows of type 2 (deploy keys; type values from `models/asymkey` and the live 28.4.0 schema,
checked 2026-12-10 on a throwaway container), so re-adding the same key later does not fail
with "Key already exists".

## Rollback

`--replace-existing-data` moves the previous directory aside only after the zip has unpacked.
If the unpack or the SQL load fails after that, the script puts the old directory back itself
and prints `ROLLBACK DONE` (or `ROLLBACK FAILED: run: mv '<aside>' '<data-dir>'`). After a
successful restore, to go back: stop Gitea, move the restored `gitea-data` away and the
`.pre-restore-*` directory back. The decrypted archive is untouched.

## What the checks can and cannot prove

- `gitea-refs.txt` lists HEAD and branch and tag heads before and after the dump. Gitea
  serves pushes while it dumps, so the restored HEAD is accepted if it equals either. Two
  pushes inside the window can leave an intermediate commit and fail the check once; run the
  drill again. A repository created and deleted inside the window may be reported as unknown.
- The restore drill (monthly, [backup-restore](backup-restore.md#drill-about-monthly-an-untested-backup-is-a-guess))
  runs the same checks on the newest archive in throwaway containers, so a restore is not
  the first time they run.
- Restoring a 1.22.6 dump into 28.4.0 migrates the schema at first start; the rehearsal is
  gate 0.1 of the plan. A fresh 28.4.0 database shows no extra users (checked 2026-12-10). UNVERIFIED (gate: that rehearsal): whether the migration of an older database adds any
  (`restore_drill_gitea_extra_users`).

## When R grows

R is the zip size, written nightly to `EXPORT_STATS` (`gitea_zip_bytes`) once the new export
runs (planned). node3 holds about 31 x R of encrypted copies + 2 x R plaintext + 2 x R
while a dump runs; node1 holds 21 x R on a 233 GB disk; the zip crosses WireGuard twice.
Examples: R = 1 GB is about 35 GB on node3 and 21 GB on node1; R = 5 GB is about 175 GB and
105 GB. **Trigger: R above 2 GB.** Then the design changes (do not build it before): a
`git clone --mirror` of each repository on node4 (SSD, refreshed by a timer) plus a small
database-only dump (`gitea dump --skip-repository`), with the mirror and the dump as the
restore path. Also measure the dump duration: the export alerts at 900 s
(`exports_monitor_duration_max_s`) and the unit times out at 1800 s.
