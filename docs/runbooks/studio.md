# Runbook: WBSS Content Studio

**State:** installed on node4 on 2026-12-22 (roles `studio` and `studio_backup`, playbooks `studio.yml` and
`studio-backup.yml`) at the release `cc19596` of the private repository (its REL-00, #131). It answers at
`https://studio.homelab.<domain>/produce`, only from the overlay and the owner's devices. Checked along the owner's
path on the same day: sign-in, a saved project and four test videos in simulation mode, the files and the session
surviving a recreate, an encrypted backup restored by the drill, and the way back of a failed release (below,
[Tested](#tested-2026-12-22)). **Not tested:** a reboot of node4. **Not done:** the real recording (ElevenLabs and
CakeShop settings, [Real recording](#real-recording)).

**2026-12-29, evening:** release `03d2f45` is live: the backend and the client now come from the one private repository
(a signed commit with the tree of `a86f152`, its #162). The client's code is the same as in `44a1a4e`; what changed is
where it is built from ([Tested](#tested-2026-12-29-the-single-repository)). It is also the pin a new machine starts from.

**2026-12-29:** the first release through GitHub is live: `44a1a4e`, a signed commit with the tree of `9118c5c` (the
private repository's #132, the admin page for the integrations; web client `248b1e9`). It went from the push to running in
about ten minutes, the switch itself took 12 s, and the session, the project, the four test videos and the database survived
it ([Tested (2026-12-29)](#tested-2026-12-29)).

**2026-12-28:** the [egress guard](#egress-guard) is deployed and was tested along the attacker's path: the containers can no
longer open the overlay, the LAN or node4's own addresses. The deployer refused `9118c5c` (GitHub's merge carries no SSH
signature); its signed release `44a1a4e` followed on 2026-12-29 ([Releasing](#releasing)). Applying the guard the first
time failed and took Studio down for about six minutes; what happened, and what stops it from happening again, is in
[Tested (2026-12-28)](#tested-2026-12-28).

The owner's brief was a real deployment with no real CakeShop order and no ElevenLabs credit. None was made: every
run so far was in simulation mode with the project's local voice.

## What it is and where it runs

One private repository has both parts (since 2026-12-29, its ADR 0009): the ASP.NET Core backend in `src/server/` and the
Angular client in `client/`. `build-image.sh` takes both from the same commit, so the image has one revision and the build
reads nothing from another repository. They are one program on port 8080 in the container, with a Playwright and FFmpeg
video runner inside it, and its own PostgreSQL 17. One owner, one worker; the project's own `docs/operations/pilot.md` is
the contract this deployment follows. Until then the client came from the public repository `wbss-content-studio-web` at a
pinned commit; nothing here uses that repository any more.

It runs on node4 because that is the only machine with the memory and an SSD for it: the three servers have 2 cores,
about 3 GB and spinning disks, and a Chromium render does not fit there ([PROJECT-CONTEXT §2](../PROJECT-CONTEXT.md)).
node4 is a laptop on Wi-Fi, so while it is down Studio is down; there is no standby and no HA is claimed.

| Part | Where | Notes |
|---|---|---|
| app, container `wbss-content-studio-studio-1` | node4, Compose project `wbss-content-studio` in `/srv/studio` | image `wbss-content-studio:git-<commit>`, built on node4; user `app` (not root), `cap_drop: ALL`, `no-new-privileges`, 2 CPUs, 2048 MiB with swap off, 1024 pids, no core dump |
| database, `wbss-content-studio-db-1` | same project | PostgreSQL 17.12 (the official image, digest-pinned by the project); 1 CPU, 512 MiB with swap off, 256 pids. It publishes **no port**. The project's compose file gives it no `cap_drop` or `no-new-privileges` ([Known gaps](#known-gaps)) |
| volumes | Docker volumes of that project | `studio-data` (PostgreSQL), `studio-media` (the videos, `/var/lib/wbss`), `studio-keys` (the ASP.NET Data Protection keys: they open every session) |
| settings | `/srv/studio` (root, 0700): `.env`, `db.env`, `login.env`, `private/` | made once by the project's own `init.sh`; the access code and the database password are in `login.env` and `db.env` and nowhere else. **Nothing reads `login.env` but the owner** |
| clean checkout | `/srv/deploy/studio`, root's clone through a read-only deploy key | what the deployer moves; the build and the compose file come from it |
| tools | `/usr/local/sbin/studio-build`, `studio-deploy`, `studio-acceptance`; ceilings in `/etc/studio/compose.override.yaml` and `buildkitd.toml` | all from the role |
| state | `/var/lib/studio`: `releases` (the journal), `lock`, `pre-upgrade/` (the last 3 dumps), `last-up.log`, `last-failure.log` | root, 0700 |
| the name | `studio.homelab.<domain>` → node1's Caddy, private listener | `edge_homelab_private_sites`; not on the public listener, not on port 80 |

Image and tag: `wbss-content-studio:git-<full commit>` is the project's own convention. Pulse's Docker probe reads
only a hexadecimal tag or a numeric one, so the App container's own version field stays empty on its page; the commit
is shown by the release record (below) instead.

## Reaching it

| Source | Destination | Purpose | Protocol | Scope |
|---|---|---|---|---|
| the owner's browser on a device on `wg1` (`10.44.1.0/24`) or a server | node1 `10.44.0.1:443`, name `studio.homelab.<domain>` | the sign-in page and the API | HTTPS, certificate of the private wildcard | the private listener serves the overlay only; the public listener aborts the name |
| node1's Caddy `10.44.0.1` | node4 `10.44.0.4:5187` → container 8080 | the proxied request | HTTP over `wg1` | **overlay guard**: every other source on `wg1` is dropped for this port (`overlay_guard_port_sources`); the app itself admits only that peer and only the exact `Host` (its second boundary) |
| the app | `db:5432` | its database | PostgreSQL on the project's own Compose network | nothing is published |
| the app (its browser, the speech and shop calls) | the Internet; **not** the overlay, the LAN or node4's own addresses | the speech provider's API, the test shop's pages and API | HTTPS | the [egress guard](#egress-guard) rejects the private ranges |
| node4 (root) | `github.com:22` | the read-only fetch of the private repository | SSH, host keys pinned for root | outbound only |
| node4 (the builder) | package and container registries | a build downloads packages and base images | HTTPS | outbound only, while a build runs |
| node4 (`studio-backup`) | node3 `10.44.0.3`, the company drop box | the nightly copy | rsync over SSH | the box that already exists; no new port |

No ufw rule was added: Docker's publishing bypasses ufw, so what keeps the port private is the bind address and the
guard. Along the attacker's path (2026-12-22): node3 asking `10.44.0.4:5187` over `wg1` got no answer while its control,
`:8095`, answered 200; a LAN route from node3 to node4 got no answer for both ports, and the guard's drop counter rose
from 6 to 9; node1 asking the bare overlay address got 400 (the second boundary), and by name through Caddy, 200.
`security.yml` ran on node4 only, after arming the 20-minute `homelab-firewall-rollback` timer, which was cancelled
once the checks passed; ufw and Fail2Ban were active and `sshd -T` unchanged.

`scripts/probe-as-device.sh` from `10.44.1.250` (a device range address) passed 25 of 25, among them "studio by name:
certificate valid, 200". The edge role also checked the name resolves to `10.44.0.1`, answers over the overlay and is
not served on the public listener's 443 or 80.

## Egress guard

**Deployed 2026-12-28** (role `studio`, `tasks/egress.yml`). The app runs a headless Chromium that loads the shop's pages, and a
page it renders can make the browser connect inward. Measured on 2026-12-28 from inside the app container (user `app`, no
capability), before the guard: node1's Caddy, node3's PostgreSQL, node2's Redis, node4's own sshd on the overlay, the bridge and
the LAN address, and the router all opened. The overlay guard lets every Compose bridge through on purpose (`br-+`) and ufw opens
node4's sshd to any source, so only passwords and logins stood in the way.

| Part | What |
|---|---|
| program | `/usr/local/sbin/studio-egress` (`apply`, `check`, `probe`, `remove`; root) |
| units | `homelab-studio-egress.service` puts the rules back at every boot and whenever Docker restarts (`PartOf=docker.service`); `homelab-studio-egress-check.timer` rechecks every two minutes and fails its unit once if anything had to be put back, which `homelab-check` turns into the usual alert |
| forward path | `DOCKER-USER` sends traffic **from the project's bridge** to the chain `HOMELAB-STUDIO-EGRESS`: to the same bridge, and replies to what came in (conntrack), pass; `0.0.0.0/8`, `10/8`, `100.64/10`, `127/8`, `169.254/16`, `172.16/12`, `192.168/16` and `224/3` are **rejected** (ICMP admin-prohibited, so a page fails at once and nothing hangs); a private DNS server of the host stays reachable on port 53; the rest, the Internet, goes as before |
| input path | `INPUT` sends traffic from the bridge to node4's own addresses to `HOMELAB-STUDIO-INPUT`: replies only, the rest rejected |
| what still works | the database (the same bridge), DNS through Docker's resolver, HTTPS to the speech provider and to the shop, and node1's Caddy reaching the app through Docker's NAT (the app's replies are established traffic) |
| the bridge | **asked of Docker every time** (`br-` and the first 12 characters of the network's id), never pinned. The rules are written atomically per chain (`iptables-restore --noflush`); exactly one jump into each chain; the jumps of an old bridge are removed once the new one is in place. A recreated network gets a new bridge: the next recheck moves the jumps and fails once |
| ports and cost | none opened or published: the guard only refuses. A few firewall rules and a check every two minutes: no CPU or memory worth counting |

**Check it** (root, on node4): `studio-egress check` exits 1, and puts things right, if a jump or a rule is missing or doubled.
`studio-egress probe` goes along the attacker's path: from **inside** the app container it tries the other servers' sshd over the
overlay, node1's Caddy, node4's sshd on the overlay, LAN and bridge addresses and the router, each against a control from node4
itself (a target that is down for everybody proves nothing and is not counted), and then what must still work: the database, DNS and
HTTPS to the speech provider. The playbook runs it and fails if the guard does not hold or if something the app needs broke.

**Rollback:** `systemctl disable --now homelab-studio-egress-check.timer homelab-studio-egress.service` (stopping the service runs
`studio-egress remove`: the jumps and the chains), or `studio-egress remove` by hand. Nothing else changes.

**Why the bridge's name is not pinned.** The first version pinned it in the compose override (`com.docker.network.bridge.name`),
so that the rules could exist before the network does. A changed network option makes Compose recreate the network and **only stop
and start the containers**; started again, the database container had lost its service-name alias, `db` no longer resolved, the
app crashed in a loop, and `studio-deploy`'s own way back, which restores the old option and so recreates the network once more,
ended the same way (2026-12-28; Studio was down from 18:21:53 to 18:27:46 UTC). Reproduced on a scratch project (Docker 29.10.0,
Compose 5.8.0): after the option is added, a plain `up -d` leaves `aliases=[]` and the sibling container cannot resolve `db`; after
it is removed again, the same; `up -d --force-recreate` gives `aliases=[<name> db]` and the name resolves, in both directions.
Hence: nothing in the role touches the network's options, and the way back of `studio-deploy` recreates the containers fresh. A
release that changes the compose file's network section (the file is pinned by hash and read before it is accepted) would need
`--force-recreate` in the forward switch too: today only the way back has it.

## Cost

Measured on node4 on 2026-12-22, against [PROJECT-CONTEXT §2](../PROJECT-CONTEXT.md):

| | |
|---|---|
| idle | app about 95 MiB and 0.03 core, database about 26 MiB (121 MiB together, as Pulse shows); nothing resident for the builder |
| a render (four 45-second videos in simulation mode, 102 s) | app peak 769 MiB of its 2048, database peak 83 MiB of 512; about a second of CPU throttling; no swap, no OOM |
| the image | 1.26 GB on disk; BuildKit's own cache stays on disk in the builder's volume: 3.7 GB (kept to at most 6 GB) |
| a build | about 5 minutes the first time, in a BuildKit of its own that has a ceiling (2500 MiB, low CPU weight, a quota of two CPUs, one build step at a time, no swap); its peak was 1.7 GB and the other services stayed healthy. The builder stops when the build ends |
| data | the media volume 4.8 MB, the database 47 MB, the keys 8 KB after the first test run; node4's root had 172 GB free of 231 GB |
| the nightly copy | 4 to 5 s; 5.0 MB for the data file and 31 KB for the keys file |

The first video render is what to watch: every run adds about 5 MB of media, and the copy refuses to send a data file
over 1 GiB ([Backup](#backup)).

## Deploy

**First installation** (done 2026-12-22), in this order:

1. `playbooks/deploy-after-merge.yml` once, so that root's SSH knows GitHub's host keys.
2. `playbooks/studio.yml`. The first run makes root's deploy key and **stops** until GitHub accepts it: the owner adds
   the printed public key in the browser at the private repository's Settings, Deploy keys, **without** write access.
   The next run clones the pinned release, builds the image (about five minutes), runs the project's `init.sh` and starts the
   stack.
3. `playbooks/security.yml --limit node4-laptop` for the guard's rule, with the firewall rollback timer armed first
   ([firewall-with-rollback](firewall-with-rollback.md)); `playbooks/edge.yml` for the name (it restarts Caddy, so every
   name drops for a few seconds; the owner's go-ahead first); `playbooks/company-backup.yml` (the intake must accept
   Studio's file names) and `playbooks/studio-backup.yml`; the drill below.
4. Set `deploy_studio_enabled: true` in `inventory/hosts.yml` once a release and a rollback have been shown to work,
   then `playbooks/deploy-after-merge.yml`: the deployer starts to look at the private repository's `main`. It is the same
   switch that adds Studio's backup to the alerts, to the USB sticks and to the monthly drill.

A machine built from scratch follows `playbooks/site.yml`: Studio before the edge (the edge checks each private name through
its upstream) with its own check through the edge off, and again after it, with the check on.

**What `studio-deploy` does** for the first installation and every later release (the same program, run by the playbook and by
the deployer; see its header):

1. builds the image of the checkout's commit if node4 has none (`studio-build`: the project's `build-image.sh` from Git,
   under the ceiling; no Node.js or .NET SDK on the host), and checks the image carries that commit as its revision label;
2. refuses a compose file that is not the reviewed one (`studio_compose_sha256` in `inventory/group_vars/all/studio.yml`);
3. waits until no run is going (20 minutes at most);
4. stops the app, dumps the database (`pg_dump -Fc`), reads the dump back (`pg_restore --list`), keeps the last 3;
5. starts the new image and waits for the app to be healthy, for the running image to carry the commit, for
   `/health/ready` inside the container and for the way through node1's Caddy;
6. on a failure puts the old files and image back and starts the old containers fresh (`--force-recreate`:
   [why](#egress-guard)); when the new release had changed the database (the migrations
   differ) and the old release is not healthy on it, it restores the dump. It always ends with an error, so the deployer
   refuses the commit.

Every outcome is a line in `/var/lib/studio/releases`. The journal also holds three lines of 2026-12-22 07:22 to 07:25 from
the rollback tests below, with commits that were never in the repository.

**A release that changes `infra/homelab/compose.yaml`** is refused until the owner has read the change: it decides what is
published and with what restrictions. `git -C /srv/deploy/studio diff <old>..<new> -- infra/homelab/compose.yaml`, then
set the new `sha256sum` in `studio_compose_sha256` and run `playbooks/studio.yml`; the deployer takes the commit again on its
next look after `sudo rm /var/lib/homelab-deploy/studio/refused`.

**By hand** (the deployer's timer is the other caller; stop it for the run, `systemctl stop homelab-deploy@studio.timer`):

~~~bash
sudo bash -c 'cd /srv/deploy/studio && git fetch -q && git checkout --detach <full commit> && /usr/local/sbin/studio-deploy'
~~~

**Check the running app along the owner's path**, from node4: `studio-acceptance begin --demo` (sign in through the edge,
save a project, run the simulation, download the files) and later `studio-acceptance reopen` (the session, the project and
the files are still there). Around a release, `settings-save` before and `settings-compare` after show that the integration
settings did not change; both only read. `integrations` tests the admin page's writes by **saving the default shop over
what is there**: not once the owner has saved real settings. All read the access code from `login.env` themselves and print
none.

## Releasing

The deployer takes a commit of the private repository's `main` only if it descends from the one running, carries an SSH
signature of the release key, and its three workflows (`server.yml`, `homelab.yml` and, since the client moved in, `web.yml`) have a green push run for that exact
commit ([deploy-after-merge](deploy-after-merge.md#what-a-commit-must-be)). The repository's own merges are made in
GitHub's page, which signs them itself, and the deployer refuses those. So a release is a **signed commit with the tree of
`main`'s tip on top of it**, pushed to `main`, and then CI runs on it again:

~~~bash
cd ~/Projects/homelab-infrastructure
scripts/studio-release.sh setup      # once: makes ~/.ssh/github-studio-release, prints its PUBLIC half
# in the browser, not the terminal: add that key to the private repository (Settings, Deploy keys), with write access
scripts/studio-release.sh release    # shows what goes live, asks, signs, checks the signature, pushes
~~~

The script reads the repository's name from the deployer's own settings, so it is in no file of this repository. It refuses a
tip that does not descend from the running commit and never pushes with force. Tested against a local origin with the real
release key (it signs, the deployer's `allowed_signers` accepts the commit, a tip that is already signed is left alone, a
running commit that is not an ancestor is refused, a bad name is refused), and against GitHub on 2026-12-29: `44a1a4e`
(3 commits, 24 files, no change to `compose.yaml`, no new migration) was pushed at 13:23 UTC, CI passed, and node4 built
it in two and a half minutes and switched at 13:33.

Then, within about five minutes of CI turning green, node4 builds the image (about six minutes, even for a commit with the
same tree: the revision label is the commit), waits for an idle moment, dumps the database and switches.

~~~bash
systemctl list-timers 'homelab-deploy@studio*'
journalctl -u homelab-deploy@studio -n 20 --no-pager
cat /var/lib/homelab-deploy/studio/status
tail -5 /var/lib/studio/releases
~~~

The write key lets whoever holds it push to the private repository's `main`; the release key still has to sign the
commit, and CI has to pass, before anything deploys. Both keys are in the owner's account on node4, without a
passphrase, as the release key already is: any process of that account can sign and push, which is no more than that
account can do already ([posture](../security/posture.md#content-studio)).

## Backup

`studio-backup.timer` runs at 23:00 UTC on node4, up to five minutes later by a random delay (the first of its jobs, before the company's at 23:20). It takes the same lock
as `studio-deploy`, waits until no run is going (30 minutes at most, then fails), **pauses the app** for the seconds it takes
to dump the database and copy the two volumes, and lets it go. Two files go through the company backup's drop box to node3,
encrypted with that backup's passphrase, each decrypted again and compared before it is sent:

| File | Holds |
|---|---|
| `studio-data-<UTC>.tar.enc` | the database (`pg_dump -Fc`) and the media volume (the videos) |
| `studio-keys-<UTC>.tar.enc` | the Data Protection keys and the settings: `.env`, `db.env`, `login.env`, the compose files, `private/production.json` when it exists. **Never** `private/storage-state.json`: that is the shop's short-lived session |

The keys and settings are apart from the data on purpose: they open the rest. node3 keeps both 14 days in
`/srv/company-backups` (root, out of node4's reach), and every USB stick holds the same copies in `company/`
(`usb_backup`, since 2026-12-22). A data file over `studio_backup_max_data_mib` (1024) is not sent and the job fails: the
store and every stick keep 14 days of them. An alert fires when the newest `studio-data-*` is over 26 hours old, and a failed
`studio-backup.service` is a failed unit. The container check of the alerts also reports the app **paused** if its five-minute
sample falls inside the few seconds of the nightly pause, and then "recovered"; TheBulgariaWeLost's copy does the same.

A copy is not a backup until it is restored. **The monthly drill** (`restore-drill.yml`, `--tags studio` alone) decrypts the
newest pair, checks that a wrong passphrase opens nothing, and restores them into a throwaway PostgreSQL and a throwaway app
of the live image on a Docker network that leads nowhere (`--internal`, `10.99.77.0/24`). It signs in with the restored
access code, lists the projects and downloads every finished run's files, comparing them with the restored files on disk; the
key ring must be one the live one holds, and the tables and migrations must equal the live ones. It cleans everything up.
First run 2026-12-22: 12 s; four migrations; the counts equal; the restored app admitted the restored code; one project, one
run, eight files byte for byte; nothing left behind.

**Restoring for real** (rehearsed by the drill on throwaway containers; **not run on the live data**, which would be a
reset: the owner's go-ahead first, with the impact stated, and the app stopped):

~~~bash
# as root on node4; the pair of one stamp from node3's /srv/company-backups or a stick's company/
cd /srv/studio && docker compose stop studio
w=$(mktemp -d /var/tmp/studio-restore.XXXXXX) && cd "$w"
for f in studio-data-<UTC> studio-keys-<UTC>; do
  openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass file:/etc/homelab-company-backup/passphrase -in "$f.tar.enc" | tar -x
done                                            # studio.dump media.tar keys.tar config.tar
docker exec wbss-content-studio-db-1 dropdb -U studio --force --if-exists studio
docker exec wbss-content-studio-db-1 createdb -U studio studio
docker exec -i wbss-content-studio-db-1 pg_restore -U studio -d studio --no-owner --exit-on-error < studio.dump
# media and keys: into the volumes' directories (docker volume inspect), keeping numeric owners
tar --numeric-owner -xf media.tar -C "$(docker volume inspect -f '{{.Mountpoint}}' wbss-content-studio_studio-media)"
tar --numeric-owner -xf keys.tar  -C "$(docker volume inspect -f '{{.Mountpoint}}' wbss-content-studio_studio-keys)"
# config.tar holds the settings of that day; unpack it into /srv/studio only if they are lost
cd /srv/studio && docker compose up -d --wait && studio-acceptance reopen
~~~

If node4 is lost, the passphrase is in the owner's recovery bundle and vault ([secrets-management](../security/secrets-management.md));
the installation is `studio.yml` again, and then this restore over the fresh installation (same project name and volumes).

## First login

Over WireGuard, open `https://studio.homelab.<domain>/produce`. The access code is the generated line of `/srv/studio/login.env`:
**the owner reads it in their own terminal** (`sudo cat /srv/studio/login.env`), never through an AI tool, a log or a chat. Copy the
whole line into "Код за достъп" and press "Влез в студиото". There is no sign-up and no second account. The code is the only
credential, so it is stored only in `login.env` and, encrypted, in the keys file of the backup.

Simulation mode needs nothing else: "Симулация → Създай пробни видеа" makes the four test videos (BG and EN, 16:9 and 9:16)
with the project's local voice, and the downloads are in "Резултати".

## Real recording

**Not done, and not needed to accept the infrastructure.** Since `44a1a4e` the settings are made in the browser, over
WireGuard, at `/admin/integrations` (**Интеграции**), and kept in a protected file in the media volume, encrypted with the key
ring in the keys volume: the backup carries both. The project's `infra/local/START-BG.md` section 4 is the guide. In this
order, all of it the owner's:

1. A separate test shop for CakeShop Commerce, isolated from real customers, payments, messages and production, that sends
   the `x-wbss-stage` header, with a test account that has the role **Shopkeeper** only and a second factor. Studio refuses
   the shared staging and refuses a seller login until isolation is confirmed.
2. In ElevenLabs a restricted API key (Text to Speech and Voices read, with a credit limit).
3. In Studio, within 15 minutes of signing in: the shop's address and the test product, **Запази магазина**, **Провери
   магазина**; the isolation box only once the isolation is confirmed independently; the shopkeeper's login and its six-digit
   code; the key, **Зареди гласовете**, a voice for BG and one for EN, **Провери и запази**.
4. **Създай видео → Тестов магазин → Провери връзките.** A restart of Studio ends the shop session: log in to the shop again.

**The older way**, from the project's `docs/operations/pilot.md`, is only for a build without the page: a helper on a trusted
computer with a browser (`infra/homelab/prepare-connect.py`, Python 3.12 and Playwright 1.62.0) writes `production.json` and
`storage-state.json`, and only those two files go to `/srv/studio/private/` over SSH or SFTP, readable by the app's user
(`setfacl -m "u:$uid:r"`), then `docker compose restart studio` with no run going. A setting made on the page overrides those
files, and disconnecting a provider on the page blocks them too. The backup leaves `storage-state.json` out on purpose.

The first paid capture is the owner's decision at the page ("Запиши и озвучи"): it confirms a test order and speech
credits. Nothing in this deployment starts one.

## Pulse and alerts

HomeLab Pulse shows Studio (since 2026-12-22; [pulse](pulse.md)): an application with its two containers (memory, CPU,
restarts), a release record (the commit running and since when; only successful releases are public, as for the company's
site), a pipeline card (its two workflows' runs, success only in public, and the deploy), and a private site, checked every 15 s
through the edge by its name (there is no `direct` check: the app admits only the edge, so Pulse cannot ask it past Caddy).
Its page lists both containers with memory against the ceiling. A stranger sees the application, release and pipeline entries on
the Services and Pipelines pages, as for the company's site, and **nothing** on the Sites pages: the owner decided on 2026-12-21 that
private applications may be listed there. Removing those entries is three lines in `pulse.yml`.

The alerts to the phone are the existing ones: a container with a restart policy that is not running or is unhealthy, a failed
unit, the root filesystem above 80 %, and the age of the backup above.

## Tested (2026-12-22)

On node4, along the owner's path unless stated. None of these used a real shop, a real voice or a credit.

- **Installation**: the first build about five minutes, then `init.sh` and the stack healthy; a second run of the playbook
  changed nothing; the role asserts the effective state: the app published on `10.44.0.4` only and the database nowhere,
  not privileged, the ceilings and no swap, `cap_drop: ALL` and `no-new-privileges`, a non-root process with no capability
  in effect, and the bare overlay address answering 400.
- **Acceptance** (`studio-acceptance begin --demo`): ready, the page, an anonymous request refused (401), the CSRF token, sign-in
  (204) with `Secure` cookies, a project saved, read back and listed, subtitles, a cross-origin write refused (403), the order
  plan, and a simulation run that reached `review` after 102 s with four MP4 files and their subtitles downloaded.
- **Persistence**: `docker compose up -d --force-recreate --wait`, then `studio-acceptance reopen`: the session survived, the
  project and the four MP4 files were byte for byte the same, sign-out gave 204 and the next request 401.
- **Backup and drill**: the first two copies stored whole on node3 and on all four sticks with equal checksums; the drill 12 s,
  as above.
- **Rollback of `studio-deploy`**, with fake local commits and images that were all removed: (A) an unreviewed compose file is
  refused before anything is touched; (B) a release that crashes goes back to the old image by itself, `.env` and the files
  back, a dump kept, the journal line "refused", exit 1, twice (the second time after a fix that stopped the staging copies from
  staying behind); (C) a good upgrade took 9 s and a repeat said "already running"; (D) moving the checkout back to an older
  commit stepped back in 9 s. The restoring chain (`dropdb --force`, `createdb`, `pg_restore`) ran on a throwaway
  PostgreSQL and restored. It has not run on the live database.
- **Enrolment**: the deployer reads the private repository through the read-only key and the Actions token (HTTP 200), `server.yml`
  and `homelab.yml` are green for `cc19596`, the status reads `current`, and Pulse shows the release.
- **Pulse**: all four listings above as the owner and as a stranger (a forged public address): the Sites list gives the four
  public sites without Studio, and `/api/v1/sites/studio.json` answers 404 to the stranger and 200 to the owner.

## Tested (2026-12-28)

On node4. None of these used a real shop, a real voice or a credit.

- **The guard on a throwaway network** (its own chains, so that the live ones were not touched; two containers, one named `db`):
  `apply` said `changed`, a second `apply` `unchanged`; `check` passed; `probe` from inside the container refused all eight targets
  (each open from node4) and kept the database, DNS and HTTPS to the speech provider; the network was recreated, the next `check`
  found the guard on the old bridge, moved it and exited 1, the one after exited 0 with exactly one jump per chain; `remove` left no
  rule.
- **The guard on the live network** (`studio.yml`): the same `probe` from inside the app container, eight targets refused and the
  rest working. Like for like with the measurement before it (a plain TCP connect from inside the container): node1's Caddy,
  node3's PostgreSQL, node2's Redis, node4's sshd on the overlay, bridge and LAN addresses and the router's port 80 went from open to
  refused, each still open from node4; the Internet, `db` and ElevenLabs by name stayed as they were. The role converged (changed 1,
  then 0 and 0, after an unstable order of the probe's peer list was sorted).
- **Under the guard**: `studio-acceptance begin --demo` (through the edge, a simulation run of 106 s, four MP4 files and their
  subtitles) as before it; `scripts/probe-as-device.sh` from a device's range, 26 of 26, `studio by name` 200.
- **The new admin screens' test** (`studio-acceptance integrations`) against the running `cc19596`, which does not have them: it
  fails on exactly the missing pieces, as it must (the client's scripts do not carry the screens' routes; the settings answer 404),
  so it will mean something when it passes on the next release.
- **An incident, the first application of the guard**: with the bridge's name pinned in the override, `studio.yml` ran
  `studio-deploy`; Compose recreated the network and only stopped and started the two containers; the database container had lost
  the alias `db`, the app crash-looped on "Resource temporarily unavailable" (the name did not resolve) and the way back failed the
  same way: `ROLLBACK FAILED` in the journal, Studio down from 18:21:53 to 18:27:46 UTC. Recovered with
  `docker compose up -d --force-recreate --wait` in `/srv/studio` (the same files; the volumes stayed): the session from before, the
  project and the four MP4 files were byte for byte the same (`studio-acceptance reopen`). The test made beforehand had shown that
  the containers were not recreated, not that the sibling could still resolve them. Then the pin was removed, the guard made to
  follow the network's own bridge, the way back made to recreate the containers, and the journal got a line saying what was done by
  hand.

## Tested (2026-12-29)

The release `44a1a4e` on node4, through the edge by its name. No real shop, no real voice, no credit.

- **Before:** `studio-acceptance begin --demo` on `cc19596` passed (a simulation run of 111 s, four MP4 files and their subtitles).
- **The release:** `scripts/studio-release.sh release` signed the tree of `9118c5c` on top of it and pushed it with the write
  key; both workflows passed on the commit; the deployer built the image, dumped the database (4 migrations before and after)
  and switched in 12 s. The database container was not touched. Pulse showed the deploy `live` at `44a1a4e`.
- **After:** `studio-acceptance reopen`: the session from before the release still worked, the project was there and the four
  MP4 files were byte for byte the same. `studio-acceptance integrations`: the admin page and its API, without a secret and
  without a paid call, passed after one fix to the test itself: the new client builds the disconnect route from its parts
  (`"/" + kind + "/disconnect"`), so the literal `elevenlabs/disconnect` was not in its scripts although the button calls it.
- **Restart:** `docker compose restart studio` with no run going (healthy after 9 s), then
  `studio-acceptance integrations-after-restart`: the saved shop settings survived (the protected file and the key ring), the
  shop session did not, as documented. The egress guard was still active, and `studio.yml` (changed 1, the test program)
  probed it again from inside the app container.
- **The owner's path:** `scripts/probe-as-device.sh` from a device's range, 26 of 26, `studio by name` 200 with a valid
  certificate.

## Tested (2026-12-29, the single repository)

The release `03d2f45` on node4. No real shop, no real voice, no credit, no request to ElevenLabs.

- **Before:** a backup by `studio-backup.service`, `settings-save`, `begin --demo` on `44a1a4e`, and a list of the row
  counts and of the checksums of every media and key file.
- **The release:** `scripts/studio-release.sh release`; the three workflows passed on the commit; the deployer built the
  image from the one checkout and switched (91 s for the whole attempt). The image's revision and web-revision labels
  are both `03d2f45`. The database container was not touched.
- **Data:** the same before and after, line for line: 4 migrations, the row counts, 41 media files and the key file by
  sha256, the settings files and the three volumes (created 2026-12-22). `reopen`: the old session still worked and the
  four videos were byte for byte the same. `settings-compare`: the integration settings as before.
- **The new build:** `begin --demo` again, a simulation run of 114 s with four MP4 files and their subtitles, then `reopen`.
- **The pages:** `/produce` and `/admin/integrations` in a headless Chromium (a throwaway container of the live image, on
  the host's network, through the edge), signed out and signed in: they render, with no script error and no failed request.
- **The rest:** both containers healthy, no restart; the egress probe refused eight of eight targets;
  `scripts/probe-as-device.sh` 26 of 26; Pulse showed the deploy `live` at `03d2f45` and both containers running.

## Known gaps

- **A reboot of node4 has not been tried.** Both containers have `restart: unless-stopped`, Docker and containerd are enabled,
  and the app waits for the database's health check; whether the stack is back by itself is shown only by a reboot, which the
  owner has to allow.
- **The restore on the live data has not run**, only on throwaway copies.
- **The database container has the project's compose settings only**: no `cap_drop`, no `no-new-privileges` (the official image's
  entrypoint starts as root and drops to `postgres`). It publishes nothing and has a private network. Adding them is a change
  to the reviewed compose file or to the override, and a test of the entrypoint.
- **The egress guard is new.** It closes what [the measurement of 2026-12-28](#egress-guard) showed. What is left: IPv4 only (the
  project's network has no IPv6); the Internet stays open on purpose, so a page the browser renders can still make it call any
  public host; a reboot of node4 has not been tried (the unit and the timer are enabled, but between Docker's start and the
  unit's there are seconds in which the rules are not yet there, and only a reboot shows the order); the network has been recreated
  only on a throwaway project, not the live one; the forward switch of `studio-deploy` does not recreate containers fresh
  ([why](#egress-guard)).
- **The deployer's GitHub token is wider than these pages said**: it reads Actions on all 31 repositories of the owner's account,
  not on the three it serves ([posture](../security/posture.md#known-gaps)). Re-issuing it for the chosen repositories is the
  owner's step in the browser.
- **One machine, a laptop on Wi-Fi**, and nothing else to take over.
- **No disk figure of its own in Pulse** for the volumes: the volume probe is not wired to Studio. The root disk, SMART and the
  media size in the backup's size check are what cover it.
- **The app container's version in Pulse is empty**: the project's tag form `git-<commit>` is not one Pulse reads. The release
  record shows the commit.
- **The monthly drill is the only restore of the media files**; a run's size is not limited by the app.

## Rollback of the deployment

Take it apart in the reverse order, none of it touching the data: remove `studio` from `edge_homelab_private_sites` and run
`edge.yml` (delete the Cloudflare record `studio.homelab.<domain>` by hand: the role only creates records); `deploy_studio_enabled: false`
and `systemctl disable --now homelab-deploy@studio.timer`; `systemctl disable --now studio-backup.timer`; `docker compose stop` in
`/srv/studio` (never `down -v`: the volumes hold the data; the node3 copies expire after 14 days); remove the entry from
`overlay_guard_port_sources` and run `security.yml --limit node4-laptop` under the firewall rollback timer; remove the three
lines from `pulse.yml`; delete the deploy key (and the write key, if made) in GitHub and the key files. The egress guard goes
with `systemctl disable --now homelab-studio-egress-check.timer homelab-studio-egress.service`, then delete the three units and
`/usr/local/sbin/studio-egress`.
