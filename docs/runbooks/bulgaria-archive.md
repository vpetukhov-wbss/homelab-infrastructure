# TheBulgariaWeLost on node4

> **Status: live since 2026-12-07, private.** It answers over WireGuard only, in the
> project's own staging mode. Its copy goes to node3 every night and was restored into a
> throwaway stack. Still open:
>
> - the first administrator with two-factor sign-in (the owner's step, below);
> - a restore onto the live stack has not been run (the drill restores into a copy);
> - nothing watches the 365-day control certificate between playbook runs (it was issued
>   on 2026-12-07).

The archive is the owner's own project in its own public repository; `bulgaria_github_repo`
in the private inventory names it, and `bulgaria_release` (role `bulgaria_archive`) pins a
commit whose CI passed. This runbook covers only how the homelab carries it.

## How it is carried

| Name | Where | Path |
|---|---|---|
| `bulgaria.<homelab_names>` | WireGuard only | node1's private listener (the homelab wildcard) → `10.44.0.4:8095` over the overlay → the project's Caddy → web, API, Media API |

- Seven containers from the project's `compose.yaml` and `compose.staging.yaml` plus the
  homelab's override: its Caddy, the web app, the API, the Media API, **its own** MongoDB
  8, OpenSearch and an SFTP file store. It does not use the platform's MongoDB.
- Only its Caddy is published, on node4's overlay address. The database (no password), the
  search engine and the file store sit on internal Docker networks.
- Its Caddy speaks plain HTTP (the overlay encrypts the hop), takes the visitor's address
  from node1 only, and answers 404 to `/internal/*`.
- Mail goes through the company site's Zoho account (the owner's choice, 2026-12-07). The
  role reads those settings from the site's live `settings.env` at each run, so a changed
  password reaches the archive with the next `bulgaria.yml`.

## Secrets

- `vault_bulgaria_secrets` in `inventory/group_vars/homelab/bulgaria.yml` (ansible-vault):
  the application's signing keys, service tokens and `AUTH_MFA_ENCRYPTION_KEY`. Without
  that last one, restored accounts cannot use their authenticator. It travels in the
  controller's [recovery bundle](controller-recovery.md).
- The SFTP keys and the private control certificate are generated once into
  `/etc/bulgaria-archive` on node4. They are not backed up; a rebuild makes new ones.

## Deploy

From `ansible/` on node4:

~~~bash
~/homelab/.venv/bin/ansible-playbook playbooks/edge.yml             # the name and its certificate
~/homelab/.venv/bin/ansible-playbook playbooks/bulgaria.yml         # builds and starts the stack
~/homelab/.venv/bin/ansible-playbook playbooks/bulgaria-backup.yml  # needs company-backup.yml first
~~~

`bulgaria.yml` ends with the project's own staging check, run through node1 over WireGuard.
It refuses a kernel on which MongoDB 8 does not start.

On a rebuild, `edge.yml` fails its check of this name because nothing answers yet: run
`bulgaria.yml`, then `edge.yml` again.

**A new release.** Take a copy first (`sudo systemctl start bulgaria-backup.service`), set
`bulgaria_release` to a commit whose CI passed, and run `bulgaria.yml`. The role refuses a
commit that changes the project's Caddyfile or Compose files until the role's own files
are compared with them and the hashes updated. To go back, set the previous commit and run
it again; if the newer release changed the database, restore the copy.

**A change to the homelab's own files** (the Compose override, the settings) needs no new
release: take the same copy and run `bulgaria.yml` again. Compose recreates only what
changed. The first such run (2026-12-11, MongoDB's health check, below) took 3 minutes
because it also rebuilt the API image, whose build cache was no longer complete. MongoDB
and the API were recreated within 12 seconds (11:17:09 to 11:17:21 UTC); the other five
containers were not touched. The role then reads the health check from the running MongoDB
container and fails if it differs from `bulgaria_mongo_healthcheck`.

**Releases so far.** `ca9082c` (2026-12-07, the first), `640bcb8` (2026-12-09: its
PR #109, the production portal's new screens; web and API code only, the project's edge
files unchanged, so the hashes stayed) and `04e4893` (2026-12-11, described after the
second). Before the second, a copy
(`archive-bulgaria-20261209T073748Z`, on node3); the run took 18 minutes, nearly all of it the
three image builds on node4's four cores, and the web, API and Media API containers were
recreated within 12 seconds (07:56:41 to 07:56:53 UTC). The project's check passed, and over
WireGuard the home page, the archive search and the web app's pages answered 200, the
private paths 404 and the administration 401. The archive does not deploy itself: a merge
into its `main` changes nothing on node4 until the pin moves and `bulgaria.yml` runs
([deploy after merge](deploy-after-merge.md)).

The third, `04e4893`, is the head of the project's PR #110 (branch
`codex/atlas-of-decades-home`), pinned before the merge at the project author's request,
once all six check runs of that commit (read from GitHub) had succeeded (12:44 UTC). It
adds the Atlas of Decades landing page at `/`, moves the Bulgarian home
page to `/bulgaria`, and records an author's consent for the archive's YouTube channel in
an optional field of MongoDB; no migration, no new dependency, and the three files that
the role hashes were identical to the pins. A copy first
(`archive-bulgaria-20261211T124440Z`, on node3). The run took 1 minute 23 seconds: the API
and web images were rebuilt on a warm cache, the Media API's image was unchanged. The
API, Media API and web containers were recreated within 18 seconds (12:45:50 to 12:46:08
UTC; the Media API's only because its image tag carries the release). MongoDB, OpenSearch,
SFTP and the edge Caddy were not touched. The project's check passed, with the same one
active alert as before (`storage_probe_stale`, above). By name over WireGuard the new
flags under `/assets/flags/` answered 200 with their sizes, the API's and the Media API's
health 200, and the private path 404; Pulse showed seven of seven running, none unhealthy.
A pin that is a pull-request head must move to a commit of `main` after the merge: a fresh
checkout fetches branches and tags, and a merged branch can be deleted.

Two things that run showed, neither caused by the new release:

- The web app's fonts (Open Sans, from Fontsource) are requested at `/media/…woff2`, a path
  the project's Caddyfile sends to the Media API, which answers 404; browsers fall back to
  their own sans-serif font. The previous release's image has the same fonts under the same
  path. The fix is the project's (the build's `media` output folder), not this role's.
- The project's check prints one active alert, `storage_probe_stale`: no administrator has
  run the storage connection check for its storage location, so it has none recorded in
  the last 24 hours (the probe that the check itself runs, an SFTP write, read and delete,
  passes). Running the check from the administration records one.

**The control certificate** (between its Caddy and the Media API): with under 30 days left
the role stops. Move `/etc/bulgaria-archive/control-tls` aside and run `bulgaria.yml`.

## The first administrator

Once, in the owner's own terminal on node4:

~~~bash
sudo bulgaria-first-admin
~~~

It asks for an e-mail address and a password (12 to 128 characters, typed twice) and runs
the project's one-time bootstrap command, which refuses once an administrator exists. Then
sign in at `https://bulgaria.<homelab_names>/login`, open `/mfa`, type the shown secret
into an authenticator app (there is no QR code), confirm with its code, and save the
recovery codes, which are shown once.

## Backup

`bulgaria-backup.timer` on node4, 23:40 UTC (up to five minutes later), role
`bulgaria_backup`:

1. The API and the Media API are frozen (`docker pause`, under a second on 2026-12-07)
   while the project's `scripts/staging-restore.sh snapshot` reads MongoDB and the files:
   the project wants both from one moment. The health check runs just before, so that the
   freeze does not raise an alert.
2. The journal of deleted accounts is added; a restore replays it.
3. The set is encrypted with the copies' own passphrase (`vault_company_backup_passphrase`), checked to decrypt byte for byte, and
   pushed to node3 into `/srv/company-backups` (root only), pruned after 14 days.
4. The run is reported to the application, whose administration shows when a copy was
   made, verified and restore-tested, and raises `backup_overdue` after 30 hours. A failed
   run is also a failed unit, which the homelab's alerts send to the phone.

Every copy is a full one: all stored files, times 14 nights, on node3 (421 GB free on
2026-12-07). Revisit this when the files reach tens of gigabytes.

## Restore drill

~~~bash
~/homelab/.venv/bin/ansible-playbook playbooks/restore-drill.yml --tags bulgaria
~~~

Takes the newest copy from node3 and restores it into a throwaway copy of the whole stack
with the project's own script, waits for its health checks, compares the number of files
and removes everything. It is part of the monthly drill. It needs about 1.5 GB of RAM more
while it runs. Last run on 2026-12-07, as part of the whole drill: 40 collections, 27
documents, 0 files, 78 s.

## Restore for real

Not yet run against the live stack; the drill performs the same restore into a copy. It
replaces the database, so it is the owner's decision.

1. From `ansible/` on node4, fetch the copy wanted (the names carry the UTC time):

   ~~~bash
   ~/homelab/.venv/bin/ansible node3-data -b -m fetch \
     -a "src=/srv/company-backups/archive-bulgaria-<stamp>.tar.enc dest=/var/tmp/ flat=true"
   ~~~

2. As root (`sudo -i`):

   ~~~bash
   install -d -m 700 /root/restore
   openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 \
     -in /var/tmp/archive-bulgaria-<stamp>.tar.enc | tar -x -C /root/restore   # asks vault_company_backup_passphrase
   cd /srv/bulgaria/checkout
   stack() { docker compose -p the-bulgaria-we-lost-staging -f compose.yaml -f compose.staging.yaml \
     -f /etc/bulgaria-archive/compose.homelab.yaml --env-file /etc/bulgaria-archive/staging.env "$@"; }
   # If the old data still runs, take the journal from it: it knows the later deletions.
   stack exec -T api npm run --silent account-deletion-journal -- export > /root/restore/account-deletions.json
   stack stop edge web api media
   stack exec -T mongo mongorestore --drop --stopOnError --archive --gzip < /root/restore/mongo.gz
   stack exec -T -u 0 sftp tar -C /home/media/archive -xpf - < /root/restore/sftp.tar
   stack run --no-deps --rm -T api sh -c 'npm run migrate >&2 && npm run --silent account-deletion-journal -- replay' \
     < /root/restore/account-deletions.json
   stack up -d --no-build --wait
   rm -rf /root/restore /var/tmp/archive-bulgaria-<stamp>.tar.enc
   ~~~

   On a rebuilt node4 there is no old data: run `bulgaria.yml` first and leave the
   `export` line out, so that the journal from the copy is used.

3. Rebuild the search index: sign in as an administrator with two-factor and follow
   "Възстановяване" in the project's `docs/operations/archive-search.md`.

## Cost on node4

Measured idle on 2026-12-07: about 1.5 GB of RAM for the seven containers, two thirds of it
OpenSearch. Their ceilings add up to 5 GB (MongoDB 1.5 GB with a 0.5 GB cache, OpenSearch
1.5 GB, Media API 1 GB, API 768 MB, the rest 128 MB each), so that a runaway part cannot
take the whole machine. Images take about 3 GB of disk.

Measured again on 2026-12-11, when Pulse's tile for `archive` read 964 MiB: OpenSearch 632
MiB, MongoDB 149, API 90, Media API 68, the other three about 28 together. The daily average
was 1169 MiB on 12-09 (the day the release was built), then 900 and 965.

CPU, from the cgroup counters over 30 s that day: 0.45 of a core for the seven containers,
0.29 of it MongoDB. The project's health check for MongoDB runs every 3 s and each run
starts `mongosh`, about 0.9 CPU-seconds. Pulse's tile for `archive` read 1.06 cores that
day because its figure is a one-second sample, which can land on such a run.

The Compose override now runs that check every 15 s, with six tries (the same 90 s before
MongoDB counts as unhealthy) and the project's 3 s pace while the container starts (it was
healthy 3.7 s after its start). After, over 30 s: 0.26 of a core for the seven (MongoDB
0.09, API 0.07, OpenSearch 0.03, SFTP 0.03, Media API 0.02, web 0.02), and the tile 0.06.

## Watching it

The homelab's health check covers every container on node4: one that stops or turns
unhealthy sends an alert. Since 2026-12-09 HomeLab Pulse shows the stack as one application,
`archive`: containers running of seven, memory, CPU and restarts, with no names, address or
content. It does not show the seven one by one (the agent takes at most eight single
containers per node, and node4 uses them for other services).

## Remove

`stack down` (the `stack` function above) stops it and keeps its data volumes.
`sudo systemctl disable --now bulgaria-backup.timer` stops the copies. Taking it out of
the platform also means removing its two lines in `playbooks/site.yml` and its name from
the edge role's private sites.
