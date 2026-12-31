# HomeLab Infrastructure

![Ubuntu Server](https://img.shields.io/badge/Ubuntu%20Server-22.04%20%7C%2024.04%20%7C%2026.04-E95420?logo=ubuntu&logoColor=white)
![Ansible](https://img.shields.io/badge/Configuration-Ansible-EE0000?logo=ansible&logoColor=white)
![Docker](https://img.shields.io/badge/Runtime-Docker%20Compose-2496ED?logo=docker&logoColor=white)
![WireGuard](https://img.shields.io/badge/Overlay-WireGuard-88171A?logo=wireguard&logoColor=white)
![PostgreSQL](https://img.shields.io/badge/PostgreSQL-16%20primary%20%2B%20standby-4169E1?logo=postgresql&logoColor=white)
![Redis](https://img.shields.io/badge/Redis-7.4%20%2B%20Sentinel-DC382D?logo=redis&logoColor=white)
![Gitea](https://img.shields.io/badge/Git%20%2B%20CI-Gitea%20Actions-609926?logo=gitea&logoColor=white)
[![HomeLab Pulse](https://img.shields.io/badge/Monitoring-HomeLab%20Pulse-3776AB?logo=python&logoColor=white)](apps/homelab-pulse/README.md)
![License](https://img.shields.io/badge/License-MIT-blue)
[![Built with Claude Code](https://img.shields.io/badge/Built%20with-Claude%20Code-D97757?logo=claude&logoColor=white)](docs/claude-code.md)

A self-hosted platform on four second-hand machines, configured entirely with Ansible
and run by one person. The repository is also an honest record of how it was built,
including what went wrong.

## The goal

One owner, four machines, and:

- **the services my applications need**: replicated PostgreSQL and Redis, RabbitMQ,
  SQLite, SFTP, **MongoDB**, an AWS emulator (**LocalStack**) and a log server (**Seq**);
- **self-hosted Git with CI**, application hosting behind a single edge, and a password
  manager of my own (**Vaultwarden**);
- **my own monitoring**, [HomeLab Pulse](apps/homelab-pulse/README.md): an agent on
  every machine that feeds a live dashboard (running since 2026-12-07);
- **reachable from anywhere by me, over WireGuard**, and by nobody else;
- **encrypted backups with a tested restore**;
- **every machine rebuildable** from a USB stick and one password, including the
  controller, which lives on node4 together with Claude Code.

[docs/roadmap.md](docs/roadmap.md) breaks this into milestones.

## The machines, which set every limit

| | node1 | node2 | node3 | node4 |
|---|---|---|---|---|
| Hardware | Dell Latitude E6410 laptop, Core i5 M520 | Lenovo desktop, Pentium G630 | Dell OptiPlex 755, Core 2 Duo | ThinkPad L470, i5-6200U |
| RAM / disk | 3.7 GB / 250 GB HDD | 3.7 GB / 250 GB HDD | 3.7 GB / 500 GB HDD | 7.3 GB / 256 GB SSD |
| Network | wired | wired | wired | Wi-Fi |
| Runs | **Edge**: Caddy, Vault, SFTP, RabbitMQ, Sentinel, backups | PostgreSQL **primary**, Redis, Sentinel | PostgreSQL standby, Redis, Sentinel, app host, Gitea + CI runner, SFTP mirror, backup copy | **Controller** (Ansible, Claude Code), headless since 2026-11-22, on wg1 since 2026-11-24. LocalStack since 2026-12-06; HomeLab Pulse, the company's site (behind the edge), MongoDB and my community archive since 2026-12-07; Seq, a log server, since 2026-12-15; WBSS Content Studio, my video studio, since 2026-12-22. Next: the rest of WireGuard remote access, then Vaultwarden |

A fifth machine, `node1-ci` (the Lenovo that was the gateway, Pentium G620, 3.7 GB, one HDD), is set
up since 2026-12-31 to run CI only, in a rootless Docker daemon behind an egress guard, with a
self-hosted GitHub runner registered and no job run on it yet
([runbook](docs/runbooks/ci-node.md)).

The CPUs have two cores and the disks spin. **Disk I/O is the ceiling**, and containers
do not change that. Memory is not the limit yet. Measured on the live machines on
2026-11-22, node4 on 2026-11-23 after its reinstall (grey: installed, blue: in use):

~~~mermaid
---
config:
  themeVariables:
    xyChart:
      plotColorPalette: "#c9d1d9, #1f6feb"
---
xychart-beta
    title "Memory in use vs installed (GiB)"
    x-axis ["node1", "node2", "node3", "node4"]
    y-axis "GiB" 0 --> 8
    bar [3.65, 3.66, 3.68, 7.13]
    bar [0.74, 0.69, 0.78, 0.90]
~~~

~~~mermaid
---
config:
  themeVariables:
    xyChart:
      plotColorPalette: "#c9d1d9, #1f6feb"
---
xychart-beta
    title "Root filesystem used vs size (GB)"
    x-axis ["node1", "node2", "node3", "node4"]
    y-axis "GB" 0 --> 500
    bar [243, 243, 490, 248]
    bar [16, 9, 17, 9]
~~~

node4 was reinstalled headless on 2026-11-22 and runs nothing but the controller yet, so
its bars show an idle server. Why each service sits where it does:
[docs/PROJECT-CONTEXT.md §3](docs/PROJECT-CONTEXT.md#3-role-assignment-and-why-each-one-landed-where-it-did).

## How it fits together

~~~mermaid
flowchart TB
    subgraph mesh ["wg1 · WireGuard full mesh · 10.44.0.0/24"]
        direction LR
        n1["node1 · edge · 10.44.0.1<br/>Caddy · Vault · SFTP · RabbitMQ<br/>Sentinel · nightly backup job"]
        n2["node2 · data · 10.44.0.2<br/>PostgreSQL primary<br/>Redis · Sentinel"]
        n3["node3 · data + apps · 10.44.0.3<br/>PostgreSQL standby · Redis · Sentinel<br/>nginx + SQLite apps · Gitea + runner<br/>SFTP mirror · backup copy"]
        n1 <--> n2
        n2 <--> n3
        n3 <--> n1
    end
    n4["node4 · controller · 10.44.0.4<br/>headless laptop on Wi-Fi<br/>Ansible · Claude Code"]
    n4 <-- "wg1, direct to each server" --> mesh
    n4 -- "Ansible: SSH over the LAN, pinned host keys" --> mesh
~~~

- **The mesh has no hub.** Every machine peers directly with the other three, so any one
  of them can fail without cutting the others apart.
- **Every database, broker, Vault and application port binds to the overlay.** The LAN
  sees only SSH and Caddy.
- **Roles move.** Redis Sentinel moves the master and a promotion moves the PostgreSQL
  primary, so scripts discover them at run time instead of trusting host names.

Full topology and service catalog:
[docs/architecture/overview.md](docs/architecture/overview.md).

## Who can reach what

~~~mermaid
flowchart LR
    internet(["Internet"])
    lanhost(["any device on the LAN"])
    peer(["a wg1 peer"])

    internet -- "TCP 2345" --> laptop["node4 SSH :2345<br/>keys only · Fail2Ban"]
    internet -- "TCP 443 and 80<br/>forwarded since 2026-12-07" --> caddy
    internet -. "UDP 51821–51824 forwarded (2026-12-04)<br/>the owner's devices since 2026-12-05<br/>then 2345 is closed" .-> peer

    lanhost -- "SSH, LAN subnet only" --> nodessh["node1 :2222<br/>node2 :22 · node3 :22<br/>keys only · Fail2Ban"]
    lanhost -- "HTTPS" --> caddy["node1 Caddy, public listener<br/>public names only<br/>Pulse · the company's site"]
    lanhost -- "adds a route<br/>to 10.44.0.x" --x guard{{"overlay guard<br/>raw table: drops overlay<br/>traffic not from wg1"}}
    peer --> guard
    guard --> svc["overlay-only services<br/>PostgreSQL · Redis · MongoDB<br/>Sentinel · RabbitMQ<br/>Vault · SFTP<br/>Gitea · app host<br/>private names: Caddy's private listener"]
~~~

Docker's port publishing bypasses ufw, so the bind address alone did not keep overlay
services off the LAN: on 2026-11-21 a LAN machine with one extra route reached **14 of
14** of them. The overlay guard drops that traffic before Docker's NAT sees it. The same
test afterwards: **14 of 14 blocked**. On 2026-12-06, with the owner's devices admitted to
every service, a protocol-level probe got **0 of 15** answers that way and **15 of 15** over
`wg1`, both from the nodes and from the owner's devices' range. Details and the remaining gaps:
[docs/security/posture.md](docs/security/posture.md).

## How data is protected

~~~mermaid
flowchart TB
    subgraph live ["Live copies: they survive a dead disk, not a mistake"]
        direction LR
        pgp[("PostgreSQL primary<br/>node2")] -- "async streaming<br/>replication" --> pgs[("PostgreSQL standby<br/>node3")]
        sen{{"3 Sentinels<br/>quorum 2"}} -. "watch,<br/>promote" .-> rm[("Redis master")]
        rm -- "replication" --> rr[("Redis replica")]
        sftp[("SFTP tree<br/>node1")] -- "lsyncd → rrsync<br/>over wg1" --> mirror[("SFTP mirror<br/>node3")]
    end
    subgraph nightly ["Nightly archives: the only real backup"]
        direction LR
        exp["23:40 · node3<br/>SQLite .backup<br/>gitea dump"] -- "pulled via<br/>rrsync" --> job["00:00–00:15 · node1<br/>backup job finds today's<br/>primary and master first<br/>+ RabbitMQ definitions<br/>+ WireGuard config"]
        job --> arc[("AES-256 archive<br/>node1 · 21 kept<br/>verified by decrypt")]
        arc --> copy[("copy on node3<br/>30 days, newest 14 always")]
        copy -.-> off[/"off-site copy:<br/>not yet"/]
    end
    live -. "every database + roles from the primary<br/>RDB from the master · SFTP tree" .-> nightly
~~~

A standby and a mirror copy a `DROP TABLE` within milliseconds, so only the encrypted
archives count as backups. The current archive format was restored in full, into throwaway
containers, on 2026-11-29, and a monthly timer repeats that (`restore-drill.yml`); there is
no off-site copy (roadmap M8). The company site's database on node4 has its own nightly
encrypted copy on node3, kept 14 days as its privacy notice states, and its own step in
the same drill (since 2026-12-07,
[runbook](docs/runbooks/backup-restore.md#the-company-sites-database)).

## When a machine dies

Redis fails over by itself. This is what happened when node2 was lost for 28 hours on
2026-11-18:

~~~mermaid
sequenceDiagram
    autonumber
    participant C as Sentinel-aware client
    participant S as Sentinels on node1, node2, node3
    participant M as Redis on node2
    participant R as Redis on node3
    C->>S: which node is the homelab-redis master?
    S-->>C: node2
    C->>M: reads and writes
    Note over M: node2 is lost
    S->>S: no answer for 20 s, 2 of 3 Sentinels agree
    S->>R: promote (REPLICAOF NO ONE)
    S-->>C: the master is now node3
    C->>R: reads and writes
    Note over M: node2 comes back
    S->>M: demote (REPLICAOF node3)
    M->>R: resynchronise as a replica
~~~

PostgreSQL is promoted by hand, on purpose. Promoting while the old primary is merely
unreachable creates two primaries. In the same outage the standby was left alone and
resumed streaming by itself when node2 returned. Runbooks:
[Redis failover](docs/runbooks/redis-failover-and-reboots.md),
[PostgreSQL promotion](docs/runbooks/postgres-promotion.md).

## Rebuilding a machine from nothing

~~~mermaid
flowchart TB
    bare(["bare machine"]) --> stick["installer stick built for this machine<br/>disk serial · SSH keys · Wi-Fi<br/>encrypted recovery bundle"]
    stick --> check{"right disk serial,<br/>and the owner<br/>confirms the wipe?"}
    check -- no --> safe(["stops, nothing written"])
    check -- yes --> os["unattended Ubuntu Server 26.04<br/>whole-disk LVM · key-only SSH"]
    os --> restore["controller only: sudo homelab-restore<br/>one password brings back SSH keys,<br/>vault password, repository and inventory,<br/>Claude Code"]
    restore --> converge["ansible-playbook site.yml<br/>WireGuard · firewall · Docker · services"]
~~~

The stick for node4 was tested end to end in a UEFI virtual machine on 2026-11-21:
offline install, restore, and Ansible reaching node1–3. The test found three bugs before
any hardware was wiped. On 2026-11-22 it rebuilt the real laptop: from node4, Ansible
reaches all four machines and the vault opens. See [installer/README.md](installer/README.md).

## HomeLab Pulse, my own monitoring

~~~mermaid
flowchart LR
    subgraph each ["every machine"]
        src["/proc · /sys · SMART snapshots<br/>NGINX · SQLite · Redis · PostgreSQL"] --> agent["pulse-agent<br/>every 15 s<br/>unprivileged"]
        agent --> q[("outbox<br/>on disk")]
    end
    q -- "POST over wg1<br/>token per machine" --> api["receiver (.NET, SQLite)<br/>history · Angular dashboard"]
~~~

A small Python agent, standard library only, measures each host and its services. It queues
samples on disk and delivers them to a private receiver, which keeps the history and
drives a live dashboard. The agent, its JSON contracts, the receiver and the dashboard are
here with their tests, and a Compose file for local development. **Since 2026-12-07 it
runs**: an agent on all four machines, the receiver and the dashboard on node4, over
WireGuard; since the same day the router forwards 443 and 80 to the edge, which serves
the dashboard publicly (checked through the router's forward from inside the home; the
check from a network outside it is still to do).
It sends no alerts yet. Operating it: [docs/runbooks/pulse.md](docs/runbooks/pulse.md).
How it works, with sequence diagrams and
flowcharts: [apps/homelab-pulse/README.md](apps/homelab-pulse/README.md).

## Status on 2026-11-29

**Running, and checked against the live systems:**

- the WireGuard mesh and its overlay guard;
- PostgreSQL 16 primary plus standby, and Redis 7.4 with three Sentinels;
- the Caddy edge, SFTP with its mirror, RabbitMQ, and the nginx/SQLite app host;
- Vault (initialised, with the owner's login and the root token revoked; on the overlay
  only; no secrets in it yet; unsealed by hand after every restart until the owner enrols
  its key for automatic unsealing with Clevis and Tang);
- Gitea 1.22.6 with its Actions runner (act_runner, registered, no pipelines yet);
- nightly encrypted backups with an off-node copy and a monthly restore drill;
- key-only SSH, Fail2Ban, SMART monitoring and watchdogs on every server;
- health checks every five minutes on every machine, which send alerts through ntfy
  (since 2026-12-04; a stopgap until Pulse);
- HomeLab Pulse: an agent on every machine, the receiver and the dashboard on node4,
  over WireGuard, the dashboard also public through the edge (since 2026-12-07; checked
  from inside the home through the router's forward, not yet from outside it);
- the company's site (its own deployment kit) on node4 behind the edge (since
  2026-12-07): the site, `www` and the recipients' portal public, the administration on
  the overlay only; checked from inside the home through the router's forward, not yet
  from outside it; its database copied to node3 every night, encrypted, with the restore
  drilled (since 2026-12-07);
- MongoDB 8 on node4, a single node with no failover, in the nightly backup and the
  restore drill (since 2026-12-07);
- [TheBulgariaWeLost](docs/runbooks/bulgaria-archive.md), my community archive, on
  node4 and private over WireGuard, copied to node3 every night with the restore drilled
  (since 2026-12-07; no accounts yet);
- [a test copy of The Cunning Bears](docs/runbooks/cunning-bears-test.md), the street-food
  ordering site I build, on node4 and public through the edge, with Stripe in test mode and no
  backup (since 2026-12-13; checked from outside the home);
- [WBSS Content Studio](docs/runbooks/studio.md), my video studio (an ASP.NET Core backend, an
  Angular client, a Playwright and FFmpeg runner and a PostgreSQL of its own), on node4 and private
  behind the edge: only node1's Caddy can reach its port, a nightly encrypted copy goes to node3 and
  the USB sticks and its restore is drilled, and node4 deploys the private repository's signed, green
  commits by itself (since 2026-12-22, in simulation mode only; a reboot of node4 is not yet
  tried).

**node4** was reinstalled headless on 2026-11-22 and is the controller again. Since
2026-11-24 it has the firewall, the overlay guard and Fail2Ban, and it is on wg1;
Docker, smartd and the watchdog run there too. Its SSH (2345, keys only) is the router's one TCP forward
to it; since 2026-12-04 the router also forwards UDP 51821–51824 to the four WireGuard endpoints, and
since 2026-12-07 TCP 443 and 80 to node1's edge.

**Next:** the fixes that an audit found, in
[docs/audit-remediation-plan.md](docs/audit-remediation-plan.md), including pending
reboots. After that come the rest of WireGuard remote access, and then Vaultwarden on
node4. Open security gaps are listed in
[docs/security/posture.md](docs/security/posture.md).

## Rebuild and operate

~~~bash
# A bare machine: build its installer stick (Wi-Fi, SSH keys, optional recovery bundle)
scripts/build-installer-iso.py --help                    # see installer/README.md

# Converge every layer, in order (or run one playbook), from ansible/
cd ansible && ~/homelab/.venv/bin/ansible-playbook playbooks/site.yml
~~~

[ansible/README.md](ansible/README.md) lists the playbooks, roles and run order.
[docs/runbooks/](docs/runbooks/) holds the runbooks: Vault initialisation, Redis
failover and rolling reboots, PostgreSQL promotion, restoring a backup, recovering
the controller, operating HomeLab Pulse, carrying the company's site behind the edge,
running TheBulgariaWeLost, the test copy of The Cunning Bears and WBSS Content Studio. For the planned (written and tested offline, **not applied**) move of
the owner's repositories into Gitea 28.4.0 with light CI in a rootless-Docker runner
([roadmap M10](docs/roadmap.md#m10--repositories-to-gitea-light-ci-in-gitea-heavy-ci-stays-in-github)):
[Gitea upgrade](docs/runbooks/gitea-upgrade.md), [organisation and accounts](docs/runbooks/gitea-repos.md),
[CI egress guard](docs/runbooks/ci-egress-guard.md), [Gitea restore](docs/runbooks/gitea-restore.md)
and [the rootless CI daemon](docs/runbooks/ci-docker.md).

## Repository layout

~~~text
ansible/      roles and playbooks: all machine and service configuration
apps/         application code: HomeLab Pulse (monitoring agent, receiver, dashboard)
inventory/    example inventory, secret-variable template, image pins
              (the real inventory and the secrets are git-ignored)
installer/    unattended Ubuntu installer stick and the controller restore tool
scripts/      build and write the stick, recovery bundle, homelab password rotation
docs/         handover context, architecture, security, roadmap, runbooks
.claude/      Claude Code agents, skills, rules and safety hooks
~~~

## Documentation map

| Read | For |
|---|---|
| [docs/PROJECT-CONTEXT.md](docs/PROJECT-CONTEXT.md) | **Start here.** Hardware, placement reasoning, traps, incidents, current state |
| [docs/architecture/overview.md](docs/architecture/overview.md) | Topology, data flows, service catalog |
| [docs/roadmap.md](docs/roadmap.md) | Goal, milestones, decisions still open |
| [docs/owner-checklist.md](docs/owner-checklist.md) | What only the owner can do, step by step (in Bulgarian) |
| [docs/security/posture.md](docs/security/posture.md) | Verified controls and open gaps |
| [docs/security/secrets-management.md](docs/security/secrets-management.md) | Where every secret lives and how it comes back |
| [ansible/README.md](ansible/README.md) | Roles, playbooks, run order |
| [installer/README.md](installer/README.md) | From bare metal to a reachable host |
| [apps/homelab-pulse/README.md](apps/homelab-pulse/README.md) | HomeLab Pulse: how the monitoring agent works |
| [docs/claude-code.md](docs/claude-code.md) | How Claude Code is set up to work on this repository |

## Not part of this platform

Early revisions of this repository planned Jenkins, Microsoft SQL Server, Terraform and
seven machines. Jenkins and SQL Server were dropped to fit the hardware. Terraform was
dropped because nothing provider-managed exists yet. Four machines serve, and the old gateway runs CI only. Kubernetes
is not used: four 2-core machines are served well enough by Docker Compose. See
[PROJECT-CONTEXT §6](docs/PROJECT-CONTEXT.md#6-what-was-cut-and-why).

## Security

The repository is public. No secrets, keys, real inventory or state are committed; see
[SECURITY.md](SECURITY.md).

## License and author

MIT, see [LICENSE](LICENSE).

**Vladimir Petukhov**: .NET, backend, architecture. Building a reproducible
self-hosted platform from bare metal upward.
