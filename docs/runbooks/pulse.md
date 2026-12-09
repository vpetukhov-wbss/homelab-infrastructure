# Runbook: HomeLab Pulse

**State:** deployed on 2026-12-07 (roles `pulse_agent` and `pulse_server`,
`playbooks/pulse.yml`, also the last entry of `site.yml`). All four nodes report, and all
28 services read "available" (2026-12-07): with PostgreSQL and Redis on both data nodes,
read as `pulse-monitor` (role `pulse_monitoring`), and the company site's five containers.
Since the same day node4 deploys the receiver and the dashboard by itself after a signed
merge into `main` whose CI passed ([deploy after merge](deploy-after-merge.md)); the agents
stay this manual run. The dashboard answers over WireGuard at
`http://10.44.0.4:8088`. The public name `pulse.homelab.<domain>` is served by Caddy on
node1, and since 2026-12-07 the router forwards TCP 443 and 80 to node1, so it is
**public**. Checked through that forward from inside the home; **not yet from a network
outside it** (roadmap M6).

Pulse sends no alerts. Alerts to the phone stay with the `alerts` role
([alerts](alerts.md)). The code and how it works: [`apps/homelab-pulse/`](../../apps/homelab-pulse/README.md).

## What runs where

| Part | Where | Runs as | Listens on |
|---|---|---|---|
| `pulse-agent.timer`: host metrics, and the TLS, Gitea, SQLite, PostgreSQL and Redis checks where listed; on node4 also the deployer's release records, read-only | every node, every 15 s | `pulse-agent`, unprivileged; starts only while `wg1` and the overlay guard are active | nothing; it posts to node4 |
| `pulse-smart.timer`: SMART of the system disk | every node, every 60 s | root, no network, only the listed disk | nothing |
| `pulse-docker.timer`: the listed containers and Compose projects | every node, every 60 s | `pulse-docker`, with the `docker` group while it runs; no network | nothing |
| receiver, container `pulse-receiver` (.NET, SQLite) | node4, Compose project `pulse` in `/opt/homelab/pulse` | uid 1654 | `10.44.0.4:5080`: agents' ingest `/internal/v1/telemetry`, the API, `/health/*` |
| dashboard, container `pulse-web` (Angular, served by nginx) | node4, same project | uid 101 | `10.44.0.4:8088`: `/`, `/api/`, `/hubs/` (SignalR); `/internal/*` and `/health/*` answer 404 |
| public name `pulse.homelab.<domain>` | Caddy on node1, public listener (`edge_public_sites`) | — | proxies to `http://10.44.0.4:8088`, with HSTS |

Both containers have a read-only root, `cap_drop: ALL`, `no-new-privileges`, memory
limits (receiver 384 MB, nginx 64 MB), pids limits and health checks. Both ports are
published on node4's overlay address only. Port 5080 is never behind a public name.

What each node reports, and what the public sees of it, is in
[`inventory/group_vars/all/pulse.yml`](../../inventory/group_vars/all/pulse.yml). Public
node aliases: `gateway` (node1), `data-1` (node2), `data-2` (node3), `controller`
(node4). Host names never appear on the dashboard. Every node: CPU, memory, swap, root
disk, LAN network, CPU temperature, uptime and load, a hardware profile, and SMART of the
system disk. Services: the listed Docker workloads, the TLS certificate of node1's
private listener, Gitea's health, Pulse's own SQLite file, PostgreSQL and Redis on both
data nodes, and node4's applications and releases (below).

**Not covered yet:**
- RabbitMQ: it needs a monitoring account, which its role does not create;
- Gitea Actions and `gitea.db`: Gitea's data is under the owner's home, mode 0750;
- nginx `stub_status` and the access log on the app host;
- LocalStack: it runs on a rootless daemon, and the Docker probe sees only the root daemon.

**Cost** (against [PROJECT-CONTEXT §2](../PROJECT-CONTEXT.md#2-the-hardware--this-is-the-whole-constraint)):
on node4 the receiver uses about 93 MB and nginx about 3 MB when idle. The agents are
oneshot timers, so nothing stays resident on the nodes. A sample is 2.2 to 3.3 KB and
arrives every 15 s from each node, so the database grows by about 14 MB per node a day
(2026-12-09, after two days: 114 MB of samples in a 180 MB file) and keeps raw samples for
7 days: about 400 MB of samples at that age. The applications add 1.6 KB to each of node4's
samples (3.3 KB before, 4.8 KB after, measured the same day), about 60 MB over the 7 days.
Once a minute the Docker producer reads `docker stats` for their 15 containers: about 9 s of
wall clock and 1.2 s of CPU on node4 per run, 22 MB of memory at the peak.

## Applications, releases and memory by application

**Applications** (`applications` in `pulse.yml`, node4): one row per Compose project, with
the containers running of those expected, memory, CPU in cores and restarts. The producer
finds the members by Compose's labels and leaves out one-off `run` containers and finished
one-shot jobs (exited 0, no restart policy). Memory and CPU appear only when every running
member answered, so a sum is never short. A problem shows only when two readings in a row
agree: `application.down` (nothing runs) or `application.degraded` (fewer than expected, or
one unhealthy); a deploy that replaces containers stays quiet, and a paused container
counts as present (backups pause writers).

**Releases** (`releases` in `pulse.yml`): what the deployer recorded
([deploy after merge](deploy-after-merge.md#what-it-records)): the commit running and since
when, shortened to 7 characters; with `detail: all` (Pulse, a public repository) also its
state, the refused and failed commits and rollbacks; with `detail: releases` (the company
site, a private repository) only successful releases. A deployer that has not looked for 15
minutes raises `release.not_checked`.

**Memory by application:** `/api/v1/history/applications/{1h|24h|7d}.json`, rebuilt every
five minutes like the fleet history. The dashboard draws each application's memory and
"everything else" (the host's memory in use minus the applications) only for the buckets
where every application has a reading; the line of all memory in use is always drawn. The
history starts when the agents start sending applications.

**Order of a change to the telemetry format** (this one, 2026-12-09): the deployer first if
it records something new, then the receiver and dashboard (the deployer ships them from
`main`), then the agents with `playbooks/pulse.yml`. A receiver that does not know the new
sections (older, or rolled back) refuses the whole sample; the agent then sends it once
more without them, so a rollback costs only the new readings.

## Services on each machine's page

A machine's page (`/machines/<alias>`) has a "Services on this machine" panel (2026-12-09).
It lists what that machine hosts in the groups of the Services page (applications and
releases, databases and queues, CI, proxy, Docker): the name, the kind, up to four facts
(for example `7/7 up · 1.1 GiB · 0.27 cores`, or `running · healthy · 54.8 MiB`), the same
status chip as the Services page, and one line for each reading that needs attention. It
reads the public `/api/v1/services.json` the Services page already reads. It adds no
endpoint, no telemetry and no cost on the nodes, and it shows nothing the public catalog
does not already list for that machine. A machine with no published service says so.

## Deploy

Commit first. The images are built from the commit, not from the working tree. Stop the
deployer's timer around a manual run, so the two never replace the receiver at once:

~~~bash
cd ~/Projects/homelab-infrastructure/ansible
sudo systemctl stop homelab-deploy@pulse.timer
~/homelab/.venv/bin/ansible-playbook playbooks/pulse.yml
sudo systemctl start homelab-deploy@pulse.timer
# Expect: no failures; a second run reports no changes
~~~

The first play (`pulse_monitoring`, on the data nodes) creates the agents' account
`pulse-monitor` without a restart: a `pg_monitor` login on PostgreSQL's primary and, on
each Redis, a user that may run `INFO` only. It asserts the login, `INFO`, and that `GET`
and `CONFIG GET` are refused.

Play 1 runs on every node (group `homelab`):
- finds the LAN interface and the CPU temperature sensor (hwmon `coretemp`, else
  `thinkpad`) at deploy time;
- installs the agent and its timers;
- reads the node's hardware profile (`inventory --smbios-memory`). The profile has no
  serial numbers, UUIDs or host names.

Play 2 runs on node4 (group `controller`), role `pulse_server`:
- builds each image that is missing on node4, from `git archive` of `HEAD`, tagged by
  the git tree hash. The same commit gives the same tag, so nothing is rebuilt without a
  change. Old images stay on disk for a rollback;
- writes the token digests, the public catalog and the hardware profiles;
- starts the stack and waits until both containers are healthy.

The agent's code is copied from the checkout as it is, so commit it too before a deploy.

## What the role checks

Every run asserts:
- each node has an entry in `pulse_nodes` and a token in the vault;
- no uncommitted change to the receiver, the contracts or the dashboard; it refuses to
  deploy otherwise;
- both containers are published on `10.44.0.4` only. Docker's publishing bypasses ufw,
  so the bind address is what keeps them private;
- `/health/ready` on 5080 answers 200, and ingest without a token answers 401;
- on 8088, `/` answers 200 with the app and a Content-Security-Policy, while
  `/internal/v1/telemetry` and `/health/ready` answer 404;
- all four nodes read `available` in `/api/v1/overview.json`, within 150 s;
- every listed application reads `available` with at least one container, and every release
  the deployer has recorded reads `available`, within three minutes (`playbooks/pulse.yml`
  only). It names the releases without a record: run `deploy-after-merge.yml` for them.

## Manual checks

From any node, or a device over WireGuard:

~~~bash
curl -s -o /dev/null -w '%{http_code}\n' http://10.44.0.4:5080/health/ready      # 200
curl -s http://10.44.0.4:8088/api/v1/overview.json |
  python3 -c 'import json,sys; [print(n["alias"], n["status"]) for n in json.load(sys.stdin)["nodes"]]'
# Expect: controller, data-1, data-2, gateway, each "available"
curl -s -o /dev/null -w '%{http_code}\n' http://10.44.0.4:8088/health/ready      # 404
~~~

The public listener, straight on node1's LAN address:

~~~bash
curl -sI --resolve pulse.homelab.<domain>:443:192.168.0.101 https://pulse.homelab.<domain>/
# Expect: 200, Content-Security-Policy, Strict-Transport-Security, nosniff,
# exactly one X-Frame-Options: DENY. /internal/v1/telemetry and /health/ready: 404
~~~

Checked on 2026-12-07 with these results.

Through the router's forward. The name resolves to the home address; from inside the home
the router loops it back through the same forward rules, from outside it is the visitor's
own path:

~~~bash
curl -s -o /dev/null -w '%{http_code}\n' https://pulse.homelab.<domain>/   # 200
curl -s -o /dev/null -w '%{http_code}\n' http://pulse.homelab.<domain>/    # 308 to https
~~~

Checked on 2026-12-07 from inside the home with these results. Not yet from a network
outside it (for example a phone on mobile data, without WireGuard).

**The attacker's path**, from a LAN host, as root. Done from node3 on 2026-12-07: 5080,
8088 and 4566 got no answer (the overlay guard). node3's agent queues its samples while
the route is in place.

~~~bash
ip route add 10.44.0.4/32 via 192.168.0.35
for p in 5080 8088 4566; do timeout 3 bash -c "</dev/tcp/10.44.0.4/$p" && echo "OPEN $p"; done
ip route del 10.44.0.4/32 via 192.168.0.35
# Expect: no OPEN line
~~~

## Rollback

The previous images stay on node4. Check out the older commit and run the playbook
again. Its trees name the older tags, which are still on disk, so nothing is rebuilt:

~~~bash
cd ~/Projects/homelab-infrastructure
git checkout <older commit>
cd ansible && ~/homelab/.venv/bin/ansible-playbook playbooks/pulse.yml
~~~

The older commit also brings back its agents and its catalog. If the newer commit added
a database migration, the older receiver may not work with the database. The data is only
telemetry, so then remove it (see Data, below). Once the fix is committed,
`git checkout main` and run the playbook again.

To stop Pulse: `cd /opt/homelab/pulse && sudo docker compose down`. Every agent then fails
each tick and keeps its samples. Expect failed-unit alerts from the `alerts` role.

## Add a node or change what is public

Edit [`inventory/group_vars/all/pulse.yml`](../../inventory/group_vars/all/pulse.yml),
commit, and run the playbook. Nothing in it is secret. Only what is listed there reaches
the dashboard. The receiver restarts when the catalog or a hardware profile changes.

- A new node: an entry under `pulse_nodes`, keyed by its inventory host, with `alias` and
  `disks`; a token in the vault (next section).
- Aliases: a lowercase letter first, then lowercase letters, digits, `-` or `_`, at most
  32 characters. Each alias is unique. A node alias must differ from every inventory host
  name: the receiver compares them without case and refuses to start.
- Containers: at most eight per node, public alias to exact container name.
- Applications: at most eight per node, public alias to `{project, containers}`: the Compose
  project name and how many containers it runs when healthy.
- Releases: public alias to `{app, detail}`: an app of the deployer on that node, `detail`
  `releases` or `all`. Use the application's alias to show the release beside it.
- Disks: whole disks only (`sda`, not `sda1`). They are also the disks SMART reads.

## Rotate an agent token

Each node has its own ingest token: 64 hex characters in ansible-vault,
`vault_pulse_agent_tokens` in `inventory/group_vars/homelab/pulse.yml`, keyed by inventory
host. The node holds only its own (`/etc/pulse-agent/ingest-token`, root 0600), and the
receiver holds only the SHA-256 digests (`/opt/homelab/pulse/receiver.env`, root 0600).
A leaked token lets someone on the overlay post readings as that node, nothing more.

1. Make a new value with `openssl rand -hex 32` and put it in place of the node's
   entry: `ansible-vault edit ../inventory/group_vars/homelab/pulse.yml`, in a tmux
   window of its own, never in a chat.
2. Run `playbooks/pulse.yml`. The node gets the new token, the receiver the new digest.
   The last check waits until every node reports again, which proves the pair.

Not exercised yet. A new node gets its token the same way.

## Data

SQLite at `/opt/homelab/pulse/data/pulse.db` on node4. The directory belongs to uid 1654
and group `pulse-agent`, mode 0750, so the agent can measure the file. Raw samples are
kept 7 days (`pulse_server_retention_days`; the receiver allows 7 to 30).

**Not backed up, on purpose.** It is telemetry that rebuilds itself. Every setting is in
Git and in ansible-vault. Restore means redeploy, and history starts again:

~~~bash
cd /opt/homelab/pulse && sudo docker compose down && sudo rm -f data/pulse.db*
cd ~/Projects/homelab-infrastructure/ansible && ~/homelab/.venv/bin/ansible-playbook playbooks/pulse.yml
~~~

The agents keep up to 512 samples, or 24 hours, while the receiver is away. At one sample
every 15 s that covers about two hours. They deliver the backlog when it returns.

## Troubleshooting

| Symptom | First step |
|---|---|
| A node reads "unavailable" | On that node: `journalctl -u pulse-agent -n 50`. The agent starts only while `wg1` and the overlay guard are active. A 401 means its token and the receiver's digest differ: run the playbook |
| A Docker workload, an application or SMART reads "unavailable" | `journalctl -u pulse-docker` or `journalctl -u pulse-smart` on that node |
| A release reads "unavailable", or "has not looked for releases lately" | `journalctl -u homelab-deploy@<app>` and `ls /var/lib/homelab-deploy/<app>` on node4 |
| The receiver does not start | `sudo docker logs pulse-receiver` on node4. It validates the catalog and the hardware profiles at startup, and stops on a bad entry. Fix `pulse.yml` and run the playbook |
| A temperature is missing after a reboot | hwmon numbers follow probe order. Run the playbook, which finds the sensor again. The same after a kernel or hardware change |
| "Commit these first" | The role refuses uncommitted changes to the receiver or the dashboard |
| The public name answers 502 | The dashboard on node4 is down, or node4 is off `wg1` |

Not yet proven: that the stack and the agents come back after a reboot of node4 (stage 2).
