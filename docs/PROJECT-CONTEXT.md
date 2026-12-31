# Project Context

> **Read this first.** It is the handover document for anyone — human or agent —
> picking this platform up without prior context. It records not just *what* exists
> but *why it is the way it is*, including the compromises, the decisions that were
> reversed, and the traps that cost real debugging time.
>
> Last verified against the running systems: **2026-11-29** (a read-only audit on
> 2026-11-28, then fixes on 2026-11-29). What the audit found and what is still open is in
> [`audit-remediation-plan.md`](audit-remediation-plan.md).
>
> [`docs/architecture/overview.md`](architecture/overview.md) describes the topology.
> [`docs/security/posture.md`](security/posture.md) records verified security controls.
> This document explains the reasoning behind both.

---

## 1. What this is

A four-machine self-hosted platform built from second-hand desktop hardware, running
replicated PostgreSQL and Redis, a message broker, application hosting, self-hosted
git with CI, and encrypted backups — configured entirely through Ansible.

The repository is **public**. Architecture, automation and runbooks belong in it.
Credentials, private keys and real inventory do not, and are git-ignored.

**The goal** — one owner, these four machines, the services their applications need
(plus MongoDB, Vaultwarden, LocalStack and Seq on node4), reachable from anywhere by the owner
over WireGuard and by nobody else, encrypted backups with tested restores, and every
machine rebuildable from a USB stick and one password — and the milestones towards it
are in [`roadmap.md`](roadmap.md).

---

## 2. The hardware — this is the whole constraint

Everything in this platform is shaped by what these machines actually are. Read this
table before proposing anything.

| | `node1-gateway` | `node2-data-replica` | `node3-data` | laptop (`node4`) |
|---|---|---|---|---|
| Make | **Dell Latitude E6410** (laptop, 2010) | Lenovo 0385BE3 | **Dell OptiPlex 755** | Lenovo ThinkPad L470 |
| CPU | Core i5 M520 @ 2.40 GHz | Pentium G630 @ 2.70 GHz | Core 2 Duo E8400 @ 3.00 GHz | i5-6200U @ 2.30 GHz |
| Cores / threads | 2 / 4 | 2 / 2 | 2 / 2 | 2 / 4 |
| RAM | 3715 MB | 3742 MB | 3769 MB | 7304 MB |
| Disk | WD WD2500BEKT 233 G **HDD** | WD WD2500AAKX 233 G **HDD** | WD WD5000AAKX 466 G **HDD** | Samsung MZ7LN256 238 G **SSD** |
| Root filesystem | 227 G | 227 G | 456 G | 233 G |
| OS | Ubuntu **24.04.5** | Ubuntu **24.04.5** | Ubuntu 22.04.5 | Ubuntu **26.04.1** |
| Kernel | 6.8.0-155 | 6.8.0-149 (-151 installed, reboot pending) | 5.15.0-181 (-204 installed, reboot pending) | 7.0.0-44 (since 2026-12-07) |
| NIC | `eno1`, wired | `eno1`, wired | `enp0s25`, wired | `wlp5s0` **Wi-Fi** (`enp0s31f6` unplugged) |
| LAN | 192.168.0.101 | 192.168.0.28 | 192.168.0.103 | 192.168.0.35 |
| Overlay | 10.44.0.1 | 10.44.0.2 | 10.44.0.3 | 10.44.0.4 |
| SSH port | **2222** | 22 | 22 | **2345** |

Two more measured facts, both found on 2026-11-21:

- **Every server NIC links at 100 Mb/s** although the NICs are gigabit — cabling or the
  switch/router port. Replication, backups and rsync are capped at ~11 MB/s.
- **node2 has no second data disk.** Its `sdb` is a forgotten Windows 11 installer USB
  stick — a boot-order hazard, not storage. Remove it before node2's next reboot.

**The gateway is a laptop since 2026-12-29.** node1's role moved, with its identity (LAN
address, `wg1` key, Vault's data, certificates, SFTP files and host keys), from a Lenovo desktop
to a Dell Latitude E6410, because the Lenovo stops on its own
([runbook](runbooks/gateway-move.md)). The machine calls itself `node5-gateway`; `node1-gateway`
stays the name of the role. Its CPU has SSE4.2 and AES and **no AVX**; its battery is at about
45% of design (a short UPS, no more); its disk has about 720,000 head parks, above the usual
rating, so watch that count. It was installed by hand with stock Ubuntu: the installer stick made
for it ([`installer/README.md`](../installer/README.md)) did not boot from one USB stick, and the
cause is not known.

**The Lenovo is the CI machine since 2026-12-31**, `node1-ci` at `192.168.0.105`, SSH 2222,
overlay `10.44.0.5` (Pentium G620: SSE4.2, no AVX; 3.7 GB; one 250 GB HDD; Ubuntu 22.04.5). It
was cleaned in place, so it is no longer the way back from the move. It still stops on its own
now and then (§2 above, the reason for the move), which now costs a CI job, not the edge.

Four facts from that table drive almost every decision:

1. **Every server disk is a spinning platter.** Disk I/O, not RAM or CPU, is the
   ceiling. The single highest-value upgrade available is one SATA SSD in whichever
   node holds the PostgreSQL primary.
2. **~3 GB of usable RAM per node.** Enough for two or three modest services, not for
   a full enterprise stack.
3. **Mixed OS versions, deliberately.** 22.04, 24.04 and 26.04 coexist. Nothing is
   reinstalled to align a version number.
4. **The laptop was not a server — that decision was reversed on 2026-11-21.** It was
   reinstalled headless as `node4` on 2026-11-22 (Ubuntu Server 26.04.1, Wi-Fi, suspend
   and lid switch disabled) and is the controller again; it becomes a server in roadmap
   M3. It is the **only
   machine with AVX**, which MongoDB 5.0+ requires; the Pentium G630, the i5 M520 and the Core 2
   Duo do not have it. See `installer/README.md`.

**CI machine: node1-ci (M10, base applied 2026-12-31).** It runs only CI: a rootless daemon of
the account `ci` in one slice of at most **2.8 GB** (`MemoryHigh` 2600 MiB, no swap, 180% CPU,
`io.max` 80/60 MiB/s), leaving about 0.9 GB for the system, behind an egress guard by uid and a
Caddy lock. The limits are starting values, not measured. A self-hosted **GitHub runner** for the
owner's organisation has been registered since 2026-12-31 (no job has run yet); **no Gitea runner**
(Gitea is not upgraded). MongoDB 5+ cannot run there (no AVX). Runbook: [ci-node](runbooks/ci-node.md);
details: [architecture overview](architecture/overview.md#gitea-and-ci-m10).

**All three servers have static addresses from one role**, `lan_address`, since
2026-12-04. It writes `/etc/netplan/90-homelab-lan.yaml`, which sorts after
`50-cloud-init.yaml` and overrides its `dhcp4: true`. It also stops cloud-init from
rewriting the network config at boot. Before that, each server got its address a
different way:

- **node1** had two addresses on one NIC: .101 from `00-installer-config.yaml` and a
  DHCP lease (.23), because the later `50-cloud-init.yaml` switched DHCP back on.
  The lease is gone now.
- **node2** was on a plain DHCP lease.
- **node3** used a hand-written `/etc/systemd/network/10-enp0s25-static.network` that
  beat netplan's DHCP file by sorting first. node3 still has no IPv6 link-local
  address and accepts no router advertisements (`lan_ipv6: false`).

The files the role replaced are kept as `*.pre-homelab`, which netplan and networkd
ignore. `sudo /usr/local/sbin/homelab-lan-rollback` on a server puts them back and
re-applies the old setup.

**The router cannot reserve addresses.** It is a Technicolor cable gateway with 2015
firmware. The LAN page's script has `AddDhcpReservation()`, but the provider's build
renders no fields for it, and no other page has any. So every server sets its own
address, and the router's DHCP pool is **192.168.0.110–.254**, above all four server
addresses (narrowed from .10–.254 on 2026-12-04).

---

## 3. Role assignment, and why each one landed where it did

| Node | Runs | Why here |
|---|---|---|
| **node1** | Caddy (public 80/443), Vault, SFTP primary, Redis Sentinel, RabbitMQ, backup job | The security boundary. Its disk is the least busy, which is why the broker and backups live here. |
| **node2** | PostgreSQL **primary**, Redis, Sentinel | Newest CPU of the three. (It does *not* have a second data disk — see §2.) |
| **node3** | PostgreSQL standby, Redis, Sentinel, nginx app host, SQLite, Gitea + Actions runner (planned, not applied: Gitea 28.4.0 and its runner, which goes to node1-ci, M10), SFTP mirror | Twice the disk of the others (466 G) — repositories, application data and the mirror all need space. Read-mostly database load leaves headroom. |
| **laptop → node4** | Ansible controller, LocalStack (since 2026-12-06), HomeLab Pulse receiver and dashboard (since 2026-12-07), the company's site (since 2026-12-07: its own deployment kit, a Caddy, three ASP.NET sites and PostgreSQL 18, on the overlay only behind node1's Caddy; about 330 MB of RAM, measured as the development server), MongoDB 8 (since 2026-12-07: single-node replica set, no HA, ~140 MB idle), TheBulgariaWeLost (since 2026-12-07: the owner's community archive, private, ~1.5 GB idle; [runbook](runbooks/bulgaria-archive.md)), a test copy of The Cunning Bears (since 2026-12-13: five containers, public behind node1's Caddy, ~320 MB idle; [runbook](runbooks/cunning-bears-test.md)) Seq (since 2026-12-15: the log server, on the overlay only, ~60 to 85 MiB idle and capped at 768 MiB; [runbook](runbooks/seq.md)) and Content Studio (since 2026-12-22: the owner's video studio and its PostgreSQL 17, on the overlay only behind node1's Caddy, ~120 MiB idle and ~770 MiB while it renders, capped at 2 GiB and 512 MiB; [runbook](runbooks/studio.md)) and Route Racoon staging (since 2026-12-23: a private API-gateway platform with its own PostgreSQL and Redis, loopback only behind an SSH tunnel, ~300 MiB a minute after the start and capped at about 2.7 GiB together, built under a 2 GiB ceiling because node4 had 2.3 GiB available; [runbook](runbooks/route-racoon.md)). Planned: Vaultwarden | Only AVX CPU, only SSD, most RAM (7.3 GB). CI stays on node3 so the password manager and MongoDB never share a host with CI. The company's site stayed where it already ran as a development server. |

### Placement decisions worth understanding

**Applications are on node3, not node1.** node1 terminates public traffic *and* holds
Vault. Application code there would already be inside the security boundary if
compromised. node2 was rejected because it is the write primary on a single spindle.

**RabbitMQ is on node1, not a data node.** A broker with persistent queues competing
with PostgreSQL for the same platter is the worst available placement. node1's disk is
comparatively idle.

**Gitea moved from the laptop to node3.** Originally planned for the laptop's SSD. The
laptop had 591 MB free with its other work, and the blocker that stalled the move (the
user not being in the `docker` group) was really a symptom: a laptop is the wrong place
for a service.

**Content Studio is on node4, and the ceilings are what keep it a neighbour.** A render starts
Chromium and FFmpeg inside a .NET app: 770 MiB at the peak of four videos, 1.7 GB for the build of
its image. The servers have about 3 GB each with services of their own and spinning disks, so node4
is the only candidate (the project's own guide says "node4 is a candidate, not an assignment", and
asks to check the headroom first: 7.3 GB, 3.5 GB available with everything running). The price is
one more service on the controller laptop, so both containers have a CPU, memory and pids ceiling with
swap off, and the image is built in a BuildKit of its own that has a ceiling too, one step at a time
(2026-12-22: the other services stayed healthy through the build). There is no standby.

**Sentinels run on the three wired nodes only.** A Wi-Fi Sentinel produces false
failure detections. Quorum stability matters more than an extra vote.

---

## 4. Network design

### Underlay — treat the LAN as hostile

Packet capture on the wired segment shows ARP traffic from **other subscribers' CPE
devices** in the ISP's `10.209.0.0/16` range, leaking through the cable modem. The LAN
is semi-public. No control in this platform may rest on "only our devices are here".

### Overlay — WireGuard `wg1`, 10.44.0.0/24

A **full mesh** between all four machines, not hub-and-spoke, so any one node can
fail without partitioning the others. Each peer carries a single `/32` `AllowedIPs`.

Every database, broker, Vault and application port is published on the overlay
address. **That binding is necessary but NOT sufficient**, and this was wrong in this
document until 2026-11-21:

> **Docker publishes ports with DNAT rules that match the destination address on ANY
> ingress interface, and that traffic never reaches ufw's INPUT chain.** A LAN host that
> adds `ip route add 10.44.0.0/24 via <node LAN IP>` reaches every "overlay-only" port.
> Verified: 14 of 14 ports were open that way.

**The control is the overlay guard** (firewall role, `homelab-overlay-guard.service`): a
`raw`-table chain, evaluated before NAT, that drops every packet for `10.44.0.0/24`
unless it arrived on `wg1`, loopback or a Docker bridge. Re-tested: 14 of 14 blocked.
The bind address still matters — it keeps ports off `0.0.0.0` — and the `app_host` and
`rabbitmq` roles still assert it.

**The overlay range collides with the ISP.** `10.44.0.1` answers from about six hops
inside the ISP's network. Without `wg1`, traffic for the overlay would follow the
default route there (Redis `AUTH` is clear text). The guard unit therefore also
installs `unreachable 10.44.0.0/24 metric 4000`; `wg1`'s route wins whenever it is up.
A machine that is not on the overlay must not talk to `10.44.0.x`. All four machines were
given the guard's unreachable route (2026-12-04), so such traffic fails locally. On 2026-12-15
node2 and node4 no longer had it, with the unit still active ([gap](security/posture.md#known-gaps)).

**The owner's devices get a range of their own, `10.44.1.0/24`** (2026-12-04, before any
device exists). ufw trusts `wg1` only from the servers' `10.44.0.0/24` and allows SSH
alone from the devices' range. `pg_hba` and Fail2Ban's `ignoreip` name only the servers'
range, so a device is never trusted like a server. A device still reaches the
Docker-published overlay ports, because DNAT bypasses ufw: there each service's own login
decides, and PostgreSQL refuses it. The guard's unreachable route covers the devices'
range too.

### Edge

node1 is the only machine listening publicly on anything but SSH. Since 2026-12-07 Caddy
(a local build with the Cloudflare DNS plugin) has two listeners on two host addresses:

```
Internet → router → node1 192.168.0.101:443 (public listener)
                      ├── pulse.homelab.<domain>            → 10.44.0.4:8088 (Pulse's dashboard; its ingest port is never public)
                      ├── <domain>                          → https://10.44.0.4:443 (the company's Caddy, its own root checked)
                      ├── portal.<domain>                   → https://10.44.0.4:443 (the same)
                      ├── cunningbears.homelab.<domain>     → 10.44.0.4:8096 (The Cunning Bears' test copy, its own Caddy)
                      ├── cunningbears-api.homelab.<domain> → 10.44.0.4:8096 (the same)
                      └── www.<domain>                      → 308 to https://<domain>
                      (any other name: connection closed; :80 only redirects the public names)

WireGuard → node1 10.44.0.1:443 (private listener; overlay and devices only)
                      ├── vault.homelab.<domain>            → 10.44.0.1:8200 (Vault's own certificate checked)
                      ├── git.homelab.<domain>              → 10.44.0.3:3000 (Gitea)
                      ├── rabbitmq.homelab.<domain>         → 10.44.0.1:15672
                      ├── admin.homelab.<domain>            → https://10.44.0.4:443 (the company's administration)
                      ├── bulgaria.homelab.<domain>         → 10.44.0.4:8095 (TheBulgariaWeLost's own Caddy)
                      ├── seq.homelab.<domain>              → 10.44.0.4:8097 (Seq, the platform's log server; since 2026-12-15)
                      ├── studio.homelab.<domain>           → 10.44.0.4:5187 (Content Studio; since 2026-12-22)
                      ├── my.homelab.<domain>               → 10.44.0.4:8088 (Pulse, the owner's view; since 2026-12-22)
                      └── cunningbears-seq.homelab.<domain> → 10.44.0.4:8096 (The Cunning Bears' Seq, through its Caddy)
```

A private name has no route on the public listener, so a mistake in a matcher cannot
serve it to the Internet. `remote_ip` on the private one was written as a second lock, but
it does not run today (see the trap in section 7). Inside the container the private
listener is 8443/8080, since both cannot be 443. Certificates come
by DNS-01 at Cloudflare: issuing them opens no port, and the private names share one
wildcard certificate, which keeps them out of Certificate Transparency logs. A CAA record
lets only Let's Encrypt issue under `homelab.<domain>`. The private names are public A
records on the overlay address: they say which services exist, nothing more.
`homelab-ddns` (a systemd timer on node1, every five minutes) keeps the public names on the
home address, which it reads from Cloudflare's own trace endpoint.

**Since 2026-12-07 the router forwards TCP 443 and 80 to node1**, so the public listener,
and with it the Pulse dashboard and the company's site, is on the Internet. Through that
forward, from inside the home (the router loops its public address back), the public names
answered and the private names did not (no answer on 443 or 80). On 2026-12-13, from a network
outside the home, the names of The Cunning Bears' test copy were checked: the public ones
answered, `cunningbears-seq.` and the bare address did not. The older names were not
checked from there.

**The company's site** (2026-12-07, [runbook](runbooks/company-site.md)) is a deployment
kit of its own, not managed by this repository. Its Caddy on node4 serves the names with
certificates of its own authority and is published on `10.44.0.4` only; node1 checks them
against that authority's root, so the second hop is encrypted and verified. The kit trusts
`X-Forwarded-For` from `10.44.0.1` alone. Its names have no access log of their own on node1
(since 2026-12-22 no name there has; the count of the visits gets a line without the link),
and Caddy's own log drops the URI and the headers, because the portal's addresses carry
invitation tokens. The kit sends
its own security headers, so node1 only removes `Server` from them. Every site on node1 now
cuts request headers off after 10 s and idle connections after 2 m.

**The Cunning Bears' test copy** (2026-12-13, [runbook](runbooks/cunning-bears-test.md))
is started by hand from the application's own repository. Its Caddy on node4 speaks plain
HTTP on `10.44.0.4:8096`, which WireGuard encrypts, and trusts `X-Forwarded-For` from
`10.44.0.1` alone. Its Seq has a private name only.

**Content Studio** (2026-12-22, [runbook](runbooks/studio.md)) has two boundaries behind the name. The
overlay guard now takes a per-port source (`overlay_guard_port_sources`): on `wg1`, every source but
node1 is dropped for `10.44.0.4:5187`, so another node, or the owner's devices, cannot reach the app
past Caddy. And the app itself admits only node1's address under the exact name; the bare overlay
address answers 400. That is also why Pulse has no `direct` check for it. Its database publishes no
port. The checks along the attacker's path are in the runbook. Since 2026-12-28 its containers cannot open the overlay, the LAN
or node4's own addresses either: rules in `DOCKER-USER` and `INPUT` for the project's bridge ([runbook](runbooks/studio.md#egress-guard)).

Gitea is administration: since 2026-12-05 it answers only the overlay and the owner's
devices (plan R4.5), and since 2026-12-07 at `https://git.homelab.<domain>`; the old
`http://10.44.0.1/git/` redirects there. The app host no longer gets unknown names from
Caddy: each deployed application will get its own public name.

The router forwards, as of 2026-12-07:

| External | To | Purpose |
|---|---|---|
| TCP 2345 | node4 :2345 | SSH, the tracked exception until WireGuard remote access works |
| TCP 443 | node1 :443 | Caddy's public listener (since 2026-12-07) |
| TCP 80 | node1 :80 | Caddy's public listener, redirects to HTTPS only (since 2026-12-07) |
| UDP 51821 | node1 :51821 | WireGuard `wg1` |
| UDP 51822 | node2 :51821 | WireGuard `wg1` |
| UDP 51823 | node3 :51821 | WireGuard `wg1` |
| UDP 51824 | node4 :51821 | WireGuard `wg1` |

A stale UDP 51820 → node4 forward (nothing listened there) was removed the same day.
UPnP and remote management are off, and the IPv6 firewall is on; the provider assigns no
global IPv6 address. WireGuard answers only peers whose keys it holds: since 2026-12-05 the owner's Windows
laptop and iPhone, and the Mac's key. The Internet-facing services are Caddy's public
listener on node1 (443 and 80, public names only) and SSH on node4 (2345).

---

## 5. Data layer and failover semantics

### PostgreSQL 16.16 — asynchronous streaming replication

Primary on node2, standby on node3, bootstrapped with `pg_basebackup`, held by
replication slot `node3_slot`. Asynchronous is deliberate: synchronous commit on
spinning disks makes every write wait on the slower of two platters.

**There is no automatic PostgreSQL failover, by design.** Promoting while the old
primary is merely *unreachable* produces two primaries and forces `pg_rewind` or a full
re-basebackup. Promotion is a human decision — `docs/runbooks/postgres-promotion.md`.

Until 2026-11-21 a promotion could not actually have worked: the standby ran on the
image's default `pg_hba` (local connections only), so neither the applications nor
node2 could have connected to it, and with `wal_log_hints` off `pg_rewind` refuses to
run. Both nodes now have a templated `pg_hba`, `wal_log_hints = on`, and the
replication slot is capped (`max_slot_wal_keep_size = 20GB`) so a standby that stays
down for days cannot fill the primary's only disk.

### Redis 7 — replication with Sentinel

One master, one replica, three Sentinels at `quorum 2`, monitoring `homelab-redis`.

**The quorum arithmetic is the thing to internalise.** Three Sentinels at quorum 2
tolerate exactly one Sentinel loss. With two down, the survivor can never reach quorum
and **no failover is possible**. This is not a bug; it is the trade-off, and it was
observed in production (§8).

**Failover state must survive restarts, and until 2026-11-21 it did not.** Sentinel
persists the current master by writing a temp file and renaming it over its config;
on a single-file bind mount that rename fails (EBUSY), so every Sentinel still had
`monitor … node2` on disk while node3 was master. Redis configs were read-only files
with a hard-coded `replicaof`. A simultaneous Sentinel restart would have followed the
wrong master. Now: config *directories*, seeded once from the live topology (role
`redis_topology`) and owned by Redis/Sentinel afterwards; Sentinel requires a password;
`down-after-milliseconds` is 20 s. Controlled failover and rolling reboots:
`docs/runbooks/redis-failover-and-reboots.md`.

### Both halves were validated by a real outage

On 2026-11-18 node2 disappeared for 28 hours. Redis promoted node3 automatically and,
when node2 returned, Sentinel demoted it to a replica without intervention — textbook
behaviour, no split-brain. PostgreSQL was deliberately **not** promoted, so node2 came
back as the single primary and the standby resumed streaming on its own.

**Had PostgreSQL been promoted, recovery would have required a full re-basebackup** —
`pg_rewind` was impossible at the time (see above), and the promoted standby would not
even have accepted application connections. Waiting was the correct call and is the
precedent to follow.

---

## 6. What was cut, and why

These appear in older revisions of the repository. They are **not** part of the
platform. Do not reintroduce them without revisiting the constraints in §2.

| Cut | Reason |
|---|---|
| **MongoDB** | WiredTiger's memory appetite on a 3.7 GB node; the 4.4 series is end-of-life; and **none of the three servers has AVX**, which MongoDB 5.0+ requires. It returned on node4 only, on 2026-12-07 (§3). |
| **Microsoft SQL Server** | Developer/Standard needs 2 GB minimum, realistically 4+. Express would fit on node1 (it self-caps at ~1.4 GB) — **this was offered on 2026-11-20 and the user explicitly declined. Do not re-propose it.** |
| **Jenkins** | A JVM controller plus agents did not fit beside the data services. Light CI is Gitea Actions (planned, M10); heavy CI stays in GitHub until there is a bigger machine. |
| **RabbitMQ** | Cut originally, then **reinstated** on 2026-11-20 once Mongo, SQL Server and Jenkins were gone and ~3 GB per node was free. |
| **Dedicated DevOps node** | There was no fifth machine. The Dell Latitude that arrived on 2026-12-25 took over node1's role (§2); the Lenovo it replaced is to get the CI runner ([roadmap](roadmap.md#decisions-pending-owner)). |
| **Terraform** | Planned for DNS/Cloudflare and Vault configuration; nothing provider-managed was ever created, so the empty `terraform/` directory was removed on 2026-11-21. Revisit only together with a real resource (e.g. DNS automation for TLS). |

The general principle: **containers solve version and dependency isolation. They do
not create RAM, cores or disk throughput.** Two databases on one spindle are slow
whether or not they are containerised.

---

## 7. Traps discovered the hard way

Each of these produced a system that *reported success while achieving nothing*. They
are the most valuable part of this document.

### sshd honours the FIRST value it reads

`Include /etc/ssh/sshd_config.d/*.conf` expands **alphabetically**, and sshd takes the
first value for a keyword. Ubuntu cloud images ship `50-cloud-init.conf` containing
`PasswordAuthentication yes`, which **beat** a hardening file named `99-*`. node1 and
node2 accepted SSH passwords for days while the Ansible role reported success on every
run. The drop-in is now `00-homelab-hardening.conf`.

Worse, the role validated with `sshd -t`, which checks **syntax** and cannot detect an
overridden directive. It now asserts against `sshd -T`.

> **Verify the effective state, never the configuration you wrote. A green role run
> proves only that the role ran.**

### Editing a bind-mounted config file is not deployment

`admin off` disables Caddy's admin API, so `caddy reload` fails with connection refused
on :2019. And `docker compose up -d` does **not** recreate a container when only a
bind-mounted file changed. The new Caddyfile sat on disk while Caddy served the old
config from memory. The `edge` role now restarts Caddy from a handler.

### lsyncd fails silently

lsyncd runs as root and the ssh options it hands to rsync do not reliably carry
`StrictHostKeyChecking`. Every sync died with `Host key verification failed` and rsync
exit 255 while the playbook reported success. The role now seeds
`/root/.ssh/known_hosts` with `ssh-keyscan` before lsyncd starts.

> **Check `/var/log/lsyncd/lsyncd.log`, not the play recap.**

### The act_runner image ignores CLI flags

*(The old runner; it leaves with the planned Gitea 28.4.0 upgrade, M10, not yet applied.)*

Its entrypoint is `/sbin/tini -- run.sh`, a wrapper that configures itself from
**environment variables**. Passing `--instance` to it yields `instance address is empty`
and an endless retry loop. Registration must use `--entrypoint act_runner`.

Separately, `register` writes its `.runner` credential into the **current working
directory**, not `/data`. Without `-w /data` the step reports changed, writes nothing
the daemon can find, and act_runner loops on `token is empty`.

### Gitea refuses to run as root

`docker exec gitea gitea …` lands as root and aborts. The CLI must drop with `-u git`.

### Ubuntu's installer under-allocates LVM

subiquity creates a ~100 GB logical volume and leaves the rest of the volume group
unallocated. **All three servers** were affected — node3 was using 100 G of a 466 G
disk. The user suspected a failed install and asked for a reinstall; a reinstall would
have reproduced the same layout and destroyed the replicas.

Fixed online, no downtime, no reboot:

```bash
sudo lvextend -l +100%FREE /dev/ubuntu-vg/ubuntu-lv
sudo resize2fs /dev/mapper/ubuntu--vg-ubuntu--lv
```

> **Check `vgs` for free extents before accepting "the disk is too small".**

### Binding a container port to the overlay IP did not keep it off the LAN

The platform's "primary control" was never tested along the attacker's path: a LAN
route to the overlay address. 14 of 14 ports answered. See §4 and
`docs/security/posture.md`. **Test the path an attacker would use, not the one you
configured.**

### A single-file bind mount breaks anything that replaces its config file

Both Sentinel (persisting failover state) and Ansible's `template` write a temp file and
rename it into place. On a single-file mount the rename fails (Sentinel: EBUSY, state
lost on restart) or lands on a new inode the container never sees (PostgreSQL
`pg_reload_conf()` re-read the stale file). **Mount directories.**

### A container cannot reach its host's published port via the host's own IP

act_runner pointed at `http://10.44.0.3:3000` from the same compose bridge as Gitea.
Docker does not DNAT same-bridge traffic, so the packet reached INPUT and ufw dropped
it: 693 crash-loop restarts while this document said "runner daemon stable". Use the
compose service name (`http://gitea:3000`).

It came back on 2026-12-07: Caddy proxied `vault.homelab.<domain>` to
`https://10.44.0.1:8200` from the edge stack's own bridge and got `dial tcp … i/o
timeout` (502), while RabbitMQ, on another stack's bridge, answered at the same address.
Caddy now uses `https://vault:8200`, with `tls_server_name vault.homelab`, the name in
Vault's certificate, so the check of that certificate stays on.

### systemd-modules-load honours Ubuntu's watchdog blacklist

`/etc/modules-load.d/iTCO_wdt.conf` loads nothing at boot, silently — found only by
actually rebooting node1. The driver is loaded by an explicit `modprobe` in
`homelab-watchdog-module.service`; check `/sys/class/watchdog/watchdog0/state` is
`active`. node3's Dell BIOS locks the TCO timer, so node3 uses `softdog`.

### rrsync refuses what lsyncd sends by default

lsyncd passes `-s` (`--protect-args`), which rrsync rejects ("option -s has been
disabled"), and `default.rsyncssh` runs plain `ssh mv/rm`, which a forced command
refuses. Use `default.rsync` with `protect_args = false`.

### Any `netplan apply` failure aborts an autoinstall

The first node4 stick configured Wi-Fi in the autoinstall `network:` section with
`regulatory-domain: BG`. In the live installer netplan starts `netplan-regdom.service`
synchronously, and that runs `iw reg set`. `iw` is not on the Ubuntu Server ISO, so
`netplan apply` returned 1 and subiquity stopped at "An error occurred". A VM test
with the stick's exact configuration caught it before the laptop was wiped. Wi-Fi is
now written only into the installed system, and the country is set through a
`cfg80211` module option.

> **Test an installer in a VM with the real configuration before wiping hardware.**
> Schema validation and source reading did not catch this. Running it did.

### The stick never asks "Continue with autoinstall?"

The docs and the install plan said the owner would type `yes` at "Continue with
autoinstall?". That prompt exists only when the autoinstall is fully non-interactive.
This stick keeps `identity` interactive, so the installer shows the Profile
configuration screen and then a "Confirm destructive action" dialog whose default is No.
Typing `yes` into the Profile form would only have corrupted it. The gate itself works:
nothing is written before Continue. A read-only boot of the final image in a UEFI VM on
2026-11-22 showed the dialog. The earlier VM test booted the kernel directly with the
`autoinstall` argument, so it never saw the boot menu or the dialog.

> **A test that skips the boot menu does not test the boot path.** Boot the artefact the
> way the owner will.

### A secret printed to a terminal ends up wherever the terminal is copied

The first `vault operator init` was pasted, output and all, into a chat on 2026-11-21 —
the owner's habit is to paste the whole terminal as the "done" signal. Vault was still
empty, so it was reset and initialised again. For any step that prints a secret: write
it down, run `clear`, and reply with "done" only.

Inside tmux, `clear` is not enough: with `scroll-on-clear` (on by default in 3.6) the
cleared screen goes into the pane's history. Run `tmux clear-history` as well, or close
the window.

### A secret shown once is lost unless someone checks the copy

The second init's key never reached paper. Two weeks later, when Vault had to be
unsealed, nobody had it. Nothing was lost only because Vault was still empty, so it was
reset on 2026-12-05. `scripts/vault-init.sh` now asks for the key back from paper before
it goes on, and names the group that differs. It never shows the root token: the token is
used and revoked in the same run. Any future "write this down" step needs the same
read-back.

The owner could not open a tmux window either: from an SSH client on another laptop,
`Ctrl-b c` did nothing. Claude opened it with `tmux new-window`, which switches the
attached client to it.

### atmoz/sftp reads its keys once per container

On 2026-12-06 a second authorised key for SFTP reached the host file, and a `docker restart
sftp` left the container's `authorized_keys` with the old single key. The image copies
`~/.ssh/keys/*` only when it sets up its users, which a restart skips. Only a new container
reads them. The same image also makes new host keys in every new container, so each
recreate would have changed SFTP's identity; the host keys now live on node1. The edge
role recreates the container when the keys change, and `grep -c ssh-` inside it shows
what it really accepts.

### A server that asks for a client certificate can lock out a browser

On 2026-12-06 the Vault UI failed on the owner's Windows laptop with "This site can't
provide a secure connection", while `curl` from node4 worked. Vault asks every client
for a certificate by default. The browser offered one from the Windows store, Go
refused to parse it (`x509: negative serial number`) and dropped the handshake. Vault's
own log named it (`docker logs vault | grep 'TLS handshake error'`), with the client's
overlay address. `tls_disable_client_certs` ends it, but only after a restart: a SIGHUP
leaves the listener as it was, so the edge role now checks the running listener. Vault was
restarted with the owner's go-ahead the same day; the probe (`openssl s_client -msg`, no
`CertificateRequest`) then came back clean.

### The `wg` tool reads keys only under /etc/wireguard

On 2026-12-06 `wg set … private-key /run/…/key` failed as root with `fopen: Permission
denied`, while `cat` read the same file. Ubuntu ships an AppArmor profile for `wg` that
allows keys under `/etc/wireguard` only; the kernel log names it (`apparmor="DENIED" …
profile="wg"`). Keep keys there rather than loosening the profile.

### Caddy's Cloudflare plugin rejects a placeholder token

The `edge` role checks a new Caddyfile with `caddy validate` before it replaces the old
one. With `CF_API_TOKEN=validate` that failed: the plugin checks the token's form while
it loads (`API token 'validate' appears invalid`). The check now reads the real env file,
with `--network none`, so it calls nothing. The old Caddy kept serving meanwhile, which is
what the check is for.

### A nameserver change reaches some resolvers two days late

The `.com` registry pointed at Cloudflare within minutes of the switch on 2026-12-06, but
on 2026-12-07 one of the provider's two resolvers (`213.226.0.181`) still answered from
the old SmarterASP servers, which say the new names do not exist, while the other
answered right. The registry's NS records may be cached for up to two days. To tell
"wrong record" from "stale cache", ask Cloudflare's servers or `1.1.1.1` directly.

### A config that disagrees with the running daemon waits for the next restart

On 2026-11-21 `host_hardening` wrote `"storage-driver": "overlay2"` into node2's and
node3's `daemon.json`, while their Docker ran the containerd image store. dockerd was only
reloaded, a reload ignores that key, and nothing happened for a week. The next restart
would have started dockerd on the other store, without a single container or image.

A rehearsal on node4 (2026-11-29) showed that it is worse than an outage: with
`live-restore` the old processes keep running while Docker no longer lists them. Creating
the containers again in that state would put two PostgreSQL processes on one data
directory. The way back is to name the store that holds the containers in `daemon.json`
and restart dockerd; the same container returns with the same process.

The role now writes back the data root and the store that dockerd runs on, validates the
file, and asserts that a restart would keep the store.

### "Is there a watchdog device?" is the wrong question

The watchdog task loaded the hardware driver, and where no device appeared it loaded
softdog and wrote softdog into the boot loader. On its second run softdog's device
already existed, so it wrote the locked `iTCO_wdt` into node3's loader. node3 would have
booted without a watchdog. The role now asks which driver owns `watchdog0`.

### Rootless CI: the egress filter is by uid in `raw OUTPUT`, not in `DOCKER-USER`

*Applied on node1-ci on 2026-12-31 (it was written for node3); the capture was proven the same day from inside containers: the DROP counters grow.* A rootless Docker
daemon runs its containers' networking in user space (slirp4netns), so a job's packets leave
node3 as ordinary connections of the unprivileged account `ci`. They never cross `docker0`
or the `DOCKER-USER` chain, so a rule there filters nothing, and ufw does not see them
either. The guard is an `iptables -t raw` chain jumped to from position 1 of `OUTPUT` with
`-m owner --uid-owner <uid>`, loaded before `user@<uid>.service` starts. A "blocked" test
must also read the DROP rule's packet counter, because a closed port looks like a block.
See [ci-egress-guard](runbooks/ci-egress-guard.md).

### The E8400 has no SSE4.2, POPCNT or AVX

Anything built for a newer x86-64 level dies with "illegal instruction" or is silently
slower on node3 (the other two servers also lack AVX): .NET 11 (it will not start), ReadyToRun code
(.NET 10 starts but rejects it, so it JITs), MongoDB 5+ (already the reason it lives on
node4), and possibly the Node 24 binary that JavaScript actions need. Plan gate 0.0 runs
`node --version`, `dotnet --info` and a timed build in throwaway containers on node3
**before** anything else; until it has run, do not claim these work. The planned workflow
fails with a clear message if `global.json` asks for an SDK above 10.

### Runner config `docker_host: '-'` gives jobs no socket; `''` is the default

In the Gitea runner's config, `container.docker_host: "-"` means "mount no socket", which
is what the old design wanted. The planned design needs the rootless daemon's socket in
the job, and the value that gives it is the empty string. A config that looks right but
keeps `'-'` produces jobs that fail to find Docker (Testcontainers included).

### A bare `abort` in the Caddyfile does not stop a name that has a handler

Measured on the planned Caddy lock: `abort` at the site level runs after every `handle`
block, so a request for a name that has its own handler is answered by that handler and
`abort` never fires. The existing `abort @outside_overlay` comment in the private block
describes a second lock that named sites do not get; real exposure is low because of the
overlay bind plus the raw overlay guard. The lock for the runner is therefore written to be
tested from node3 (`curl --resolve ...` to the other names must be refused), and fixing the
old rendered comment is a separate change with its own live test (changing the comment
alters the Caddyfile bytes, so a normal edge run would restart Caddy). A guard that
allows `:443` to Caddy is only as safe as that lock, and the lock lives in the inventory
(`edge_git_only_hosts`), not in role defaults, which another host's `hostvars` cannot see;
the `ci_egress` role asserts it.

### A key removed from the Gitea compose stays in `app.ini`

Gitea writes every `GITEA__section__KEY` it sees into `app.ini` once and never removes it.
Dropping a variable from the compose (the dead `GITEA__server__DOMAIN`, for instance) does
not unset it, and an assertion on the compose file passes while the live setting is
unchanged. The planned upgrade role asserts on `app.ini` itself, and only for keys with a
value (whether Gitea writes `KEY =` for an empty one is unproven).

### Gitea 28.x migrates its SQLite database forward only

The first start of 28.4.0 migrates the schema of the 1.22.6 data; the old image cannot read
it afterwards. "Roll back to the old image" is false once it has started on real data. The
rollback is the stop-time `tar` of the data directory taken first
([gitea-upgrade](runbooks/gitea-upgrade.md)); `gitea dump` is not a rollback. That tar is
plaintext (it holds `app.ini` and the database), so it sits root-only in
`/srv/gitea-pre-upgrade` and is deleted on acceptance.

### The runner's `.runner` registration is long-lived

Registration does not consume the token it was given, and the `.runner` file keeps a
credential that outlives it. Pass the registration token through the environment (never
`--token` in argv, which any local uid can read on node3, which has no `hidepid`), never
into a compose file, and **reset the token in the UI** after the runner registered. After
any restore of Gitea from a dump, rotate it again: the dump resurrects revoked ones.

### Gitea 28.x statuses 8 and 9 do not wait for a runner

In 28.x an action job's status 8 is "cancelling" and 9 is "pending" (its `needs` are not
finished); only status 5 is waiting for a runner. The plan's mapping of 8 as running and 9
as blocked is wrong; the alert counts status 5 only. The same upgrade added reusable-workflow
caller rows (`is_reusable_caller`) and `runners.is_disabled`: the old Pulse SQL still ran but
**counted wrongly**, and a schema difference used to give "unavailable" with exit 0, so
nothing looked failed. The probe now exits non-zero with one line in the journal. Also,
the live DB holds two `action_runner` rows of the old runner; a naive "a runner row exists
and nobody is online" alert would fire after the upgrade removes the container, so the
runner-offline check has its own switch.

### Root Ansible must not write inside a tree that a CI job can write

Applied on node1-ci (`ci_docker`). A job holds the rootless daemon's socket and can bind-mount any path
the account `ci` owns, so it can plant a symlink there; a root-run task that creates,
chowns or chmods under the account's home would follow it and hand job code a root-owned
file. The `ci_docker` role therefore writes nothing inside the account's tree as root: the
runner configuration, compose file, `daemon.json`, Dockerfile and the user units are
root-owned under `/etc/ci-docker` and `/etc/systemd/user` (the unit is `ci-docker.service`,
not `docker.service`, which is LocalStack's name in the same directory), and the checks of
the registration file run as `ci`. A static scan guards it:
`ansible/roles/ci_docker/tests/test-no-root-writes.sh`.

### A `homelab-check` child does not outlive the check

`homelab-check.service` is a oneshot unit with the default `KillMode=control-group`:
when the check exits, systemd kills every leftover process in the unit's cgroup, and
`setsid` does not leave a cgroup. A drop-in that starts a slow measurement in the
background (the `du` of the CI data root on a spinning disk) never produces its reading,
and the missing reading is silent. Measurements that outlast a check run belong in a timer
unit of their own (`homelab-ci-disk.timer`, every 6 hours); the drop-in only reads the cache
and raises `ci:probe` when it is missing or stale.

### A documented command can select no task and still exit green

Found by review before the first live step. The guard's rollback was written as
`ansible-playbook … --tags ci_egress_remove`, but the task file behind that tag was included
by no play: the command selected zero tasks, printed a recap with `ok=0` and exited 0, while
the guard stayed installed. The same shape hid in the runbook of another role. Every rollback
or disruptive command in a runbook is now backed by a playbook of its own that fails without
its confirmation variable (`playbooks/ci-egress-remove.yml`), and `--list-tasks` on the exact
documented command must be non-empty.

### A green test suite proves nothing until a deliberate bug turns it red

A mutation review applied 52 one-line bugs to copies of the production code and ran the
unchanged tests: 24 survived. A backup missing the database, a corrupt zip, the free-disk
guard, the check that a recorded size matches, the busy-guard of the guard's own removal, and a
dropped CIDR in the shipped defaults all went unnoticed. Several tests had hand-copied the
value they were meant to check. A guard in this repository is not done until a test turns red
when the guard is removed; the report of such a test names the mutant it kills.

### Gitea prints its version in a different case on 1.22 and on 28

`gitea --version` says `Gitea version 1.22.6` on the running instance and `gitea version
28.4.0` on the pinned one. A parser written against the first would have stopped the account
step right after the irreversible upgrade ("this role needs Gitea 28.x"). Every version check
is case-insensitive.

### Ansible's `environment:` is not a secret channel

`environment:` on a `shell` or `command` task puts `KEY=value` into the argv of the module's
`sh -c` wrapper, so `ps` and `/proc/<pid>/cmdline` show it for as long as the task runs, also
under `no_log` (shown on this controller with ansible-core 2.22; the SSH connection builds the
same command). On a node without `hidepid` every local uid can read it. Today that is harmless
because the nodes where these roles run have no untrusted uid; the CI account is on node1-ci,
where `ci_docker` mounts `/proc` with `hidepid`. The roles that pass Redis or Mongo passwords this
way (`redis_topology`, `redis_sentinel`, `mongodb`, `restore_drill_schedule`) are still not covered
by "no secret in argv": new code passes secrets on stdin, through a file descriptor or a 0600 file
removed in a trap.

### A host that stops at a guard leaves its partner's plays running

`site.yml` stops node3 at the Gitea upgrade guard (the pin is 28.4.0, the node runs 1.22.6),
but the plays for the other nodes still run. The new `backup.sh` on node1 asked for files that
only the new exporter on node3 writes, so a plain full run before the upgrade would have turned
the nightly backup red. A change that couples two hosts tolerates the old format of the other
until the owner applies both together (the new parts are required only once the new exporter
has published its marker file).

### `hidepid` on `/proc` stops rootless Docker from starting any container

On node1-ci (2026-12-31) `docker info` looked right, every check of the role passed, and no
container could start: `unable to start unit "docker-….scope": Interactive authentication
required`. With `hidepid` the account cannot read `/proc/1/cgroup`, so `busctl --user status`
prints no `OwnerUID`; runc then takes itself for the real root and asks the **system** systemd.
The fix keeps `hidepid`: a root-owned `busctl` first in the daemon's `PATH` adds the line, and
every run of `ci_docker` now starts a throwaway container.

### WireGuard's encrypted packets carry the uid of the socket that sent the inner one

The CI egress guard matches by uid in `raw OUTPUT` and allowed the job's traffic to Caddy over
`wg1`, yet the connection died. The outer UDP packet to the edge's LAN address keeps the same
owner, so the rule for private ranges dropped it. An allow rule for the edge's WireGuard
endpoint fixed it.

### systemd reads `M` in an I/O bandwidth limit as 1000000

`IOReadBandwidthMax=… 80M` gave 80 MB/s, not the 80 MiB/s the check expected. Write bytes.

### Smaller ones

- **A tmpfs counts against the container's memory limit.** SQLite spilled its sorting to Pulse's `/tmp`
  tmpfs, so the receiver was killed for memory in a loop under 384 MB once the database reached 830 MB
  (2026-12-31). The dashboard answered 502 in between, and both the deploy and its rollback failed on it.
  `journalctl -k | grep oom-kill` names it; a health check that says healthy between two kills does not.
- **An old `docker.list` with another `signed-by` path stops apt** ("Conflicting values set for
  option Signed-By"). A machine from before this repository had one; role `docker` removes it.

- **The drop-in loader must not read output through a pipe.** A drop-in that starts a
  background `sleep` keeps the pipe open and a `$(...)` or `|` collecting its output hangs
  for as long as the grandchild lives. The planned loader writes to a file under `ulimit -f`
  with `timeout`, which kills the process group. Drop-in text is also untrusted: the sender
  neutralises a body that starts with `@`, which `curl --data-binary` would have taken as a
  file name (a latent hole in the existing sender that drop-ins made reachable).
- **Gitea API quirks found in the offline rehearsal on 28.4.0 (planned role, not applied).** A
  team-membership GET answers 200, not 204, for a member; `GET /users/{name}` needs
  `read:user`, so "restricted" is asserted through the team's member list; a `PATCH` on a
  team without `units` wipes its grants; a Bot account cannot have a password (so a Bot
  token cannot be retired without a DB row delete, unproven). An Ansible ad-hoc `-a` string
  is Jinja-templated, so `docker --format '{{.Names}}'` breaks there; `ansible.cfg` lives in
  `ansible/`, so a script run from elsewhere must set `ANSIBLE_CONFIG`.
- **Restoring Gitea does not clear everything.** Webhook secrets, Actions secrets, 2FA and
  sessions come back with a dump; the restore script says what it did not touch and the
  [runbook](runbooks/gitea-restore.md) has a review step. `/data/ssh` (the host keys) is not
  in the dump: without the separate export a restore generates new keys and breaks every
  pinned host key.
- **systemd 255 hands credentials over group-readable, and libpq then ignores a password
  file.** On Ubuntu 24.04 (node2) a `LoadCredential` file is `root:root 0440` with an ACL
  for the unit's user; on 22.04 it was the user's own `0400`. psql reads it, decides that
  the group may read it, and silently sends no password ("fe_sendauth: no password
  supplied"), so Pulse showed node2's PostgreSQL as "unavailable" while node3's worked
  and the same file worked as root. The agent now gives psql a private `0600` copy.
- **PostgreSQL's `stats_reset` is NULL until the first reset.** Pulse compared two readings
  only when both carried it, so the transaction rate, cache hits and deadlocks showed "—" on
  both servers while their cards read "available" (until 2026-12-09). Reading only the
  connected database also measured the idle `postgres`, not the applications'.
- **A sample the receiver refuses is deleted.** The agent drops what is answered 400, 413 or
  422, so agents updated before the receiver would have thrown away every reading of the
  whole node. It now sends such a sample again without the newer sections, the newest left out
  first; update the receiver first anyway.
- **A clean deploy checkout needs every git-ignored input.** The deployer's Pulse checkout
  had the inventory and the vault files but not node4's own `host_vars` (its sudo
  password), so the first automatic deploy failed at sudo. Its rollback failed too: the
  commit running then predated the playbook it rolls back with.
- **A pipeline's run is a push, not a workflow run.** The company site's CI is two workflows
  on every push, one of 12 minutes and one of 11 seconds. Counted as separate runs, the median
  read 13 s and the table listed pairs of rows with the same start time. The real data showed
  it (2026-12-09), not the mocks: runs are now rolled up by commit (worst result, longest
  duration), as the deployer waits for them.
- **A missing record is not a zero.** With the old deployer (no `runs` file) the Pipelines card
  said "0 deploys in 7 days" while several had been made. The count is now unknown, and
  shown as nothing, until the deployer has recorded a deploy; after that it counts from
  that record (the first week after an upgrade may undercount), and it is unknown again if
  `runs` (30 lines) holds only this week's, because its oldest may be gone.
- **A blocked TCP connect times out; it does not fail.** `IPAddressDeny=` drops the packets
  silently, so a test that expects "permission denied" proves nothing. Run the same unit once
  without the filter as a control: the overlay and LAN connect there and time out with it.
- **Caddy logs a site without `log` if its address has a port.** When some sites of a server
  have an access log, Caddy's Caddyfile adapter lists the others in `skip_hosts`, port
  included (`portal.test:8080`), and compares a request's host without it, so that site goes
  to the default access logger after all: address and headers, everything but what the
  global filter deletes. Found in a throwaway test on 2026-12-22. node1's public names have
  no port, so they are skipped; adapt the real file (`caddy adapt`) and read `skip_hosts`
  before trusting a site without a log. Since the same day the global filter also deletes the
  headers and cuts the address, so such a line keeps neither.
- **A Unix socket connection is listed in the namespace of the side that connected.** The
  visits counter has no network (`PrivateNetwork=true`) and Caddy connects from its
  container: `/proc/<counter>/net/unix` shows only the listener, and the connection, with
  the socket's path, is in `/proc/<caddy>/net/unix` (checked on node4, 2026-12-22). A check
  that reads only the listener's side says "not connected" forever.

- **An apostrophe in a `community.general.ufw` comment** fails the task with "Invalid
  command syntax in run_command", which names neither the comment nor the quote.
- **`${#array[@]}` in a `.j2` bash template opens a Jinja comment** (`{#`): "Missing end
  of comment tag". Count with a variable instead.
- **ControlPersist hides host-key checking.** A deliberately wrong pinned key "passed"
  because Ansible reused an already-verified SSH master; test with `ControlMaster=no`.
- **netplan/networkd cannot match Wi-Fi by glob** (name the interface), and the Ubuntu
  Server image does not ship `wpasupplicant` (it is in the ISO's offline pool).
- **The laptop's address was static in NetworkManager, not reserved on the router.**
  The router's 2345 forward points at it, so a DHCP reinstall would have succeeded and
  cut the owner's only remote path. Before rebuilding a machine that something points
  at, read `nmcli -f ipv4.method,ipv4.addresses …`; node4's stick pins the address.
- **A later netplan file overrides an earlier one, key by key.** node1's static
  `00-installer-config.yaml` was undone by `50-cloud-init.yaml`'s `dhcp4: true`, which
  gave it a second address. Read the merged result with `netplan get`.
- **The router has no DHCP reservations,** although the docs told the owner to make them
  for a week. The firmware has the script but the provider's build shows no fields. Read
  the device's pages before writing a step for it. Fixed addresses now live on the hosts,
  and the pool starts above them (§2).
- **`gitea dump` aborts on an instance with no repositories yet**
  (`open /data/git/repositories`); create the directory first.
- **A rebuild restores the controller, not the host's controls.** `homelab-restore`
  brought back node4's keys, vault password, repository and inventory, and every
  document still said "Fail2Ban on all four". On the new install ufw was disabled and
  Fail2Ban absent, because `security.yml` targets only the three servers and nothing had
  converged node4 (both were applied on 2026-11-24). After any rebuild, check the
  controls themselves (`ufw status`, `fail2ban-client status`), not the documents.
- **MongoDB 8.0 refuses to start on Linux 6.19.0 to 7.0.13** (SERVER-121912), and node4's
  7.0.0-30 is upstream 7.0.12 (`/proc/version_signature`; `uname -r` hides it). The reason
  is only in the container's log, so the role prints it. Kernel -44 carries 7.0.14, and
  MongoDB 8.0.37+ exempts Ubuntu kernels from 7.0.14 on (SERVER-131779): 8.0.38 started on
  7.0.0-44 on 2026-12-07.
- **The `mongo` image runs any `mongo*` command as uid 999**, so a root container's
  `mongodump` could read neither its 0600 config nor the output directory. Use
  `--entrypoint mongodump`. `--quiet` hides the error as well.
- **A container on node4's bridge cannot reach `10.44.0.4`**: it arrives in INPUT from the
  bridge, and ufw admits only `wg1` and loopback.
- **Wi-Fi power saving lost 37-42% of the packets sent to an idle node4**, and none
  outbound, so every test started from node4 looked healthy. Measured 2026-11-24 from
  node1 and node2, 1 s apart; with node4's radio kept busy the loss was 0 of 40. Off since
  then (role `wifi_power_save`): 0 of 60 from each, 3 ms instead of 37-54. Measure from
  the other end, and with a quiet radio: faster pings hide it.
- **`rabbitmqctl` before the first start breaks the broker.** Run as root in a new
  container, it creates the Erlang cookie itself and the server then cannot read it. Wait
  for port 5672 first. Reading standard input (`import_definitions`, `authenticate_user`)
  it waits forever through `docker exec -i`; give it a file.
- **systemd's sandboxing is ignored without an error in user units on node4.**
  `systemd-run --user -p ProtectHome=tmpfs` left `~/.ssh` readable, because Ubuntu
  restricts unprivileged user namespaces. Only a system unit isolates; prove it by testing
  that the path is hidden.
- **`ansible_host` of node4 is its inventory name**, because it connects locally. The
  `wireguard` role takes its endpoint from `controller_lan_ip` instead.
- **Ubuntu 26.04's Fail2Ban bans through nftables by default**
  (`jail.d/defaults-debian.conf`), where `ufw` cannot see the ban. `jail.local` overrides
  it and the role asserts the action. OpenSSH there logs from `sshd-session`, so a jail
  matching only `_COMM=sshd` would miss those lines; this one also matches `ssh.service`. After
  an OS upgrade, make one failed login and watch `fail2ban-client status sshd`.
- **Every SSH session into node4 died with its connection, and Claude Code with it.**
  All nine sessions that ended between 2026-11-22 and 2026-11-24 ended with
  `Connection timed out` in sshd's journal; the owner closed none of them. sshd sent no
  keepalive (30 s since 2026-11-24), but the last one dropped 23 s after activity, so an
  idle NAT timeout does not explain them all and the cause on the path is not established
  (the Wi-Fi power saving below is a candidate, not proven). The fix does not
  depend on it: logins attach to a tmux session on node4 (role `persistent_session`),
  verified by killing a real connection under a running process. tmux runs its panes
  under the user manager, so the role also enables linger. A reboot still ends it;
  `claude --continue` resumes the conversation. The owner wants it to look like the plain
  Ubuntu terminal (2026-12-05), so tmux shows no status bar and leaves the mouse to the
  client terminal; do not bring either back.
- **dockerd reads the log options at start, never on reload,** and a container keeps the
  options it was created with. No container on node2 or node3 rotates its log until it is
  recreated (plan R5.5).
- **`redis-cli --rdb` registers as a replica** for a few seconds, and every Sentinel keeps
  `10.44.0.1:0` in its list from then on. It is harmless to failover; count replicas from
  the master's `INFO`.
- **The lint tools vanished with the 2026-11-22 reinstall** because `homelab-restore`
  installed only Ansible. It installs `ansible/requirements.txt` and shellcheck now.
- **Git on Windows ignores case,** so `.gitignore`'s `Backup*/` also hid new files under
  `ansible/roles/backup/`. An exception line covers it.
- **`docker ps` combines filters with different keys by AND.** `--filter health=unhealthy
  --filter status=exited` counts containers that are both, so a check written that way
  reports no problem, ever. Query each condition on its own.
- **A write-only rrsync key can still destroy what it cannot delete.** `-wo -no-del`
  blocks `--delete`, but a file pushed under an existing name replaces it, and rsync
  3.2.8's rrsync has no option against that. node3 moves backup copies out of the key's
  reach instead. Also: two `ReadWritePaths=` are two bind mounts, and a rename between
  them fails even on one filesystem, so the intake service gets their common parent.
- **`wg syncconf` runs no `PostUp`.** The role reloads `wg1` and never restarts it, so a
  route added to `PostUp` would appear only at the next boot. The role sets the devices'
  route on the live interface as well, and asserts it.
- **systemd's `%d` specifier (the credentials directory) needs systemd 250.** Ubuntu 22.04
  (node1, node3) has 249, so the Pulse units that used it failed to load there. Use
  `${CREDENTIALS_DIRECTORY}`, which 249 expands (tested on 2026-12-07).
- **smartctl 7.2 (Ubuntu 22.04) puts `local_time` only in the information section.** With
  `-H -A` alone, SMART read "unavailable" on node1 and node3. The probe now passes `-i`.
- **Caddy's `header X-Frame-Options …` runs before `reverse_proxy`,** so an upstream that
  sets the header too sends two. `header >X-Frame-Options …` sets it after the upstream
  answers. A `header` block that deletes a field is deferred on its own, which is why the
  hardening block never doubled anything.
- **The router rejects a forwarding rule whose description is over 14 characters,** with
  only "Error converting one or more entries".
- **The router's web page does not take a scripted login reliably.** One scripted login
  had worked; on 2026-12-07 the login POST timed out after 60 s twice, and each time the
  web page then refused connections for about a minute. The owner was away from home, so
  a throwaway Caddy container on node4's overlay address (`10.44.0.4:8091`; `Host`,
  `Referer`, `Origin` and `Location` rewritten; every capability dropped except
  `NET_BIND_SERVICE`; read-only) relayed the page to the owner's browser over WireGuard.
  It did not answer from the LAN, and it was removed right after (the container gone, no
  rule for 8091 left). From the browser the TCP 443 and 80 forwards went in at once. For
  the router, use the owner's browser, through such a relay when they are away, not a
  script.
- **hwmon numbers follow probe order,** so a temperature path such as `hwmon2` can change
  at a reboot. `pulse.yml` finds the sensor by name at deploy time; after a kernel or
  hardware change, run it again.
- **`ansible-inventory --host` prints variables unrendered.** A templated value such as
  `homelab_names` came out as `homelab.{{`, and copied from there it broke a setting. Read
  the rendered value with `ansible <host> -m debug -a var=<name>`.
- **`-e flag=true` passes the string `"true"`,** and Ansible's conditionals refuse a
  string. Pass JSON instead: `-e '{"edge_company_site": true}'`.
- **To an https upstream, Caddy sends the upstream's address as `Host`.** The company's
  proxy serves no site by that name and answered an empty 200, which a status-only check
  took for success. The edge sets `Host` for it now, and its checks refuse a 200 without a
  body. Look at the body, not only the status.
- **`homelab-ddns` refused the zone's own apex** ("`<zone>` is not in `<zone>`"), so the
  company's apex record could not be kept. Fixed on 2026-12-07.
- **An input window must validate what it asks for.** The owner's answers "да" and
  "пак там" were written literally into an e-mail field and the hosting location, and the
  company's administration refused to start ("Email:From is required and must be an email
  address").
- **Pulse's CPU figure for a container is a one-second sample, so a health check that starts
  a process reads as a whole core.** The Docker producer asks Docker for each container's
  stats once a minute, and Docker answers with the change over about the last second. The
  archive's MongoDB check started `mongosh` every 3 s (about 0.9 CPU-seconds a run), so a
  sample that met one read 1.06 cores for the whole archive while the cgroup's `cpu.stat`
  over 30 s said 0.45 (MongoDB alone 0.29). Measure `cpu.stat` over half a minute before
  acting on the tile. The role has run that check every 15 s since 2026-12-11; the archive
  then measured 0.26 cores (MongoDB 0.09) and the tile 0.06.
- **Seq's container needs one capability, and its restore needs `seqinit` first.** The
  server binary carries `NET_BIND_SERVICE` as a file capability, so with `cap_drop: ALL`
  alone the exec fails; the role adds it back. `seqsvr restore` stops with "No configuration
  file could be found at /data/Seq.json" until `seqinit` has written it, so the restore runs
  `seqinit && exec seqsvr restore` ([runbook](runbooks/seq.md#restore)).
- **Caddy runs `abort` after `handle`, whatever the order in the file, so the `remote_ip`
  lock on the private listener never runs.** In the private block of the Caddyfile,
  `abort @outside_overlay` is written first, but Caddy sorts `abort` after `handle` and a
  `handle` that proxies ends the request, so every routed private name is answered before
  the abort is reached (`caddy adapt` shows the abort as the last route). Found on
  2026-12-15 while the name for Seq was checked: from node1's own Docker bridge address,
  which is outside the overlay ranges, `seq.` and `git.` answered 200 and an unknown name
  was aborted. What keeps the private names private is the bind address and the overlay
  guard, which did its job (from node3 along a LAN route to `10.44.0.1` ports 443 and 80
  got no answer and the guard counted the drops). A `handle @outside_overlay { abort }`
  before the other `handle` blocks would make the lock real. Open, see the gap in
  [posture.md](security/posture.md#known-gaps).

- **`IPAddressDeny=` sees the container's address, not the published one.** A unit that may reach only
  `10.44.0.4` could not open that machine's own published ports: Docker's DNAT runs before the unit's
  filter, so the packet already carries `172.x` or `192.168.x`. From another machine the same rule works.
  Pulse's sites producer therefore allows Docker's ranges too, without the /20 the LAN is in (2026-12-21).
- **One machine that is off would have failed every Pulse deploy, and then its rollback.** The role waited for
  all four nodes to report. Found in the code while node1 was off (2026-12-21), before a release met it. It
  now waits only for the machines that answer on SSH, names the rest, and `pulse.yml` uses the hardware
  profile the receiver already has of a machine it cannot read.
- **A test that fails by chance stops node4's deploys.** node4 takes a commit only when its CI is green, and about
  one run in ten failed on good code (seen on 2026-12-15 and 2026-12-21). GitHub shows a log only to those signed
  in, and 15 runs on node4, some with the processor squeezed, found nothing. A temporary branch whose workflow ran
  the suite six times on each of 16 of GitHub's machines named the three tests in five minutes. A failed test's
  name is now in a public annotation:
  `curl -s https://api.github.com/repos/<owner>/<repository>/check-runs/<job id>/annotations`.
- **SQLite's .NET driver looks at a locked database again only every 150 ms.** Pulse's receiver gives a writer one
  second, so of ten at the same moment the last could get a 503 (measured 2026-12-21; of five, none waited longer
  than 0.62 s). An agent keeps such a sample and sends it again; a visit is not counted.

- **A script under `set -o pipefail` ended without a word.** Content Studio's build script
  exited 1 with no output on its first real run: `docker buildx ls | grep ^studio-builder | while read ...`
  fails the whole pipeline when `grep` finds nothing (as on a first run), and `set -e` then ends the
  script. A pipeline whose first stages may legitimately be empty needs `{ ...; } || true`, and every
  long script of the lab now has an `ERR` trap that names the failing line. Found 2026-12-22; it
  cost one failed installation (nothing had been started).
- **A role's defaults are not loaded for another role's playbook.** `studio_state` is in the role
  `studio`; the nightly copy is another role, and running only that playbook failed with "undefined".
  What two roles share belongs in `group_vars/all` (`inventory/group_vars/all/studio.yml`).
- **Three roles set one directory's mode.** `/etc/homelab` is the backup's and the USB role's
  secrets directory (0700) and also the geoblock rules' directory, which set 0755: every run of one
  undid the other, on all four nodes. Found 2026-12-22 when a dry run of `usb-backup.yml` showed the
  change on every node; one mode, 0700, in all three roles now.
- **The deployer's links point where the playbook was run from.** `deploy_after_merge` linked the
  inventory relative to `playbook_dir`, so a run from a git worktree would have linked the worktree,
  which goes away. `deploy_inventory_source` names the real inventory (see
  [deploy-after-merge](runbooks/deploy-after-merge.md)).
- **A GitHub web merge is never a release.** The deployer refuses it by design (GitHub's own signature), so
  a private repository merged only in the browser (Content Studio's) has no deployable commit until a
  signed one is put on top of it (`scripts/studio-release.sh`).
- **A token's reach is read from GitHub with the token, not from the page it was made on.** The
  deployer's token was written down as Actions-read on two repositories; `GET /user/repos` with it
  (names only, the token never printed) listed 31, the owner's whole account. Found 2026-12-22 when
  Studio's repository turned out to be visible with no step of the owner's. Its permission is still
  Actions-read (Contents, Issues and Pull requests answered 403), so the reach, not the right, was
  wrong. A replacement for the chosen repositories is the owner's step.
- **"Publishes no port" is not "cannot reach anything".** The overlay guard keeps the LAN away from a
  container's port; nothing keeps a container from connecting out. From inside Studio's app container
  (user `app`, no capabilities) a plain `bash -c '</dev/tcp/<ip>/<port>'` opened node3's PostgreSQL, node2's
  Redis, Gitea, Seq, node4's sshd, the router and the Internet. The same holds for every container on
  node4; it counts for Studio because a headless browser there will load other people's pages. Test it
  from inside (`docker exec`), and put rules in `DOCKER-USER` before such a container gets real work.
  Done for Studio on 2026-12-28 (`studio-egress`, the runbook's "Egress guard"); the CI jobs' network still needs it.
- **Recreating a Compose network without recreating its containers loses their service names.** Changing a
  network option (the bridge's name, to key firewall rules on it) made Compose 5.8 recreate the network and only
  stop and start the two Studio containers; the database container came back with `aliases=[]`, so `db` no longer
  resolved, the app crash-looped on "Resource temporarily unavailable" (`getaddrinfo` EAI_AGAIN, which looks like a
  network fault, not a missing name), and `studio-deploy`'s way back, which restores the old option and recreates the
  network again, ended the same way: Studio was down for six minutes (2026-12-28). The test beforehand had shown
  that the containers were not recreated, not that a sibling still found them. Reproduced on a scratch project, in both
  directions; `up -d --force-recreate` is the fix, the way back now uses it, and nothing in the role touches the network's
  options any more (the guard asks Docker for the bridge instead). A check of the effect after a change like this is a
  lookup of the sibling's name from inside, not the container's age.
- **One field that says who may open a site and who is told of it will break one of the two.** Pulse's
  `pulse_sites[].access` first meant both. To show Content Studio to strangers it was set to `public` (2026-12-23):
  the page then listed it under "Open to everyone" although only WireGuard reaches it, and the agent's template
  picks the edge listener to ask from the same field, so its next run would have asked the public listener, which
  does not serve the name (`curl --resolve` to node1's LAN address: no answer; to its overlay address: 200). Found
  by looking at the page as a stranger, not by any check, about half an hour after the deploy. `access` is now only
  who can open it; `listed: true` (private sites, status only) is who is told of it.
- **.NET reads a JSON `true` as the string "True".** The receiver's catalog comes from a JSON file rendered by
  Ansible, and a boolean in it reaches `IConfiguration` as "True", not "true" (checked with a throwaway console
  program, `Microsoft.Extensions.Configuration.Json` 10.0.15). A string compare against `"true"`, like the one
  the other catalog fields use, would have stopped the receiver at its first start; `bool.TryParse` takes both,
  and the test for a listed site feeds it "True".
- **A container that is paused for a copy looks down to an alert.** `docker pause` is what keeps the
  database and the files of one moment; the container check of `alerts` sees "paused" if its sample falls
  inside, and then "recovered". Known for TheBulgariaWeLost and now Studio, accepted for seconds a night.

### `docker kill` marks a container as stopped by hand, even with HUP

`docker kill --signal=HUP` only signals the process, which keeps running. Docker still records
`HasBeenManuallyStopped`, so `restart: unless-stopped` leaves the container down at the next
boot. The edge role reloaded Vault this way, and after the Dell's reboot on 2026-12-30 Vault
was the one service that did not come back (`Exited (255)`; `docker start vault` brought it
up, sealed as expected). Signal from inside instead: `docker exec <name> kill -HUP 1`. A
reload that looks fine shows the fault only after a reboot.

### An active unit does not mean its routes are there

`homelab-overlay-guard` is a oneshot that stays `active` after it has run. `systemd-networkd`
removes routes it did not create whenever it restarts or configures a link again, so the
guard's `unreachable` routes disappeared while the unit kept reading `active`: on node2,
node3 and node4 at different times since 2026-12-15, and on node5 five minutes after it was
installed, when an update restarted networkd. The `firewall` role now sets
`ManageForeignRoutes=no` and restarts the guard when a route is missing
([posture](security/posture.md#known-gaps) says which hosts have that). Ask for the effect
(`ip route show type unreachable`), not for the unit.

### Toolchain mechanics

- **A branch deployed but not merged is undone by the next run from `main`.** node4's guard
  carried a rule of `feat/route-racoon-edge` (2026-12-29); `security.yml` from `main` would
  have removed it and opened the port to the whole overlay. Run a fleet-wide playbook with
  `--check` first, and read what it would change on the hosts you did not mean.
- **`-e flag=true` is the string "true".** ansible-core refuses a string as a condition, so
  `when: flag` fails where `when: flag | bool` works.
- **Run ansible from `ansible/`.** `ansible.cfg` points at `../inventory/hosts.yml`;
  the real inventory lives at the **repository root**, not under `ansible/`.
- **Ansible ad-hoc `-a` chokes on Docker Go templates** (`{{.Names}}`) because Jinja
  parses them first. Use `docker ps | awk` instead.
- **The ansible shell module uses `/bin/sh` (dash)**, not bash — no `${var:0:8}`.
- **A command run by ansible may have a terminal,** so `psql` opens its pager and waits
  forever. Pass `-P pager=off` (or `PAGER=cat`).
- **`ansible-vault` needs blocking stdio**; redirect its output to a file. And
  `ansible-vault view` corrupts binary payloads — use `decrypt --output=FILE`.
- **YAML folded scalars (`>`) preserve newlines** on more-indented continuation lines.
  This split an `ssh-keyscan` host argument onto its own line and broke it. Use a
  literal block (`|`) for multi-line shell.
- **`$(cmd)` inside a double-quoted `ssh "…"` runs locally**, not on the remote host.
- **Commands for the owner's Windows laptop.** Bash syntax fails in PowerShell, and
  PowerShell fails in cmd (`cd $HOME` there says the path does not exist). On 2026-12-05
  multi-line blocks pasted into PowerShell came out partly run: one device got another's
  key, one public key was uploaded without the other. What worked: one short `scp` that
  fetches a script, then `powershell -ExecutionPolicy Bypass -File <script>`. The script
  creates its own folder, prints each step and stops at the first error. node4's
  `journalctl -t sshd-session` shows each `scp` the laptop makes, which is the only view
  of what ran there.

---

## 8. Incident history

### 2026-11-15 to 11-19 — two nodes lost, four days apart

node1 vanished on 11-15 at 21:10 local; node2 on 11-18 at 07:21. Both disappeared
instantly and completely from layer 2 with no graceful-shutdown signature. Neither
responded to ICMP, ARP, IPv6 multicast, passive `tcpdump`, or Wake-on-LAN. Both
returned only when physically powered on.

What this cost, and what it taught:

- **With two Sentinels down, Redis auto-failover was impossible.** Exactly the
  documented quorum trade-off, observed live.
- **For 28 hours the platform had no writable database.** The standby is read-only and
  PostgreSQL does not self-promote.
- **`arp-scan --localnet` run from a *wired* node is the definitive presence test** —
  it works at ARP level and firewalls cannot hide a host from it. ICMP sweeps from the
  Wi-Fi laptop were consistent but less convincing.

Both journals simply stop (no shutdown, no OOM, no MCE): a hard hang or a power loss.
Since 2026-11-21 a hang ends in a reboot instead of days of absence — hardware watchdog
(iTCO on node1/node2, `softdog` on node3) fed by systemd every 30 s, plus
`kernel.panic=10` and soft/hard-lockup panics. Still manual: BIOS *power on after AC
loss* on each machine, and a UPS.

### Reversible decisions taken under pressure

While node1 was down, the edge role was **temporarily relocated to node3** so the build
would not be hostage to one machine. When node1 returned, its own stack auto-restarted
(`restart: unless-stopped`), producing two edge stacks. The duplicate was torn down and
the relocation reverted.

> Nothing was lost because that Vault was never initialised and the SFTP tree was
> empty. Had either held state, the rollback would have been destructive. Temporary
> relocations of stateful roles need an explicit teardown plan.

---

### 2026-11-26: node1 restarted on its own

At 06:20 UTC node1's journal stops on routine ufw lines, and the next boot starts two and
a half minutes later. There is no shutdown record, pstore is empty and the watchdog's
`bootstatus` is 0. A hang that the watchdog ended, or a short power cut at its plug, both
fit; node2 and node3 kept running. Everything came back by itself except Vault, which
stayed sealed. Nothing alerts, so nobody noticed until the audit two days later.

node1's journal ends the same way on 2026-11-05 and 2026-11-14. Whether someone reset it
on those days is not known.

---

### 2026-11-30: node1 restarted again, unnoticed for four days

At 16:01:39 UTC node1's journal stops on routine ufw lines, and the next boot starts at
16:05:31. Again there is no shutdown record, and node2 and node3 kept running. It was
found on 2026-12-04 while checking the status, not by an alert. node1's journal has now
ended this way on five days (2026-11-05, 11-14, 11-15, 11-26, 11-30), node2's on one
(11-18). That points at node1's hardware. memtest86+ and a look at the power supply are
the owner's to do (plan R2.6).

Since 2026-12-04 the next stop leaves a trace, if the kernel prints anything. node1 and
node2 send every kernel console message to node3 with netconsole (role `netconsole`), so a
lockup or panic that never reaches the disk lands in node3's journal: `journalctl -t
netconsole-node1-gateway` (or `netconsole-node2`). With `kernel.panic_on_oops=1` on all
four, an oops panics and reboots ten seconds later instead of leaving a half-working
kernel. A hang that prints nothing, or a power cut, still leaves no line; then the gap
itself is the evidence.

---

### 2026-12-05: node1 restarted again, the first time with an alert

At 23:35:51 UTC node1's journal stops on routine ufw lines, and the next boot starts at
23:37:23. node2, node3 and node4 kept running. This time the owner's phone got "node1-gateway
booted" at 23:40, from `homelab-check`. Netconsole caught nothing before the stop: node3's
journal has node1's first kernel line only at 23:38, after the boot. The watchdog's
`bootstatus` is 0 again. A hang that prints nothing, or a power cut at node1's plug, still
both fit. That makes six silent stops on node1 (2026-11-05, 11-14, 11-15, 11-26, 11-30,
12-05). memtest86+ and the power supply (plan R2.6) are still open.

Vault was empty and not yet initialised again (reset that afternoon), so the restart cost
nothing. An uninitialised Vault also reports itself sealed, so the "Vault is sealed"
alert the owner saw dates from before the init. Its "recovered" came at 10:05 on
2026-12-06, a minute after the owner's init had unsealed Vault.

---

### 2026-12-11: node1 stopped and stayed off for 85 minutes

At 08:10:28 UTC node1's journal stops on a routine ufw line. Pulse's last report from it was
at 08:10:39, the Sentinels on node2 and node3 marked its Sentinel down at 08:11:11, and the
`wg1` check opened its problem on node2, node3 and node4 at 08:14. It did not reboot this
time. node2 and node3 (wired) and node4 (Wi-Fi) got no ARP answer from it, and
`arp-scan --localnet` from node3 listed four devices (the router, node2, node4 and a second
address of the router's make) and not node1. Someone at home pressed its power button at
09:35 UTC; SSH answered a minute later.

The stopped boot ended with no shutdown record, no panic and an empty `pstore`; the
watchdog's `bootstatus` is 0 and node3's netconsole log has no line from node1 for it. The
disk is not the cause (SMART PASSED, 0 reallocated, 0 pending sectors). A hang that prints
nothing and a power loss at its plug both still fit. The watchdog is active and would have
reset a hang, and a plain power cut would have restarted the machine by itself if its BIOS
starts after AC loss (not known: the owner's checklist asks them to write that setting
down), so a machine that stays off fits a power supply or board that dropped out better than
a hang. That is a reading, not a finding.

The pattern got worse. Its journal also ended without a shutdown record on 12-08 at 20:07,
12-09 at 21:56 and 12-09 at 22:39, each followed by a boot about two minutes later (all on
kernel 5.15.0-208, so no update explains it), and on 12-05 at 18:54, whose cause is not
known. That is ten silent stops since 2026-11-05, four of them since the entry above. Most
ended in a reboot after two to four minutes; two stayed off until someone powered the
machine on: 11-15 (four days) and this one.

**Cost.** For 85 minutes (08:10 to 09:35 UTC) every public name (the company's site, its
portal, Pulse's public name) and every private name (`git.`, `vault.`, `rabbitmq.`,
`bulgaria.`, `admin.`) did not answer, because node1 carries both listeners, and Vault,
RabbitMQ and SFTP were down with it. Nothing else was lost: PostgreSQL's primary (node2) and
standby (node3, streaming, 0 bytes behind), Redis, Gitea, the archive and Pulse kept
answering over WireGuard, and Sentinel kept quorum with two of three, so no failover was
needed. The last node1 copy on node3 was from 00:04 that day.

**What came back by itself,** checked with the steps of
[the restart runbook](runbooks/node-restart.md): all five containers within a minute; the
overlay guard (6 rules) and the unreachable routes; ufw and Fail2Ban; `wg1` handshakes with
every peer within 34 s; no failed unit; RabbitMQ fully booted; the backup timer; lsyncd;
`scripts/probe-as-device.sh` 21 of 21; the public names through node1's LAN address with a
valid Let's Encrypt certificate (Pulse 200, the apex 200, `www` 308, `portal` 404 with its
page); Pulse 4 of 4 available; the Sentinels cleared their down mark at 09:37. The `wg1`
problems on the other three nodes cleared on their next run (09:40). **What did not:** Vault,
sealed as after every restart. It holds no secrets, and its "sealed" alert is expected.

**What it showed.**

- The check that reports a dead node by the others worked: four minutes after the stop.
- A node that stays off needs a person at the machine. There is no remote power control,
  and Wake-on-LAN did not work in November.
- node1 is the only public edge, so a stop that does not end by itself is an outage of
  every public name, not a blip. Whether the edge should stay on this machine is open
  ([roadmap, decisions](roadmap.md#decisions-pending-owner)).

### 2026-12-21: node1 without its network for eight hours

node1's NIC lost its link at 07:45:58 UTC and got it back at 16:01:50, after the
owner was asked to look at the machine. From outside it looked like the stops above (no ARP answer, no handshake),
but it was running: its journal goes on, and it also restarted at 11:19, still without a
link.

**Cost.** Every public and private name was down from 07:45, and stayed down after the
network was back, until 16:05: Caddy did not return by itself.

**The trap.** Caddy publishes its public ports on `192.168.0.101`. At the 11:19 boot the NIC
had no link, so the address did not exist, Docker could not bind it (`cannot assign requested
address`) and gave up. `unless-stopped` does not retry a container that failed to start. A
plain `docker start caddy` then made it worse to read: the container ran, `docker ps` said
`Up`, and it had no network and no published port (`docker inspect`: `nets={}`). What works is
to recreate it alone; the certificates are in the `edge_caddy_data` volume:

```sh
cd ~/stacks/edge && docker compose up -d --no-deps --no-build --pull never --force-recreate caddy
ss -ltn | grep -E ':(443|80) '          # four listeners: the LAN and the overlay address
```

Not fixed: the next boot without a link ends the same way. Vault, SFTP, RabbitMQ and the
Sentinel came back, because they publish on the overlay address, which `wg1` creates without
a link.

---

## 9. Current state

### Deployed and verified (against the running systems; last on 2026-11-29)

- WireGuard full mesh (node4 joined on 2026-11-24 without a lost packet on the other
  tunnels); all peers handshaking. **Overlay guard** live on all four machines; the LAN-route attack re-tested: 14 of 14 overlay ports blocked.
- PostgreSQL 16.16 primary (node2) + streaming standby (node3), zero lag. Write on the
  primary seen on the standby, which refuses writes. `wal_log_hints` on, slot capped at
  20 GB (`wal_status = reserved`), standby has its own `pg_hba`.
- Redis 7.4.12 master (node3) + replica (node2); roles persisted on disk; three
  Sentinels with authentication, quorum OK, state persisted (`myid`, peers, epoch 7).
  Since 2026-12-06 the master is node2: a controlled failover before node3's reboot
  (epoch 8).
- Edge: Caddy proxying to Gitea and the app host, with security headers.
- Vault 2.2.2 (1.18.5 until 2026-12-05), initialised again on 2026-12-19 (one unseal key,
  in Bitwarden with the owner). The owner's login `vpetukhov` and the AppRole `backup` exist;
  the root token is revoked. On the overlay only (`10.44.0.1:8200`; the LAN-route test from
  node4 was blocked for 8200 and 8201 again that day). The Vault of 2026-12-16 had been
  initialised and never set up, so every nightly backup since had failed on `vault.snap`.
  Holds no secrets yet; seals on restart. Clevis and Tang (2026-12-30) let the gateway unseal
  it once the owner enrols the key. Its TLS key is readable only by its owner and
  the group Vault runs in (2026-11-29).
- RabbitMQ 3.13.7. nginx app host + SQLite on node3.
- Gitea 1.22.6 + act_runner 0.6.1: runner declared to Gitea, stable (0 restarts), jobs
  without the Docker socket and resource-capped. No job has been run as a test yet.
  **Planned, not applied (M10):** Gitea 28.4.0 at a pinned digest, and its runner in the
  rootless Docker daemon of the account `ci` on node1-ci (that daemon is live since
  2026-12-31) instead of act_runner and the root socket
  ([roadmap M10](roadmap.md#m10--repositories-to-gitea-light-ci-in-gitea-heavy-ci-stays-in-github)).
  Until the owner's go-ahead, the live state is the line above.
- SFTP mirror node1 → node3 through the rrsync-confined `homelab-sync` account; shell
  access with the key refused.
- Nightly encrypted backups: **every PostgreSQL database** (+ roles), Redis, RabbitMQ
  definitions, SQLite, **Gitea dump**, **SFTP tree**, **node1's WireGuard config**;
  verified, then **copied to node3**. Since 2026-11-29 a part that fails costs only itself
  and fails the run, only a complete run prunes node1 to 21 archives, node3 always keeps
  its newest 14, and `backup.yml` passes at any hour. The restore drill passed on the new
  layout that day, through the monthly timer on node4 (next run 2026-12-25). Production
  data is still tiny, Redis and Gitea are empty.
- **A USB stick in every node, since 2026-12-19** (role `usb_backup`): the newest 21
  archives, copied at 01:00 and 01:30 UTC and read back from the stick before anything is
  pruned. node1 and node3 copy their own; node2 and node4 fetch from node3 with a read-only
  key. The sticks stay in the house, so the off-site copy is still open
  ([runbook](runbooks/backup-restore.md#usb-sticks)).
- **The sticks also hold the 14-day copies, since 2026-12-19:** the company site's database,
  TheBulgariaWeLost and Seq's configuration (`company/` on each stick). The monthly restore
  drill is a system unit that runs `main`, not the working copy.
- Key-only SSH, X11/agent forwarding off, SSH accepted from the LAN subnet and `wg1` only
  (on `wg1` from the servers' range and the devices' range). Ansible verifies host keys.
- Fail2Ban on all four; only loopback, overlay and the controller are exempt. All four
  read the same journal units, and each counted one test login on 2026-11-29.
- LXD is closed on all four (2026-11-29): the group is empty, the installer socket masked
  on node2 and node4, the snap disabled on node1 and node3.
- smartd on every server (all three HDDs PASSED, 0 reallocated/pending sectors), but its
  warnings reach nobody; watchdog active on all three; Docker `live-restore`; Docker starts
  after `wg1`. Every image pinned (`inventory/group_vars/all/images.yml`).
- Since 2026-11-29 node2's and node3's `daemon.json` names the containerd store their
  Docker runs, and node3's watchdog loader names softdog. Both are proven on disk and on
  node4, not yet by a reboot of node2 or node3. Log rotation is configured but not in
  effect for their existing containers.
- node1 rebooted onto kernel -204 and came back on its own with everything above intact.
- **node4 reinstalled on 2026-11-22** (verified 2026-11-23): Ubuntu Server 26.04.1,
  Wi-Fi on its old static address, sshd on 2345 offering `publickey` only, suspend,
  hibernate and the lid switch disabled. `homelab-restore` ran: from node4
  `ansible homelab -m ping` passes for all four and both ansible-vault files open.
- **node4 firewalled on 2026-11-24**: ufw default deny, overlay guard, Fail2Ban and the
  sshd hardening; tested from node1 and by a new login from outside, not yet by a reboot.
- **Fixed addresses and router forwards, 2026-12-04.** node1, node2 and node3 are
  static (`lan_address`, applied one node at a time under a dead-man timer; a second run
  changes nothing). node1 lost its extra DHCP address and default route, and networkd on
  node3 now reads netplan's file. Replication kept streaming, no Sentinel logged a down
  event, the containers kept running and Caddy still answers. The router's DHCP pool is
  .110–.254. It forwards UDP 51821–51824 to the four `wg1` endpoints and TCP 2345 to
  node4, and nothing else (TCP 443 and 80 to node1 followed on 2026-12-07). A UDP probe
  from node4 to the public address on 51822 reached node2's `eno1` on 51821 through the
  router's NAT. That is not yet a test from outside,
  and no server's static address is proven by a reboot yet.
- **Kernel messages from node1 and node2 reach node3, 2026-12-04.** netconsole sends
  unicast to node3's MAC on UDP 6666 and 6667. node3's ufw accepts each port from its own
  sender's address only. The role writes a probe line into each sender's kernel log and
  requires it in node3's journal; both arrived, and a second run changes nothing.
  `kernel.panic_on_oops=1` is live on all four. Neither has been tested by a reboot or a
  real crash.
- **The devices' range, 2026-12-04.** On all four machines ufw trusts `wg1` from
  `10.44.0.0/24` only (the rule for any source is gone) and lets `10.44.1.0/24` reach SSH
  alone. Every node routes that range into `wg1` and has the guard's unreachable route for
  it. Verified:
  - the rules in iptables;
  - SSH between the servers over `wg1`;
  - replication streaming, and no Sentinel event;
  - node4's 2345 from the LAN, over `wg1` and through the router's public address;
  - a second run of `overlay.yml` and `security.yml` with no change.
  No device exists yet, so nothing has been tested from that range.
- **Alerts through ntfy, 2026-12-04** (role `alerts`). Every node checks itself every
  five minutes and sends one message per change. A dead node is reported by the others
  through `wg1`. Every check that can be provoked safely was provoked once, and its alert
  and recovery reached ntfy. A test message reached the owner's iPhone on 2026-12-05.
- **The old laptop tunnel `wg0` is gone, 2026-12-04.** node1 no longer listens on UDP
  51820, takes SSH from `10.10.10.0/24`, or masquerades all of `eno1`. node4's restored
  copy is deleted too. The `wireguard` and `firewall` roles assert that it stays so.
- **HomeLab Pulse, 2026-12-07** ([runbook](runbooks/pulse.md)). Agents on all four
  through `playbooks/pulse.yml`; the receiver and the dashboard on node4, published on
  `10.44.0.4:5080` and `:8088` only. The role asserts the publish addresses, a 401 for
  ingest without a token, that the dashboard's origin hides ingest and health, and that
  all four nodes report. 19 of 19 services read "available". From node3 along a LAN
  route to `10.44.0.4`, 5080, 8088 and 4566 got no answer. Caddy's public listener serves
  `pulse.homelab.<domain>` with CSP, HSTS and one `X-Frame-Options`, checked on the LAN
  listener, and since the router's forward the same day through it from inside the home
  (200, and 308 to HTTPS on 80); not yet from a network outside the home. A second run
  changes nothing.
- **The company's site behind the edge, 2026-12-07** ([runbook](runbooks/company-site.md)).
  The kit (commit `a774698`, its own Caddy, three ASP.NET sites, PostgreSQL 18) runs on
  node4 in `TLS_MODE=upstream`, on `10.44.0.4:80` and `:443` only; node4's LAN address
  answers neither. Its own check passed 18 of 18. The database held only its migration
  history, so nothing was dropped; the deploy took a dump. On node1's public listener,
  checked from the LAN: the apex 200 with its page (6.9 KB and the kit's headers), `www` 308 to the apex, `portal` 404 with its page at `/` (its sign-in has its own path), the administration no answer; over the overlay the administration 302 to its sign-in, Pulse still 200. The
  kit's proxy sees node1 as `10.44.0.1`; in a throwaway copy of it a visitor's address from
  node1 was passed on and one forged from node3 was ignored. A second edge run changes
  nothing. Public since the router's forward the same day (below); not yet checked from a
  network outside the home. Its database is backed up off node4 since the same day
  (below).
- **The router forwards TCP 443 and 80 to node1, 2026-12-07.** The owner added the two
  rules in the router's web page, in a browser over WireGuard (the scripted login hung; see
  §7, "Smaller ones"). Through the forward, from inside the home (the router loops its
  public address back): `<domain>` 200 with its page, `www` 308 to the apex, `portal` 404
  with its page at `/`, `pulse.homelab.<domain>` 200, and 80 a 308 to HTTPS for each;
  `admin.`, `vault.`, `git.` and `rabbitmq.homelab.<domain>` no answer on 443 or 80. The
  check from a network outside the home, the attacker's path itself, is still to do.
- **node3's backup copies are out of node1's reach, 2026-12-04.** node1 pushes into a
  drop box. node3 moves each copy at once into `/srv/homelab-backups` (root only),
  refusing names it already holds. With the sync key, as root on node1, an overwrite and
  a `--delete` changed nothing in the store. A backup run landed its copy there, and the
  restore drill restored from that store in 22 s.
- **The company site's database off node4, 2026-12-07** (role `company_backup`,
  [runbook](runbooks/backup-restore.md#the-company-sites-database)). At 23:20 UTC node4
  runs the kit's own dump, encrypts it with the backup passphrase, checks it decrypts back
  to the dump byte for byte, and pushes it to node3 as `company-drop`, an account its key
  reaches only from `10.44.0.4` and only as `rrsync -wo`. node3 moves each copy at once into
  `/srv/company-backups` (root only) and prunes after 14 days, the privacy notice's period,
  which is why it stays out of node1's 30-day archive. Tested as root on node4 with that
  key: no shell, no listing, no reading, no `..`; a badly named file was refused by the
  intake and an old-dated copy pruned. The restore drill's new `company` step restored the
  copy into a throwaway PostgreSQL 18 with no network and matched the live database:
  schemas 15/15, tables 26/26, migrations 31/31; a wrong passphrase and a cut-off copy each
  failed it. A second role run changes only its deliberate run.
- **MongoDB 8 on node4, 2026-12-07** (role `mongodb`): 8.0.38, replica set `homelab`,
  authentication enforced, loopback and `10.44.0.4:27017`; the owner's devices admitted.
  `mongodump` with the oplog is in node1's nightly archive, and the drill's `mongodb` step
  restored it into a throwaway server, with its users and their passwords. From node1 along
  the LAN, 27017 got no answer; as one of the owner's devices it answered.
- **TheBulgariaWeLost on node4, 2026-12-07** (roles `bulgaria_archive`, `bulgaria_backup`,
  [runbook](runbooks/bulgaria-archive.md)): the project's staging mode at a pinned commit,
  seven containers, only its Caddy published, on `10.44.0.4:8095`. Its staging check passed
  through node1; the public listener does not serve its name; 8095 got no answer from the
  LAN. A nightly encrypted copy goes to node3 (the API and Media API frozen for under a
  second while it is taken) and the newest one was restored into a throwaway stack:
  40 collections, healthy, 77 s. No account exists yet.
- **The Cunning Bears' test copy on node4, 2026-12-13**
  ([runbook](runbooks/cunning-bears-test.md)): five containers started by hand, only its
  Caddy published, on `10.44.0.4:8096`. From a network outside the home both public names
  answered with a valid certificate, the web site's WebSocket held through both proxies, and
  `cunningbears-seq.` and the bare address got no answer. The API's per-visitor limit
  counted the visitor, not node1. From node3 along a LAN route, 8096 got no answer and the
  overlay guard counted the drops; over `wg1` it answered. No backup, on purpose.
- **Content Studio on node4, 2026-12-22** (roles `studio`, `studio_backup`, the overlay guard's
  per-port source, [runbook](runbooks/studio.md)): release `cc19596` of the owner's private
  repository, built on node4 (about five minutes under a ceiling), two containers, only the app
  published, on `10.44.0.4:5187`, and the name `studio.homelab.<domain>` at node1's private
  listener. Along the attacker's path: another node and a LAN route got no answer, the bare overlay
  address 400; a device passed the probe by name (25 of 25). Sign-in, a saved project, four simulation
  videos (102 s), and the session and files after a recreate, all through the edge. A nightly
  encrypted copy of the data and, apart, of the keys goes to node3 and the four sticks, and the drill
  restored it into a throwaway stack in 12 s. A failed release goes back by itself (tested with
  fake releases). Pulse shows it (application, release, pipeline, a private site) and node4's
  deployer is enrolled; nothing had gone through it by then. Not tried: a reboot of node4, and the
  real recording (ElevenLabs and CakeShop), which is the owner's. Found on the way and written down
  as gaps, not changed: the deployer's GitHub token reaches all 31 of the owner's repositories (its
  right is Actions-read only), and the app container could open connections to the overlay, the LAN and
  the Internet (closed on 2026-12-28 for the overlay, the LAN and node4's own addresses: `studio-egress`,
  8 of 8 targets refused from inside the container, each open from node4). The deployer refused the next
  merge (`9118c5c`, the admin page for the integrations), unsigned; its signed release `44a1a4e` went
  through GitHub and the deployer on 2026-12-29 with the owner's write key, and the session, the files and
  the settings survived the switch and a restart.

- The gateway on the Dell since 2026-12-29: public names down about seven minutes; every name and
  port answered as before the move, on the LAN and the overlay, and 26 of 26 services from a
  device's address; SFTP host keys and certificates unchanged.
- The backup from the Dell, 2026-12-30: through its systemd unit, with the Vault snapshot and the
  MongoDB dump, a copy on node3 and the same file (by checksum) on the stick. **No backup ran in the
  night of 2026-12-30:** a moved gateway has no backup timer until Vault is unsealed and `backup.yml`
  has run.

### Outstanding

| Item | Why it is not done |
|---|---|
| **Audit findings** | The open ones are in [`audit-remediation-plan.md`](audit-remediation-plan.md). |
| **Vault** | Set up again on 2026-12-19; its Raft snapshot is in the nightly backup and passed the drill that day. Seals on every restart; the gateway unseals it once the owner has enrolled the key (Clevis, Tang on node3 and node4). Still to do: the restore drill with the paper key, then the first consumers (roadmap M7). |
| **node3 reboot (kernel -181 → -204, libc)** | Needs a controlled Redis failover first; failovers need the user's go-ahead. Runbook ready. |
| **node2 reboot (kernel -149 → -151, since 11-25)** | The Windows USB stick comes out first. Its address is static now, so the reboot also proves that it persists. |
| **100 Mb/s links, BIOS power-on-after-AC-loss** | Physical/BIOS. |
| **node4's SSH on 2345** | node4 rebooted onto kernel -44 on 2026-12-07 and came back by itself. Its SSH (2345, key-only) stays open to any source until M4. |
| **TLS at the edge** | Certificates and both Caddy listeners since 2026-12-07, and the router forward of TCP 443 and 80 to node1 the same day (the owner's step), checked through it from inside the home. Left: the check from a network outside the home (for example mobile data); on 2026-12-13 only The Cunning Bears' test names were checked from one. |
| **The company's site** | Live behind the edge since 2026-12-07, public through the router's forward the same day, the administration on the overlay only ([runbook](runbooks/company-site.md)). Left: the kit's check from outside the home; the kit's own "Before launch" gates; its secrets (`settings.env`) into ansible-vault or the recovery bundle; an alert on its backup's age; the owner's confirmation of the legal form and full address. The owner made the first administration account on 2026-12-07. |
| **TheBulgariaWeLost** | Live and private since 2026-12-07 ([runbook](runbooks/bulgaria-archive.md)). Left: the first administrator (the owner's step); a restore onto the live stack has not been run; whether it goes public is the owner's decision. |
| **The Cunning Bears' test copy** | Live and public since 2026-12-13 ([runbook](runbooks/cunning-bears-test.md)). Left: the first administrator (the owner's step). It is started by hand, with no role, and has no backup, on purpose. |
| **Content Studio** | Live and private since 2026-12-22 ([runbook](runbooks/studio.md)). Left, the owner's: read the access code in their own terminal; the ElevenLabs and CakeShop settings for a real recording, on the admin page `/admin/integrations` (live since 2026-12-29; the release now is `03d2f45`, backend and client from the one private repository), and an isolated test shop for the capture (none exists yet, and this account has no access to the shop's host or repository); the go-ahead to reboot node4, which has not been tried for this stack (nor the egress guard's order against Docker's start); a new GitHub token for three repositories only. Done 2026-12-28: rules for what the container may reach ([runbook](runbooks/studio.md#egress-guard)). |
| **Remote access over WireGuard** | Works for the Windows laptop and the iPhone (2026-12-05, tested from outside the house); the Mac's file is made, not imported ([runbook](runbooks/remote-access.md)). Port 2345 stays open until the owner decides to close it. |
| **The Lenovo stops on its own** | Ten stops without a shutdown record between 2026-11-05 and 12-11 while it was node1, and more on 12-25 to 12-28; two stayed off until someone powered it on ([incident](#2026-12-11-node1-stopped-and-stayed-off-for-85-minutes)). The disk is fine. The gateway left it for the Dell on 2026-12-29. Before it gets another job: its socket, its power supply and memtest86+ (plan R2.6), the owner's. |
| **The gateway has no stick to rebuild it** | The Dell was installed by hand: the stick made for it did not boot from one USB stick. Until a stick boots it, a dead disk means a hand install, then `gateway-stage.yml`, the backup and the runbooks. |
| **Backup key offline (`age`), off-site copy** | Design decision on where the key and the off-site copy live. |
| **Gitea has no user** | Registration is off and no admin was ever created, so nobody can sign in (found 2026-11-24). The owner creates the first one in their own terminal. |
| **Alerts** | Deployed on 2026-12-04 ([runbook](runbooks/alerts.md)). The owner's iPhone is subscribed (test message received 2026-12-05). Left: an outside heartbeat (decision) for a whole-house outage. |
| **Monitoring and metrics** | HomeLab Pulse deployed on 2026-12-07 ([runbook](runbooks/pulse.md)); the same day PostgreSQL and Redis on both data nodes (account `pulse-monitor`, role `pulse_monitoring`) and the company site's containers: 28 of 28 cards available. Since then node4 deploys its receiver and dashboard by itself after a signed merge whose CI passed ([deploy after merge](runbooks/deploy-after-merge.md)). Left: RabbitMQ (no queue yet), Gitea Actions, the app host's nginx and LocalStack; the public name, public since 2026-12-07, is not yet checked from outside the home. Pulse sends no alerts; the `alerts` role does. Since 2026-12-09: each machine's page lists the services it hosts (live), and a Pipelines screen with the CI runs of the deployer's apps, the deploy, and a live view of a run in progress is live (rolled out 2026-12-09, [runbook](runbooks/pulse.md#pipelines)); it adds the first Internet egress of Pulse, a sandboxed producer on node4. A real push was seen going and finishing on the page on 2026-12-09 (about 30 s behind GitHub). A visitor counter, deployed 2026-12-13 ([runbook](runbooks/pulse.md#visitors)), adds the first public write: each page load stores the visitor's IP address for 30 days. The public sees only the network part of each address, and the owner's networks see full addresses. A Sites page (live since 2026-12-21, [runbook](runbooks/pulse.md#sites)) checks 11 portals and sites every 15 s from node4: speed, outages, certificate, memory, processor and version. A stranger sees the four public ones only; the owner sees all over WireGuard. node1 was off when it went live; its agent and the speed through the edge followed once it was back, and the look from outside the home is left. Step 2, real visits and the map, is live since 2026-12-22 ([runbook](runbooks/pulse.md#sites-visits-and-the-map)): node1's Caddy sends a shortened line for each request to a counter there that keeps counts only, no address and no link. Step 3, numbers from the sites themselves, is not built. A public map of fail2ban's own sshd bans, by jail and country, is live since 2026-12-22 too ([runbook](runbooks/pulse.md#security-map)): the owner asked for it and chose it public, after declining an AI counter-attack capability outright. Only the sshd jail feeds it; geoblock's Israel/Cato-Networks policy drop is deliberately not shown as an "attack". A globe on the same page, since 2026-12-22, draws every visitor's request as an arc from the country of its address to the lab's country, 25 s late and at the pace they came; a stranger sees there only the requests to Pulse and The Cunning Bears ([runbook](runbooks/pulse.md#sites-visits-and-the-map)). The recipients' portal, left out of step 2's counting at launch, joined it later the same day on the owner's go-ahead: the link was already stripped for every counted site, so counting it too names no invitation. |

### The single largest risk

**node4 (the controller) is a single point of failure for the entire platform.** These
exist nowhere else but on it and in the encrypted recovery bundle:

```
~/.ssh/homelab-controller     the only key with access to all three servers
~/.homelab_vault_pass         opens every ansible-vault secret AND the WireGuard backup
inventory/hosts.yml           git-ignored
inventory/group_vars/...      git-ignored, encrypted
```

(The repository itself is on GitHub since 2026-11-21; only the git-ignored files above
are not.)

There is a circular trap here: the WireGuard configuration backup is encrypted with the
vault password that also lives only on the laptop.

The 2026-11-20 recovery bundle was written to `/tmp`, which is tmpfs on the laptop: it
vanished with the next reboot. **Never put anything that must survive in `/tmp`.** The
bundle is now produced by `playbooks/recovery-bundle.yml` into `~/homelab-recovery/` on
node4, sealed with the homelab password (`scripts/set-homelab-password.sh` lets the user
pick one they can remember). The reinstall of node4 used one from the installer stick on
2026-11-22. A bundle made on 2026-12-25 was checked by decrypting it, and is in three
places: node4's disk, node4's backup stick (`/srv/usb-backup/recovery/`, root only) and
the installer stick made for the Dell. It gets old with every new secret, and all three are
in the same house, so a copy elsewhere is still the owner's step
([checklist](owner-checklist.md)).

---

## 10. Operating this repository

```bash
cd ansible
V=/home/vpetukhov/homelab/.venv/bin

$V/ansible-playbook playbooks/site.yml          # every layer below, in this order
$V/ansible-playbook playbooks/base.yml          # packages, sysctl, smartd, watchdog, Docker daemon
$V/ansible-playbook playbooks/overlay.yml       # WireGuard mesh
$V/ansible-playbook playbooks/security.yml      # ufw + overlay guard + sshd (asserts sshd -T, guard live)
$V/ansible-playbook playbooks/fail2ban.yml
$V/ansible-playbook playbooks/data-primary.yml  # node2  (discovers the live Redis master first)
$V/ansible-playbook playbooks/data-replica.yml  # node3  (same)
$V/ansible-playbook playbooks/sentinels.yml     # one Sentinel at a time, then a quorum check
$V/ansible-playbook playbooks/edge.yml          # node1
$V/ansible-playbook playbooks/app-host.yml      # node3
$V/ansible-playbook playbooks/rabbitmq.yml      # node1
$V/ansible-playbook playbooks/gitea.yml         # node3
$V/ansible-playbook playbooks/sftp-mirror.yml   # node3 sync account + exports, then node1 mirror
$V/ansible-playbook playbooks/mongodb.yml       # node4; before the backup, which then dumps it
$V/ansible-playbook playbooks/backup.yml        # after every service: snapshots what they create
$V/ansible-playbook playbooks/company-backup.yml # node4 → node3: the company site's database (needs the kit on node4)
$V/ansible-playbook playbooks/bulgaria.yml      # node4: TheBulgariaWeLost (needs edge.yml and the company's mail settings)
$V/ansible-playbook playbooks/bulgaria-backup.yml # node4 → node3: its database and files
$V/ansible-playbook playbooks/controller.yml    # node4: persistent tmux session, monthly drill timer
$V/ansible-playbook playbooks/pulse.yml         # Pulse agents on all four, then the receiver and dashboard on node4
```

Not part of `site.yml`, because they deploy nothing:

```bash
$V/ansible-playbook playbooks/restore-drill.yml     # also monthly, by the timer on node4
$V/ansible-playbook playbooks/recovery-bundle.yml   # after every meaningful change
```

Quality gates: `ansible-lint`, `yamllint .` and shellcheck, pinned in
`ansible/requirements.txt` (see `CONTRIBUTING.md`).

On a machine built from scratch the order matters: node3's exports snapshot Gitea and
the app host's SQLite, so `sftp-mirror.yml` (which installs them) runs after both.
Templates for the git-ignored files: `inventory/hosts.example.yml`,
`inventory/secrets.example.yml`.

Secrets are `ansible-vault` files unlocked by `~/.homelab_vault_pass`, configured in
`ansible.cfg`. Never commit a decrypted one. Image versions live in
`inventory/group_vars/all/images.yml`; host keys are pinned in `~/.ssh/known_hosts`
under the inventory names.

Runbooks: `docs/runbooks/` — Vault init, Redis failover and rolling reboots, PostgreSQL
promotion, restoring a backup, controller recovery, a node that restarted on its own,
node4's firewall with a rollback, remote access, HomeLab Pulse, the company's site behind
the edge, TheBulgariaWeLost.

Scripts: `scripts/set-homelab-password.sh` (re-key the vault to a password you choose),
`scripts/make-recovery-bundle.sh` (encrypted controller bundle, run by the playbook),
`scripts/build-installer-iso.py` + `scripts/write-installer-usb.sh` (node installer).

### Conventions worth keeping

- **Discover roles at runtime, never hardcode them.** The backup job probes for
  `pg_is_in_recovery() = f` and asks Sentinel for the Redis master, because failover
  moves both. A hardcoded host would silently dump a read-only standby.
- **Every role that exposes a port asserts it is not on `0.0.0.0`.**
- **Every safeguard verifies itself.** The backup decrypts and lists its own archive
  and deletes it on failure; the SFTP mirror writes a canary and confirms arrival.
- **Host and container names lie.** `node2-data-replica` holds the PostgreSQL
  *primary*; node3's container named `redis-replica` is the Redis *master*. Query the
  service, never the name.
- **Never re-template state a service owns.** Redis and Sentinel configs are seeded once
  and then belong to Redis/Sentinel; tunables go through `CONFIG SET`/`SENTINEL SET`.
- **Reboot to prove it.** A setting that only exists in the running system (a module
  loaded by hand, an iptables rule) is gone at the next boot. node1's reboot is what
  exposed the watchdog driver never loading.
