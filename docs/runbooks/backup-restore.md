# Runbook — restore from a backup

## Old export format tolerated until the new exporter runs (planned, not applied)

`EXPORT_STATS` is written only by the new exporter (role `node_exports`). Until node3 has run it,
the archive may lack `gitea-refs.txt`, `gitea-ssh.tar` and `EXPORT_STATS`: the backup then logs one
`WARNING: node3 still delivers the old export format` and neither fails the unit nor skips
retention for that reason. A plain `site.yml` before the Gitea upgrade leaves node3 on the old
exporter (it stops at the upgrade guard), so this is expected. Apply `sftp-mirror.yml --limit
node3-data` together with the Gitea upgrade ([gitea-upgrade](gitea-upgrade.md)). From the first
run of the new exporter on, a missing part fails the run. Offline proof:
`scripts/test-backup-parts.sh`.

## Where the backups are

| Copy | Location |
|---|---|
| Primary | node1 `/home/vpetukhov/backups/homelab-YYYYMMDD-HHMMSS.tar.gz.enc` (newest 21; pruned only by a complete run) |
| Second disk | node3 `/srv/homelab-backups/`, root only (node3 prunes copies older than 30 days, and always keeps the newest 14) |
| USB sticks | every node `/srv/usb-backup/archives/` (a stick labelled `HLBACKUP`), the newest 21 or fewer on a small stick, each with its checksum; since 2026-12-19, [below](#usb-sticks) |
| The company site's database | node3 `/srv/company-backups/company-wbss-YYYYMMDDTHHMMSSZ.dump.enc`, root only, 14 days; node4 keeps the kit's own dumps, unencrypted, in `/var/lib/wbss/backups/` (14 days; linked from the kit's `deploy/backups`). Not in node1's archive: [below](#the-company-sites-database) |
| TheBulgariaWeLost (database, files, journal of deleted accounts) | node3 `/srv/company-backups/archive-bulgaria-YYYYMMDDTHHMMSSZ.tar.enc`, root only, 14 days. Backup, drill and restore: [bulgaria-archive](bulgaria-archive.md#backup) |
| Seq's configuration (API keys with their tokens, signals, retention rules, settings, users, dashboards; no events) | node3 `/srv/company-backups/seq-config-YYYYMMDDTHHMMSSZ.seqbac.enc`, root only, 14 days; Seq's own last 7 stay on node4 in `/opt/homelab/seq/data/Backups`. Backup, drill and restore: [below](#seq) |
| WBSS Content Studio (the database and the videos; the sessions' keys and the settings) | node3 `/srv/company-backups/studio-data-YYYYMMDDTHHMMSSZ.tar.enc` and `studio-keys-YYYYMMDDTHHMMSSZ.tar.enc`, root only, 14 days; every USB stick holds the same pair in `company/`. Backup, drill and restore: [studio](studio.md#backup) |

node1 pushes each copy into the drop box `/srv/homelab-sync/data/backups/`.
`homelab-backup-intake.path` moves it out at once into `/srv/homelab-backups/`, which node1's
key cannot reach. A copy with a name the store already holds is refused
(`journalctl -u homelab-backup-intake`). An archive left in the drop box means the intake
is not running.

Nightly at 00:00 UTC (`homelab-backup.timer`, node1). node3 snapshots its own SQLite and
Gitea for the job to pull (`homelab-exports.timer`): at 23:40 UTC today; **planned, not yet
applied:** 22:30 UTC (`exports_on_calendar`), because a 20-minute window against a
30-minute timeout is too tight once real repositories exist. The pull sees a set about
1.5 h old, inside `backup_exports_max_age_hours` (6).

**Gitea exports and failure (planned, not yet applied).** A failed Gitea dump no longer
rotates `exports/current` into `previous`: `previous` is left alone, `current` becomes a
set with fresh SQLite snapshots and hard links to the last good Gitea files, plus a
`FAILED_AT` marker (UTC time and reason, no secrets). A later success removes the marker.
Two bad nights in a row therefore keep the last good zip. `backup.sh` fails the run when it
pulls a set with `FAILED_AT`, and the `exports:failed` / `exports:duration` drop-in
(`/etc/homelab-check.d/exports.sh`) alerts. The set also holds `EXPORT_STATS` (zip size
`R` in bytes, dump duration), so `R` is measured, not guessed.

**Disk budget, with R = the Gitea zip size.** node3: about 31 x R of encrypted copies
(newest 14, plus anything younger than 30 days; one a night) + 2 x R plaintext in
`exports/` + about 2 x R while a dump runs. node1: 21 x R. The zip crosses WireGuard
twice a night. Retention numbers are unchanged. If R > 2 GB the design changes: see
[gitea-restore](gitea-restore.md#when-r-grows).

There is no point-in-time recovery. After a mistake in PostgreSQL the way back is the
last nightly dump, so up to about 24 hours of changes can be lost (plan R3.10 and R8.3).

A part that cannot be read costs only itself. The job still archives and copies the rest,
logs `ERROR:` with the part's name, prunes nothing and fails the systemd unit. The same
holds for node3's exports. Check `systemctl --failed` and `journalctl -u homelab-backup`
on node1. Nothing alerts yet.

`backup.yml` makes node3 export first and then runs the job once, so it passes at any
hour. A run of `backup.sh` by hand more than 6 h after the nightly export reports stale
exports: start `homelab-exports.service` on node3 first.

## USB sticks

**State:** deployed 2026-12-19 (role `usb_backup`, `playbooks/usb-backup.yml`, in `site.yml` after
the backup). Checked live that day on all four machines: the newest archive on each stick has the
checksum of the same archive in node3's store; every stick's `SHA256SUMS` verifies; one archive
decrypted and listed from node1's stick; a pulled stick (node4's, unmounted) stopped the job with a
reason, refused a write into the empty mount point and opened the failed-unit alert, and putting it
back closed it; a prune to 5 and the copy back to 21 worked; a second run of the playbook changed
nothing. **A reboot found a fault, since fixed:** on node3's reboot (2026-12-19, 14:12 UTC) the
stick did not mount. The kernel saw it at 3.6 s, but `x-systemd.device-timeout=5s` gave up on its
by-label link before udev made it, and nothing mounted it afterwards, so the first night would
have failed. The timeout is 30 s now, and the job's own `homelab-usb-mount.service` (not
sandboxed, because a mount made inside a sandboxed unit vanishes with it) mounts a stick the boot
gave up on. Proved by unmounting node3's stick and starting the job: it mounted and copied.
Two boots with the fix in mounted the stick by themselves: node2 on 2026-12-22 and node1 on
2026-12-25. **Not yet tried:** a reboot of node3 or node4 since the fix, and the alert on a stick
that disappears between two nightly runs ([below](#usb-alerts)).

node4's stick has one more folder, `/srv/usb-backup/recovery/`, with a copy of the controller's
[recovery bundle](controller-recovery.md). It was put there by hand; the job never touches it.

Since 2026-12-31 the sticks are in node2, node3, node4 and the gateway (the Dell), which has the
one the old node1 had; both changed sticks passed the role's checks that day. Since 2027-01-02
`node1-ci`, the old node1, has a fifth one (28.8 GB, Kingston) and fetches from node3 like node2
and node4; the owner asked for it although the machine runs CI jobs
([posture](../security/posture.md)). On it the role passed, a second run changed nothing, both
checksum lists verified and the account `ci` could not read the stick. A reboot with it in and its
alerts have not been tried.

Each of the first four has one 57.7 GB Kingston stick, ext4, label `HLBACKUP`, mounted at `/srv/usb-backup`
by label (`nofail`, so a missing stick never stops a boot; the boot waits up to 30 s for a slow
one). The owner is told in the
[owner-checklist](../owner-checklist.md) not to pull one without saying so. The stick holds archives that are already encrypted. The
passphrase never goes onto it. It protects against a dead disk or a dead machine; it does **not**
protect against fire, theft or a surge through the house. The off-site copy stays open (roadmap M8).

| Machine | Copies from | At (UTC) |
|---|---|---|
| node1 | its own `~/backups/` | 01:00 |
| node3 | its own store `/srv/homelab-backups/` (and refreshes the feed first) | 01:00 |
| node2, node4, node1-ci | node3's feed `/srv/homelab-usb/feed/`, over the overlay | 01:30 |

Pull, never push: no machine can write to another's copies. node2, node4 and node1-ci log in to node3 as
`homelab-usb`, an account outside the docker and sudo groups, with a key of their own that is
limited to their overlay address and forced to `rrsync -ro` on the feed. The feed is a copy of
the newest 21 archives and their `SHA256SUMS`; the store itself stays root-only and out of that
account's reach. node3 pins its host key in `/etc/homelab/usb-backup.known_hosts` on the pullers.
The role keeps one key per overlay address in node3's list: a new key replaces the old line, and a
line for an address that no fetching machine in the inventory has is removed.

`/etc/homelab/usb-backup.sh` does, in this order, and stops at the first failure:

1. fetch the feed (pullers) and check it against its `SHA256SUMS`;
2. refuse unless the filesystem labelled `HLBACKUP` is the one mounted at `/srv/usb-backup`, is
   ext4, read-write, and takes a write. An unmounted mount point is immutable (`chattr +i`) and
   the script checks `mountpoint -q` as well, because a copy into an empty mount point lands on
   the system disk and looks like success;
3. choose N, the newest archives to keep: at most `usb_backup_keep` (21, the primary's
   `backup_keep`), and N times the largest archive within 80 % of the stick. Fewer than two is an
   error, not a smaller copy;
4. copy each missing archive to a `.part` file, flush it, read it back **from the stick** (not the
   page cache) and compare its SHA-256 with the source's, and only then give it its name;
5. read the newest archive back again on every run;
6. prune to the newest N, only after all of the above passed, and write `SHA256SUMS` for what is
   on the stick.

`/srv/usb-backup/LAST_OK` holds the time of the last complete run and the newest archive.

<a id="usb-alerts"></a>
**Alerts.** Today a stick that is missing, wrong, read-only or full makes the nightly job fail, and
the failed-unit alert of `homelab-check` reaches the phone (opened and closed on node4's stick on
2026-12-19; the loader recorded both, the owner confirms the phone). **Planned:** the drop-in
`/etc/homelab-check.d/usb.sh` is installed on every node and reports `usb:mount` (not mounted or
read-only), `usb:stale` (the newest copy is 36 h old or more) and `usb:space` (under 15 % free)
within five minutes, not at the next night. It runs once the drop-in loader of the `alerts` role
is deployed (it is part of the Gitea migration work and is not on `main` yet).

**Check:**

~~~bash
# from ansible/, every stick at once: mounted, the list verifies, space
ansible homelab -b -m shell -a 'findmnt /srv/usb-backup; cd /srv/usb-backup/archives && sha256sum -c --quiet SHA256SUMS && echo ok; cat /srv/usb-backup/LAST_OK'
ansible-playbook playbooks/usb-backup.yml      # runs the job once and asserts the stick's state
~~~

**Restore from a stick.** The archive is the same file as in [Decrypt](#decrypt): take it from
`/srv/usb-backup/archives/<archive>` instead of `~/backups`, and check it first with
`sha256sum -c --quiet SHA256SUMS` in that directory. A stick moved to another machine is mounted
by hand and read-only: `mount -o ro,noexec,nosuid,nodev LABEL=HLBACKUP /mnt`. If two sticks are in
one machine they share the label: look at `blkid` and mount by device.

**Replace or reformat a stick.** Only after the owner's exact words „форматирай флашките“ (or the
same with one machine named): `scripts/format-usb-backup-stick.sh` without arguments checks and
says what it would format, with `--format` it formats the one Kingston stick on the machine (it
refuses with two, or if one is mounted or `HLBACKUP` already exists). The project's safety hook
blocks formatting commands typed in a session; the script is the sanctioned way. Then run
`playbooks/usb-backup.yml`. **Pulling a stick:** tell Claude first; `/srv/usb-backup` is
immutable while nothing is mounted, so nothing lands on the system disk, and the job fails with
the reason until the stick is back.

**The copies with a 14-day limit** (since 2026-12-19; Content Studio's two files since 2026-12-22). The company site's database,
TheBulgariaWeLost, Seq's configuration and Studio's data and keys are not in the archive; their copies are in
`/srv/usb-backup/company/` on every stick, with their own `SHA256SUMS`. A second job
(`homelab-usb-company.timer`, `/etc/homelab/usb-backup-company.sh`) takes them from node3's
store: node3 at 01:10 UTC, the others at 01:40 from `feed/company/`, with the same read-only
key (node1 has one since then). Each copy is read back from the stick. A copy leaves the stick
14 days after the date in its name, as in the store, and **only** by that date: a store that
is empty or lost does not empty the sticks, but 14 days later no stick holds a copy. A kind
with no copy younger than 14 days fails the job. They have a passphrase of
their own (`vault_company_backup_passphrase`), not the archive's: node1 holds the archive's,
faces the Internet and keeps these copies on its stick. Copies dated before the switch on
2026-12-19 open with `vault_backup_passphrase` until they expire. Checked that day: node1's passphrase file opens none of the three new
copies on its stick, and the drill restores all three from node3's stick with the new one.
First run 2026-12-19: 40 copies, 2.6 MB per stick; restored from node3's stick by the drill.

Restore one as below, taking the file from the stick. To drill them from a stick (node3's):

~~~bash
homelab-monthly-drill -e restore_drill_company_store=/srv/usb-backup/company --tags company,bulgaria,seq
~~~

**Cost.** 21 archives of about 56 KB per stick today, 1 % of 57.7 GB; the job runs a few seconds
a night. `usb_backup_keep` and the fill limit scale it down for a smaller stick.

## Decrypt

On node1, as root (the passphrase file is there):

~~~bash
mkdir -p /root/restore && cd /root/restore
openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass file:/etc/homelab/backup.pass \
  -in /home/vpetukhov/backups/<archive> | tar -xz
ls -R
~~~

Elsewhere, the passphrase is `vault_backup_passphrase` in the ansible-vault files; feed
it with `-pass stdin` rather than putting it on a command line.

## What is inside, and how each part goes back

| File | Restore |
|---|---|
| `postgres-globals.sql` | **First**, roles and their passwords: `psql -h <primary> -U postgres -f postgres-globals.sql` |
| `postgres/<database>.dump` | One per database, listed in `postgres/databases.txt`. Into the **primary**: `createdb -h <primary> -U postgres <database>` if it is gone, then `pg_restore -h <primary> -U postgres -d <database> --clean --if-exists postgres/<database>.dump`. Archives from before 2026-11-29 hold one `postgres.dump` of `homelab` instead |
| `redis.rdb` | Stop Redis, start it with `appendonly no` and this file as `/data/dump.rdb`, then `CONFIG SET appendonly yes` — with AOF on, Redis ignores the RDB |
| `rabbitmq-definitions.json` | Copy it into the container, then `rabbitmqctl import_definitions <file>` (topology only, not messages). From a file: on standard input it waits forever |
| `node3-exports/sqlite/*` | Stop the app, copy into `~/stacks/apphost/sqlite/` on node3 |
| `node3-exports/gitea-dump.zip` | Gitea's own dump: repositories, database, `app.ini` (holds the Actions secret key). Dumped with `--skip-log --skip-index --skip-package-data` (planned; repositories, attachments and LFS stay in). Restore with [`scripts/gitea-restore.sh`](../../scripts/gitea-restore.sh) and the [gitea-restore runbook](gitea-restore.md), which also revokes the credentials a dump resurrects. By hand, into an empty `/data`: the zip's `data/` becomes `/data/gitea`, `app.ini` goes to `/data/gitea/conf/`, `repos/` to `/data/git/repositories/`; delete the copied `gitea.db` and load `gitea-db.sql` into a new one; `chown -R 1000:1000`. The drill does exactly this |
| `node3-exports/gitea-refs.txt` | Planned. Required by the backup only once `EXPORT_STATS` exists (see below). For each repository its HEAD and every branch and tag head, listed **before and after** the dump (Gitea serves writes meanwhile; the restored HEAD must be in either list). Input to the drill's and the script's checks, nothing to restore |
| `node3-exports/gitea-ssh.tar` | Planned. Gitea's SSH host keys (`/data/ssh`), which `gitea dump` does not contain; private keys. On node3 the staged set is owned by `homelab-sync` (0750), because that account's nightly pull has to read it: compromise of the sync key (node1 to node3, rrsync) yields `app.ini`, the database and these host keys, not only the zip. Unpack into `/data/ssh` as root:root 0700, or a restored Gitea invents new keys and every pinned host key (the deployer's, the devices') breaks |
| `node3-exports/EXPORT_STATS` | Planned. Zip size `R`, creation time, dump duration and result of the last run; nothing to restore |
| `node3-exports/FAILED_AT` | Present only after a failed Gitea export: the zip in the set is then the last good one, older than the date of the set |
| `mongodb.archive.gz` | The whole of node4's MongoDB with its oplog (since 2026-12-07); see [below](#mongodb) |
| `sftp-tree.tar` | Into node1's `~/stacks/edge/sftp_data/` (owner 1001:1001) |
| `etc-wireguard.tar` | node1's `/etc/wireguard` (private keys) — only when rebuilding node1 |
| `vault.snap` | Vault's Raft snapshot (since 2026-12-06), taken by the AppRole `backup` from inside the Vault container. Still sealed by Vault's barrier: it opens only with the owner's paper unseal key. Restore: [vault-init.md](vault-init.md#restore-from-a-snapshot). No snapshot while Vault is sealed, so after a restart of node1 the night's run is incomplete until the owner unseals |

Run every restore into the **current primary/master** — discover them first
(`redis-failover-and-reboots.md`), never assume node2.

Not in the archive, on purpose: LocalStack (disposable), HomeLab Pulse's SQLite on
node4 (telemetry that rebuilds itself; restore means redeploy, [pulse.md](pulse.md#data)),
and three with copies of their own: the company site's database ([below](#the-company-sites-database)),
TheBulgariaWeLost, which runs its own MongoDB ([bulgaria-archive](bulgaria-archive.md#backup)),
and Seq's configuration ([below](#seq)). Seq's events are in no backup, on purpose.

## MongoDB

Deployed on 2026-12-07 (role `mongodb`, 8.0.38). Run as root on node4, from the directory
that holds the decrypted archive. The password goes in a file,
never on the command line, and `--entrypoint` matters: the image's own drops to uid 999.

~~~bash
C=$(mktemp); read -rsp 'MongoDB root password: ' P; printf 'password: "%s"\n' "$P" > "$C"; unset P
docker run --rm --network host --entrypoint mongorestore -v "$C:/run/m.yaml:ro" -v "$PWD:/r:ro" \
  <mongodb_image from inventory/group_vars/all/images.yml> \
  --config /run/m.yaml --host 10.44.0.4 --username root --authenticationDatabase admin \
  --gzip --archive=/r/mongodb.archive.gz --nsInclude '<database>.*'
rm -f "$C"
~~~

Expect `N document(s) restored successfully. 0 document(s) failed to restore.` Add `--drop`
to replace existing collections. This one-database form was tried with MongoDB 7.0
(2026-11-24). For the whole instance at the dump's end point, leave out `--nsInclude` and
add `--oplogReplay`, into a server without users yet; the drill restores that way.

## The company site's database

Since 2026-12-07 (role `company_backup`, `playbooks/company-backup.yml`). The site's privacy
notice keeps a backup 14 days, so these copies live 14 days and stay out of node1's
archive, which keeps 30 days and more copies.

- **node4, 23:20 UTC** (`company-backup.timer`, `/usr/local/sbin/company-backup`): the kit's
  own `scripts/backup.sh` (`pg_dump` custom format, checked with `pg_restore --list`, 14
  days in `/var/lib/wbss/backups/`, linked from the kit's `deploy/backups`). The newest dump is encrypted with a passphrase of its own
  (`/etc/homelab-company-backup/passphrase`, root 0600; the same cipher as the archive),
  decrypted back and compared byte for byte, then pushed to node3.
- **node3**: node4's key logs in only as `company-drop`, only from `10.44.0.4`, and only as
  `rrsync -wo` into `/srv/company-drop/in`: it can write there and nothing else.
  `company-backup-intake.path` moves each arrival at once into `/srv/company-backups` (root,
  0700), refusing any other name, a name the store holds, links and hard links
  (`journalctl -u company-backup-intake`). On each arrival and daily at 06:00 UTC it prunes
  copies older than 14 days by the date in the name. Root on node4 can neither delete nor
  overwrite a copy that has arrived.

Check: `systemctl status company-backup` on node4; `ls /srv/company-backups` on node3. A
file left in `/srv/company-drop/in` means the intake is not running. Nothing alerts on a
missed night yet.

**Restore.** From `ansible/` on node4, the newest copy, still encrypted:

~~~bash
~/homelab/.venv/bin/ansible node3-data -b -m shell -a 'ls /srv/company-backups | tail -n 1'
~/homelab/.venv/bin/ansible node3-data -b -m fetch \
  -a 'src=/srv/company-backups/company-wbss-<stamp>.dump.enc dest=/var/tmp/ flat=true'
~~~

Then as root on node4 (the passphrase file is there; elsewhere it is
`vault_company_backup_passphrase`, fed with `-pass stdin`), in the kit's directory:

~~~bash
cd /srv/deploy/company/deploy
openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass file:/etc/homelab-company-backup/passphrase \
  -in /var/tmp/company-wbss-<stamp>.dump.enc -out backups/wbss-<stamp>.dump
chmod 600 backups/wbss-<stamp>.dump && rm /var/tmp/company-wbss-<stamp>.dump.enc
scripts/restore.sh backups/wbss-<stamp>.dump
~~~

The kit's `scripts/restore.sh` stops the sites, replaces the database, carries over the
revocations made since the dump, and leaves the recipients' site stopped until the owner
has checked what changed since (the kit's `docs/deployment.md`). On a new machine run the
kit's `scripts/deploy.sh` first. The kit's own secrets (`settings.env`) are **not** in any
backup yet: if node4's disk is lost the database comes back, but the keys it depends on
do not ([secrets-management](../security/secrets-management.md)). These steps have not been
run against the live site: the drill below proves the copy, its decryption and
`pg_restore`, and `scripts/restore.sh` is the kit's own, rehearsed in its CI (it asks before it replaces anything).

## Seq

Since 2026-12-15 (role `seq_backup`, `playbooks/seq-backup.yml`). Only Seq's configuration is
backed up: the API keys with their tokens, signals, retention rules, settings, users and
dashboards. The events are not, on purpose (the owner's decision of 2026-12-15). Seq keeps them 14
days (Debug and Verbose events 2 days).

Seq's own backup runs at 23:30 UTC into `/opt/homelab/seq/data/Backups` on node4. The last 7 stay
there, so they share node4's fate. The copy that leaves node4 is made at 23:50 UTC by
`seq-backup.timer`. It asks Seq for a fresh backup through the API with the `backup` key (System
permission only), encrypts it with the company backup's passphrase, decrypts it again to compare,
and pushes it to node3's `company-drop` account. The intake there moves it into
`/srv/company-backups` and deletes copies older than 14 days by the date in the name. An alert
fires when the newest copy is older than 26 h ([alerts](alerts.md)).

To restore, follow [seq](seq.md#restore). It needs a Seq of exactly the version that made the copy,
the storage key (`vault_seq_secret_key`) and the passphrase (on node4
`/etc/homelab-company-backup/passphrase`; elsewhere `vault_company_backup_passphrase`). After an image bump,
take a fresh copy at once (`seq-backup.yml`): a copy of the old version does not restore into the
new one.

Tested: the drill. It restores the newest copy from node3 into a throwaway Seq of the live image,
with the same restrictions and no network, and compares its keys, signals and retention rules with
the live Seq's. It checks that the admin signs in, that the automation key opens it and that a
wrong storage key is refused. The monthly timer on node4 runs it with the other drills, once the
controller's checkout has this change and `seq.yml` is in the vault. To run only this step, from
`ansible/` on node4:

~~~bash
~/homelab/.venv/bin/ansible-playbook playbooks/restore-drill.yml --tags seq
~~~

First run, 2026-12-15: restored and healthy in 17 s, 7 keys, 6 signals, 3 retention rules. Not
tested: a restore into the live instance's own data directory (stop the container, set the data
aside, restore, start). The drill proves the command in a throwaway directory, not the swap on the
live one.

## WBSS Content Studio

Since 2026-12-22 (roles `studio` and `studio_backup`, `playbooks/studio-backup.yml`). Every night at 23:00 UTC (up to five minutes later) `studio-backup.timer` on
node4 takes the lock that `studio-deploy` shares, **pauses the app** for the few seconds the copy needs, dumps the database
(`pg_dump -Fc`) and copies the media and keys volumes, and lets the app go. Two files leave node4, encrypted with the company
backup's passphrase and decrypted again to compare before they are sent: `studio-data-<UTC>.tar.enc` (the database and the
videos) and `studio-keys-<UTC>.tar.enc` (the sessions' keys and the settings, never the shop's short-lived session). They are
apart on purpose: the second opens the rest. node3's intake accepts only those names and deletes copies older than 14 days;
the sticks take them with the other 14-day copies, and an alert fires when the newest data file is over 26 hours old
([alerts](alerts.md)). A data file over 1 GiB is not sent and the job fails.

To restore, follow [studio](studio.md#backup): stop the app, put the pair back, start it, and `studio-acceptance reopen`. It needs
the passphrase (on node4 `/etc/homelab-company-backup/passphrase`; elsewhere `vault_company_backup_passphrase`). A restore into the live
database is a reset, so it waits for the owner's go-ahead.

Tested: the drill (the step `studio`). To run only this step, from `ansible/` on node4:

~~~bash
~/homelab/.venv/bin/ansible-playbook playbooks/restore-drill.yml --tags studio
~~~

First run, 2026-12-22: 12 s, four migrations, one project and one run, eight media files byte for byte, a wrong passphrase
opens nothing. Not tested: the restore on the live data.

## Drill (about monthly; an untested backup is a guess)

From `ansible/` on node4:

~~~bash
~/homelab/.venv/bin/ansible-playbook playbooks/restore-drill.yml
~~~

It takes the newest archive from **node3's copy** (the one left if node1 is lost), checks
that node1's copy has the same checksum, and restores it on node4 into throwaway
containers without a network. Nothing is written to a production service. The decrypted
data lives only in a RAM mount that cannot be swapped out. Expect one `ok` line per part
and `RESULT: everything restored`; any other result fails the play.

| Step | What passes |
|---|---|
| `archive` | newer than 26 h, decrypts, every expected part present, **no part without a step below** |
| `postgres` | the archive lists exactly the databases of the live primary; globals and every dump restore without errors; tables and rows as in each dump; the vault's password works and a wrong one does not; the replication role exists |
| `redis` | keys as in the snapshot, and still there after a restart from the AOF |
| `rabbitmq` | every archived definition is in the broker, password hashes included; the vault's password works |
| `sqlite` | `integrity_check` of every database |
| `gitea` | starts from the SQL dump and is healthy; users and repositories as in the dump; `git fsck --full` of every repository (1800 s each). **Planned:** every repository's HEAD is in `{before, after}` of `gitea-refs.txt`, has a branch and an existing default branch; repositories listed both before and after are present; `restore_drill_gitea_min_repos` (0 now, 5 after the migration); `FAILED_AT` fails the step. The RAM mount is `1.2 GiB + 3 x R` (`restore_drill_gitea_zip_mib`) and the script refuses to start unless the controller's free RAM also covers `restore_drill_ram_reserve_mib` (1536) on top of that, so the drill cannot push node4's other services into OOM; whether the repositories part may leave RAM when the archive outgrows that is the owner's decision (the knob is not enabled) |
| `ssh` | Planned. `gitea-ssh.tar` unpacks; every host key has a public half that its private key reproduces; fingerprints readable |
| `sftp` | unpacks, owned by 1001:1001 |
| `mongodb` | restores with its oplog into a throwaway server with no failed document; the root and backup users come back, the vault's root password works and a wrong one does not |
| `wireguard` | the archived private key belongs to the peer node1 uses now |
| `studio` | the newest pair from node3 (when Content Studio is switched on, `deploy_studio_enabled`) decrypts and a wrong passphrase opens nothing; it restores into a throwaway PostgreSQL and a throwaway app of the live image on a network that leads nowhere, signs in with the restored access code, lists the projects and downloads every finished run's files, comparing them with the restored files on disk; the key ring is one the live app holds, and the tables and migrations equal the live ones. Cleans up after itself |
| `vault` | Vault's own check of the snapshot (`raft snapshot inspect`: checksums, Raft index), offline. Opening it needs the paper key, so the full restore is a separate drill with the owner ([vault-init.md](vault-init.md#restore-drill-with-the-paper-key)) |

Rehearse a Gitea upgrade on the newest backup with
`-e gitea_image=<new pin> -e restore_drill_gitea_extended=false` (an archive made before
the new export has no refs or SSH files; the run says `LEGACY MODE`) and, if the new image
adds users of its own, `-e restore_drill_gitea_extra_users=N`.

A system timer on node4 runs the drill on the 25th of every month, as the controller's
account (`systemctl list-timers homelab-restore-drill.timer`; role `restore_drill_schedule`).
It runs a clean export of the local `main` branch with the git-ignored inventory linked in
(`/usr/local/bin/homelab-monthly-drill`), never the working copy. The result is in
`journalctl -u homelab-restore-drill`; a failed run is a failed unit, which `homelab-check`
sends to the phone (a reboot clears that state). By hand: `sudo systemctl start
homelab-restore-drill`. Until 2026-12-19 it was a user unit that ran whatever branch the
working copy stood on and alerted nobody.

**Last run: 2026-11-29**, through that timer's service, archive of 09:26 UTC the same day
(the new layout, two databases), everything restored in 21 s. Run again with a database
that the archive lacks (`-e restore_drill_live_databases=...`), it failed on
`postgres` and removed the decrypted data. The run of 2026-11-24 matched PostgreSQL,
RabbitMQ, SFTP and SQLite against the live counts. Two limits:

- the platform holds almost no data yet, and Redis and Gitea were empty at the source. Both
  were therefore also tried with a synthetic archive (500 keys; one user, one repository);
- the time is for 53 KB with the images already pulled, so it is not a recovery-time
  estimate for a real load.

The drill itself was tested the same day with a wrong passphrase, wrong service passwords,
a truncated and an old archive, an unknown and a missing part, damaged PostgreSQL, Redis,
SQLite and Gitea data, and a foreign WireGuard key: each one failed on the right step. A
run killed halfway cleaned up after itself; after `kill -9` the mount stays until
`umount /run/homelab-restore-drill`, and the next run refuses to start.

**2026-12-06**, archive of 10:47 UTC, the first with `vault.snap`: every step `ok`, `vault`
included (Raft index 160), in 23 s. The backup's Vault part and the drill's step were
tested first on throwaway Vaults: a sealed Vault and a wrong secret ID are reported as a
missing part, the AppRole token is revoked and no snapshot is left in the container, a
truncated snapshot fails the step, and a restored snapshot opens only with the original key.

**The company site's database** has its own step (`tasks/company.yml`, tag `company`,
`restore_drill_company: true`; alone with `--tags company`). It takes the newest copy from
node3, which must be younger than 26 h, and decrypts it straight into `pg_restore` (never
written in clear) inside a throwaway `postgres:18.6-alpine3.24` with no network and its
data in memory (`--no-owner --no-privileges --exit-on-error`). Then it asks the restored
copy and the live database the same questions: schemas, tables and the EF migrations
applied. **2026-12-07:** schemas 15/15, tables 26/26, migrations 31/31. A wrong passphrase
and a cut-off copy each failed it, and no container was left. The database is still almost
empty, so this proves the path, not a recovery time.

**2026-12-07**, the first with MongoDB: every step `ok`, `mongodb` included, both users with
their passwords. The server was still empty, so this proves the path, not a recovery time.
**TheBulgariaWeLost** has its own step too (tag `bulgaria`,
[bulgaria-archive](bulgaria-archive.md#restore-drill)). Seq's configuration has its own step too
(tag `seq`, [above](#seq)).

Not covered: rebuilding a machine. A database whose
name has other characters than letters, digits, `_` and `-` fails the backup.
