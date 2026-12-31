# Roadmap

> Last updated **2026-12-31** (M10: the CI machine node1-ci is set up; nothing of the Gitea steps is applied). A box is ticked only when the result was verified on the
> running systems, not when the code exists. Evidence for the ticked items is in
> [`PROJECT-CONTEXT.md` §9](PROJECT-CONTEXT.md#9-current-state).

An audit on 2026-11-28 found problems that come before the open milestones. Their stages
are in [`audit-remediation-plan.md`](audit-remediation-plan.md); part of them was done on
2026-11-29. The audit also changed how M3 to M8 have to be done, noted there and below.

## The goal

One owner, four machines:

- **the services my applications need**: replicated PostgreSQL and Redis, RabbitMQ,
  SQLite, SFTP and a log server (Seq), plus MongoDB and an AWS emulator (LocalStack) for
  development;
- **self-hosted Git with CI**, application hosting behind one edge, and a password
  manager of my own (Vaultwarden);
- **reachable from anywhere by me, over WireGuard**, and by nobody else;
- **encrypted backups with a tested restore**;
- **every machine rebuildable** from a USB stick and one password, including the
  controller (Ansible and Claude Code), which lives on node4.

## Target placement

| Node | Today | Target |
|---|---|---|
| node1 | Caddy, Vault, SFTP, RabbitMQ, Sentinel, backup job | CI runners only; base applied 2026-12-31 as `node1-ci` ([ci-node](runbooks/ci-node.md)) |
| node2 | PostgreSQL primary, Redis, Sentinel | unchanged |
| node3 | PostgreSQL standby, Redis, Sentinel, app host, Gitea + runner, SFTP mirror, backup copy | the runner leaves for node1 |
| node4 | reinstalled headless 2026-11-22: controller on Wi-Fi, firewall, Fail2Ban and `wg1` since 2026-11-24; LocalStack since 2026-12-06; HomeLab Pulse, the company's site (behind the edge), MongoDB 8 and TheBulgariaWeLost (private) since 2026-12-07; a test copy of The Cunning Bears (public) since 2026-12-13; Seq (private) since 2026-12-15; WBSS Content Studio (private) since 2026-12-22 | headless server on `wg1` (10.44.0.4): controller + MongoDB 8, Vaultwarden, LocalStack, Seq, Content Studio, monitoring |

Every node is also a WireGuard endpoint for the owner's devices (M4).

**Why node4 gets the new services.** It has the only CPU with AVX, which MongoDB 5.0+
requires. It also has the only SSD and the most RAM (7.3 GB). CI goes to node1 once the gateway
has moved to node5 (2026-12-29), so that the password manager never shares a host with CI jobs.

**Planning budget for node4's RAM.** Measured on 2026-12-07 with everything below but
Vaultwarden running: 2.8 GB of 7.3 available.

| Service | RAM |
|---|---|
| MongoDB (WiredTiger cache capped at 1 GB, container at 1.5 GB; ~140 MB idle on 2026-12-07) | ~1.5 GB |
| TheBulgariaWeLost (seven containers, ~1.5 GB idle on 2026-12-07 and 964 MiB on 2026-12-11, two thirds of it OpenSearch; ceilings add up to 5 GB) | ~1.5 GB |
| LocalStack (capped at 1.5 GB; 96 MB idle on 2026-12-06) | ~1 GB |
| HomeLab Pulse receiver and dashboard (budget, capped at 384 + 64 MB; idle on 2026-12-07 with four agents: receiver ~93 MB, nginx ~3 MB) | ~0.7 GB |
| Vaultwarden | ~0.1 GB |
| The company's site (its own kit, five containers; ~330 MB measured as the development server) | ~0.35 GB |
| The Cunning Bears' test copy (five containers, ceilings add up to 2 GB; ~320 MB just after the start on 2026-12-13) | ~0.35 GB |
| Seq (capped at 768 MiB; 60 to 85 MiB idle on 2026-12-15) | ~0.1 GB |
| WBSS Content Studio (app and PostgreSQL, ceilings 2 GiB + 512 MiB; 121 MiB idle on 2026-12-22, a four-video render peaked at 852 MiB for under two minutes) | ~0.15 GB |
| OS, Docker, Claude Code, Ansible | ~1.5 GB |
| **Headroom** | **~0.55 GB** (about 3.5 GB were available on 2026-12-22, and a render takes up to ~0.85 GB of it) |

## Order agreed with the owner (2026-12-06)

The owner asked for the rest of the setup in stages, one at a time, each verified before
the next. A stage that waits on the owner does not hold up a later one that does not.
Their requirement for every service: reachable from their devices over WireGuard, and
from every machine; nothing from the LAN or the Internet unless named public below.

| # | Stage | Needs from the owner | Done when |
|---|---|---|---|
| 1 | Vault: restart for the browser fix (done 13:34 UTC), paper-key restore drill (M7) | the paper key, typed twice in their own window | the drill Vault shows the live cluster ID and is removed |
| 2 | Kernel reboots: node3 (the Redis master moves to node2 first), node2, then node4 last | go-ahead given 2026-12-06 („рестартирай машините ти“); the Windows stick out of node2; at home for node4 | each node on its new kernel; replication, quorum, firewall, guard and WireGuard up after boot |
| 3 | Every service from the owner's devices and between the machines (PostgreSQL's `pg_hba` admits only `10.44.0.0/24` today); a connection sheet in Bulgarian | runs one test script on the Windows laptop | every port answers from `10.44.1.11` and from each node; none along the LAN route |
| 4 | LocalStack on node4: the last community image, pinned by digest and frozen, overlay only; Lambda, EventBridge and SQS (the owner's ask) | — | S3, SQS, Lambda and EventBridge round trips from another node |
| 5 | Domain: public names (Pulse, apps) on the home address, kept current by an updater; private names on the overlay address; one wildcard certificate by DNS-01 for all (M6) | the domain and its DNS host; an API token typed into ansible-vault in their own window; router TCP 443 and 80 to node1 (done 2026-12-07) | from mobile data: public names HTTPS-only, private names do not answer |
| 6 | HomeLab Pulse: agents on all four, receiver on node4, dashboard public through Caddy (M5) | — | the dashboard loads from mobile data; disk, backup age, replication, quorum and SMART alerts reach the phone |
| 7 | Vaultwarden on node4, on a private name with HTTPS (M5) | creates their account | login over WireGuard; backup and restore drill |
| 8 | MongoDB 8 on node4, after its reboot (M5) | — | backup and restore drill |
| 9 | Backups onto a USB stick in every machine (M8) | buys the sticks, plugs them in, types `/usb-backup` | each stick holds recent archives with bounded retention; a restore from one tested |
| 10 | The rest of the audit plan (the Gitea upgrade is planned in [M10](#m10--repositories-to-gitea-light-ci-in-gitea-heavy-ci-stays-in-github), not applied): Gitea upgrade and the owner's account, CI off the databases, first secrets in Vault, one sudo password per server, port 2345 closed, an off-site copy, a full rebuild test | „да“ for the Gitea upgrade; WireGuard on the Mac | as in the [audit plan](audit-remediation-plan.md) |

node4 also runs the company's site: the owner's own `wbss` deployment kit (its Caddy,
three ASP.NET sites and PostgreSQL 18; since 2026-12-07 from a clean checkout in
`/srv/deploy/company`, before that from `~/wbss`), not managed by this repository. It
ran there as a development server on the LAN from 2026-12-04; since 2026-12-07 it is
published on the overlay address only and carried by node1's Caddy
([runbook](runbooks/company-site.md)). Its RAM is in the budget above.

**Progress.** Stage 1: Vault restarted on 2026-12-06 and the browser fix proven; the
paper-key drill did not pass on its first run and stays open (M7).
Stage 2: node3 done on 2026-12-06; node4 on 2026-12-07 (13:11 UTC, kernel 7.0.0-44, all
of it back on its own: ufw deny inbound, Fail2Ban, `wg1` with fresh handshakes, the guard,
sshd on 2345 by `sshd -T`, Wi-Fi power saving off, the watchdog; node1's full TCP scan of
node4's LAN address found only 2345; from node3 along a LAN route 80, 443, 4566, 5080 and
8088 got no answer). node2 waits for its USB stick to come out. Stage 3: done on 2026-12-06. PostgreSQL admits the devices' range, SFTP the
owner's laptop key with stable host keys. 15 of 15 services answer from every node and from
the devices' range itself (`scripts/probe-as-device.sh`), 0 of 15 along the LAN route. The
owner's laptop, iPhone and all four nodes had fresh handshakes at the time.
Stage 4: done on 2026-12-06 (M5, LocalStack). It came back by itself after node4's reboot
on 2026-12-07: S3, SQS, Lambda and EventBridge round trips passed. Stage 5, 2026-12-07: DNS at Cloudflare, the token stored
by the owner; Caddy with two listeners and a Let's Encrypt wildcard; `vault.`, `git.` and
`rabbitmq.homelab.<domain>` answer over WireGuard with a valid certificate (19 of 19 from
the devices' range), and the public listener closes the connection for them; Gitea moved
to its name. The owner added the router forwards of TCP 443 and 80 to node1 the same day
(in the router's web page, over WireGuard through a temporary relay on node4, since its
web page does not take a scripted login reliably). Through that forward, from inside the
home (the router loops the public address back), the public names answered and the
private ones did not. Left: the check from outside, for example from mobile data.
The company's site joined the edge the same day ([runbook](runbooks/company-site.md)):
`<domain>` and `portal.<domain>` proxied over the overlay to the kit's own Caddy on node4,
`www.<domain>` a redirect, `admin.homelab.<domain>` on the private listener only;
`homelab-ddns` now keeps the apex too. Checked on node1's LAN listener (the apex's page,
`www` 308, `portal`'s page, the administration no answer, and its sign-in over the overlay),
and then through the router's forward from inside the home with the same result, so it is
public since 2026-12-07. Its database is backed up off node4 since the same day: nightly,
encrypted, into a store on node3 that node4 cannot touch, 14 days, and restored in the
drill with the live schema matched ([runbook](runbooks/backup-restore.md#the-company-sites-database)).
Open: the check from outside; the kit's own launch gates; the owner's legal details; the
kit's secrets into ansible-vault or the recovery bundle; an alert on the backup's age.
The owner made the first administration account on 2026-12-07.
Stage 6, 2026-12-07: agents on all four, the receiver and dashboard on node4 on the overlay
only ([runbook](runbooks/pulse.md)); all four nodes and 19 services report. Caddy serves
`pulse.homelab.<domain>`, checked on node1's LAN listener and then through the router's
forward from inside the home (200, and 308 to HTTPS on 80), so it is public since
2026-12-07. Left: the check from mobile data. The alerts in its "done when" reach the phone
from the `alerts` role; Pulse sends none yet.
Stage 8, 2026-12-07: MongoDB 8 on node4 (M5), in the nightly backup and restored in the
drill. The same day, at the owner's request, their community archive TheBulgariaWeLost
went up on node4 in the project's staging mode, private behind the edge
([runbook](runbooks/bulgaria-archive.md)); it is copied to node3 every night and its copy
was restored into a throwaway stack. It has no account yet.
Stage 9, 2026-12-19: a formatted USB stick in every node holds the newest 21 encrypted
archives, read back from the stick and compared with their source
([runbook](runbooks/backup-restore.md#usb-sticks)). node3's reboot that day found the stick
unmounted; with the fix in, node2 and node1 mounted theirs at boot (2026-12-22 and 2026-12-25).
Left: the alert drop-in that waits for its loader.
The connection sheet: [connect.md](connect.md).

## Done

- [x] Hardware recorded; roles placed to fit it.
- [x] WireGuard full mesh and the overlay guard. The LAN-route attack is blocked on 14 of
  14 overlay ports.
- [x] Firewall default deny. Key-only SSH, verified with `sshd -T`. Fail2Ban. Ansible
  pins host keys.
- [x] PostgreSQL 16 primary + streaming standby, ready for promotion (`pg_hba`,
  `wal_log_hints`, capped slot).
- [x] Redis 7.4 + 3 authenticated Sentinels with failover state persisted. A real
  failover was survived on 2026-11-18.
- [x] Edge (Caddy), Vault (initialised, on the overlay), SFTP with an rrsync-confined mirror,
  RabbitMQ, app host.
- [x] Gitea 1.22.6 + Actions runner (act_runner) on node3. The runner is registered, and job
  containers are configured without the Docker socket. No job has run yet. M10 plans to
  replace both (not applied).
- [x] Nightly backups: encrypted, self-verifying, including Gitea, SFTP and WireGuard,
  with a copy on node3.
- [x] SMART monitoring (its warnings reach nobody yet), watchdogs, pinned images. Docker
  log rotation is configured; node2's and node3's containers take it up when they are
  recreated (plan R5.5).
- [x] Unattended installer stick for node4: Wi-Fi, key-only SSH, recovery bundle and
  `homelab-restore`.
- [x] The repository describes the deployed platform and this goal.

## M1 — Publish the current state

- [x] Get a clean `gitleaks` run (8.30.1) over the committable tree and all 19 commits,
  on 2026-11-21. The one finding was prose and is recorded in `.gitleaksignore`.
- [x] Commit the work in three reviewable commits (2026-11-21): the audit fixes, the
  installer and recovery tooling, and the documentation.
- [x] Push to GitHub (2026-11-21). `main` was fast-forwarded to the current state with
  a deploy key that has write access to this repository only:
  `~/.ssh/github-homelab-infrastructure`, SSH alias `github-homelab`.

**Done when** GitHub shows the current state and no deployed claim in it is false.

## M2 — node4 reinstalled as a server

- [x] The owner set the homelab password (`scripts/set-homelab-password.sh`, 2026-11-21).
  All 5 ansible-vault files were re-keyed.
- [x] The recovery bundle was rebuilt with that password
  (`homelab-recovery-20261121-1821.tar.gpg`, rebuilt after the Vault work and the VM test). Verified: it opens with the new password
  (119 entries) and includes the GitHub deploy key and the laptop's `/etc/wireguard`.
  The old bundle was deleted.
- [ ] The owner keeps a copy of the bundle outside the house. The one of 2026-12-25
  (`playbooks/recovery-bundle.yml`) is on node4's disk, on node4's backup stick and on the
  installer stick, which was rewritten for the Dell that day; all three are at home.
- [x] The installer stick was rebuilt and verified on 2026-11-21. It carries Wi-Fi, SSH
  on 2345 and the bundle, with the three fixes found by the VM test. Its
  `homelab-restore` also fast-forwards the repository from GitHub, so commits pushed
  after the stick was made are not lost.
- [x] The stick keeps node4's address. The laptop's 192.168.0.35 was static in
  NetworkManager, not reserved on the router, and the router's 2345 forward points at
  it, so a DHCP install would have moved it. The Wi-Fi is now pinned to the same address,
  gateway and DNS servers (`--wifi-address`), checked with `netplan generate`. Written
  and read back: image sha256 `577920af…`.
- [x] The install and restore flow was tested end to end in a UEFI VM on 2026-11-21, with
  a variant of the stick's configuration: a direct kernel boot with the `autoinstall`
  argument, the identity set without prompts, a test sudoers drop-in and a test bundle
  with its own password. It predates the static Wi-Fi address. The VM had the disk
  serial set and no network, like the laptop without a cable. The test found three bugs
  before any hardware was wiped:
  - Wi-Fi in the live installer aborted the install (`iw` is missing);
  - `homelab-restore` could not read its own staged files as the user;
  - `homelab-restore` hit a stale apt index after the offline install.
  After the fixes:
  - install, restore and GitHub fast-forward all pass;
  - `ansible homelab -m ping` from the restored VM reaches node1–3;
  - the deploy key can push;
  - Claude Code installs.
- [x] The final image was booted on 2026-11-22 in a Secure Boot UEFI VM (OVMF with the
  Microsoft keys), read-only, with no network and a disk carrying the configured
  serial. It went through GRUB and the Profile configuration screen to the "Confirm
  destructive action" dialog (default No); nothing was written to the disk. Joining the
  Wi-Fi with the static address has not run on the real hardware yet.
- [x] Installed on 2026-11-22 (14:23 UTC), then `sudo homelab-restore` (14:25–14:30).
  Verified on 2026-11-23: Ubuntu 26.04.1, the Wi-Fi on 192.168.0.35, sshd on 2345 offering
  `publickey` only, suspend and the lid switch disabled.
- [x] SSH into node4 from outside, through the router. Verified on 2026-11-24 in sshd's
  journal: nine logins with the owner's workstation key from one public address between
  2026-11-22 and 2026-11-24. Unrelated Internet scanners reach sshd through the same
  forward.

**Done when:**

- from node4, `ansible homelab -m ping` passes with the pinned host keys and the vault
  opens (**passes**, 2026-11-23: all four machines, both vault files);
- the owner can still SSH in from outside (**passes**, 2026-11-24).

## M3 — node4 joins the platform

- [x] Add node4 to the mesh as `10.44.0.4` (2026-11-24). During the change the three
  server tunnels lost 0 of ~680 pings and did not restart; PostgreSQL lag 0, three
  Sentinels agreed. Sentinels and replication stay on the three servers.
- [x] Apply `security` and `fail2ban` to node4 (2026-11-24, with a rollback timer:
  [runbook](runbooks/firewall-with-rollback.md)). The `firewall` role reads the SSH port
  from `sshd -T`, and node4 has an explicit any-source exception for 2345. Verified: from
  node1, 2345 is open while a listener on another port is blocked; a failed login raises
  the jail's count; a new login from outside worked before the timer was cancelled; a
  second run changes nothing. The reboot below still has to prove persistence.
- [x] Apply `base` and `host_hardening` to node4 (2026-11-24): smartd (SSD PASSED),
  watchdog iTCO fed by systemd, panic sysctls. A second run changes nothing.
- [ ] Keep node4's SSH reachable from outside until M4 is done, then delete
  `inventory/group_vars/controller/firewall.yml`.
- [x] Docker on node4 (2026-11-24): 29.10.0, `live-restore`, json-file log rotation,
  ordered after `wg1` and the guard. The owner's account is not in the `docker` group.
- [x] Wi-Fi power saving off on node4 (2026-11-24, role `wifi_power_save`). Packets to an
  idle node4, 1 s apart: 37.5% lost from node1 and 42.5% from node2 before, 0 of 60 from
  each after. The reboot below also has to prove that it persists.
- [x] No LXD on node4 (2026-11-24, role `lxd_disabled`): the installer's first account is
  in the `lxd` group, which is root without a password as long as `lxd-installer.socket`
  listens. The group is empty and the socket masked; a second run changes nothing.
- [x] A become password for node4 (2026-11-24). The `ansible_become_pass` in
  `group_vars/homelab/vault.yml` is node1–3's and fails on node4 (verified 2026-11-23,
  with both `sudo-rs` 0.2.13, the 26.04 default, and the classic `sudo.ws`). node4's own
  is in `inventory/host_vars/node4-laptop/vault.yml` (ansible-vault, git-ignored); from
  node4, `ansible node4-laptop -b` becomes root.
- [x] The owner's terminal survives a dropped connection (2026-11-24): role
  `persistent_session`, plus the sshd keepalive (30 s) on node4, checked with `sshd -T`.
- [x] Make the `wireguard` role ready for a fourth peer that connects locally
  (2026-11-24): the endpoint no longer comes from `ansible_host`, the handler reloads
  instead of restarting, and the role asserts the live peers and pings each through `wg1`.
- [x] Reboot node4 onto kernel -44 (pending since 2026-11-23, done 2026-12-07): `ufw`,
  Fail2Ban, `wg1` and the guard came back on their own (stage 2 above).

**Done when:**

- node4 reaches every node over `wg1` (**passes**, 2026-11-24);
- the overlay guard is live on node4, and the LAN-route test is blocked there too
  (**passes**, 2026-11-24).

## M4 — Remote access over WireGuard

- [x] Decide where the endpoint lives (owner, 2026-11-24): on every node. A device peers
  with each node directly, so no node forwards traffic and no node is a single point of
  failure.
- [x] The laptop's legacy `wg0` (10.10.10.0/24) and node1's end of it, which forwarded
  into the LAN: removed on 2026-12-04 (owner's decision, plan R4.2). The roles keep it
  absent.
- [x] The owner's devices get their own range, `10.44.1.0/24` (2026-12-04): laptop `.11`,
  Mac `.12`, iPhone `.13`. ufw on `wg1` trusts the servers' `10.44.0.0/24` only and
  grants the devices' range SSH alone. Fail2Ban never trusted it; `pg_hba` admits it since
  2026-12-06 (stage 3 below). Every node
  routes the range into `wg1` and has the guard's unreachable route for it. Applied on all
  four machines, verified live, idempotent.
- [x] The Windows laptop (`.11`) and the iPhone (`.13`) are peers (2026-12-05). Both shook
  hands with all four servers from outside the house, and the iPhone's HTTP request reached
  Caddy on node1 over the tunnel. Their keys were made on the Windows laptop
  ([runbook](runbooks/remote-access.md)); the iPhone's file went to it by the owner's e-mail.
- [ ] The MacBook (`.12`): its key is on all four servers and its file is made, not yet
  imported.
- [x] Four UDP forwards on the router, one per node, and the stale UDP 51820 one removed
  (2026-12-04, with the owner's go-ahead). A probe from node4 to the public address on
  51822 reached node2 through the router's NAT. Proven from outside only when a device
  connects.
- [x] Fixed server addresses without reservations, which the router cannot make
  (2026-12-04). node1, node2 and node3 are static through the new `lan_address` role
  (node4 already was, in NetworkManager), and the DHCP pool is .110–.254, above every
  server address. Their next reboots will prove that it persists.
- [ ] Remove the router's SSH forward to the laptop.

**Done when:**

- from outside, the owner reaches every node's SSH and every overlay service over
  WireGuard;
- the router forwards no TCP port other than 80/443.

## M5 — Services on node4

Each service goes through `/service-onboard`, which produces:

- a role and a placement;
- a bind on the overlay;
- a backup and a restore runbook;
- a row in the service catalog.

- [x] **MongoDB 8**: a single-node replica set (`homelab`), so transactions and change
  streams work. Deployed on 2026-12-07 on kernel -44: 8.0.38, loopback and overlay
  `:27017`, authentication enforced, WiredTiger cache capped at 1 GB, no HA claimed.
  `mongodump` is in node1's nightly archive, and the restore drill's `mongodb` step
  restored it into a throwaway server the same day (users and their passwords intact).
  It answers from the devices' range and nothing along the LAN route. With the backup
  password in the vault but no MongoDB, every nightly backup would fail.
- [x] **TheBulgariaWeLost** (the owner's ask, 2026-12-07): their community archive, from
  its public repository at a pinned commit, in the project's own staging mode, with its
  own MongoDB, search and file storage. Private: `bulgaria.<homelab_names>` over
  WireGuard only ([runbook](runbooks/bulgaria-archive.md)). The project's staging check
  passed through the edge; a nightly copy goes to node3 and was restored into a throwaway
  stack. Left: the first administrator, which is the owner's step.
- [x] **The Cunning Bears, a test copy** (the owner's ask, 2026-12-13): the street-food
  ordering site they build, from its own repository, started by hand on node4, with Stripe in test mode
  and no backup. Public: `cunningbears.` and `cunningbears-api.<homelab_names>`; its Seq
  over WireGuard only ([runbook](runbooks/cunning-bears-test.md)). Left: the first
  administrator, which is the owner's step.
- [x] **Seq**, a structured log server (the owner's decisions, 2026-12-15): 2026.2.17886,
  pinned by digest, from role `seq` on node4, overlay only: the web UI and REST API on
  `10.44.0.4:8097`, ingestion (CLEF and OTLP over HTTP) on `:5341`. Authentication is on
  and writing needs an API key, one per source (`homelab`, `pulse`, `company`,
  `cunningbears`). The free Individual licence, which the owner accepted. Events are kept
  14 days (Debug and Verbose 2 days) and are not backed up, on purpose. The configuration
  is backed up every night, encrypted, to node3, with an alert when the newest copy is over
  26 hours old, and the drill restored it into a throwaway Seq on 2026-12-15 (7 keys, 6
  signals, 3 retention rules, 17 s). A second run of `seq.yml` changes nothing, also after
  `docker restart seq`. From node3 along a LAN route neither port answered and the overlay
  guard counted the drops; over `wg1` the UI's `/health` gave 200 and an ingestion post
  without a key gave 401. The private name `seq.homelab.<domain>` has been live since the
  same day (`edge.yml` at 14:52 UTC, with the owner's go-ahead; it restarted Caddy on node1):
  the play's own checks passed, the name answers over `wg1` under the wildcard certificate,
  and the public listener gives it no answer on 443 or 80.
  Cost: 60 to 85 MiB of RAM idle, capped at 768 MiB; 100 000 test events of about 190 bytes
  took about 19 MB of disk and 114 MiB of RAM; it stops taking events below 20 GiB free
  ([runbook](runbooks/seq.md)). Not done:
  - [ ] Clients that send logs: the Pulse receiver by OTLP to `10.44.0.4:5341` (a separate
    change, with .NET code and tests), the company's site and The Cunning Bears.
  - [ ] A Pulse row for Seq. The public dashboard would list an application named `seq`,
    so it goes in a later change with a full `pulse.yml` run, after the owner agrees.
  - [ ] The Cunning Bears' test copy moves from its own Seq to this one, once this one is
    proven (the owner, 2026-12-15).
  - [ ] Host logs (journald and Docker, for example through Fluent Bit): a separate
    decision.
  - [ ] A reboot of node4, and a restore into the live instance's own data directory. The
    drill restores into a throwaway directory, and the restart was proved with
    `docker restart seq`.
- [x] **WBSS Content Studio** (the owner's ask, 2026-12-22): the video studio of their private project, an
  ASP.NET Core backend with an Angular client and a Playwright and FFmpeg runner, one owner, one worker, its own
  PostgreSQL 17. Release `cc19596` of the private repository (its REL-00), built on node4 from Git (no Node.js or .NET SDK
  on the host) and run by the project's own Compose file under ceilings: role `studio`, `playbooks/studio.yml`, installed
  and verified the same day. Private: `studio.homelab.<domain>` behind node1's Caddy; its port `10.44.0.4:5187` answers
  node1 only (the overlay guard learned a source per port) and the app admits that peer and its own name only. Checked along the
  owner's path: sign-in, a saved project, four test videos in simulation mode (102 s), the session and the files after a
  recreate. A nightly copy, encrypted, goes to node3 and the four sticks, and the drill restored it (12 s, eight files byte for
  byte, a wrong passphrase opens nothing). `studio-deploy` backs up, switches and, on a failure, goes back (four cases
  tested), and the deployer takes signed, green commits of the repository's `main`. It is in Pulse as an application,
  a release, a pipeline and a private site (the twelfth), and in the alerts, the sticks and the monthly drill
  ([runbook](runbooks/studio.md)). Not done:
  - [ ] A reboot of node4 (the owner's go-ahead) and a restore into the live database.
  - [x] The first release through GitHub, 2026-12-29: `44a1a4e` (the signed tree of `9118c5c`, the admin page for the
    integrations), with the write key the owner added; the session, the project, the videos and the database survived it,
    and the saved settings survived a restart ([tested](runbooks/studio.md#tested-2026-12-29)).
  - [x] One private repository for the backend and the client, 2026-12-29: `03d2f45` is built from it alone, its three
    workflows gate the deploy and the data is unchanged ([tested](runbooks/studio.md#tested-2026-12-29-the-single-repository)).
  - [ ] The real recording: an isolated test shop, its test account, and the restricted ElevenLabs key, in the owner's hands,
    set on the admin page `/admin/integrations` ([runbook](runbooks/studio.md#real-recording)).
  - [x] Rules for what its container may reach, 2026-12-28 (the overlay, the LAN and node4's own addresses answered a plain
    connect before; eight of eight targets are refused from inside now, each open from node4;
    [runbook](runbooks/studio.md#egress-guard)). Its first application failed and took Studio down for six minutes
    ([tested](runbooks/studio.md#tested-2026-12-28)); the Internet stays open on purpose, a reboot has not shown the rules back
    in time ([posture](security/posture.md#known-gaps)).
  - [ ] The deployer's GitHub token limited to the three repositories it serves (it reads Actions on all 31 of the
    owner's; [posture](security/posture.md#known-gaps)).
- [x] **LocalStack**: decided 2026-12-06: the last community image, pinned by digest and
  frozen (no auth token, no updates). Its state is disposable and not backed up. Deployed
  the same day: 4.14.0 (2026-02-26; `community-archive` is a later dev build), overlay
  `:4566`. The owner runs Lambda functions, so it moved the same day to a rootless Docker
  daemon of its own (user `localstack`), whose socket it gets; the root daemon's would be
  root on the controller. `scripts/localstack-smoke.py` passed from node4, node1 and node3:
  S3, SQS, a `python3.12` function invoked directly, and an EventBridge rule delivering
  to a queue and to the function. It answers the devices' range, nothing answers along the
  LAN route or on node4's LAN address, and it came back by itself 10 s after its user
  manager was restarted (as at boot, by linger).
- [ ] **Monitoring**: HomeLab Pulse (decided 2026-11-24, instead of Prometheus and
  Grafana): the agent on all four machines, the receiver and dashboard on node4.
  Nothing in it sends an alert yet. A stopgap does since 2026-12-04 (role `alerts`,
  plan R2), so done includes alerts for at least:
  - disk space;
  - backup age;
  - replication lag;
  - Sentinel quorum;
  - SMART.

  Progress:
  - [x] Deployed on 2026-12-07 ([runbook](runbooks/pulse.md)): role `pulse_server` runs
    the receiver and dashboard on node4, on `10.44.0.4:5080` and `:8088` only; tokens per
    node in ansible-vault. The LAN-route test from node3 gets no answer on either port.
  - [x] Agents on all four through `playbooks/pulse.yml` (2026-12-07): host metrics,
    temperature, hardware profile and SMART on each, 19 services, all "available".
  - [ ] Public through Caddy: served on node1's public listener; since 2026-12-07 the
    router forwards TCP 443 and 80 there, and through that forward, from inside the home,
    the dashboard answered 200 and 80 redirected to HTTPS. Left: the check from mobile
    data (M6).
  - [x] PostgreSQL and Redis probes on both data nodes (2026-12-07, role
    `pulse_monitoring`); on 2026-12-09 PostgreSQL's transaction rate, cache hits and
    deadlocks, which had shown "—", read every database.
  - [x] node4's applications, their releases and memory by application (2026-12-09):
    TheBulgariaWeLost appears as one application.
  - [x] Each machine's page lists the services it hosts (2026-12-09, merged as
    `d1c7b70`, deployed and checked on the dashboard).
  - [x] A Pipelines screen (rolled out 2026-12-09, merged as `7eb6e34`): per pipeline the
    runs of the last 7 days, success rate, durations, what went live and when, and a run in
    progress shown within about 30 s (its jobs, the time running, then the result). The
    company's pipeline shows only what is safe to show; Pulse's own shows everything. It is
    the first thing on these machines that talks to the Internet on purpose (a sandboxed
    producer asks GitHub every 15 s, a 304 costs no rate limit). Rolled out in order: the new
    deployer (`deploy-after-merge.yml`), the receiver and dashboard by the signed merge (it
    deployed itself in 92 s), then the agents (`pulse.yml`, all four nodes, 2 m 37 s). Checked
    on the live unit: its own account, `AF_INET` only, the overlay, the LAN, loopback and
    link-local get no answer, the company's checkout and the deployer's records give
    `EACCES`, `systemd-analyze security` 1.3 (OK); both pipelines `available`, Pulse with its
    first recorded deploy. Costs measured: the producer 0.4 s CPU and 16 MB per look every
    15 s; node4's sample is 6.7 KB, of which the pipelines are 2.0 KB (about 12 MB of samples a
    day, kept 7 days); 17 of the token's 5000 requests an hour used.
    ([runbook](runbooks/pulse.md#pipelines))
  - [x] A visitor counter (deployed 2026-12-13, `e8006f1`): unique visitors and the last 24 hours in the header, the latest 20 (10 since 2026-12-23) in a panel to the
    right. Owner's decision (2026-12-12): the public sees only the network part of each address,
    and the owner's networks see full addresses. Bots are listed but not counted. The owner's
    networks, the home's address and a browser marked with `?me` are never counted. Addresses
    are kept 30 days. Done when a real visit through the edge is counted and shows masked, and
    the owner's own visit does not ([runbook](runbooks/pulse.md#visitors)). Checked 2026-12-13:
    the first real visit from outside counted and shown masked; the public view masked also
    with a forged `X-Forwarded-For` sent through the edge; a visit from the home's address not
    recorded. The owner's browsers are marked with `?me` by the owner (checklist item 14).
  - [x] A real push seen going on the screen (2026-12-09): the docs push `b43568e` started
    at 22:43:22 UTC, was on the page as "running" at 22:43:54 (about 30 s, as designed) with
    its jobs counting 0, 2 and 4 of 5 done, and as a finished 52 s success at 22:44:42. Read
    from `/api/v1/pipelines.json` every 2 s through nginx on `10.44.0.4:8088`.
  - [x] A Sites page, **step 1** (2026-12-21, merged as `9bc562e`): all 11 portals and sites on one screen
    and each on its own, checked every 15 s from node4: state, speed, outages and where they broke,
    certificate, memory, processor, version. A stranger sees only the four public ones (and since 2026-12-23 Content Studio, a private site the owner
    chose to list, as private and by its status alone), and of the company's two only whether they work and how fast; the owner sees everything over WireGuard
    ([runbook](runbooks/pulse.md#sites)). Checked live as both, and through the public name and the edge once
    node1 was back.
  - [x] Sites page, **step 2** (2026-12-22, `ec43466` and `7ff1dee`): real visits and the map, on the owner's go-ahead of
    2026-12-21 with the restart of Caddy on node1. Caddy sends a shortened line for each request to a counter on
    node1 that keeps counts only: requests by result, visits of people, programs and the lab, the countries
    people's addresses are registered to, and the hours they come. The count keeps neither visitors' addresses
    nor the links they open. A stranger sees them for Pulse and The Cunning Bears, the owner for every counted
    site, the company's too; the recipients' portal joined the counted sites later the same day
    (`dbe6023`/`9bfb0e4`, the owner's „да, брой и портала“ reversing the earlier call to leave it out — the
    link was already stripped for everyone, so counting it too names no invitation)
    ([runbook](runbooks/pulse.md#sites-visits-and-the-map)).
    Checked live as the owner over WireGuard and as a stranger through the public name, on a wide and a phone
    screen, and with a restart of the counter: Caddy was back in 5.5 s, and the count said it was unavailable
    meanwhile, not zero.
  - [x] No access log of its own for any name on node1 (2026-12-22, the owner's decision): Pulse's and The
    Cunning Bears' full log in Caddy (every request's address and link, up to 30 MB) is gone and its lines
    cleared; Caddy's own messages keep no link, no header and only the /24. The edge role fails if a site gets
    a log again ([runbook](runbooks/pulse.md#sites-visits-and-the-map)).
  - [x] No log of the visitors in Pulse's nginx on node4 (2026-12-22, `e4ae895`, the owner's decision): no
    access log, and no error message below `crit`, which named the visitor and the link. The old log went with
    the old container; the deploy fails if nginx writes a visitor's address again
    ([runbook](runbooks/pulse.md#visitors)).
  - [x] A public map of fail2ban's own bans (2026-12-22, `0e4d919` and `eb57d31`), on the owner's go-ahead after
    declining an AI counter-attack capability outright: a comet arc from a banned address's country to the lab,
    by jail and country only, never an address; the same page for the owner and a stranger. Only the sshd jail
    feeds it; geoblock's Israel/Cato-Networks policy drop is deliberately left off, since it is a standing
    decision, not a response to an attack ([runbook](runbooks/pulse.md#security-map)). Kept 6 hours, in memory
    only. Checked live end to end with a safe, reversible test ban (`1.1.1.1`, unbanned at once): jail, country
    and time came through correctly on all four nodes and reached `GET /api/v1/security.json` after node4's
    redeploy (`797fc3f`), the same for the owner and a stranger, and nothing else named the address.
  - [x] The owner's own name for the dashboard, `my.homelab.<domain>` (2026-12-22, the owner's request for an address
    easier than `10.44.0.4:8088`): a name of node1's private listener, so it answers over WireGuard only, and one of
    the receiver's owner names (`Dashboard:OwnerNames`), so over the tunnel it gives the owner's view. The public
    name keeps giving everyone a stranger's ([runbook](runbooks/pulse.md#sites)). Checked live after the deploy of
    `03df926`: the name resolves to node1's overlay address at 1.1.1.1 and has no answer on the public listener;
    over WireGuard it gives the owner's view of all 12 sites, the same sections as each site's page through
    `10.44.0.4:8088`; from the devices' range (`scripts/probe-as-device.sh`) it answers with a valid
    certificate; a forged address still gets a stranger's view (the role's own check).
  - [x] A globe of the visitors' requests on the Sites page (2026-12-22, the owner's request): every visitor's
    request as an arc from the country of its address to the lab's country, a parabola over the shortest way,
    25 s late and at the pace the requests came. The agent now gives every visitor's request its country, a
    program's too, not only a person's first; the lab's own have none. A stranger sees on it only the requests to
    Pulse and The Cunning Bears. The arcs end at the country's middle, never at the home
    ([runbook](runbooks/pulse.md#sites-visits-and-the-map)). The map of bans under it, drawn without its card
    since it went live, got it back. After the owner's question about the far side: what is behind the globe
    shows faintly through it, a sideways drag turns it, and the request itself is a bright head with a tail.
  - [x] Visits by city and kind of network (the owner's question of 2026-12-28, which of the sites' visitors are
    from where), live on node1 since 2026-12-29 on the owner's „да“. It counts each visit by the city its address
    is listed in and by the kind of network (operator, cloud, company gateway, Cato Networks) from DB-IP's free
    lists, a count a day for each site and place, with no address, and it is read on node1 with
    `sudo pulse-visit-places report`; the dashboard shows nothing of it
    ([runbook](runbooks/pulse.md#sites-visits-and-the-map)). Counted from 2026-12-29 on, not before.
  - [ ] Sites page, **step 3**: numbers from the sites themselves (orders, documents, commits). It needs read-only
    accounts in the sites. Not started; waits for the owner's own decision.
  - [ ] Collectors for backup age, Vault's seal, quorum and replication lag, and a RabbitMQ
    probe (it needs a monitoring account).
  - [ ] A sender. Until then the `alerts` role covers these.
- [ ] **Vaultwarden**: behind Caddy with HTTPS (M6, or Caddy's internal CA while it is
  WireGuard-only). Signups off, admin token in ansible-vault. Its SQLite database and
  attachments go into the backup.

`pulse.yml`, `mongodb.yml`, `bulgaria.yml` and `bulgaria-backup.yml` joined `site.yml` on
2026-12-07.

**Done when** each service has passed its restore drill, not only its health check.

## M6 — TLS at the edge

- [x] DNS name, decided 2026-12-05: one of the owner's existing domains. The deployed
  sites are public on it; Gitea, Vault, the databases and the rest of administration
  stay on WireGuard.
- [x] Gitea off the LAN (plan R4.5, 2026-12-05). It gets no public name: since 2026-12-07
  it is the private name `git.homelab.<domain>`, over WireGuard only.
- [x] The owner named the domain (2026-12-06): the company's domain; the name is kept in
  the inventory. Its DNS moves from the web host's servers, which have no API, to
  Cloudflare (free); the mail provider's MX and SPF records move first. Services get
  names under `homelab.`; the apex and `www` stay for the company's site. The private
  names share one wildcard certificate over DNS-01, which keeps them out of Certificate
  Transparency logs.
- [x] DNS at Cloudflare (2026-12-07): the owner moved the nameservers after the mail
  records were checked on Cloudflare's servers; the API token (DNS edit on that zone
  only) was typed by the owner into ansible-vault. The private names are A records on the
  overlay address, managed by the `edge` role; a CAA record admits only Let's Encrypt
  under `homelab.`.
- [x] A DNS record for each public name, kept on the home address by `homelab-ddns` on
  node1 (a systemd timer, every five minutes; 2026-12-07).
- [x] Caddy (2026-12-07): a local build with the Cloudflare DNS plugin; one Let's Encrypt
  wildcard by DNS-01 serves every name, so no port is needed for issuance and no service
  name reaches the CT logs (HTTP-01 for the public names was dropped for this). Two
  listeners: public on the LAN address (public names, HSTS, 80 only redirects), private
  on the overlay address. Gitea at `https://git.homelab.<domain>`; `/git/` redirects.
- [x] The company's site behind the edge (2026-12-07, [runbook](runbooks/company-site.md)):
  the apex, `portal` and `www` public, the administration private. Its database backup
  off node4, with the restore drilled, since the same day (role `company_backup`), and the
  owner's first administration account (two passkeys). The kit's launch gates and its
  secrets in a backup are still open.
- [x] Router: TCP 443 and 80 to node1 (2026-12-07, the owner's step). A scripted login
  to the router's web page hung twice that day, so the owner, away from home, added the two
  rules in a browser over WireGuard, through a temporary relay of the page on node4's
  overlay address that was removed right after. Checked through the forward from inside
  the home (the router loops its public address back): `<domain>` 200 with its page,
  `www` 308 to the apex, `portal` 404 with its page at `/`, `pulse.homelab.<domain>` 200,
  80 redirecting each to HTTPS; `admin.`, `vault.`, `git.` and `rabbitmq.homelab.<domain>`
  no answer on 443 or 80.
- [ ] From outside without WireGuard (for example mobile data): the public names load over
  HTTPS, and the private names and every administrative port do not answer. Not done yet.

**Done when** every public route is HTTPS-only with a valid certificate and HSTS, and
nothing administrative answers from the Internet.

## M7 — Secrets in Vault

- [x] Initialised with one key share ([runbook](runbooks/vault-init.md)). The first init
  (2026-11-21) was pasted into a chat; the second's key never reached paper. Both times
  Vault was empty, so it was reset. The third, on 2026-12-06, ran through
  `scripts/vault-init.sh`, which checks the owner's paper copy before going on; the
  owner's later unseal with it proved the copy against Vault itself.
- [x] Vault published on the overlay (`10.44.0.1:8200`). Reachable from node4; the
  LAN-route test from node4 is blocked for 8200 and 8201 (2026-12-06).
- [x] Upgrade Vault while it is empty (plan R6.3): 2.2.2 since 2026-12-05, pinned by digest,
  with a health check, running as its unprivileged user without `IPC_LOCK`. The restart
  re-sealed it; the owner unseals it with `scripts/vault-unseal.sh`.
- [x] Since 2.0, `generate-root` needs a token as well as the unseal key. Decided
  2026-12-05: the paper unseal key alone is enough (`enable_unauthenticated_access =
  ["generate-root"]`, applied by reload, not a restart); `rekey` still needs a token. Vault's
  config is a directory mount since that day, so such changes no longer re-seal it.
- [x] An admin policy and identity, then revoke the initial root token. Done 2026-12-06
  by `vault-init.sh` through `scripts/vault-bootstrap.sh`: the owner's login `vpetukhov`
  (policy `admin`), the AppRole `backup` (snapshot only, credentials in ansible-vault),
  and the root token revoked, which the script checked. The root token was never shown.
- [x] Back up Vault: a Raft snapshot (`vault.snap`) in the nightly archive since
  2026-12-06, taken by the AppRole `backup`; the monthly drill checks it with `raft snapshot
  inspect`. The first archive with it passed the drill the same day.
- [ ] Restore drill with the paper key: the snapshot restored into a throwaway Vault on
  node1 and unsealed by the owner ([runbook](runbooks/vault-init.md#restore-drill-with-the-paper-key)).
  First run 2026-12-06 not passed: the drill refused the key that opened the live Vault
  (most likely a mistyped character; the mechanism passed with a test key). Open.
- [x] Automatic unsealing, installed 2026-12-30: Tang on node3 and node4, Clevis and a timer
  on the gateway. Tested with a throwaway Vault, with each Tang server stopped, and with a key
  that was not that Vault's.
- [ ] The owner enrols the key, and one reboot of the gateway proves that Vault opens by itself.
- [ ] Move the first consumers from ansible-vault to Vault.
- [ ] One sudo password per server, kept in Vault (plan R8.7).

**Done when** a service reads its credential from Vault, and Vault's own restore has
been drilled.

## M8 — Recovery you can trust

- [ ] Keep an off-site encrypted copy of the backups, with the backup key held offline
  (age) and its custody decided.
- [x] Run a full restore drill of the current archive format into throwaway containers
  (2026-11-24, `playbooks/restore-drill.yml`, from node3's copy): all eight parts restored
  and matched the live counts. Redis and Gitea are empty in production, so those two were
  also tried with synthetic data ([runbook](runbooks/backup-restore.md#drill-about-monthly-an-untested-backup-is-a-guess)).
- [x] The backup job on node1 no longer reports success without RabbitMQ (2026-11-24).
  The archive it wrote was restored by the drill the same evening, 8 of 8. The failing
  branch was exercised with a stubbed `docker`, not by stopping the live broker.
- [x] A monthly timer on node4 runs the drill since 2026-11-29; it passed that day on the
  new archive layout (every database).
- [x] node1's key can no longer delete or overwrite node3's copies (2026-12-04, plan R3.5):
  they leave a drop box for a store outside its reach.
- [ ] The reboots of node3 and node2 (plan R5) and the `pg_read_all_data` role for the
  dump (plan R3.4). node3 rebooted on 2026-12-06; node2 waits for its USB stick to come out.
- [x] A copy on a USB stick in every machine, with bounded retention (decided 2026-12-05;
  done 2026-12-19, role `usb_backup`). The owner plugged in four 57.7 GB sticks and gave the
  go-ahead to format them. Every stick holds the newest 21 archives, read back from the stick
  and compared with their source, pruned only after that; the job failed and recovered when
  a stick was pulled on node4, and a second run of the playbook changed nothing
  ([runbook](runbooks/backup-restore.md#usb-sticks)). node3's reboot the same day found
  that the stick did not mount at boot (device timeout of 5 s); fixed, and the job mounts a late
  stick itself. node2 and node1 have booted with the fix in and mounted theirs. **Open:** the
  stick's drop-in alerts, which wait for the drop-in loader. The sticks stay in the
  house, so the off-site item above stays open.

**Done when** the whole platform can be restored from the off-site copy and the paper
password alone.

## M9 — Deploy after merge (live for Pulse and the company site since 2026-12-07; WBSS Content Studio enrolled 2026-12-22)

The owner's ask: once a change is merged and GitHub has built and tested it, it goes live
by itself. Their decisions the same day: the company's site and HomeLab Pulse; the site
goes live from its repository's `main`, work keeps being merged into `dev`, and a release
is a merge of `dev` into `main`.

**Design: node4 pulls; nothing pushes into the homelab.** A timer on node4 looks every
five minutes at each app's live branch. For a new commit it:

1. checks that the commit is signed by node4's release key (`git verify-commit` against an
   allowed-signers file holding that key only), and refuses it otherwise;
2. asks GitHub, with a read-only token, whether every required workflow on that exact
   commit succeeded: still running, it waits for the next look; failed, it refuses;
3. deploys from a clean checkout of its own (never a working tree), checks the result, and
   on a failed check goes back to the previous version.

| App | Live branch | Deploys when | Deploy, check, rollback |
|---|---|---|---|
| Company site | its repository's `main` | any new commit; CI `Build` and `Validate setup` passed | the kit's `scripts/deploy.sh` (dump first, migrations, its own check), then `scripts/check.sh`; on failure `scripts/rollback.sh` (the database is not rolled back: the kit's rule is that a migration leaves the previous version working) |
| HomeLab Pulse | this repository's `main` | the commit changes what the receiver and the dashboard are built from; `.github/workflows/pulse.yml` passed on push | `playbooks/pulse-server.yml` (node4 only; the agents on the four nodes stay a manual run), whose role asserts health; on failure the same at the previous commit |
| WBSS Content Studio | its private repository's `main` | any new commit; `server.yml`, `homelab.yml` and `web.yml` passed on push | `studio-deploy` (builds the image, dumps the database, switches, checks inside and through the edge); on failure it puts the old image, files and, if needed, the dump back ([runbook](runbooks/studio.md#deploy)). Enrolled at `cc19596`; releases `44a1a4e` and `03d2f45` went through it on 2026-12-29, each a signed commit pushed by `scripts/studio-release.sh` |

**Why the signature.** The deploy runs code from the repository as root on node4, the
controller that holds every secret. Without the check, anyone who got into the GitHub
account (a stolen browser session is enough) would own the homelab five minutes later.
With it they also need node4's key. Merges into `main` are made and signed on node4; a merge
in GitHub's web page is not deployed, and the journal says why. The company repository
takes pull requests into `dev` in GitHub; its releases into `main` are made on node4.

**Credentials, all on node4.** A fine-grained GitHub token, Actions read-only, meant for
the repositories served and one year (ansible-vault, then `/etc/homelab-deploy/`, root 0600;
found on 2026-12-22 to reach all of the owner's repositories, [posture](security/posture.md#known-gaps)). A
read-only deploy key for the company repository and another for Studio's, root's, apart from the working key. The
release signing key in the owner's account; its public half in the allowed-signers file
and, for GitHub's "Verified" mark, on the owner's GitHub account.

**Exposure and cost.** No new port, no CI runner, no homelab credential in GitHub; only
outbound HTTPS from node4 to GitHub. A build only on a new commit: minutes of CPU and
1–2 GB of RAM at peak on node4 (7 GB). Two API calls per app per look.

**Hold points (the owner's go-ahead), passed 2026-12-07:** moving the kit's live directory
from `~/wbss/deploy` into a clean checkout under `/srv/deploy/` (the sites restart once, for
seconds); the first release, `dev` into `main` of the company repository.

- [x] The deployer role on node4 (2026-12-07), tested against a local repository and a
  stubbed GitHub in 14 cases ([runbook](runbooks/deploy-after-merge.md#tested-2026-12-07)),
  then reviewed for security; its findings applied.
- [x] A GitHub workflow for Pulse in this repository (receiver restore, build and test in
  locked mode; dashboard format, test and build; the agent on Python 3.10, 3.12 and 3.14),
  on every push to `main` and on pull requests.
- [x] The token, typed by the owner in a window (2026-12-07).
- [x] The owner's read-only deploy key on the company repository (2026-12-07). Still
  optional: the release key's public half on their GitHub account, for the "Verified" mark.
- [x] The company site from `/srv/deploy/` and its first release from `main` (2026-12-07).
  The owner asked why `main` had not gone live: PRs #152 to #163 had been merged into
  `main` in GitHub's web page, which the deployer does not take, and the company's deploy
  was still off. After the owner's „деплойни main“ the live directory moved at `a774698`
  (the kit's check 18 of 18; the nightly copy to node3 from the new place), then the signed
  release `772571a` on top of `7eabc91` went live by itself at 16:02 UTC, once `Build` and
  `Validate setup` had passed on it; the kit's check passed again. `/company` shows the
  work history. The projects are not public yet: they are stored as private drafts by
  the kit's `add-draft-projects` and published by the owner in the administration.
- [x] The first signed merge (`025d9ec`) deployed by itself once its CI passed, after one
  fix (the checkout lacked node4's own `host_vars`); the unsigned tip before it was refused.
- [x] A dashboard change deployed by itself: the signed merge `02ff22f` (the
  "[object Object]" fix) went live at 11:51 UTC on 2026-12-07 with no hand on it; the
  dashboard's image is the tree of that commit's `frontend/`.
- [x] A docs-only commit that is not deployed: the signed merge `d436f46` was counted as
  `skipped` at 11:55 UTC, and neither container restarted.
- [ ] Later: an alert in Pulse on a refused or failed deploy (Pulse watches no units yet).

**Done when** a signed merge into either `main` is live within ten minutes of its CI
passing, an unsigned or red one never is, and a failing check leaves the previous version
running.

## M10 — Repositories to Gitea, light CI in Gitea, heavy CI stays in GitHub

**Status: started. On 2026-12-31 the CI machine was set up: node1 cleaned in place as `node1-ci`,
the account `ci` with its rootless Docker daemon, the slice, the egress guard, the Caddy lock and a
reboot proof; from inside containers Gitea and GitHub answer while the LAN, the overlay, Vault and
RabbitMQ do not. The GitHub runner is registered. Nothing of the Gitea steps is applied.** A first
job, the runner's return after a reboot, the full egress matrix, the
Testcontainers pilot and the feasibility gate have not run.
Since 2026-12-29 the CI machine is node1 (cleaned in place after the gateway move, not node3) and
self-hosted GitHub runners for private repositories are added: [ci-node](runbooks/ci-node.md). Gitea is still 1.22.6
with the old runner. Two independent reviews of the code (one per phase; read-only agents that
tried to break it, with skeptics for each finding) found no blocker; their findings that touch the
live path were fixed before any live step (see "Review of the code" below). Nothing below is ticked, because a box is ticked only when the result is verified
on the running systems. Every live step waits for the owner's exact phrase; Claude first
states the impact and the rollback.

The owner's ask (2026-12-09): five of their GitHub repositories live in Gitea on node3;
every push goes to both; CI and deploys can run through Gitea, with Vault for secrets if a
workflow ever needs one. The repository you are reading stays in GitHub, and so do its Pulse
CI and the Pulse deploy.

**The owner's decisions of 2026-12-09:**

1. Only code migrates: branches, tags, releases, wiki. Issues, pull requests and the board
   stay in GitHub.
2. Light CI in Gitea, heavy CI in GitHub Actions, until there is a bigger machine.
3. Jobs get Docker, but from a separate rootless daemon of the account `ci`. This is a
   deviation from the rule "jobs without the Docker socket" that the owner accepted
   ([posture](security/posture.md#ci-runner), `.claude/agents/cicd-engineer.md`). It depends on
   the Testcontainers pilot (step 0.4д): if that fails, the question returns to the owner.

**Defaults the plan proposes, not yet confirmed by the owner (they may change them before
the start):**

- **A.** The site's deploy gate is Gitea CI **and** GitHub CI, both green, until the owner
  decides otherwise. Gitea holds the code, runs the jobs and keeps the runner's credential,
  so it is not an independent witness; GitHub stays the second one.
- **B.** One runner, on the rootless daemon's socket, for all repositories (all are the
  owner's). Splitting it in two (one without Docker) doubles the memory for parallel jobs
  and is postponed.
- **C.** The gate's latency (estimated for node3 at 30 to 70 minutes against about 20 in GitHub;
  not measured) is decided after the shadow period's measured p95 (2.2). If unacceptable,
  Gitea CI only advises and GitHub remains the gate.

**Stages.** The code for Phase 0 exists; the rows say what is built and which phrase starts
each live step. The plan uses Cyrillic letters for the sub-steps of 0.4.

| Step | What | Code state | Owner's phrase that starts it |
|---|---|---|---|
| 0.0 | Feasibility gate: Node 24, .NET and a timed build on node1's CPU (SSE4.2, no AVX), in throwaway containers on the existing Docker | `scripts/ci-feasibility-gate.sh` (control flow tried on node4 with tiny images; never run on node3) | „давай“ |
| 0.1 | Backup and upgrade of Gitea 1.22.6 to 28.4.0 at a pinned digest, hardening block, old runner removed; the guard stops a normal run on a node still on the old image | role `gitea`, [gitea-upgrade](runbooks/gitea-upgrade.md); rehearsal of 28.4.0 on a real dump still to do | „обнови Gitea“ |
| 0.2 | The owner: first admin, TOTP, SSH keys, delete the old runner's row | [checklist](owner-checklist.md) items 4 and 14 | — |
| 0.3 | Organisation, read-only bot `homelab-deployer`, non-admin `homelab-provisioner`; tokens by `scripts/gitea-new-token.sh` | role `gitea_repos` (stage `org`, inert by default), rehearsed on a throwaway 28.4.0 on node4; [gitea-repos](runbooks/gitea-repos.md) | after 0.1; the token script is the owner's own terminal |
| 0.4 (а–в) | Rootless CI: `ci` account, egress guard by uid, Caddy lock, slice limits, the rootless daemon, **no runner** | roles `ci_docker` (stages `none`/`base`/`runner`; **applied on node1-ci 2026-12-31**) and `ci_egress`; offline netns test 97 of 97 on node4's iptables, not run on node3's; [ci-egress-guard](runbooks/ci-egress-guard.md), [ci-docker](runbooks/ci-docker.md) | „приложи ci на node1“ |
| 0.4г | One reboot of node1: proof that the guard starts before `user@<uid>` | **done 2026-12-31**: rebooted, the assertion passed, a container started | „рестартирай node1“ |
| 0.4д | Scratch runner and repository: the matrix of blocked destinations, Testcontainers pilot, limits, cleanup, `actions/checkout`, re-run | `scripts/ci-egress-matrix.sh` | within the 0.4 go-ahead; the runner starts only at stage `runner` |
| GitHub | One self-hosted GitHub runner for the private repositories of the owner's organisation, in the same rootless daemon | role `ci_docker` (`github_*` tasks) and `playbooks/github-runner-register.yml`; **registered on node1-ci 2026-12-31**; no job run yet ([ci-node](runbooks/ci-node.md)) | the organisation, the transfer, one registration token |
| 0.4е | Actions enabled on a real repository, only after 0.4д | | „пусни Actions на <repo>“ |
| 0.5 | Persistence and restore: a standing canary repository, the Gitea restore drill extended to real repositories | `scripts/gitea-restore.sh`, [gitea-restore](runbooks/gitea-restore.md), the extended drill and exports; the restore itself not exercised | — |
| 1 | Migration of the five repositories (code only), identical refs, branch protection, dual push (GitHub first, Gitea second), a divergence guard, backup sized by measured repository size | **code written, tested offline** against stub servers and local git, never against GitHub or a real Gitea: `scripts/github-repo-inventory.sh`, role `gitea_repos` stage `migrate` with `playbooks/gitea-migrate.yml` (not in `site.yml`: it asks for a token), `scripts/dual-push-setup.sh`, role `repo_sync_check` (in `site.yml`, inert); runbooks [gitea-migration](runbooks/gitea-migration.md), [dual-push](runbooks/dual-push.md), [repo-sync-check](runbooks/repo-sync-check.md); Pulse's Gitea probe adapted to 28.x. Needs steps 0.1 and 0.3, **not** the rootless CI: the live order is the owner's decision (see Open) | the owner's token in a hidden prompt, per batch |
| 2 | Light CI in Gitea in shadow for at least two weeks and ten pushes; then the deployer also reads Gitea (site only), AND-gate | not started | a separate security review, as for M9; its own go-ahead |
| 3 | What stays in GitHub: heavy workflows and pull requests; no GitHub Actions are switched off without the owner's explicit command per repository | not started | per repository |
| 4 | Vault for CI secrets | **not built on purpose**: starts only when the M7 drill with the paper key has passed, a secret exists, and at least two repositories share it | — |

**Monitoring: live on node1-ci only (2026-12-31).** A drop-in loader for `homelab-check` (`/etc/homelab-check.d`),
alerts for Gitea health, the runner, queue, failures, disk, pressure, OOM, foreign
processes and a missing guard, and `pg:replay-lag` for the standby; the CI and Gitea
drop-ins install only when staged. **The loader itself goes live on all four nodes with the next
normal `site.yml` run** (the dry run shows two changes per node); only the drop-ins are staged.
Alerts go to ntfy, not Pulse ([alerts](runbooks/alerts.md)).

**Budget on node1-ci:** a CI slice with a 2.8 GB ceiling on a machine that runs nothing
else; I/O limits on the single spindle ([overview](architecture/overview.md#gitea-and-ci-m10)).

**Review of the code (2026-12-10).** The first review found three defects on the live path and
fixes were made: the documented rollback of the egress guard selected no task and exited green (now
`playbooks/ci-egress-remove.yml`, which fails without `-e ci_egress_remove_confirmed=true`); the
version check of `gitea_repos` was case-sensitive and would have stopped step 0.3 right after the
upgrade (Gitea 28.4.0 prints `gitea version`); and the new `backup.sh` required files that node3's old
exporter never writes, so a plain `site.yml` before the upgrade would have broken node1's nightly
backup. Mutation testing (52 deliberate bugs, 24 survived) led to stronger tests for the exporter, the
restore tool, the egress rules and the alert loader. The review of the Phase 1 code runs separately.
None of this replaces the live gates below.

**Open, with who decides or what proves it:**

- The live order is the owner's decision: Phase 1 (migration, dual push) does not need the
  rootless CI, so it can run right after 0.1, 0.3 and the alerts and backup roles, with the CI
  (0.0, 0.4) afterwards; or the order of the table. Each live step still waits for its phrase.
- Decisions A, B and C above (owner, before the start).
- Gate 0.0: whether Node 24 and .NET run on node1's CPU (live). If not, the plan is reworked.
- Unproven on the live node, so gates and not assumptions: the direct jump 1.22.6 to 28.4.0
  (rehearsed first on node4 against the latest dump), whether the uid match captures the
  rootless daemon's traffic including DNS, boot order at reboot, Testcontainers against the
  rootless daemon, the shape of `/api/healthz` on 28.4.0, the `path` format and status-check
  context of runs, whether one key can be a deploy key of several repositories, the host set
  of `[migrations] ALLOWED_HOST_LIST`, and dual push when the Gitea URL is unreachable.
- Run `scripts/test-ci-egress-rules.sh` on node1 itself before the first guard apply (iptables
  1.8.7 on 22.04, newer on node4). Its slirp topology test (`scripts/test-ci-egress-slirp.sh`) ran on
  node4's slirp4netns 1.3.3 and libslirp 4.9.1, node3 has 1.0.1 and 4.6.1: evidence, not proof.
- Residuals of the rootless CI the owner accepts or decides (not fixed in code): the guard's 127/8
  rule is the only barrier against crafted host-loopback packets (`--disable-host-loopback` closes
  only the 10.0.2.2 alias; a matrix row for it is built); while the guard is on, published ports of the
  rootless daemon cannot serve loopback or private peers, so the Testcontainers pilot must reach its
  containers inside the daemon's own network namespace; a job reaches the whole web and API
  surface of Gitea through Caddy (the lock is by Host name only), so online password guessing from a
  job is possible; a job also reaches the host's world-connectable unix sockets (for example
  `snapd`) as the CI account. None is a reason to loosen the guard.
- Phase 1 is unproven against the real systems: whether an organisation owner reports admin on the
  collaborator-permission endpoint (the protection step stops safely if not), Gitea's own
  `[git.timeout] MIGRATE` against the 3600 s client timeout, the asset host set and the wiki and
  release migration with a Contents-read token (pilot), how Gitea stores the migrate task's token,
  that GitHub and Gitea accept the Basic `x-access-token` header on `git ls-remote`, the real
  texts of GitHub's rate-limit answers, and git 2.32 or newer on node4. The dual-push claim that an
  unreachable first URL stops the push was proved with git 2.53.0 in an offline test; it is
  implementation behaviour, not documented, so the test is its guard.
- Applying the Caddy lock restarts Caddy on node1: every name behind it is down for seconds.
- A separate change, with its own live test: the Caddyfile's `abort @outside_overlay` and its
  rendered comment are wrong about named sites ([posture](security/posture.md#ci-runner)).
- `scripts/set-github-token.sh` may not find the vault password file when run from the
  repository root (there is no `ansible.cfg` there): UNVERIFIED, found on reading.
- A Gitea Bot token cannot be retired without a database row delete (UNVERIFIED); a restore
  of Gitea does not clear webhook secrets, Actions secrets, 2FA or sessions (the runbook has a
  review step); Gitea 28.x may add system users that the restore drill counts
  (`restore_drill_gitea_extra_users` is a guess to settle).
- The backup budget depends on the repositories' size R, not yet measured (Phase 1.1): if R
  is above 2 GB the design changes to a mirror clone on node4 plus a small database dump.
- The runners reach Gitea through Caddy on the gateway, and node1, which will run them, has stopped
  by itself many times as the gateway. While either is down, new commits get no CI and wait.
- Off-site copy of the repositories stays the M8 decision.
- Merging this branch touches `inventory/group_vars/all/pulse.yml` (the `ci-runner: act_runner`
  mapping was removed: Pulse's Docker producer cannot see a rootless daemon), so node4
  redeploys the Pulse receiver, which is harmless and idempotent.

**Done when** the five repositories are in Gitea with the same refs as GitHub for seven days
of dual push without an alert; the egress matrix, the reboot proof and the restore drill with
real repositories have passed on the running systems; and the site deploys only when both CIs
are green for the exact commit. Only then does this milestone get ticked, and the documents
change from "planned" to "deployed".

## The owner's tasks

They live in [owner-checklist.md](owner-checklist.md), in Bulgarian and with exact steps:
the first Gitea account, node4's reboot, WireGuard on the owner's devices, and the
physical tasks (the USB stick in node2, the 100 Mb/s links, BIOS power-on after AC loss,
a longer Wi-Fi password). The router forwards and fixed addresses were done on 2026-12-04,
the TCP 443 and 80 forwards to node1 on 2026-12-07;
the router cannot reserve DHCP addresses, so that task was dropped.

## Backlog (no milestone)

- **`ansible-lint`.** The tools are back on node4, pinned in `ansible/requirements.txt`.
  On 2026-11-29, 20 findings were left (`name[casing]`, `risky-shell-pipe`,
  `no-changed-when`, `jinja[spacing]`), none in the tasks changed that day. Fix each with
  a live re-run of its role.
- **A pipeline** in Gitea Actions that runs the quality gates on every push (plan R7.7).
  The old runner exists; no pipeline does yet. Superseded by [M10](#m10--repositories-to-gitea-light-ci-in-gitea-heavy-ci-stays-in-github)
  (planned, not applied); this repository's own CI stays in GitHub.

- **OpenGeoForge private staging** (planned, not deployed). Preflight on 2026-12-22 found no
  node that meets the project's 4 GiB floor, so nothing was installed; it waits for a new
  SSD machine with enough RAM. Evidence and procedure:
  [runbook](runbooks/opengeoforge-staging.md).

## Decisions pending (owner)

The audit added more, with recommendations, in
[the plan's table](audit-remediation-plan.md#decisions), starting with where alerts go.

| Decision | Options | Blocks |
|---|---|---|
| ~~A domain for TLS~~ | decided 2026-12-05: one of the owner's existing domains, with Let's Encrypt over HTTP-01. Still open: how a WireGuard-only service such as Vaultwarden gets its certificate | Vaultwarden |
| ~~LocalStack~~ | decided 2026-12-06: the last community image, pinned and frozen | — |
| Off-site backups | where they go (a cloud bucket or a second location) and who holds the key. On 2026-12-06 the owner answered: onto a USB stick in every machine. Those stay in the house, so this stays open | M8 |
| ~~Who sees the Pulse dashboard~~ | decided 2026-12-06: public behind Caddy with TLS (its anonymous read endpoints are written for it), so after M6 | — |
| Host for OpenGeoForge staging | a new SSD machine with about 16 GiB (recommended; the stack needs about 3.7 GiB of ceilings, no current node qualifies) | the OpenGeoForge staging runbook |
| TheBulgariaWeLost in public | today private over WireGuard, in staging mode. Going public needs a public name, the project's own launch gates and the owner's word; node4's RAM budget would be revisited with it | nothing today |
| ~~The public edge on a machine that stops~~ | answered 2026-12-29: the edge moved to the Dell; the Lenovo left the edge (since 2026-12-31 it is the CI machine). Before the move: node1 is the only public edge and its journal has ended without a shutdown ten times since 2026-11-05; on 2026-12-11 it stayed off for 85 minutes and every public and private name was down. Cheapest first: another socket, a new power supply, memtest86+ ([plan R2.6](audit-remediation-plan.md)). If it keeps stopping: a second machine ready to take the edge (its own certificate copy by the edge role; the router forward is the owner's step), or a replacement for node1. On 2026-12-25 it was off again, about 15:16 to 15:48 UTC, without a shutdown record; the Dell of the next row could replace it | every stop takes all names with it |
| ~~The role of the fifth machine, the Dell Latitude E6410~~ | decided 2026-12-25, confirmed 2026-12-29: the gateway in place of node1 (Caddy, Vault, RabbitMQ, SFTP, Sentinel, the backup job and node1's WireGuard identity), with no application or CI beside it. **Moved 2026-12-29** ([runbook](runbooks/gateway-move.md)) | — |
| ~~Where the Gitea CI runner runs~~ | decided 2026-12-29: node1, once the gateway has moved to node5, cleaned in place without a reinstall (Ubuntu 22.04.5 stays); Gitea stays on node3. The M10 code, applied nowhere, targets node1 (`node1-ci`, [ci-node](runbooks/ci-node.md)) | the go-ahead for the cleanup: it removes the gateway move's rollback |
| ~~GitHub runners~~ | decided 2026-12-29: self-hosted on node1, for private repositories only; 2026-12-30: one runner for a free organisation that the private repositories move to (a personal account allows only one runner per repository) | the organisation's name, the transfer and a registration token |
| ~~Seq on node4~~ | decided 2026-12-15: yes, a log server on node4 | — |
| ~~Seq's retention~~ | decided 2026-12-15: every event 14 days, Debug and Verbose events 2 days, the metrics Seq derives 14 days | — |
| ~~Seq's backup~~ | decided 2026-12-15: the events are not backed up, only the configuration | — |
| ~~Seq's private name~~ | decided 2026-12-15: `seq.homelab.<domain>`. Live the same day, after the owner's go-ahead for `edge.yml` (it restarted Caddy on node1, so every name dropped for a few seconds) | — |
| ~~The Cunning Bears' Seq~~ | decided 2026-12-15: the test copy moves to the platform's Seq once that one is proven. Not done | — |
| Host logs in Seq | decided 2026-12-15: they come later, as a separate decision (journald and Docker, for example through Fluent Bit) | nothing today |
| ~~Where Content Studio runs~~ | decided 2026-12-22 (the brief left it to the survey): node4, the only machine with the memory and an SSD for a Chromium render; the servers have about 3 GB and spinning disks. One machine on Wi-Fi: no standby, no HA claimed | — |
| ~~How Content Studio is built~~ | decided 2026-12-22: on node4 from the private repository, with the project's own `build-image.sh` under a ceiling (the brief's fallback). GitHub's registry would need a package-read credential on node4 that does not exist today, and a manual run of `homelab.yml` with `publish` for every release; CI still builds and tests each commit there, and the deployer waits for it | — |
| Content Studio's release key | proposed 2026-12-22: a write deploy key for that one repository in the owner's account on node4, so that a release can be a signed commit pushed by `scripts/studio-release.sh`; the alternative is to sign nothing there and deploy by hand | the first release through the deployer |
| Caddy's overlay lock on the private listener | found 2026-12-15 ([posture](security/posture.md#known-gaps)): the `remote_ip` abort never runs, because Caddy sorts `abort` after `handle`. The fix is a first `handle @outside_overlay { abort }` in the private block. It restarts Caddy once, and node1's own processes and containers would be refused too, so the owner decides whether to do it and whether anything on node1 must still reach the private names | the second lock the docs describe |

## Not doing

- **Microsoft SQL Server**: declined by the owner on 2026-11-20.
- **Prometheus and Grafana**: HomeLab Pulse replaces them (owner, 2026-11-24).
- **Jenkins**: Gitea Actions is used instead, because of RAM.
- **Kubernetes**: four 2-core machines are served well by Docker Compose.
- **Terraform**: nothing provider-managed exists yet. Revisit it with DNS automation.
- **MongoDB on node1–3**: those CPUs have no AVX.
- **A dedicated DevOps node**: there was no fifth machine. The one that arrived on
  2026-12-25 has no role yet ([decisions](#decisions-pending-owner)).
