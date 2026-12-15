# Runbook — restore from a backup

## Where the backups are

| Copy | Location |
|---|---|
| Primary | node1 `/home/vpetukhov/backups/homelab-YYYYMMDD-HHMMSS.tar.gz.enc` (newest 21; pruned only by a complete run) |
| Second disk | node3 `/srv/homelab-backups/`, root only (node3 prunes copies older than 30 days, and always keeps the newest 14) |
| The company site's database | node3 `/srv/company-backups/company-wbss-YYYYMMDDTHHMMSSZ.dump.enc`, root only, 14 days; node4 keeps the kit's own dumps, unencrypted, in `/var/lib/wbss/backups/` (14 days; linked from the kit's `deploy/backups`). Not in node1's archive: [below](#the-company-sites-database) |
| TheBulgariaWeLost (database, files, journal of deleted accounts) | node3 `/srv/company-backups/archive-bulgaria-YYYYMMDDTHHMMSSZ.tar.enc`, root only, 14 days. Backup, drill and restore: [bulgaria-archive](bulgaria-archive.md#backup) |
| Seq's configuration (API keys with their tokens, signals, retention rules, settings, users, dashboards; no events) | node3 `/srv/company-backups/seq-config-YYYYMMDDTHHMMSSZ.seqbac.enc`, root only, 14 days; Seq's own last 7 stay on node4 in `/opt/homelab/seq/data/Backups`. Backup, drill and restore: [below](#seq) |

node1 pushes each copy into the drop box `/srv/homelab-sync/data/backups/`.
`homelab-backup-intake.path` moves it out at once into `/srv/homelab-backups/`, which node1's
key cannot reach. A copy with a name the store already holds is refused
(`journalctl -u homelab-backup-intake`). An archive left in the drop box means the intake
is not running.

Nightly at 00:00 UTC (`homelab-backup.timer`, node1). node3 snapshots its own SQLite and
Gitea at 23:40 UTC (`homelab-exports.timer`) for the job to pull.

There is no point-in-time recovery. After a mistake in PostgreSQL the way back is the
last nightly dump, so up to about 24 hours of changes can be lost (plan R3.10 and R8.3).

A part that cannot be read costs only itself. The job still archives and copies the rest,
logs `ERROR:` with the part's name, prunes nothing and fails the systemd unit. The same
holds for node3's exports. Check `systemctl --failed` and `journalctl -u homelab-backup`
on node1. Nothing alerts yet.

`backup.yml` makes node3 export first and then runs the job once, so it passes at any
hour. A run of `backup.sh` by hand more than 6 h after the nightly export reports stale
exports: start `homelab-exports.service` on node3 first.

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
| `node3-exports/gitea-dump.zip` | Gitea's own dump: repositories, database, `app.ini` (holds the Actions secret key). Into an empty `/data`: the zip's `data/` becomes `/data/gitea`, `app.ini` goes to `/data/gitea/conf/`, `repos/` to `/data/git/repositories/`; delete the copied `gitea.db` and load `gitea-db.sql` into a new one; `chown -R 1000:1000`. The drill does exactly this |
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
  days in `/var/lib/wbss/backups/`, linked from the kit's `deploy/backups`). The newest dump is encrypted with the backup passphrase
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
`vault_backup_passphrase`, fed with `-pass stdin`), in the kit's directory:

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
`/etc/homelab-company-backup/passphrase`; elsewhere `vault_backup_passphrase`). After an image bump,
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
| `gitea` | starts from the SQL dump and is healthy; users and repositories as in the dump; `git fsck` of every repository |
| `sftp` | unpacks, owned by 1001:1001 |
| `mongodb` | restores with its oplog into a throwaway server with no failed document; the root and backup users come back, the vault's root password works and a wrong one does not |
| `wireguard` | the archived private key belongs to the peer node1 uses now |
| `vault` | Vault's own check of the snapshot (`raft snapshot inspect`: checksums, Raft index), offline. Opening it needs the paper key, so the full restore is a separate drill with the owner ([vault-init.md](vault-init.md#restore-drill-with-the-paper-key)) |

A user timer on node4 runs the drill on the 25th of every month
(`systemctl --user list-timers homelab-restore-drill.timer`); the result stays in
`journalctl --user -u homelab-restore-drill`.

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
