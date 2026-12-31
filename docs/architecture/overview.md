# Architecture Overview

> **Status:** describes the platform **as actually deployed**, last checked against the
> running systems on 2026-11-29,
> on the four machines that exist. Anything not deployed is listed under
> [Planned](#planned-not-deployed) or [Explicitly cut](#explicitly-cut) and is not
> implied anywhere else in this document. The goal and milestones are in
> [`../roadmap.md`](../roadmap.md).

## Design intent

The lab is modelled as a small platform with explicit edge, data and control-plane
responsibilities. Logical roles are the stable abstraction; physical hosts are
replaceable implementation details.

Two constraints shape every decision here, and both are hardware-imposed:

- **Four machines in service.** Three repurposed servers (a Dell Latitude laptop, a Lenovo
  and a Dell desktop; 2 cores, ~3.7 GB RAM, spinning disks) plus the controller laptop. Roles
  are packed onto these four, not spread across an idealised topology. The Lenovo that was the
  gateway until 2026-12-29 is a fifth machine beside them, for CI only (since 2026-12-31).
- **Disk I/O is the ceiling.** The three servers have spinning HDDs. The single
  highest-value hardware upgrade would be one SATA SSD in the PostgreSQL primary.

## The four machines

| Host | LAN | Overlay | OS | Role |
|---|---|---|---|---|
| `node1-gateway` | 192.168.0.101 | 10.44.0.1 | Ubuntu 24.04.5 | Edge: Caddy, Vault, SFTP primary, Sentinel, RabbitMQ, backup job. On the Dell Latitude since 2026-12-29 ([runbook](../runbooks/gateway-move.md)) |
| `node2-data-replica` | 192.168.0.28 | 10.44.0.2 | Ubuntu 24.04 | PostgreSQL **primary**, Redis, Sentinel |
| `node3-data` | 192.168.0.103 | 10.44.0.3 | Ubuntu 22.04.5 | PostgreSQL standby, Redis, SFTP mirror, Sentinel, **app host** (nginx + SQLite) |
| laptop (`node4`) | 192.168.0.35 (Wi-Fi, static) | 10.44.0.4 | Ubuntu 26.04.1 | Ansible + Claude Code controller, headless since 2026-11-22, on `wg1` since 2026-11-24; one reboot left in [roadmap](../roadmap.md) M3 |

**Host and container names do not reliably indicate current role.** After a Redis
failover the names invert: `node2-data-replica` holds the PostgreSQL *primary*, and
node3's container named `redis-replica` may be the Redis *master*. Always query the
service, never the name:

~~~bash
# PostgreSQL: which is primary?   (f = primary, t = standby)
docker exec postgres-primary psql -U postgres -At -c "select pg_is_in_recovery();"

# Redis: which is master?  (the containers carry REDISCLI_AUTH; no password on the command line)
docker exec <redis-primary|redis-replica> redis-cli info replication | grep '^role'
~~~

SSH ports differ per host: node1 listens on **2222**, node2 and node3 on **22**, the
laptop on **2345**.

## Network layers

### Underlay

Switched Ethernet. node1, node2 and node3 are wired; the laptop is on Wi-Fi. The LAN
is **not** a trusted boundary — the cable modem leaks other subscribers' ARP traffic
onto this segment (CPE devices in the ISP's `10.209.0.0/16` range have been observed).
Nothing in this platform may depend on the LAN being private.

The router cannot reserve DHCP addresses. Each server sets a static address itself
(the `lan_address` role on node1–node3 since 2026-12-04; NetworkManager on node4), and the router's DHCP pool
(.110–.254) holds none of them. It forwards TCP 2345 to node4, UDP 51821–51824 to the
four `wg1` endpoints and, since 2026-12-07, TCP 443 and 80 to node1's Caddy, and nothing
else.

### Overlay

WireGuard `wg1`, `10.44.0.0/24`, a **full mesh** between all four machines —
not hub-and-spoke, so any one node can fail without partitioning the others.
Each peer carries a single `/32` `AllowedIPs`. Every database, Vault and SFTP socket
binds to the overlay address only.

The owner's devices use a range of their own, `10.44.1.0/24`: the Windows laptop `.11`
and the iPhone `.13` since 2026-12-05, the Mac `.12` not yet. ufw grants that range SSH on every node and LocalStack on node4; the
Docker-published services never pass ufw's INPUT chain, and since 2026-12-06 they all admit
it by the owner's decision: PostgreSQL's `pg_hba` lists `10.44.1.0/24`, SFTP accepts the
owner's laptop key. Every service answers by its own protocol from all four nodes
and from the devices' range (`scripts/probe-services.py` and `scripts/probe-as-device.sh`,
15 of 15), and none along the LAN route. Seq on node4 (since 2026-12-15) has no ufw rule
and is not in that count: its two ports are published on `10.44.0.4` only, and from node3
along a LAN route neither answered while the overlay guard counted the drops. The probe
from the devices' range, with Seq's two ports and its private name added, passed 24 of 24
on 2026-12-15. The owner's connection sheet: [`../connect.md`](../connect.md). The servers'
range stays theirs.

node4 joined `wg1` as `10.44.0.4` on 2026-11-24; Ansible still reaches the fleet over the
LAN via SSH. The old laptop's tunnel `wg0` (`10.10.10.0/24`, node1's UDP 51820) was
removed on 2026-12-04, with node4's restored copy of it.

### Edge

`node1-gateway` is the only machine that listens on a public port other than SSH.
Caddy has two listeners on two host addresses, so a private name cannot be served to the
Internet by a mistake in a matcher. The public one, on the LAN address (the router's
target for TCP 443 and 80), serves only the public names and aborts any other name. Since
2026-12-07
those are `pulse.homelab.<domain>`, proxied over the overlay to Pulse's dashboard on node4,
and the company's site: `<domain>` and `portal.<domain>`, proxied over the overlay to the
site's own Caddy on node4 with its certificates checked, and `www.<domain>`, a redirect to
the apex ([company-site](../runbooks/company-site.md)). The private one, on the overlay
address, serves the private names under one wildcard certificate, and only to the overlay
and the owner's devices; the company's administration, `admin.homelab.<domain>`, and Content Studio, `studio.homelab.<domain>`,
are two of them. Certificates come by DNS-01 at Cloudflare, so issuing them opens
no port; `homelab-ddns` keeps the public names on the home address. Everything else — databases, Vault, Sentinel, SFTP —
is overlay-only and is never reachable from the LAN, let alone the Internet. Binding to
the overlay address is not enough on its own (Docker's DNAT bypasses ufw); the overlay
guard in the `firewall` role is what makes it hold — see
[`../security/posture.md`](../security/posture.md).

## Service catalog

What runs where, as deployed. "Overlay" means bound to that node's `wg1` address and
reachable only over WireGuard.

| Service | Node | Version | Listens on | State lives in | Backed up | Failover / runbook |
|---|---|---|---|---|---|---|
| Caddy (edge) | node1 | 2.11.9, local build with the Cloudflare DNS plugin | public: LAN address `:443`, `:80` (redirect only), the router's target; `pulse.homelab.<domain>` → `10.44.0.4:8088`; `<domain>` and `portal.<domain>` → `https://10.44.0.4:443` (the company's Caddy, checked against its own root); `www.<domain>` → 308 to the apex; `cunningbears.` and `cunningbears-api.homelab.<domain>` → `10.44.0.4:8096` (The Cunning Bears' test copy, since 2026-12-13); private: overlay `:443` for `vault.`, `git.`, `rabbitmq.`, `bulgaria.`, `seq.`, `cunningbears-seq.`, `studio.`, `my.`, `admin.homelab.<domain>` (the last → `https://10.44.0.4:443`; `bulgaria.` → `http://10.44.0.4:8095`; `seq.` → `http://10.44.0.4:8097`, since 2026-12-15; `cunningbears-seq.` → `http://10.44.0.4:8096`; `studio.` → `http://10.44.0.4:5187`, since 2026-12-22, the app admitting only this peer and this name; `my.` → `http://10.44.0.4:8088`, since 2026-12-22, Pulse's dashboard under the owner's own name, which the receiver answers with the owner's view over WireGuard), overlay `:80` (`/health`, redirects). Certificates by DNS-01 (since 2026-12-07). Since 2026-12-22 every counted name sends a shortened line for each request (no link, the address cut to its /24) to the visits counter on node1 (`portal.` joined them the same day, once the owner asked for it too), through a Unix socket mounted into the container; no new port. That is the only access log: since the same day no name keeps one of its own (the owner's decision), and Caddy's own messages keep no link, no header and only the /24 | `caddy_data` volume (ACME account and certificates) | config in this repo; certificates are issued again if lost | — |
| Vault | node1 | 2.2.2 | overlay `:8200` (initialised and set up 2026-12-19; seals on restart; unseals itself once the key is enrolled, else by hand) | Raft data dir | nightly Raft snapshot (`vault.snap`, since 2026-12-06), checked by the monthly drill | [vault-init](../runbooks/vault-init.md) |
| Tang (for Vault's automatic unsealing) | node3, node4 | distribution package, socket-activated | overlay `:7500`, the gateway only | `/var/lib/tang` | not backed up: new keys, then enrol again | [vault-init](../runbooks/vault-init.md#unsealing-by-itself-clevis-and-tang) |
| SFTP | node1 | atmoz/sftp (digest-pinned) | overlay `:2022` | `~/stacks/edge/sftp_data` | nightly tree + live mirror on node3 | promote the mirror (`chown 1001:1001`) |
| RabbitMQ | node1 | 3.13.7 | overlay `:5672`, `:15672` (UI) | volume | definitions nightly (not messages) | — |
| PostgreSQL primary | node2 | 16.16 | overlay `:5432` | volume | nightly `pg_dump` of every database + globals | manual — [postgres-promotion](../runbooks/postgres-promotion.md) |
| PostgreSQL standby | node3 | 16.16 | overlay `:5432` | volume | — (a replica is not a backup) | promoted by hand |
| Redis (master/replica) | node2, node3 | 7.4.12 | overlay `:6379` | data dir (AOF) | nightly RDB from the live master | automatic — [redis-failover](../runbooks/redis-failover-and-reboots.md) |
| Redis Sentinel ×3 | node1–3 | 7.4.12 | overlay `:26379` | config dir (owned by Sentinel) | — | quorum 2 of 3 |
| App host (nginx) | node3 | 1.27.5 | overlay `:8080` | `~/stacks/apphost` | SQLite snapshots nightly | — |
| Gitea | node3 | **1.22.6 live**; 28.4.0 at a pinned digest is planned, not applied (see [Gitea and CI](#gitea-and-ci-m10)) | overlay `:3000` (HTTP), `:2223` (SSH); `https://git.homelab.<domain>` via Caddy, from the overlay and the owner's devices only (the old `/git/` redirects there) | volume | nightly `gitea dump` | [backup-restore](../runbooks/backup-restore.md) |
| act_runner | node3 | **0.6.1 live**, with the root Docker socket; it leaves with the planned Gitea upgrade (it has no repository with Actions) | — | runner data dir | — (re-registers) | — |
| SFTP mirror | node1 → node3 | lsyncd → rrsync | SSH over `wg1` | `/srv/homelab-sync/data/sftp-mirror` | — (it is a mirror) | — |
| Health check + alerts | all four | — | outbound HTTPS to ntfy.sh only | `/var/lib/homelab-check` | — | [alerts](../runbooks/alerts.md) |
| netconsole receiver | node3, from node1 and node2 | kernel netconsole | LAN `192.168.0.103:6666`/`:6667` UDP, each from its sender only | node3's journal (`journalctl -t netconsole-<host>`) | — | — |
| LocalStack | node4 | 4.14.0 (community, digest-pinned, frozen), on a rootless Docker daemon as user `localstack`; S3, SQS, Lambda, EventBridge tested | overlay `:4566` | memory; a restart empties it | — (disposable by design) | redeploy: `localstack.yml` |
| HomeLab Pulse receiver | node4 | this repository's .NET code on ASP.NET Core 10.0.15; image built on node4 from the commit | overlay `:5080`: the agents' ingest, the API, `/health/*`; never behind a public name | SQLite, `/opt/homelab/pulse/data/pulse.db`, raw samples 7 days; since the visitor counter (deployed 2026-12-13) also visitors' addresses, 30 days, and their count; for the Sites page the checks, 35 days, and the days and outages, 400 days; since 2026-12-22 the visits to the sites, counted by minute (35 days) and by day with their countries (400 days), and never an address or a link; also since 2026-12-22, in memory only (6 hours, lost on restart), fail2ban's own recent bans by jail and country, never an address, shown the same to the owner and a stranger (no geoblock drop and no other intrusion signal is on this map; see [posture](../security/posture.md#public-map-of-fail2bans-own-bans-pulse)) | — (telemetry that rebuilds itself; config in Git and ansible-vault) | redeploy: `pulse.yml`, [pulse](../runbooks/pulse.md) |
| HomeLab Pulse dashboard | node4 | nginx 1.30.8 (digest-pinned) serving the Angular build | overlay `:8088`: `/`, `/api/` (including the visitor counter's `POST /api/v1/visits`), `/hubs/`; 404 for `/internal/*` and `/health/*`. Public through Caddy since 2026-12-07 (checked through the router's forward from inside the home, not yet from outside). No access log and no error message below `crit` since 2026-12-22 (the owner's decision: nothing of the visitors) | — | — | as above |
| Pulse agents | all five (node1-ci since 2026-12-31) | this repository's Python code; systemd timers (15 s host, 60 s SMART and Docker); node4's also reports its applications and releases (since 2026-12-09). Since 2026-12-09 node4's `pulse-pipelines` producer, a sandboxed unit every 15 s that asks GitHub (HTTPS to the Internet, a read-only token, nothing else reachable) for the runs of the pipelines in `pulse.yml` and the Pipelines screen that shows them. For the Sites page (since 2026-12-21) node4's `pulse-sites` producer, sandboxed, asks 12 portals and sites (11 before Content Studio, 2026-12-22) for a page every 15 s through node1's Caddy and, for all but Vault and Studio, straight from the application. Since 2026-12-22 node1's `pulse-visits` counts the visits to the sites from Caddy's shortened lines (a long-running unit with no network; it keeps counts only), and `pulse-countries` rebuilds its table of countries once a month from the five registries' public lists (HTTPS to the Internet, nothing private reachable). Since 2026-12-29 (the owner's go-ahead; `pulse_visit_places`), node1's `pulse-places` rebuilds a table of cities and kinds of network once a month from DB-IP's free lists (the same sandbox), and the counter then also counts each visit by place, with no address, in `/var/lib/pulse-visits/places/`. On every node (node1-ci since 2026-12-31), since 2026-12-22, `pulse-fail2ban` reads the sshd jail's own log once a minute (group `adm`, no network) and reports its recent bans by jail and country, never the address | — (they post to `10.44.0.4:5080` over `wg1`) | outbox `/var/lib/pulse-agent`; on node1 today's counts and the table of countries in `/var/lib/pulse-visits`; on all four fail2ban's recent bans in `/run/pulse-fail2ban` (cleared at boot, like every `/run`) | — | [pulse](../runbooks/pulse.md) |
| Company site | node4 | the company's own deployment kit (a private repository, not managed here), since 2026-12-07; it deploys its `main` by itself after a signed release (the [deployer](../runbooks/deploy-after-merge.md), commit `772571a` since 16:02 UTC that day), from the clean checkout `/srv/deploy/company` with its settings in `/var/lib/wbss`: its own Caddy (`TLS_MODE=upstream`, certificates of its own authority), three ASP.NET sites (public site, administration, recipients' portal), PostgreSQL 18 | overlay `:80`, `:443`, the kit's Caddy; the Internet and the devices reach the public names through node1's Caddy, the administration only on the private listener | its PostgreSQL volume; dumps in `/var/lib/wbss/backups` on node4 (14 days) | since 2026-12-07: nightly dump, encrypted, to node3's `/srv/company-backups` (14 days, out of node4's reach; not in node1's archive, on purpose); restore drilled the same day ([backup-restore](../runbooks/backup-restore.md#the-company-sites-database)) | [company-site](../runbooks/company-site.md); the kit's `scripts/rollback.sh` |
| MongoDB | node4 | 8.0.38 (digest-pinned), a single-node replica set `homelab`, authentication on, WiredTiger cache 1 GB, since 2026-12-07 | overlay and loopback `:27017` | volume | nightly `mongodump` in node1's archive; restored in the drill the same day | no HA; redeploy: `mongodb.yml`, [backup-restore](../runbooks/backup-restore.md#mongodb) |
| TheBulgariaWeLost | node4 | the owner's community archive from its public repository at a pinned commit, in the project's staging mode, since 2026-12-07: seven containers with its own MongoDB 8, OpenSearch and SFTP store | overlay `:8095` (its Caddy, plain HTTP); `https://bulgaria.homelab.<domain>` via node1, from the overlay and the owner's devices only | its own volumes | nightly copy to node3's `/srv/company-backups` (14 days); restored into a throwaway stack the same day | [bulgaria-archive](../runbooks/bulgaria-archive.md) |
| The Cunning Bears (test copy) | node4 | the street-food ordering site the owner builds, from its own repository, since 2026-12-13: images of a commit copied from the owner's computer and started by hand; five containers: its Caddy, the API, the web site, PostgreSQL 18 and Seq; Stripe in test mode | overlay `:8096` (its Caddy, plain HTTP); `https://cunningbears.homelab.<domain>` and `https://cunningbears-api.homelab.<domain>` via node1, public; `cunningbears-seq.` (its Seq) from the overlay and the owner's devices only | `/srv/deploy/thecunningbears-test` | — (test data, disposable by design) | [cunning-bears-test](../runbooks/cunning-bears-test.md) |
| Seq | node4 | 2026.2.17886 (digest-pinned), the structured log server, since 2026-12-15; the free Individual licence (one user, the owner's own use); one container with a read-only root, an unprivileged uid, one capability and a 768 MiB memory cap. Not the Seq inside The Cunning Bears' test copy, which keeps its own | overlay `:8097` (web UI and REST API) and `:5341` (ingestion only: CLEF and OTLP over HTTP, an ingest key required), both published on `10.44.0.4`, never on `0.0.0.0`; no ufw rule. Reached at `https://seq.homelab.<domain>` (Caddy's private listener on node1, since 2026-12-15) and at `http://10.44.0.4:8097`, both over WireGuard only | `/opt/homelab/seq/data`; events kept 14 days, Debug and Verbose events 2 days; Seq stops taking events when the volume has under 20 GiB free | the configuration only (keys, signals, retention rules, settings, users, dashboards); the events are not, on purpose. Seq's own backup at 23:30 UTC on node4 (the last 7), and at 23:50 UTC an encrypted copy to node3's `/srv/company-backups` (14 days), with an alert when the newest is over 26 hours old; restored into a throwaway Seq in the drill (2026-12-15) | redeploy: `seq.yml` ([seq](../runbooks/seq.md#deploy)); restore: [seq](../runbooks/seq.md#restore), not yet run on the live data directory |
| WBSS Content Studio | node4 | the owner's video studio from a private repository, built on node4 from Git, since 2026-12-22 (release `cc19596`, its REL-00; since 2026-12-29 `03d2f45`, the admin page for the integrations and the client in the same repository as the backend): one ASP.NET Core and Angular app with a Playwright and FFmpeg runner (user `app`, `cap_drop: ALL`, 2 CPUs, 2 GiB, swap off) and its own PostgreSQL 17.12 (1 CPU, 512 MiB); one owner, one worker, simulation mode only so far, about 120 MiB idle and 770 MiB at the peak of a render | overlay `10.44.0.4:5187` only; the overlay guard drops every source but node1 for the port, and the app admits only node1's address and the exact name. Reached at `https://studio.homelab.<domain>/produce` (Caddy's private listener on node1, since 2026-12-22). The database publishes nothing. Since 2026-12-28 its containers cannot open the overlay, the LAN or node4's own addresses (rules for the project's bridge, [runbook](../runbooks/studio.md#egress-guard)) | volumes `studio-data`, `studio-media` (the videos), `studio-keys`; settings and the access code in `/srv/studio` (root, 0700) | since 2026-12-22 at 23:00 UTC every night: the database, the videos, the keys and the settings as two encrypted files through the company drop box to node3's `/srv/company-backups` (14 days) and onto every stick, with an alert when the newest is over 26 hours old; restored into a throwaway stack by the drill (2026-12-22, 12 s) | [studio](../runbooks/studio.md); redeploy `studio.yml`, later releases by the [deployer](../runbooks/deploy-after-merge.md) after a signed commit; the way back is built into `studio-deploy` |
| Route Racoon (staging) | node4 | a private API-gateway platform from the owner's private repository, built on node4 from Git at `965ae60`, since 2026-12-23: PostgreSQL 17.6 and Redis 8.6 of its own, three .NET 10 applications (`host`, `gateway`, `ui`; non-root, read-only root, `cap_drop: ALL`, `mem_limit` 768/512/512 MiB) and its own Caddy with a private certificate authority; one copy, no HA; about 300 MiB a minute after the start | `127.0.0.1:18443` only (Caddy's one published port), reached through an SSH tunnel; refused from node1 and node2 on node4's LAN and overlay addresses. No name on node1 yet. The other containers publish nothing | volumes `postgres_data`, `redis_data`, `caddy_data` of the project `route-racoon-staging`; settings and secrets in `/srv/route-racoon/checkout/deploy/staging/.env` (root, 0600) | `backup.sh` of the bundle dumps the database before a different release starts, to `backups/` in the checkout; nothing copies the dumps off node4 and they are not in the nightly backup; restore tried on a development machine only, not on node4 | [route-racoon](../runbooks/route-racoon.md); redeploy `route-racoon.yml`; the way back is the older commit as `route_racoon_release` (a migration is not undone) |
| Backup job | node1 (+ copy on node3) | — | — | `~/backups` (21 complete), node3 30 days and always the newest 14; since 2026-12-19 also the newest 21 on a USB stick in every node (`/srv/usb-backup`, copied and read back by the `usb_backup` role at 01:00 and 01:30 UTC; node2 and node4 fetch from node3 over the overlay, read-only); every stick also holds the company, TheBulgariaWeLost, Seq and (since 2026-12-22) Content Studio copies for 14 days | monthly restore drill from node4 | [backup-restore](../runbooks/backup-restore.md#usb-sticks) |

Planned on node4 (not deployed): Vaultwarden — see the [roadmap](../roadmap.md).

## Data resiliency

### PostgreSQL 16 — asynchronous streaming replication

Primary on node2, standby on node3, bootstrapped with `pg_basebackup` and held by
replication slot `node3_slot`. Asynchronous was chosen deliberately: synchronous
commit on spinning disks would make every write wait on the slower of two HDDs.

**There is no automatic PostgreSQL failover.** Promotion is a deliberate manual
operation, because promoting while the old primary is merely unreachable creates two
primaries and forces a `pg_rewind` or a full re-basebackup to recover.

### Redis 7 — replication with Sentinel

One master, one replica, and **three Sentinels** (node1, node2, node3) with
`quorum 2`, monitoring a master named `homelab-redis`.

Sentinels run on the three wired nodes only. The laptop is excluded on purpose: a
Wi-Fi Sentinel introduces false failure detections, and quorum stability matters more
than an extra vote.

**Quorum arithmetic is the thing to understand here.** Three Sentinels with quorum 2
tolerate exactly one Sentinel loss. With two Sentinels down, the survivor cannot reach
quorum and **no failover can occur** — this is not a bug, it is the designed trade-off,
and it was observed in practice on 2026-11-18 when two nodes were offline
simultaneously.

### SFTP mirror

`lsyncd` on node1 watches the SFTP tree and mirrors it to node3 over the overlay via
`rsync`-over-SSH, using a dedicated ed25519 key restricted in node3's
`authorized_keys` to node1's overlay address with no pty or forwarding.

Deletions propagate while lsyncd is running (`delete = "running"`), but it never
performs a bulk delete at startup, so an empty or unmounted source cannot wipe the
mirror. Ownership is **not** mirrored — rsync runs unprivileged on the target, so
promoting the mirror requires `chown -R 1001:1001` on the target directory.

This is a mirror, not a backup: it faithfully replicates deletions and corruption.

## Application hosting

Applications run on **node3**, behind nginx bound to the overlay address only. The
only path in from outside will be Caddy on the edge, one public name per deployed
application:

~~~
Internet → router → node1 LAN :443 (Caddy, the only public listener)
                       ↓ overlay
                    node3:8080 (nginx) → application containers
~~~

None is deployed yet, so no public name points there: since 2026-12-07 Caddy's public
listener no longer sends unknown names to the app host. Over WireGuard the app host
answers at `10.44.0.3:8080`.

The company's site is the exception. It is a deployment kit of its own, with its own Caddy
and PostgreSQL 18, and runs on node4, where it already ran as a development server; node1
proxies to it over the overlay ([company-site](../runbooks/company-site.md)).

node3 was chosen by elimination. node1 terminates public traffic and holds Vault,
which makes it the worst possible neighbour for application code — a compromised app
there would already be inside the security boundary. node2 is the PostgreSQL write
primary, and the single spinning disk is already the platform's ceiling. node3 has
the largest disk and a read-mostly workload.

Vhosts go in `stacks/apphost/sites/`, static files in `stacks/apphost/www/`.
Application containers join the shared `apphost` Docker network and are reachable by
name from nginx. **Applications must never publish on `0.0.0.0`** — Docker writes its
port rules ahead of ufw's INPUT chain, so the bind address, not the firewall, is what
keeps them off the LAN. The role asserts this for nginx itself.

### SQLite

SQLite databases live in `stacks/apphost/sqlite/`. They are backed up with
`sqlite3 .backup` rather than a file copy: copying a database while it is being
written captures a torn page, whereas the backup API is consistent under concurrent
writes.

## Messaging

RabbitMQ 3.13 runs on **node1**, with AMQP on `10.44.0.1:5672` and the management UI
on `:15672` — both overlay-only. It sits on the edge node precisely because it is the
one node whose disk is comparatively idle; a broker with persistent queues competing
with PostgreSQL for the same spindle would be the worst placement available.

Its memory high-watermark is set as an **absolute** value rather than a fraction, so
its appetite cannot grow if a node is ever given more RAM, and a disk-free limit
blocks publishers before a filling disk takes PostgreSQL down with it.

## Backups

Nightly, on a systemd timer, stored on **node1** — a third machine, so losing either
data node does not take the backups with it — and **copied to node3's disk** after every
run, so node1's single old HDD never holds the only copy.

The job covers `pg_dump` of every database on the PostgreSQL primary plus its roles
(`pg_dumpall --globals-only`), a Redis RDB snapshot, RabbitMQ definitions, a `mongodump` of node4's
MongoDB with its oplog, the SFTP tree and node1's WireGuard configuration. node3 snapshots its own SQLite databases and Gitea (`gitea
dump`) at 23:40 and the job pulls them through the rrsync-confined `homelab-sync`
account. Archives are **AES-256 encrypted at rest**, because none of these disks are
encrypted and the hardware is second-hand. A part that cannot be read costs only itself:
the rest is archived and copied, and the run fails. Retention is 21 archives on node1,
pruned only by a complete run, and 30 days on node3, which always keeps the newest 14.
node3 moves each copy out of the sync account's reach as it lands (`/srv/homelab-backups`),
so root on node1 can neither delete nor overwrite the copies already there.
Restore: [`docs/runbooks/backup-restore.md`](../runbooks/backup-restore.md).
The company site's database on node4 has a job of its own (role `company_backup`, since
2026-12-07): at 23:20 UTC node4 runs the kit's own dump, encrypts it with the same
passphrase, checks that it decrypts back to the dump, and pushes it to node3 through a
write-only drop box. node3 moves it out of reach as it lands (`/srv/company-backups`) and
prunes after 14 days, the period the site's privacy notice states. That is why it is not
in node1's archive, which keeps 30 days and more copies. Restore and drill:
[backup-restore](../runbooks/backup-restore.md#the-company-sites-database).
TheBulgariaWeLost has a job of its own too (role `bulgaria_backup`, since 2026-12-07): at
23:40 UTC its database, files and journal of deleted accounts go, encrypted, through the
same drop box, with the same 14 days
([bulgaria-archive](../runbooks/bulgaria-archive.md#backup)).
Seq's configuration has a job of its own as well (role `seq_backup`, since 2026-12-15):
at 23:50 UTC node4 asks Seq for a fresh backup, encrypts it with the company backup's
passphrase, checks that it decrypts back, and pushes it through the same drop box. It
holds the keys, signals, retention rules, settings, users and dashboards. The events are
not backed up, on purpose. node3 prunes after 14 days, and an alert fires when the newest
copy is over 26 hours old ([seq](../runbooks/seq.md#backup)). The drill's Seq step
restores the newest copy into a throwaway Seq (`restore-drill.yml --tags seq`; first run
2026-12-15: 7 keys, 6 signals, 3 retention rules, 17 s). A restore into the live data
directory has not been run.
Content Studio has one too (role `studio_backup`, since 2026-12-22): at 23:00 UTC node4 waits for
an idle moment, pauses the app for the seconds it takes to dump the database and copy the videos
and the keys, and sends two files, each encrypted with the company backup's passphrase, read back
and compared: the data (database and videos) and, apart, the keys and settings, which open the
rest. node3 prunes after 14 days, the sticks as well, and an alert fires when the newest data
file is over 26 hours old ([studio](../runbooks/studio.md#backup)). The drill restores the
newest pair into a throwaway database and a throwaway app on a network that leads nowhere, signs
in with the restored access code and downloads every finished video (`restore-drill.yml --tags
studio`; first run 2026-12-22: 12 s, one project, one run, eight files byte for byte). A restore
into the live data has not been run.

Two properties matter more than the schedule:

- **Roles are discovered at runtime, never assumed.** Sentinel moves the Redis master
  and a promotion moves the PostgreSQL primary, so a hardcoded host would silently
  start dumping a read-only standby. The first run found the Redis master on node3,
  where the 2026-11-18 failover had left it.
- **Every run verifies its own archive** by decrypting and listing it, and deletes it
  on failure. An unverified backup is a guess.

The current format was restored end to end on 2026-11-29, into throwaway containers on
node4 and from node3's copy. The drill is a playbook, `restore-drill.yml`, run monthly by
a timer on node4; its limits are in
[the runbook](../runbooks/backup-restore.md#drill-about-monthly-an-untested-backup-is-a-guess).

Note that neither the PostgreSQL standby nor the SFTP mirror is a backup — both
propagate `DROP TABLE` and corruption within milliseconds. Only these archives do.

## Failover: PostgreSQL is manual, Redis is automatic

| | PostgreSQL | Redis |
|---|---|---|
| Detection | manual | Sentinel, `down-after 20s` |
| Promotion | manual (`pg_promote()`), [runbook](../runbooks/postgres-promotion.md) | automatic, needs quorum 2 of 3 |
| Old primary rejoining | manual re-basebackup (`pg_rewind` possible since `wal_log_hints` was enabled on 2026-11-21) | automatic demotion to replica; the role is persisted on disk |

Both halves of this were exercised unintentionally on 2026-11-18 when node2 was lost
for 28 hours. Redis promoted node3 and, on node2's return, demoted it to a replica
without intervention. PostgreSQL was deliberately **not** promoted, so when node2
returned it was still the single primary and the standby resumed streaming on its own.
Had it been promoted, the applications could not even have connected (the standby had
no `pg_hba` for them until 2026-11-21) and recovery would have meant a full
re-basebackup.

## Control plane

Ansible configures machines and services from the controller, node4 (the reinstalled
laptop), and Claude Code works from the same machine. Roles live in
[`ansible/`](../../ansible/README.md) and are driven by inventory and group variables
rather than per-machine special cases; `playbooks/site.yml` runs every layer in order.
Secrets are held in `ansible-vault` files that are git-ignored, unlocked by the homelab
password ([secrets management](../security/secrets-management.md)). The controller is
rebuilt from an encrypted recovery bundle that the installer stick carries
([controller recovery](../runbooks/controller-recovery.md)).

HashiCorp Vault 2.2.2 runs on node1 with Raft storage behind self-signed TLS. It was
**initialised on 2026-11-21** (one unseal key, held offline by the owner) and is published
on the overlay only; it seals on every restart, and unseals itself once the owner has
enrolled its key (Clevis and Tang, installed 2026-12-30). It holds no secrets yet — see
[Planned](#planned-not-deployed) and
[`docs/runbooks/vault-init.md`](../runbooks/vault-init.md).

Gitea 1.22.6 and its Actions runner (act_runner 0.6.1, root Docker socket) run on
**node3** (moved off the laptop); no job has run yet. Planned, not applied: Gitea 28.4.0
and a runner in a rootless Docker daemon of an unprivileged account, which replace them
(roadmap M10, [Gitea and CI](#gitea-and-ci-m10)). The owner accepted on
2026-12-09 that those jobs get a Docker socket, of the rootless daemon only.

## Gitea and CI (M10)

**Partly applied.** Live since 2026-12-31 on node1-ci (the former gateway): the account `ci`, its
rootless Docker daemon, the CI slice, the egress guard and the Caddy lock. **Not applied:** Gitea
28.4.0 and the Gitea runner; the live Gitea is 1.22.6 with the old runner (catalog above). The
sequence and the owner's go-ahead phrases are in
[roadmap M10](../roadmap.md#m10--repositories-to-gitea-light-ci-in-gitea-heavy-ci-stays-in-github).

| Component | Node | What it is | Cost and limits | Runbook |
|---|---|---|---|---|
| Gitea 28.4.0 | node3 | the pinned `gitea/gitea` image (not a `-rootless` or `-dind` variant); a hardening block in the compose environment; memory ceiling 768 MB without swap; forward-only SQLite migration, so rollback is the pre-upgrade tar, not an older image | ceiling 768 MB (about 170 MB at rest today); the plaintext tar in `/srv/gitea-pre-upgrade` is temporary | [gitea-upgrade](../runbooks/gitea-upgrade.md) |
| Upgrade guard | node3 | a `site.yml` or `gitea.yml` run on a node that still runs a different image changes nothing until `-e gitea_upgrade_confirmed=true`; a fresh node (no container, no data) is not stopped | none | [gitea-upgrade](../runbooks/gitea-upgrade.md) |
| CI account and rootless daemon | node1-ci | **live**: account `ci` (fixed uid, no groups, nologin, home mode 0700 outside the owner's home) running its own Docker daemon; role `ci_docker`, stages `none` (default) / `base` / `runner` | the CI slice below | [ci-docker](../runbooks/ci-docker.md), [ci-node](../runbooks/ci-node.md) |
| Runner | node1-ci | `gitea/runner` at a pinned digest, registered at organisation scope, using the rootless daemon's socket; replaces act_runner | inside the CI slice | [ci-docker](../runbooks/ci-docker.md) |
| GitHub runner | node1-ci | **live** (registered 2026-12-31, no job run yet): the official `actions/runner` image at a pinned digest, one container for the private repositories of the owner's GitHub organisation, in the same rootless daemon; an organisation with a public repository is refused | inside the CI slice; up to 1.6 GB each | [ci-node](../runbooks/ci-node.md) |
| CI egress guard | node1-ci | **live**: iptables rules in the `raw` table's `OUTPUT` chain, matched by the `ci` uid: jobs reach the internet, Gitea (through Caddy) and DNS, and not the overlay, the LAN, the router or the other nodes. A rootless daemon's traffic never crosses `DOCKER-USER`, which is why the match is by uid | a few rules; a recheck timer every minute | [ci-egress-guard](../runbooks/ci-egress-guard.md) |
| Caddy lock | node1 | **live**: `edge_git_only_hosts`: the runner's overlay address may reach only the `git` name on Caddy; the guard role refuses to allow job traffic to Caddy until the lock is in the inventory. Applying it restarts Caddy (every name behind it is down for seconds) | none | [ci-egress-guard](../runbooks/ci-egress-guard.md) |
| Organisation and machine accounts | node3 | role `gitea_repos`, stage `org`: a private organisation, the read-only bot `homelab-deployer`, and the non-admin `homelab-provisioner` that owns the organisation; no site-admin token exists | none resident | [gitea-repos](../runbooks/gitea-repos.md) |
| homelab-check drop-ins | node1-3 | `/etc/homelab-check.d/*.sh`, run as root by `homelab-check`: `gitea.sh`, `ci-docker.sh`, `ci-egress.sh`, `exports.sh`, plus the `pg:replay-lag` check; alerts go to ntfy, not Pulse (Pulse sends none). The Gitea drop-in is installed only with `gitea_monitor_enabled` | seconds of CPU every five minutes | [alerts](../runbooks/alerts.md) |
| Gitea backup and restore | node3 | `node_exports` keeps the dump, a refs list and the SSH host keys; `scripts/gitea-restore.sh` and the drill are extended for real repositories | see the backup budget in the plan: it grows with the repositories' size, unmeasured | [gitea-restore](../runbooks/gitea-restore.md), [backup-restore](../runbooks/backup-restore.md) |

Pulse does not watch the rootless daemon (its Docker producer reads the root daemon), so
the old `ci-runner` mapping was removed from the Pulse inventory and the runner is watched
by the drop-ins. Pulse's Gitea Actions probe was rewritten for the 28.x database schema
(offline-tested, not run against 28.4.0).

**CI node budget.** node1-ci runs nothing but CI: one
slice with `MemoryHigh` 2600 MiB, `MemoryMax` 2800 MiB, no swap, 180% CPU and `io.max` limits on the
disk (80 MiB/s read, 60 MiB/s write; `IOWeight` does nothing with `mq-deadline`). `cpu` and `io` are
delegated to the user manager of `ci` only, otherwise a job's own `--cpus` and `--memory` are
silently ignored. Job images take about 5 to 10 GB; the daemon's data root has a 25 GB alert. The
limits are set; how jobs behave under them is not measured yet.

**CPU limit.** node1's Pentium G620 has SSE4.2 and POPCNT but no AVX: MongoDB 5 and later (the
`mongo:8.0` of TheBulgariaWeLost's workflows) does not start there. Whether the JavaScript runtime
for actions, .NET and the other images run on it is plan gate 0.0.

## Planned, not deployed

- **Gitea 28.4.0, its runner and the repositories (M10).** Code written offline, nothing of it
  applied (the CI machine itself is set up); see [Gitea and CI](#gitea-and-ci-m10).
- **Vault in use.** Initialised, with the owner's admin login and the root token revoked
  (2026-12-06) and a nightly Raft snapshot, but it holds no secrets yet: the first
  consumers are roadmap M7.
- **node4.** Reinstalled headless on 2026-11-22 (installer in `installer/`) and the
  controller again, with the firewall, overlay guard and Fail2Ban since 2026-11-24;
  Docker, smartd and the watchdog since the same day (roadmap M3). LocalStack since 2026-12-06;
  HomeLab Pulse, the company's site, MongoDB 8 (on the only AVX machine) and
  TheBulgariaWeLost since 2026-12-07; a test copy of The Cunning Bears since 2026-12-13;
  Seq since 2026-12-15; then Vaultwarden (M5). On `wg1` since 2026-11-24.
- **TheBulgariaWeLost, the rest.** The first administrator account; a restore onto the
  live stack has not been run; whether it ever becomes public is the owner's open decision
  ([bulgaria-archive](../runbooks/bulgaria-archive.md)).
- **The company's site, the rest.** The kit's own launch gates; the owner's legal details;
  its secrets (`settings.env`) into ansible-vault or the recovery bundle; an alert on its
  backup's age ([company-site](../runbooks/company-site.md)). Its database backup off node4,
  the restore drill and the first administration account are done (2026-12-07).
- **Seq, the rest.** A Pulse row for it (the public dashboard would list an application
  named `seq`, so it waits for the owner's agreement and a full `pulse.yml` run); any
  client that sends logs (the Pulse receiver by OTLP to
  `10.44.0.4:5341`, the company's site, The Cunning Bears); the move of The Cunning Bears'
  test copy from its own Seq to this one, once this one is proven (the owner, 2026-12-15);
  host logs (journald, Docker), a separate decision; a reboot test of node4 and a restore
  into the live data directory ([seq](../runbooks/seq.md)).
- **Remote access over WireGuard, the rest.** The Windows laptop and the iPhone are peers
  since 2026-12-05; the Mac is not yet. SSH to node4 through a router forward (port 2345)
  is still open, a tracked gap that closes once the owner agrees.
- **Public ingress, the rest.** Since 2026-12-07 the router forwards TCP 443 and 80 to
  node1, so the public listener, and with it the Pulse dashboard and the company site's
  public names, is on the Internet. It was checked through that forward from inside the
  home (the router loops its public address back): the public names answered and the
  private ones did not. The check from a network outside the home is not done yet.
- **Monitoring, the rest.** Since 2026-12-07 Pulse reads PostgreSQL and Redis on both
  data nodes (account `pulse-monitor`, statistics and `INFO` only) and the company site's
  containers; since 2026-12-09 node4's applications (TheBulgariaWeLost among them), their
  releases and memory by application. It has no RabbitMQ probe (no queue exists yet), no
  Gitea Actions, app-host nginx or LocalStack readings, and it sends no alerts: those stay
  with the `alerts` role.

Order, dependencies and acceptance criteria: [`../roadmap.md`](../roadmap.md).

## Explicitly cut

These appear in older revisions of this repository and are **not** part of the
platform. They were removed to fit 3.7 GB of RAM per node, or for lack of a use:

- **MongoDB on the servers** — WiredTiger's memory appetite, the 4.4 series is
  end-of-life, and none of the three servers has AVX (required by 5.0+). It runs on
  node4 only.
- **Microsoft SQL Server** — does not fit alongside PostgreSQL and Redis.
- **Jenkins** — a JVM controller plus agents did not fit beside the data services;
  CI/CD is Gitea Actions.
- **Terraform** — nothing provider-managed exists to manage; revisit with DNS
  automation for TLS.
- **A dedicated DevOps node** — there was no fifth machine; the one that arrived on
  2026-12-25 has no role yet.

RabbitMQ was cut at first and **reinstated on 2026-11-20** (see Messaging).

## Operating-system reality

Ubuntu Server **22.04.5** on node1 and node3, **24.04** on node2, **26.04** on the
laptop. The repository's earlier claim of "24.04 LTS everywhere" is aspirational, not
current. Mixed versions are accepted
deliberately: reinstalling working data nodes to align a version number is not worth
the outage, and the Ansible roles are written to work on both.
