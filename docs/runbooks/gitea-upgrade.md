# Runbook - upgrade Gitea 1.22.6 to 28.4.0

**Status: planned, not applied.** The running Gitea is still the previous pin. Nothing in this
document has been run against a live host. Statements marked UNVERIFIED are live gates.

## Purpose

Move the empty Gitea on node3 (0 users, 0 repositories) from 1.22.6 straight to 28.4.0 before
any repository arrives, remove the old `act_runner` container (and with it the root Docker
socket on node3), and apply the hardening block of the `gitea` role. The CI runner that
replaces it is a different role (`ci_docker`, also planned, not applied).

The role refuses to change a running Gitea to another image unless it is started with
`-e gitea_upgrade_confirmed=true`. Without it the run stops in its first task and changes
nothing, in check mode too, whatever `--tags`, `--limit` or `--check` say. The only way past
the guard is skipping the tag `always`, and then nothing in the role changes anything either.

The stop-and-tar sequence and the start share one tag list (`gitea`, `gitea_upgrade`,
`disruptive`), so no `--tags` or `--skip-tags` choice runs one without the other. If it ever
happens, the final assertion fails the run (it does not end green) and says Gitea is down.
The new image is pulled before Gitea is stopped, so a failed pull leaves the old Gitea running.

## Preconditions

- The restore-drill rehearsal with the **28.4.0 image** against the latest Gitea dump has
  passed (it proves the direct jump 1.22.6 to 28.4.0, which is UNVERIFIED until then, and
  that 28.x adds no system or bot users that break the drill's counts).
- The digests in `inventory/group_vars/all/images.yml` (`gitea_image`, `ci_runner_image`) were
  re-read from Docker Hub on the day and still match (`docker buildx imagetools inspect
  gitea/gitea:28.4.0`; the digest of the index is the pin). Check that no newer 28.x patch
  replaces 28.4.0 and decide deliberately.
- Free space in `/srv` for a tar of `gitea-data` plus a 1 GiB margin (the role measures it and
  stops before touching anything if it does not fit).
- The Pulse collector change for the new Actions schema is ready (WP-F): until then the
  Actions panel may count wrongly after the upgrade.
- The owner's command: **"обнови Gitea"**. Gitea is unavailable for a few minutes.

## The command

From `ansible/` on node4:

~~~bash
ansible-playbook playbooks/gitea.yml --limit node3-data -e gitea_upgrade_confirmed=true
~~~

What the confirmed run does, in this order, stopping at the first failure:

| Step | Action |
|---|---|
| guard | compares the running container's image with the pin; a difference is "pending" |
| (a) | records the SSH host-key fingerprints (`gitea-data/ssh/*.pub`, and what the server presents on the overlay) next to the backup |
| (b) | checks the free space for the tar |
| (c) | stops Gitea and the old `act_runner`, tars `gitea-data` and `runner-data` into `/srv/gitea-pre-upgrade/` (directory 0700, files 0600, name with the old version and a UTC time stamp), verifies the tar with `tar -tf`, records the old image reference and ID beside it. A failure here starts the old Gitea again and stops |
| (d) | `docker rm -f act_runner`, removes `runner-data` (only after the tar was verified) |
| (e) | writes the compose file (validated with `docker compose config -q`), `up -d gitea` with the new image, waits for `/api/healthz` |
| (f) | asserts the effective state (below) |

A second run on the same version changes nothing, needs no confirmation and takes no tar.
If the container is removed by hand while data exists, or data is restored onto a rebuilt
node, the guard asks for the same confirmation (it cannot know which version wrote the data).

## Dry run

`ansible-playbook playbooks/gitea.yml --limit node3-data --check` without the confirmation
stops at the guard and prints nothing useful. The plan of a confirmed upgrade is printed by
`--check -e gitea_upgrade_confirmed=true` (check mode takes no tar and changes nothing; the
debug task of `upgrade.yml` lists what would happen).

## Order relative to the backup and the exports (planned, not applied)

A plain `site.yml` run before this upgrade stops node3 at the guard (1.22.6 against the
28.4.0 pin), so node3 drops out of the later plays and keeps the OLD exports script. That is
expected and harmless: the nightly backup on node1 tolerates the old export format (it
logs one WARNING that names the missing parts and does not fail). To end the warning, apply
the new exporter together with the upgrade:

~~~bash
ansible-playbook playbooks/gitea.yml --limit node3-data -e gitea_upgrade_confirmed=true
ansible-playbook playbooks/sftp-mirror.yml --limit node3-data     # installs the new export script and its timer
~~~

Once `exports/current/EXPORT_STATS` exists, the backup requires `gitea-refs.txt`,
`gitea-ssh.tar` and `EXPORT_STATS` and fails the run when one is missing. The restore drill
needs the new parts too (`restore_drill_gitea_extended: true`): on an archive made before
the new exporter has run, run it with `-e restore_drill_gitea_extended=false`.

## Verification

The run asserts these itself and fails otherwise; the hand checks are what it cannot see.

| Check | Where |
|---|---|
| `gitea --version` is 28.4.0 | `docker exec -u git gitea gitea --version` |
| the container runs the pinned image | `docker inspect gitea --format '{{.Config.Image}}'` |
| every hardening key of `gitea_hardening` is in `gitea-data/gitea/conf/app.ini` with the expected value | role defaults |
| `/api/healthz` is 200, status pass, exactly one `database:ping` and one `cache:ping` | the shape the Pulse collector requires; seen on 28.4.0 on node4 |
| ports 3000 and 2223 listen on the overlay address only | `ss -ltnH` |
| no `act_runner` container; no `docker.sock` mount in Gitea | `docker ps -a`, `docker inspect` |
| memory and memory+swap limits are both 768 MiB | `docker inspect` |
| the SSH host-key fingerprints equal the recorded ones | files and served keys |

By hand, in addition:

- `https://git.<names>/` loads over WireGuard and asks for a sign-in; with registration off.
- `ssh-keyscan -p 2223 <node3 overlay>` shows the recorded fingerprints (they are in
  `/srv/gitea-pre-upgrade/*.ssh-fingerprints.txt`).
- `journalctl`/`docker logs gitea` carries no warning about an unknown or removed key
  (UNVERIFIED on the real `app.ini`: the live file was written by 1.22.6).
- `docker stats --no-stream gitea` stays under the 768 MiB ceiling.

Stale keys: a key dropped from compose stays in `app.ini`. After this upgrade
`[server] DOMAIN` stays there with the old value; 28.4.0 does not read it (the host comes from
`ROOT_URL`), so it is harmless. Nothing else is removed.

## Rollback

**Valid only while the instance is empty.** 28.x migrates the SQLite database forward only:
after a real repository or user exists, the older image can no longer open the data, and a
`gitea dump` is not a rollback. In that case the way back is the tar of the day of the
upgrade, and everything written since is lost.

1. Stop Gitea: `cd ~/stacks/gitea && docker compose stop gitea` (or `docker rm -f gitea`).
2. Restore the data from the tar named in `/srv/gitea-pre-upgrade/` (root; the file
   `<name>.image.txt` beside it has the old image reference and ID):
   `sudo mv ~/stacks/gitea/gitea-data ~/stacks/gitea/gitea-data.post-upgrade-$(date +%s) && sudo tar -C ~/stacks/gitea --numeric-owner -xpf /srv/gitea-pre-upgrade/<name>.tar`
   (the post-upgrade directory is moved aside, never deleted: it holds everything written since
   the upgrade, including the first administrator account of step 0.2; it is a plaintext copy
   of `app.ini` and the SSH host keys, so delete it with `shred`/`rm -rf` once the rollback is
   accepted)
   (a `runner-data` directory comes back too; it is not used).
3. Put the old pin back in `inventory/group_vars/all/images.yml` (`gitea_image`, the old
   `act_runner` image is no longer defined and a rollback to it also re-adds the root
   socket: do not unless that is the explicit decision), and run the playbook with
   `-e gitea_upgrade_confirmed=true`: the guard sees a pending change in the other
   direction and takes a new tar first.
4. The compose file no longer has `act_runner`; Gitea alone is restored.

**A run that dies after the stop** (a killed controller, a failure in the orphan or
runner-data removal, a compose validation error): the tar is taken and verified before step
(d), and `gitea-data` is untouched until step (e), so the old Gitea can be brought back with
`docker start gitea` on node3 (the old runner is only retired in step (d); `docker start
act_runner` if it was already stopped and you want it back). Check `docker ps`, then rerun
the same command. Only the rescue inside the tar block restarts Gitea by itself.

Failed `up` in step (e): the tar already exists. Gitea is stopped; do not wipe anything. Read
`docker logs gitea`, fix, rerun the same command (it tars again, which is harmless).

## What the owner does afterwards (plan step 0.2)

- Create the first administrator in your own window with `scripts/gitea-first-admin.sh`;
  TOTP and recovery codes on paper; SSH keys of the work computer and node4.
- In the web UI under Administration, Runners: delete the row of the old global runner
  (otherwise Pulse sees a runner that is offline forever, and its global label
  `ubuntu-latest` could match jobs of the organisation if that container ever came back).
- After the organisation exists: in the organisation's Actions settings set the job token to
  "Restricted" and switch off access between repositories. There is no `app.ini` key for
  these two; a `git push` with a job's `GITEA_TOKEN` must fail (planned probe).

## Notes on what is not proven

- UNVERIFIED (gate: the restore-drill rehearsal): the direct jump from 1.22.6.
- UNVERIFIED (gate: first real migration): `migrations.ALLOWED_HOST_LIST` with
  `EGRESS_MODE=strict` is a pilot set (`github.com`, `api.github.com`,
  `*.githubusercontent.com`); a migration that needs another host fails visibly and the
  list is changed in the role defaults.
- `security.DISABLE_WEBHOOKS=true` disables all webhooks. Anything that is planned to use
  one must be told.
- `/srv/gitea-pre-upgrade/*.tar` is an unencrypted copy of the Gitea data (`app.ini` with
  SECRET_KEY, INTERNAL_TOKEN and JWT secret, the SSH host private keys, the old runner
  registration). It is root-only (0700/0600) and not covered by the nightly encrypted backup.
  Retention: **delete it on acceptance** of the upgrade (step "verify" passed and the
  rollback window is over), and in any case before the first real repository is migrated:
  `sudo shred -u /srv/gitea-pre-upgrade/*.tar` (then remove the `.txt` files). Until then it
  is a plaintext secret copy that `docs/security/posture.md` should name.
