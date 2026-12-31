# Runbook: HomeLab Pulse

**State:** deployed on 2026-12-07 (roles `pulse_agent` and `pulse_server`,
`playbooks/pulse.yml`, also the last entry of `site.yml`). All four nodes report, and all
28 services read "available" (2026-12-07): with PostgreSQL and Redis on both data nodes,
read as `pulse-monitor` (role `pulse_monitoring`), and the company site's five containers.
Since 2026-12-31 a fifth machine reports, `node1-ci` (the old gateway hardware, now CI only), and
`gateway` is node5, the Dell, since 2026-12-29.
Since 2026-12-07 node4 deploys the receiver and the dashboard by itself after a signed
merge into `main` whose CI passed ([deploy after merge](deploy-after-merge.md)); the agents
stay this manual run. The dashboard answers over WireGuard at
`https://my.homelab.<domain>` (since 2026-12-22, the owner's own name: the owner's view) and at
`http://10.44.0.4:8088`. The public name `pulse.homelab.<domain>` is served by Caddy on
node1, and since 2026-12-07 the router forwards TCP 443 and 80 to node1, so it is
**public**. Checked through that forward from inside the home; **not yet from a network
outside it** (roadmap M6).

Pulse sends no alerts. Alerts to the phone stay with the `alerts` role
([alerts](alerts.md)). The code and how it works: [`apps/homelab-pulse/`](../../apps/homelab-pulse/README.md).

## What runs where

| Part | Where | Runs as | Listens on |
|---|---|---|---|
| `pulse-agent.timer`: host metrics, and the TLS, Gitea, SQLite, PostgreSQL and Redis checks where listed; on node4 also the deployer's release records, read-only, and the producer's pipeline snapshots | every node, every 15 s | `pulse-agent`, unprivileged; starts only while `wg1` and the overlay guard are active | nothing; it posts to node4 |
| `pulse-smart.timer`: SMART of the system disk | every node, every 60 s | root, no network, only the listed disk | nothing |
| `pulse-docker.timer`: the listed containers and Compose projects | every node, every 60 s | `pulse-docker`, with the `docker` group while it runs; no network | nothing |
| `pulse-pipelines.timer`: the GitHub Actions runs of the apps the deployer gates on ([Pipelines](#pipelines)) | node4 only, every 15 s | `pulse-pipelines`, which holds the deployer's read-only token as a credential; **one of the two Pulse units with Internet egress**, to GitHub, with every private address cut off | nothing |
| `pulse-sites.timer`: asks every portal and site for one page, through the edge and straight from the application ([Sites](#sites)) | node4 only, every 15 s | `pulse-sites`, no secret; its IP filter reaches only the edge, the applications and Docker's ranges | nothing |
| `pulse-visits.service`: counts the visits to the sites from Caddy's shortened lines ([visits](#sites-visits-and-the-map)) | node1 only, always running, started before Docker | `pulse-visits`, no secret, no network at all | a Unix socket, `/run/pulse-visits/in/caddy.sock`, for Caddy only |
| `pulse-countries.timer`: rebuilds the counter's table of countries from the five registries' public lists | node1 only, once a month | `pulse-visits`; **the other Pulse unit with Internet egress**, to the registries, with every private address cut off | nothing |
| `pulse-fail2ban.timer`: reads fail2ban's own recent bans, by jail and country ([Security map](#security-map)) | every node, every 60 s | `pulse-fail2ban`, with the `adm` group while it runs; no network | nothing |
| receiver, container `pulse-receiver` (.NET, SQLite) | node4, Compose project `pulse` in `/opt/homelab/pulse` | uid 1654 | `10.44.0.4:5080`: agents' ingest `/internal/v1/telemetry`, the API, `/health/*` |
| dashboard, container `pulse-web` (Angular, served by nginx) | node4, same project | uid 101 | `10.44.0.4:8088`: `/`, `/api/`, `/hubs/` (SignalR); `/internal/*` and `/health/*` answer 404 |
| public name `pulse.homelab.<domain>` | Caddy on node1, public listener (`edge_public_sites`) | — | proxies to `http://10.44.0.4:8088`, with HSTS |
| the owner's name `my.homelab.<domain>` (`pulse_owner_prefix`) | Caddy on node1, private listener (`edge_homelab_private_sites`) | — | the same proxy, over WireGuard only; the receiver gives this name the owner's view (`Dashboard:OwnerNames`) |

Both containers have a read-only root, `cap_drop: ALL`, `no-new-privileges`, memory
limits (receiver 1 GB since 2026-12-31, nginx 64 MB), pids limits and health checks. Both ports are
published on node4's overlay address only. Port 5080 is never behind a public name.

What each node reports, and what the public sees of it, is in
[`inventory/group_vars/all/pulse.yml`](../../inventory/group_vars/all/pulse.yml). Public
node aliases: `gateway` (node5, the Dell, inventory name `node1-gateway`), `data-1` (node2),
`data-2` (node3), `controller` (node4), `ci` (`node1-ci`). Host names never appear on the dashboard. Every node: CPU, memory, swap, root
disk, LAN network, CPU temperature, uptime and load, a hardware profile, and SMART of the
system disk. Services: the listed Docker workloads, the TLS certificate of node1's
private listener, Gitea's health, Pulse's own SQLite file, PostgreSQL and Redis on both
data nodes, and node4's applications and releases (below). `ci` lists no services: its jobs run on a
rootless daemon, which the Docker probe does not see (`homelab-check` watches it).

**A new node:** add it to `pulse_nodes` and its token to `vault_pulse_agent_tokens`, then run
`pulse.yml --limit <node>,node4-laptop` from the branch **before** merging it: the deployer reads
every listed node's saved hardware profile and fails on a node that has none yet.

**Not covered yet:**
- RabbitMQ: it needs a monitoring account, which its role does not create;
- Gitea Actions and `gitea.db`: Gitea's data is under the owner's home, mode 0750;
- nginx `stub_status` and the access log on the app host;
- LocalStack: it runs on a rootless daemon, and the Docker probe sees only the root daemon.

**Gitea Actions probe after the planned Gitea 28.x upgrade (code written, not yet applied).**
`gitea_actions_probe.py` counts waiting = 5, running = 6 and 8, blocked = 7 and 9, skips
reusable-workflow caller rows and disabled runners where those columns exist, and checks the
schema first. If a required table or column is missing, a status falls outside 0-9, or the database
cannot be read, the snapshot stays `unavailable` (no new status value) and the producer exits
non-zero with one line on stderr: the unit shows as failed and `homelab-check` alerts. Read the
cause with `journalctl -u pulse-actions`. UNVERIFIED (gate: first run on the upgraded node3): the
live 28.4.0 schema and the meaning of status 9 beyond the source reading.

**The receiver's memory.** On 2026-12-31 it was killed for memory again and again under 384 MB: what SQLite
spills to the `/tmp` tmpfs while it builds the history counts against the limit, and the database had reached
830 MB. `journalctl -k | grep oom-kill` shows it; the dashboard answers 502 in between.

**Cost** (against [PROJECT-CONTEXT §2](../PROJECT-CONTEXT.md#2-the-hardware--this-is-the-whole-constraint)):
on node4 the receiver uses about 93 MB and nginx about 3 MB when idle. The agents are
oneshot timers, so nothing stays resident on the nodes. A sample is 2.2 to 3.3 KB and
arrives every 15 s from each node, so the database grows by about 14 MB per node a day
(2026-12-09, after two days: 114 MB of samples in a 180 MB file) and keeps raw samples for
7 days: about 400 MB of samples at that age. The applications add 1.6 KB to each of node4's
samples (3.3 KB before, 4.8 KB after, measured the same day), about 60 MB over the 7 days.
Once a minute the Docker producer reads `docker stats` for their 15 containers: about 9 s of
wall clock and 1.2 s of CPU on node4 per run, 22 MB of memory at the peak.

The pipelines ([below](#pipelines)) add, on node4: a producer run every 15 s of about 1.1 to
1.8 s of wall clock (mostly the network), 0.15 to 0.2 s of CPU and 29 MB at the peak for two
pipelines (measured 2026-12-09), and 1.8 KB to each of node4's samples. At 5,760 samples a
day that is about 10 MB a day and about 70 MB more over the 7 days. GitHub's rate limit is
not touched by the looks that change nothing: 20 of them left `x-ratelimit-used` where it was.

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

**Order of a change to the telemetry format** (used for applications and releases, and for
the pipelines, 2026-12-09): the deployer first if it records something new
(`playbooks/deploy-after-merge.yml`), then the receiver and dashboard (the deployer ships them
from `main`), then the agents with `playbooks/pulse.yml`. A receiver that does not know the new
sections (older, or rolled back) refuses the whole sample; the agent then sends it again
without the newest sections, and without the older ones only if that is refused too. So a
rollback costs only the new readings (since 2026-12-21; before that it cost all five sections).

## Services on each machine's page

A machine's page (`/machines/<alias>`) has a "Services on this machine" panel (2026-12-09).
It lists what that machine hosts in the groups of the Services page (applications and
releases, databases and queues, CI, proxy, Docker): the name, the kind, up to four facts
(for example `7/7 up · 1.1 GiB · 0.27 cores`, or `running · healthy · 54.8 MiB`), the same
status chip as the Services page, and one line for each reading that needs attention. It
reads the public `/api/v1/services.json` the Services page already reads. It adds no
endpoint, no telemetry and no cost on the nodes, and it shows nothing the public catalog
does not already list for that machine. A machine with no published service says so.

## Pipelines

**State:** live since 2026-12-09 (merged as `7eb6e34`), after being rehearsed end to end on a
copy of the stack against the real GitHub (the real producer, agent, receiver and nginx, with a
browser on the page). The rollout and what was checked on the live unit are in the
[roadmap](../roadmap.md).

The Pipelines screen (`/pipelines`) has a card for each pipeline: what it is doing now (idle,
queued, running, deploying, or waiting for CI), the last seven days (runs, success rate,
median and slowest successful run), the recent runs with a bar for each duration, and the
deploy (what is live and since when, deploys in the week, the median deploy time). While a run
goes the card has a live block: how long it has run, how far it has got in jobs, each job and
the step it is on, and what that pipeline usually takes. At most two runs are shown going,
those that run before those that wait, then the oldest: two stuck in a queue do not hide a newer
one. A run with more than 12 jobs is shown without them. When GitHub cannot be read the chip
says so, not "Idle".

**What a pipeline is.** An app of the deployer (role `deploy_after_merge`) that has
`pipeline: true` in its `releases` entry in
[`pulse.yml`](../../inventory/group_vars/all/pulse.yml): today `pulse` and `company-site`. The
repository, the live branch and the workflows come from the deployer's own settings
(`/etc/homelab-deploy/<app>.conf`), so what is shown is what a release is gated on and the two
cannot drift. **A run is a push:** the runs of every required workflow for one commit. Its
result is the worst of theirs, its duration the longest of theirs (they start together, and a
re-run hours later must not stretch it), and it is going while any of them is. The deploy comes
from the same sample's reading of the deployer, in the receiver, by the release's name (`r-<alias>`).

**How it gets to the page, and how fast:**

1. `pulse-pipelines.timer` runs the producer every 15 s. It asks GitHub for the last week's push
   runs of the branch with a conditional request (a `304` costs nothing against the rate
   limit), and for the jobs of each push that is going. It writes
   `/run/pulse-pipelines/p-<alias>.json`: words, numbers, times and 7-character commits.
2. The agent (every 15 s) reads it with the strictest checks of any collector: every field, the
   shape, the sizes (16 KiB), the freshness (older than 90 s reads `stale`). One thing out of
   place makes the whole reading `unavailable`, and nothing from GitHub passes untouched. It
   goes to node4 as `values.pipelines` of the sample.
3. The receiver projects it every 2 s, answers `GET /api/v1/pipelines.json` (anonymous,
   `no-store`, 503 while it has nothing) and, when something changes, pushes
   `PipelinesUpdated` to the browsers on the same SignalR connection as the header's Live chip.

A change on GitHub is therefore on the page within about 30 s (15 s of producer, 15 s of agent,
up to 2 s of receiver). That is live for a run that takes minutes, not instant. The clock of a
running push is the age the receiver reports plus the time the browser has held it, so it moves
every second and does not depend on the browser's own date. Without the hub the page asks again
every 15 s, and a reading nobody has confirmed for 90 s is shown as old.

**What is public.** A pipeline's `detail` is that of its release. With `all` (Pulse, a public
repository): everything above, with the failures, the workflow names, the shortened commits,
and the job and step names. With `releases` (the company site, a private repository): only the
successful runs and their durations, that something is running and how many of how many jobs
have finished, and what went live; never a failed or cancelled run, a workflow, a commit of a
run, a job or step name, a candidate commit or a failed deploy. The receiver's projection sets
those values to null, so they are in neither the answer nor the hub's push. A public name for a
pipeline may not be an agent id or a collector source (the receiver refuses to start).

**The producer is the one Pulse unit that reaches the Internet**, so it is built to be the
least trusted:
- an account of its own (`pulse-pipelines`) with nothing else, and the token only as a systemd
  credential: a copy that only this unit sees. `/etc/homelab-deploy/github-token` stays root 0600;
- GitHub's API only, in the code: the host is fixed, redirects are not followed (a redirect would
  carry the header), an answer over 4 MiB is refused, a request is cut at 5 s and the whole look stops asking at 12 s (systemd's hard cap is 20 s);
- the network sandbox lets no private address through: IPv4 sockets only, and `IPAddressDeny` for
  loopback, the LAN, the overlay, link-local, shared (CGNAT) and multicast ranges, with only
  the resolver's stub (127.0.0.53) allowed (the deny list cannot name every global IPv6 prefix,
  so IPv6 is not offered at all). A flaw in what it reads from GitHub cannot be turned
  on this node, its overlay or its LAN;
- an empty capability set, no new privileges, a system-call filter, a read-only file system but
  its own `/run/pulse-pipelines`, no view of other processes, no access to the agent's
  configuration and state or to the company's checkout (`/srv`, `/opt/homelab`) and the deployer's
  records, `MemoryMax=128M`.

Checked on 2026-12-09 on node4, first in a throwaway unit with the same settings and then, after
the rollout, with the live unit's own file and account (`pulse-pipelines`, group `pulse-agent`): from inside
it `10.44.0.4:5080` (the receiver), `10.44.0.1:443`, the LAN router `192.168.0.1:80` and
`127.0.0.1` get no answer, and an IPv6 socket cannot be created; without the filter (the
control) the first three connect and loopback answers "refused"; `api.github.com` connects, the
token file, the agent's configuration, `/srv/deploy/company`, `/opt/homelab` and
`/var/lib/homelab-deploy` give `EACCES`, and `systemd-analyze security` scores it 1.6 (OK). **Left open:** every public address is reachable at
the IP level, because GitHub's ranges move; only the code restricts it to GitHub.

**Rollout, in this order** (a receiver or agent that does not know a piece refuses it or sends the
sample without it, so a wrong order costs only the new readings):

1. the deployer, `playbooks/deploy-after-merge.yml`: it starts to record `attempt-at` and `runs`
   (the deploy time). Until the first deploy after that the page shows no deploy times and no
   count of deploys, not a count of none; after it the count is of the deployer's record, so
   the first week may undercount;
2. the receiver and the dashboard: node4's deployer ships them from `main` after the signed merge
   once CI is green (the timer looks every 5 minutes, the build takes a few more);
3. the agents and the producer, `playbooks/pulse.yml` with the deployer's timer stopped around it
   ([Deploy](#deploy)). On node4 it installs the producer, looks once, requires every pipeline to
   read `available` (the reason of a failed one is in `journalctl -u pulse-pipelines`), and
   waits until `/api/v1/pipelines.json` reports every pipeline whose app the deployer has
   recorded. On a controller built from scratch the deployer comes after this playbook: the
   play says the pipelines are not read yet, and a second run after
   `deploy-after-merge.yml` installs the producer.

**Add or remove a pipeline:** set or drop `pipeline: true` on the app's `releases` entry, commit,
and run the steps above. At most 8 per node and 16 in the receiver. The app must be one of the
deployer's.

## Sites

**State:** live since 2026-12-21 (merged as `9bc562e`). node4 deployed the receiver and the dashboard by
itself; the agents were rolled out by hand, node1's at 16:27 UTC. node1 had been without its network since 07:45,
so the first outage on the page is a real one: every site was "down, edge" from the first check at 15:48 UTC and
up again at 16:05:15, 11 s after Caddy started. Vault stayed down: node1's restart had sealed it, and only the
owner can unseal it. Checked live:
- as a stranger, the list, the routes and the live connection give the four public sites and nothing
  that is the owner's; Vault and Gitea answer the same 404 as a name that does not exist;
- the same through the public name, the router's port forward and node1's Caddy (asked from node4), also with a
  forged `X-Forwarded-For` or `Origin`;
- over WireGuard all 11 are there, asked from node2, from node3 and from an address of the owner's devices;
- in a browser, as both, at 360, 720, 1000 and 1440 px: no error and nothing wider than the screen;
- every site but Vault has its speed through the edge, all 11 their certificate, and ten answer straight from the
  application (Vault is not asked directly); all 11 have their memory and version;
- after a restart of the receiver the list is back in 3.2 s, with the checks, the days and the same outage;
- from inside the producer's live unit, the Internet, the router, loopback and node2 give no answer; the agent's
  settings and state, the other producers' output, the Docker socket, `/srv`, `/opt/homelab` and the
  deployer's token are refused.

This was step 1 of the page: the checks and the containers. Step 2, the visits and the map, is
[below](#sites-visits-and-the-map).

**Content Studio, the twelfth site** (2026-12-22): `studio`. It started `private`, so a stranger's list had the same four sites
and its page answered 404, as for Vault and Gitea. **Since 2026-12-23 it is `listed`** (the owner's „да, направи го публичен“):
a stranger's list has five sites, and of this one learns that it exists and whether it works, how fast, its uptime, its outages
(without their cause) and its certificate's expiry; not the address, the machine, the containers, the memory, the version or
visits, and no link to it. It stays `access: private`, because the studio answers over WireGuard only, and the page says so: a
stranger finds it under "Private, only over WireGuard" with a lock, and its own page says "Only over WireGuard". (The first
change of that day made it `access: public`; the page then listed it under "Open to everyone", which was not true, and the
agent's next run would have asked the public listener, which does not serve its name. `listed` is the separate switch for
this: who may open a site and who is told of it are two questions.) It is asked through the edge only (`/health/ready`, expecting 200) and has no
`direct` check: the app admits node1's Caddy and no other peer, so Pulse cannot ask it past the edge. Its visits are `none` (it is
not on the map). The page lists both containers, the app against its 2048 MiB ceiling and the database against 512. Applied with
`playbooks/pulse.yml --limit node4-laptop` (the deployer's timer stopped around it): the run's own waits for the applications,
releases, pipelines and sites passed, and the owner's view showed 12 sites with `studio` up. Its application (`studio`, two
containers), release and pipeline card are public like the company site's, with successful releases only: the three lines
that remove them are in `pulse.yml` ([posture](../security/posture.md#content-studio)).

Checked live after the deploy of `b78d81c` (13:12 UTC, deployed by the deployer; the role's own checks passed, 30 ok, none failed):
- as a stranger, over the overlay with a forged `X-Forwarded-For` and through the public name, the list has the four public
  sites and `studio` with `access: private`, `detail: status` and no address, node, cause, memory, version or traffic;
  `/api/v1/sites/studio.json` and its history answer 200 with no containers, no visits and no request counts; `gitea`, `vault`,
  `seq` and `company-admin` still answer 404;
- the owner's view (the overlay and `my.homelab.<domain>`) has all 12, `studio` with its address;
- in a headless browser, as a stranger: the lead line says "and the status of the private ones it shows", the studio's card is
  under "Private, only over WireGuard" with a lock beside it in the row of sites, and its own page says "Only over WireGuard"
  and has no "Open the site" button;
- the studio's check still goes to node1's private listener (`curl --resolve` to node1's LAN address gets no answer for
  `studio.homelab.<domain>`, to its overlay address 200).

The Sites screen (`/sites`) has a section for every portal and site, and `/sites/<alias>` a screen
for one: whether it works and since when, how fast it answered (now, and over an hour, a day, a week
and 30 days), the days with and without outages, the outages and where each one broke, the
certificate's expiry, and the memory, processor, start and version of its containers. The list
is `pulse_sites` in [`pulse.yml`](../../inventory/group_vars/all/pulse.yml).

**Who sees what:**

| | A stranger | The owner |
|---|---|---|
| Pulse, The Cunning Bears (`access: public`) | everything but the versions of other people's programs | everything |
| The company's site and portal (`access: public`, `detail: status`) | state, speed, uptime, outages without the cause, certificate | everything |
| Administration, archive, Gitea, both Seq, Vault, RabbitMQ (`access: private`) | nothing: the same 404 as for a name that does not exist | everything |

This is what the Sites pages tell. The Services and Machines pages show everyone the containers and
applications listed for them, Vault, RabbitMQ, Gitea and the company's among them: the owner decided on
2026-12-21 to keep it so ([posture](../security/posture.md#exposure-map)).

**The full view is at `https://my.homelab.<domain>/sites`, with WireGuard on** (since 2026-12-22; also at
`http://10.44.0.4:8088/sites`). The public name shows the stranger's view even then: it resolves to the
home's address, which the tunnel does not carry, so the request arrives from the Internet. The owner's
name is the same dashboard behind the edge's private listener: an A record on node1's overlay address
under the wildcard certificate, served only to the overlay and the owner's devices, and none at all on the
public listener (the edge role checks both, 443 and 80). The receiver counts it among the owner's names.

The owner is a request from the WireGuard overlays (`10.44.0.0/24`, `10.44.1.0/24`). **The home's LAN
is a stranger here**, unlike on the visitor counter. The request must also carry one of our own names or an
IP address in `Host`, and come from the same page when the browser says which one. Without that, a
stranger's page open in the owner's browser could read the private answer. The dashboard's code is
public, so it holds no private site's name; it draws whatever the receiver tells it.

**How a check works.** On node4 `pulse-sites.timer` runs a producer every 15 s. It asks for one page of
each site twice: through node1's Caddy by the site's name, with the certificate validated, and straight
from the application. The first gives the state and the speed. The second says where a failure is:

| On the page | Means |
|---|---|
| edge | node1's Caddy did not take the connection |
| certificate | the certificate is expired, untrusted or for another name |
| path | the application answers when asked directly, and not through Caddy |
| app | the application does not answer either way (Vault has no direct question: its failure behind Caddy reads "app") |

The state says what the last check found, and the list of outages what broke first. The two can differ: Vault's
outage began at the edge and went on because Vault was sealed.

Two failed checks in a row are an outage, so one appears on the page within about 45 s (measured in the rehearsal,
with a page stopped on purpose: 37 and 40 s) and its end within about 30 s (21 and 24 s). Only the first check of all, or the first after a silence, shows a site as
down at once when it fails: there is no good one before it. A silence of more than two minutes, when node4 or the producer is
off, is "no data": not an outage, and not working time. Uptime counts from the first check.
**The checks start inside the home.** They pass through Caddy but not through the Internet and the
router's port forward, so an outage of the home's line does not show here.

**Cost** (2026-12-21, measured live with every site answering but Vault; the disk and the answers in the rehearsal,
with 35 days of made-up checks in a throwaway database):

| | |
|---|---|
| requests | 11 sites × 5,760 checks a day through the edge, and 10 × 5,760 straight to the apps |
| producer | 1.7 s long, 0.4 to 0.6 s of CPU and 16 MB at the peak, every 15 s |
| receiver | 2.6 to 3.2% of one core (before: 1.8 to 2.6%) and 71 MB of memory of its own (before: 37 MB). One minute in five takes 23%: that is the history of the other screens, which was there before |
| Caddy on node1 | 0.3% of one core in all |
| disk | about 70 MB once 35 days of checks are kept, then steady. The checks do not go into the raw samples |
| answers | the list 25 ms; the 30-day history 0.4 s, made at most once in 15 minutes for each site |

Caddy on node1 logged each request for Pulse and The Cunning Bears, the checks included: 8 lines and 13 kB a
minute, so 18 MB a day (measured) against its limit of 30 MB. Since step 2 the checks go only to the count: of
the 174 lines these logs got in the 10 minutes before (measured 2026-12-22), 83 were checks. Since the same day
those logs are gone ([What is kept, and where](#sites-visits-and-the-map)).

**The producer** (`pulse-sites.service`) holds no secret. It runs as an account of its own, with no
capabilities, a read-only system and an IP filter that lets out only the resolver, the edge's two
addresses, the applications' overlay addresses and Docker's own ranges
([posture](../security/posture.md#homelab-pulse-agents)). The containers' readings need no new
rights: the Docker producer writes which containers stand behind the sites once a minute, and the unprivileged agent
reads their memory and processor from the cgroup files, which are world-readable.

**Add or change a site:** edit `pulse_sites`, commit, let the deployer ship the receiver, then run
`playbooks/pulse.yml` as in [Deploy](#deploy). `access` says who can open it: leave it `private` unless the
site itself is open to the Internet. To show a stranger that a private site exists and whether it works, add `listed: true`
with `detail: status` (the receiver refuses to start with any other detail, and the role's stranger check looks for it): Content
Studio, 2026-12-23. `listed` does not change the check, which still goes to the private listener. The first container in the list is the main one: its version and
start are the site's. The page's own code does not change.

**Check** (the role checks the second on every run):
~~~bash
curl -s http://10.44.0.4:8088/api/v1/sites.json | jq '.owner, [.sites[] | {alias, state, cause}]'
# Expect: true and 12 sites (11 before Content Studio, 2026-12-22)
curl -s -H 'X-Forwarded-For: 192.0.2.1' http://10.44.0.4:8088/api/v1/sites.json | jq '.owner, [.sites[].alias]'
# Expect: false and company-site, recipients-portal, pulse, cunning-bears, studio (the first four before 2026-12-23;
# studio is the listed private one: its access reads "private")
~~~

## Sites: visits and the map

**State:** live since 2026-12-22 (`ec43466` and `7ff1dee`). Checked live that day:
- Caddy connected to the counter as soon as it was recreated, and within a minute the first visits were on the
  page, two of people from outside the home among them;
- as a stranger, through the public name and with a forged address over WireGuard, over HTTP and the live
  connection: Pulse and The Cunning Bears with their requests and visits, the company's site with none
  (`null`), the recipients' portal not counted, a private site 404;
- as the owner over WireGuard: every counted site, the company's with its visits;
- the counter's two files hold no address, link, browser's name or host name;
- a restart of the counter: Caddy was back in 5.5 s with the checks alone, and the count said it was unavailable
  meanwhile;
- the pages on a wide and a phone screen: nothing wider than the screen, and no error but the page's own visit
  report, which the test drops so as not to count itself.

Step 2 of the Sites page. On top of the checks of step 1, for each counted site:
- **the lanes**: every request of a visitor as a dot, coloured by how the site answered and bigger when it took
  longer; the lab's own checks are the small ticks. On the right, the requests of the last hour;
- **the card and the tiles**: the visits of the last 24 hours, and the requests of the last hour by result;
- **Requests**: what visitors asked for in the chosen window (an hour, a day, a week, 30 days), by result;
- **Where visitors come from**: a map and a list of the countries of the last 7 days, people only, by the
  country each address is registered to; an arc for every new visit while the page is open;
- **When people come**: people's visits by weekday and hour over the last 4 weeks, in the browser's time;
- **Records**: the busiest minute and the farthest visitor, next to the checks' records.

**The globe** (on the Sites page, under the lanes; since 2026-12-22, the owner's request): every visitor's
request to the counted sites the reader may see, as an arc from the country its address is registered to, over a
globe, to the lab. An arc is a parabola over the shortest way, the higher the longer the way; the colour is how
the site answered. Each arc comes 25 s after its request, at the pace the requests came: the count reaches the
page within about 20 s. A request from the lab's own country rings there; one from no known country is listed
without an arc; the lab's own requests are left out. The arcs end at the middle of the lab's country, not at the
home: the page names no place finer than the country. Beside it, the latest requests on it; a page asks for its
parts together, so the requests alike in one second are one line, with how many they were. The browser draws it
on a canvas only while an arc is on its way and the globe is in sight, and drops the arcs it could not show; for a
reader who asked that nothing move, the latest arcs stand still. The same day the map of bans under it got its
card back: it had been drawn without one since it went live.

The far side (the same day, after the owner asked how a request from the other side of the globe would show):
what is behind the globe shows faintly through it, its land and the arcs, so an arc from there is seen from where
it sets off and is bright once it rises past the edge. A sideways drag, with the mouse or a finger, turns the
globe; an upward or downward one still scrolls the page, and 20 s after it is let go the globe turns back to
where it rests. The request itself is a bright head with a tail, 1.5 to 4 s on its way, the longer the way the
longer; a request from the lab's own country rings twice there. Seen in the local look with made-up requests from
Japan, Singapore and Australia, on a wide screen and a phone's, turned by a drag and back, and without motion.

Checked live on 2026-12-22, after the deploy of `c8d61ee` and the agents' rollout to all four machines: a request
of a program to Pulse came with its country, for the owner and a stranger alike; a stranger still got no traffic
of the company's two sites. Seen in a headless Chrome on node4: the owner's page through `my.`, a stranger's
through the public name (its own visit report dropped), and the build with made-up requests from many countries,
on a wide and a phone screen and without motion; made-up data only in that local look, never on the page.

The heat map of speed stays the lab's own checks. Step 3 (numbers from the sites themselves: orders,
documents, commits) is not built, and waits for the owner's decision.

**Who sees what:**

| | A stranger | The owner |
|---|---|---|
| Pulse, The Cunning Bears | everything above, their requests on the globe included | everything |
| The company's site | "Visits to this site are not published."; nothing on the globe | everything |
| The recipients' portal | "Visits to this site are not published." (counted since 2026-12-22, owner's „да, брой и портала“); nothing on the globe | everything |
| The private sites | nothing, as before | the requests and visits; no map and no week, as they come from the lab's own network |

**How a visit is counted.** Caddy on node1 sends one line for each request to a counted name (`visits:
counted` in `pulse_sites`, with its `other_names`: `www.` counts for the company's site, `cunningbears-api.`
for The Cunning Bears). The line is cut down where it is made (snippet `(visits)` in the Caddyfile): no link, no
header but the browser's name, the address cut to its /24 (IPv6 /48). It goes to a Unix socket,
`/run/pulse-visits/in/caddy.sock`, mounted into Caddy's container; nothing is written to disk on the way. The
lab's own checks (`User-Agent: HomeLab-Pulse-check/1`) go to the counter only, never to a site's own access
log, and it does not count them. On node1 `pulse-visits.service` reads the lines and keeps, of each:

| | |
|---|---|
| result | 1xx and 2xx answered, 3xx moved, 4xx not found (or refused), 5xx failed. A 101, a live connection that has just ended, is not counted |
| who | own: an address of the lab, the home or Docker (private ranges); a person: a browser's `User-Agent` without a program's word in it; a bot: everything else |
| visit | one visitor's requests to one site with no pause longer than 30 minutes. A visitor is a digest of the site, the /24 and the browser's name, salted with a secret made at midnight (UTC) and never written: after midnight or a restart, nobody can tell whose a digest was |
| country | of every visitor's request, a person's or a bot's, from the table of countries (IPv4); an IPv6 address or one not in the table is "not known". The lab's own requests have none. The countries of the day, for the map and the farthest visitor, are of people's visits only. Until the globe (2026-12-22) only the first request of a person's visit had one |

Every 5 s the counter writes its counts to `/run/pulse-visits/visits.json`, which node1's agent sends with its
sample every 15 s. Caddy keeps its connection open, and the checks pass through it every few seconds; while none
has been open for 30 s, the counter writes instead that the count is unavailable, and the page says "The count of
the visits has not come for a while" rather than show zeros nobody counted. After a restart of either side, Caddy
is connected again within about 10 s. The receiver believes only that agent (`Dashboard:SiteCounter`) and keeps the counts by minute
for 35 days, and by day with the countries for 400 days. The requests of the last few minutes (time, result,
duration, who, whether it began a visit, its country) stay in its memory for the lanes.

**What is kept, and where.** No address, link or browser's name is kept by the count:
- the counter keeps in memory the digests of today's visitors and the last minute's requests, and on disk
  (`/var/lib/pulse-visits/state.json`) only today's counts, so that a restart loses none; with the places on
  (since 2026-12-29, below) also the counts of each day by city and kind of network, never an address;
- while the counter is away (a restart, a deploy, a node built from scratch), Caddy writes the same shortened
  lines to its own log, which Docker keeps by size (3 × 10 MB), and connects again by itself, at most every
  10 s. Seen on 2026-12-22: when a deploy restarted the counter, 11 lines (10 of them checks) went there in 3.4 s,
  each with the /24 and without the link; when it was restarted while only the checks came, Caddy was back in
  5.5 s and nothing went there.
- no site on node1 keeps an access log of its own since 2026-12-22, by the owner's decision. Until then the names
  `pulse.` and `cunningbears.`/`cunningbears-api.` had one on Caddy's standard output, with each request's full
  address and link; its 2,854 lines (all since the container was made at 00:37 that day) were cleared from the
  container's log. The edge role adapts the Caddyfile and fails before Caddy restarts onto it if a site gets one
  again. Caddy's own messages, a failed request among them, keep no link and no header, and the address cut to
  its /24. Checked live: five requests to `pulse.` over the LAN left no line in Caddy's log and were counted; a
  request to the private listener under a name it does not serve left one line from Caddy's default logger, with
  the address cut to `10.44.0.0`, no link and no header. Pulse's own nginx on node4 keeps no log of the
  visitors either since the same day ([Visitors](#visitors)).

**The table of countries.** `pulse-countries.timer` rebuilds `/var/lib/pulse-visits/countries-v4.txt` once a
month from the public lists of the five registries (AFRINIC, APNIC, ARIN, LACNIC, RIPE NCC); the first table is
built at deploy. A failed or thin download leaves the table from before. It is where an address is registered,
not where its user is: a cloud's addresses count for the cloud's country.

**Visits by city and kind of network** (**live on node1 since 2026-12-29**, on the owner's „да“:
`pulse_visit_places: true` in `inventory/group_vars/all/pulse.yml` and a [deploy](#deploy); written and tried on
2026-12-28). The owner asked for more than a country after a look at where visitors come from. With
it on, the counter counts each visit (the lab's own are left out) also by the **city its address is listed in**
and the **kind of network** it belongs to, and keeps nothing that points at a person:
- *Where it comes from.* DB-IP's two free lists, IP to City Lite and IP to ASN Lite (CC BY 4.0, no account; the
  attribution "IP Geolocation by DB-IP, https://db-ip.com" is printed by the report and must go with any figure
  taken from them onto a page). `pulse-places.timer` runs on the 5th of each month (the lists come out in the
  first days of it; the update falls back to the month before) and downloads them, some 90 MB. `pulse_agent.places`
  builds `/var/lib/pulse-visits/places-v4.bin` from the IPv4 rows: 3.2 million city ranges and 120,000 network
  ranges, 45 MB, only the ranges that hold the first address of some /24, since the counter sees a /24 and nothing
  finer. The unit has the sandbox of the table of countries' (HTTPS to the Internet, IPv4 only, every private
  range denied, no secret). A failed or thin download leaves the table from before; a new table is read back and
  used (`ExecStartPost`, under the same system-call filter as the counter) before the unit counts as done.
- *The kinds of network.* `operator` (what is none of the others), `hosting` (a cloud or a data centre, **a guess
  from the operator's name**: a keyword list, so a data centre with another name shows as an operator and a VPN in
  one as hosting), `gateway` (Netskope and Zscaler: the traffic of many employees leaves from the gateway, and the
  city is the gateway's), `cato` (Cato Networks' two autonomous systems, 13150 and 138627) and `unknown` (the list
  of networks has no row for the address).
- *What is kept.* For each UTC day, site, place (country, region, city) and kind of network, two counts: the
  visits of browsers and the visits of programs. `/var/lib/pulse-visits/places/<date>.json`, written every minute
  and at a stop, `0600` for the counter's account, at most 300 places for a site and day (the rest are counted as
  one "other"), 400 days. No address, no link, no browser's name. The agent's sample, the receiver and the
  dashboard are as they were, so the public contract does not change and none of it leaves node1. A restart of
  the counter goes on from the day's file, as it does from the state.
- *Reading it.* On node1, `sudo pulse-visit-places report [--days 7] [--site ALIAS] [--top 12]`: for each site the
  networks, countries and cities, browsers and programs apart, and a line marked `!!` if a visit came from an
  address of Cato Networks that the [geoblock](geoblock.md) does not list, which means its list is missing a
  range. `sudo pulse-visit-places check` reads the table back and looks two addresses up. To rebuild it now:
  `sudo systemctl start pulse-places.service` (not as root by hand: the counter's account could not read what root
  wrote).
- *The role checks* that the table is built and reads back, and that the counter, under its own restrictions, holds
  it mapped (`/proc/<counter>/maps`): a table it could not read is said only in its journal, and counts nothing.
- *Limits.* A city is where the address is **listed**, not where its user sits: a mobile operator's addresses are
  listed at its gateways (a phone in a village shows as the nearest gateway's town), a company's proxy at the proxy.
  DB-IP's list of networks lags the routing table: one of Cato's /24s (135.84.0.0) had a city and no network on
  2026-12-28, and is `unknown`. IPv6 is not looked up (`unknown`). **Not for a public page**: on a small site a
  city with one visit points at a person; a public figure would be by country, as now, or by city above a minimum.
  The history lives on the edge's node; if the edge moves, so must `/var/lib/pulse-visits/places/`. It is not in
  the backup.
- *Cost*, tried on node1 on 2026-12-28 in a copy of the planned units (Python 3.10, `MemoryMax=256M`, a state
  directory of its own, removed afterwards; the live counter was not touched): the update once a month 93 s, 91 s
  of CPU, 105 MB of memory at most, 45 MB written; reading the table in (it checks the digest of all of it) 0.4 s;
  the counter 20.7 MB at its start with the table mapped, 21.6 MB after nine lookups, since the table is read where
  a lookup lands and not held; a lookup 14 µs once its pages are in memory and about 11 ms from the spinning disk
  when they are not, once for each new visit and not for each request.
- *Tried.* The update from DB-IP's real files inside the unit's restrictions, and the counter inside its own with the
  real table and nine made-up lines through its socket: a cloud, a program, an operator, an address of Cato's that the
  geoblock does not list, an address with no network and an IPv6 one came out as expected, the lab's own address was
  left out, and the day's file held no address and no browser's name. The tests (`test_places.py`,
  `test_visit_places.py`) pass on Python 3.14 and, on node1, 3.10.
- *Live, 2026-12-29.* The role's check mode, then its run on node1 (changed 8: the code, the units, the command,
  the first build, the names file and one restart of the counter) and on the other three (the code only). The first
  build took 91 s of CPU and left a table of 44.7 MB (3,198,882 city ranges, 119,823 network ranges); `check` read
  it back; the counter started with it (its journal names both tables) and holds it mapped; the timer's next run is
  on 2027-01-05. Within minutes the day's file held its first two visits (146 bytes, no address and no browser's
  name), and `report` showed them by network, country and city.
- *Off again.* `pulse_visit_places: false` and a [deploy](#deploy): the timer, its units and the command go, the
  counter stops counting by place at its restart, and the table and the days stay where they are, inert.

**Cost** (2026-12-22, measured live on node1 and node4 after midnight, with little traffic; the disk is an
estimate):

| | |
|---|---|
| counter on node1 | 0.07% of one core with the checks passing through it, 22 MB of memory, one thread |
| table of countries | once a month: 18 s, 5.7 s of CPU; a 3.5 MB file of 144,571 ranges |
| Caddy on node1 | 0.34% of one core in all (before: 0.3%) |
| node1's sample | the counts, about 2 kB; the agent takes at most 32 kB of them |
| receiver | 3.0 to 4.9% of one core in 15-second steps, 4.0% in the middle (before: 2.6 to 3.2%), and the same 71 MB of memory of its own. One minute in five still takes more: the history of the other screens, as before |
| disk | one row a minute for each site that was asked something (35 days), and one a day for each site and country (400 days): some 40 MB at most if all ten were asked every minute, far less as they are |

**Check** (the role checks the counter, Caddy's connection and the stranger's view on every run):
~~~bash
# On node1: the counter runs, and Caddy is connected to it (a connection is listed in Caddy's namespace)
systemctl is-active pulse-visits
sudo awk '$6 == "03" && $8 == "/run/pulse-visits/in/caddy.sock"' /proc/$(docker inspect -f '{{.State.Pid}}' caddy)/net/unix | wc -l
# Expect: active, 1
# From any node over WireGuard: when the count last came, and the last hour of each counted site
curl -s http://10.44.0.4:8088/api/v1/sites.json | jq '.countedAt, [.sites[] | {alias, hour: .traffic.lastHour}]'
# As a stranger: nothing of the visits to the company's site
curl -s -H 'X-Forwarded-For: 192.0.2.1' http://10.44.0.4:8088/api/v1/sites/company-site.json | jq '.visits'
# Expect: null
~~~

**Stop counting.** `edge_visits: false` for node1 (its host_vars) and `playbooks/edge.yml` take the log and the
socket out of Caddy: one restart, every name drops for a few seconds. The counter then says the count is
unavailable, and the page says so. To stop it too, also set `visits: none` on every site in `pulse_sites` and run
[Deploy](#deploy): the counter, its table's timer and its directories are removed, and the page says "not
counted". The receiver's migration `AddSiteTraffic` only adds tables, so an older receiver runs on the same
database.

## Security map

**State:** live end to end since 2026-12-22 — the producer and the agent on all four nodes
(`0e4d919` and `eb57d31`), and the receiver and dashboard from node4's own redeploy of that merge
(`797fc3f`, 09:42 UTC). Checked live that day:
- a safe, reversible test ban (`fail2ban-client set sshd banip 1.1.1.1`, unbanned at once), run once before
  the redeploy and once after, came through on node1 as `{"jail": "sshd", "country": "AU", "at": "..."}`, with
  no address anywhere in the snapshot or the journal;
- `pulse-fail2ban.timer` active and its first reading `available` on all four nodes;
- the agent's graceful fallback for an older receiver, while node4 still ran the previous image: every sample
  with a `security` section was rejected once and resent without it (`WARNING Receiver rejected a sample;
  sending it without security`), so nothing else in the sample was lost meanwhile; the warnings stopped the
  moment the redeploy finished, with no further rejection since;
- after the redeploy, the second test ban's jail, country and time reached `GET /api/v1/security.json`
  (`home: "BG"`), byte-identical for the owner and a stranger (a spoofed `X-Forwarded-For`); `ufw` and
  `fail2ban-client status sshd` showed no residue afterward (`Currently banned: 0`).

A public map on the Sites page (not nested in a site's own page, since it is not about any one site): fail2ban's
own recent bans, as a comet arc from the banned address's country to the lab, like a SOC wall display. The
owner asked for this after a voice call about showing an attack on the page, and after asking whether the AI
could counter-attack — declined outright, as unauthorised and illegal action against a third party, regardless
of the address being usually forged or itself a victim. What was built instead only shows what fail2ban and
`ufw` already decided on their own; nothing here acts back toward an address. The owner then chose it **public**:
the same content for the owner and a stranger, on the same footing as the machines' CPU and memory.

Only the sshd jail feeds the map. Two things are deliberately left out, both on the owner's go-ahead of
2026-12-21/22:
- **geoblock's Israel/Cato-Networks drop.** That is a standing policy decision, not a response to anything the
  address did; showing it as "attacked" would be false and needlessly provocative.
- **Any other intrusion signal.** Caddy and the sites behind it have no request-rate or pattern detection of
  their own today, so the map can only ever be as busy as real SSH scanning makes it.

**How a ban is read.** A new account, `pulse-fail2ban`, runs a oneshot unit once a minute
(`pulse-fail2ban.service`/`.timer`) that tails `/var/log/fail2ban.log` (group `adm`, granted to the unit by
`SupplementaryGroups=`, the same mechanism `pulse-docker` uses for the Docker socket; no change to
`/etc/group`), matches fail2ban's own `NOTICE ... [sshd] Ban <address>` line, looks the address up in the same
table of countries the visits map uses (built by `pulse-countries`, now provisioned on all four nodes rather
than only where visits are counted), and writes a jail name, a country and a time to
`/run/pulse-fail2ban/security.json` — the address stops there. The main agent sends this snapshot like any
other, capped at 50 recent bans; the receiver (`SecurityPublication`) keeps up to 200 of them for 6 hours, in
memory only, deduplicated so the same ban reported again on a later tick is kept once. Nothing is written to a
database, and a restart of the receiver loses the backlog, by design: this is a live, approximate picture, not
a record of attacks. The frontend never animates what was already on the map when the page opened, only a ban
that arrives afterward.

**Cost** (2026-12-22, measured live on node1; the others are the same size of log and so cheaper still):

| | |
|---|---|
| producer, once a minute | about 0.5 s of CPU each run (roughly 0.9% of one core on average), one short-lived process, no network |
| its reading | well under 1 kB; the agent takes at most 2 kB of it |
| table of countries | shared with the visits map; no added cost since it is now built on all four nodes regardless |
| receiver | a list of at most 200 small records, kept 6 hours; not measured separately from the receiver's existing baseline, as it is well under what the visits feature already added |

**Check:**
~~~bash
# On any node: the producer runs and its last reading is available
systemctl is-active pulse-fail2ban.timer
cat /run/pulse-fail2ban/security.json
# From any node over WireGuard: the map's current bans, the same for a stranger
curl -s http://10.44.0.4:8088/api/v1/security.json | jq
curl -s -H 'X-Forwarded-For: 192.0.2.1' http://10.44.0.4:8088/api/v1/security.json | jq
# Expect: identical
~~~

**Stop it.** `pulse_agent_security_map: false` for a node (its host_vars) and
[Deploy](#deploy) remove the producer's units from that node; `/var/lib/pulse-visits` and the `pulse-visits`
account are left in place if the visits map still needs them there. The map then simply shows no new bans from
that node; the receiver's own map keeps showing whatever the other nodes still report.

## Visitors

**State:** deployed 2026-12-13 (`e8006f1`). Checked live that day:
- the public view is masked, also when a forged `X-Forwarded-For: 10.0.0.1` goes through the edge;
- the overlay sees full addresses;
- a visit from the home's address is not recorded;
- the migration applied and the home name resolved (no warning in the receiver's log);
- the first real visit from outside (13:23 UTC, Chrome on Windows) was counted and shown
  masked to the public.

The header shows the number of unique visitors and how many came in the last 24 hours. A
"Recent visitors" panel lists the latest 10 (20 until 2026-12-23, the owner's wish; checked live that day: 10 entries,
masked for a stranger and in full for the overlay). On a screen at least 1360 px wide the panel is
to the right of the page; on a narrower screen it is below the page. A visitor is a public
IP address that opened the dashboard in a browser. The page reports one page load to
`POST /api/v1/visits` and reads `GET /api/v1/visitors.json`, then reads it again once a
minute. Both endpoints are in the receiver. They are public, and nginx limits them like the
rest of `/api/`. On top of that, the report has a limit for all visitors together: 5 a
second, with a burst of 20. Above it the answer is 429, and the visit is not counted.

What is counted, and what is not:
- **The owner's networks and the machines are never recorded:** the LAN, the overlay,
  Docker's bridges, loopback, link-local, carrier-grade NAT, IPv6 unique-local, and the home's
  public address. The receiver resolves `pulse_server_home_name`, the public name that
  `homelab-ddns` keeps on that address, every 5 minutes. Inside the home, a visit through
  the public name arrives with its LAN address, so it is not recorded either.
- **The owner's browsers:** open `https://pulse.homelab.<domain>/?me` once in each of your
  browsers. The browser keeps a mark, and every page load from it then reports "owner". That
  address is then left out for 7 days: its earlier row is deleted and removed from the
  total, and every visit from it during those 7 days is ignored, whichever browser sends it.
  `?me=off` clears the mark. Anyone can set the mark in their own browser, but it hides
  only their own address.
- **Bots:** these are crawlers known by their `User-Agent` and anything that says it is
  automated. They are listed and marked "bot", and they are not counted. An address becomes a
  person once a browser visits from it.
- **Who sees what:** a visitor through the edge sees `a.b.x.x` (IPv6: the first 32 bits).
  The owner's networks see full addresses. Open `https://my.homelab.<domain>` (or
  `http://10.44.0.4:8088`) over WireGuard to see them. Nobody sees their own address in the list.
- **The home's address** is looked up again every 30 s until the first answer, and then every
  5 minutes. A row that came from it before the address was known is removed, and its count
  is taken off the total.

**Kept:** in the receiver's SQLite file, one row per address: the first and the last visit, the
number of page loads, and a short browser label such as `Chrome · Windows`. The
`User-Agent` itself is not stored. A row is deleted 30 days after its last visit. The total
is stored on its own and does not go down when a row expires. An address that comes back
after its row has expired is counted again. The receiver does not log visitors, and since
2026-12-22 the proxies do not either, by the owner's decision: Pulse's nginx on node4 keeps no
access log and writes no error message below `crit`, since nginx names the visitor's address and
the link in those (a live connection cut, the receiver restarting: 13 in the six hours before),
and Caddy on node1 keeps no access log of its own
([Sites: visits and the map](#sites-visits-and-the-map)). Until then both recorded each request
with its full address, link and `User-Agent` in Docker's json-file logs (3 × 10 MB). The deploy
checks nginx: its own requests come as `192.0.2.1`, and nginx must have written that address
nowhere. Checked live after the deploy of `e4ae895` (2026-12-22): requests through the public
name and over the overlay with a forged address, a missing file among them, left nothing in
nginx's log, and the old log, about 7,100 lines, went with the old container. When Pulse fails,
the receiver's log (`docker logs pulse-receiver`), the count's failed requests and the Sites page
tell it; nginx's own errors are not kept.

**Cost:** about 100 bytes per address, and one small write per page load on node4's SSD.
There is no new container or port.

**Check** (the role checks the second item on every run):
~~~bash
curl -s http://10.44.0.4:8088/api/v1/visitors.json | jq '.total, .masked, .recent[0]'
# Expect: masked false (you are on the overlay) and full addresses
curl -s -H 'X-Forwarded-For: 192.0.2.1' http://10.44.0.4:8088/api/v1/visitors.json | jq '.masked, [.recent[].address]'
# Expect: masked true, only a.b.x.x (as a visitor through the edge sees it)
~~~

**A test browser is a visitor too.** The dashboard's service worker sends the requests itself, so blocking the
report in the page is not enough: start the browser with service workers blocked (Playwright:
`serviceWorkers: 'block'`) and then block `POST /api/v1/visits`. An address that got into the list anyway
is taken out by a visit marked as the owner's, which also ignores it for 7 days (done for four test addresses on 2026-12-21):
~~~bash
curl -X POST -H 'X-Forwarded-For: <address>' -H 'Content-Type: application/json' -d '{"owner":true}' \
  http://10.44.0.4:8088/api/v1/visits
~~~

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

A node that is switched off does not stop the run: the receiver keeps the hardware profile it has of it
(the run still ends with that node "unreachable"). Run it again once the node is back, for its agent.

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
- `/api/v1/visitors.json` on 8088, asked as a public address (`X-Forwarded-For: 192.0.2.1`),
  answers 200 with `masked` true and only `a.b.x.x` addresses;
- `/api/v1/sites.json` on 8088, asked as a public address, names the public sites and the private ones that are `listed`
  only (those as `private`), and of those with `detail: status` nothing that is the owner's, their visits included; their own page and their day's history
  carry no visits either;
- on node1, the visits counter runs, listens on its socket (`0600`, its own) and writes its counts, and Caddy
  sends to it within 30 s; when it does not (before the edge has the count's log), the run says so instead.
  The edge role waits until Caddy is connected to it (`playbooks/edge.yml`);
- every machine that answers on SSH reads `available` in `/api/v1/overview.json`, within 150 s. One that is
  switched off is named and not waited for: it must not turn a good deploy into a rollback;
- every listed application reads `available` with at least one container, and every release
  the deployer has recorded reads `available`, within three minutes (`playbooks/pulse.yml`
  only). It names the releases without a record: run `deploy-after-merge.yml` for them;
- on node4, the producer ran and every pipeline reads `available`, and
  `/api/v1/pipelines.json` reports each one whose app the deployer has recorded, within three
  minutes (`playbooks/pulse.yml` only);
- every site has been checked, and those on node4 have their containers' memory, within three
  minutes (`playbooks/pulse.yml` only);
- the count of the visits has reached the dashboard, within two minutes, when node1 was in the run and Caddy
  sends to the counter (`playbooks/pulse.yml` only).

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
telemetry, so then remove it (see Data, below). The visitor counter's migration
(`AddVisitors`, 2026-12-12), the sites' (`AddSites`, 2026-12-21) and the visits' (`AddSiteTraffic`, 2026-12-22)
only add tables. An older
receiver ignores them, so a rollback past them keeps the database and the count. Once the fix is committed,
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
  project name and how many containers it runs when healthy. On node4: the company site, the
  archive, MongoDB, Pulse and (since 2026-12-22) `studio`.
- Releases: public alias to `{app, detail, pipeline}`: an app of the deployer on that node, `detail`
  `releases` or `all`, and `pipeline: true` to give it a card on the Pipelines screen. Use the
  application's alias to show the release beside it.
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
Git and in ansible-vault. The visitor count, the visitors' addresses (kept 30 days) and
the sites' checks (35 days), days and outages (400 days), and the visits to the sites (by minute 35 days, by
day with their countries 400 days) are in this file too. They do not rebuild: removing the file starts the count, the uptime and the outages again. Restore
means redeploy, and history starts again:

~~~bash
cd /opt/homelab/pulse && sudo docker compose down && sudo rm -f data/pulse.db*
cd ~/Projects/homelab-infrastructure/ansible && ~/homelab/.venv/bin/ansible-playbook playbooks/pulse.yml
~~~

The agents keep up to 512 samples, or 24 hours, while the receiver is away. At one sample
every 15 s that covers about two hours. They deliver the backlog when it returns.

The [security map](#security-map)'s bans are not in this file, on purpose: they live only in the receiver's
memory, 6 hours, and are gone on its restart or on a redeploy. Nothing is lost by that restore procedure that
was not already going to age out within the hour.

## Troubleshooting

| Symptom | First step |
|---|---|
| A node reads "unavailable" | On that node: `journalctl -u pulse-agent -n 50`. The agent starts only while `wg1` and the overlay guard are active. A 401 means its token and the receiver's digest differ: run the playbook |
| A Docker workload, an application or SMART reads "unavailable" | `journalctl -u pulse-docker` or `journalctl -u pulse-smart` on that node |
| A release reads "unavailable", or "has not looked for releases lately" | `journalctl -u homelab-deploy@<app>` and `ls /var/lib/homelab-deploy/<app>` on node4 |
| A pipeline reads "unavailable" or "no reading" | `journalctl -u pulse-pipelines -n 20` on node4: one line per failed look, such as `p-pulse: ValueError: GitHub answered 401` (the token expired or was revoked: `scripts/set-github-token.sh`, as for the deployer; 403 is a permission or the rate limit) or a timeout (the network). "No reading" means no agent has reported it yet: the rollout above, in order |
| A pipeline shows no deploys or deploy times | the deployer on node4 is older than the Pipelines screen: `playbooks/deploy-after-merge.yml` |
| Every site reads "No data" | `systemctl status pulse-sites.timer` and `journalctl -u pulse-sites -n 20` on node4 |
| Every site is down with the cause "edge" | node1 or its Caddy is off. The applications may be fine: the direct question tells. After a boot of node1 without a link Caddy does not come back by itself ([what works](../PROJECT-CONTEXT.md#2026-12-21-node1-without-its-network-for-eight-hours)) |
| Only Vault is down, with the cause "app" | it is sealed, as after every restart of node1. The owner unseals it: [`vault-init.md`](vault-init.md#unseal) |
| A site is down, and opens in a browser | the check expects one exact status on one path (`path`, `status` in `pulse_sites`): did the site change its first page? |
| A site has no memory or version | its container was renamed: `containers` in `pulse_sites` against `docker ps` on that node |
| "The count of the visits has not come for a while" | the counter is down, or Caddy has not been connected to it for 30 s. On node1: `journalctl -u pulse-visits -n 20` (it says when Caddy connects and when it has gone) and the [check](#sites-visits-and-the-map) of the connection; `docker logs caddy 2>&1 \| grep -c http.log.access.visits` counts the lines that went to Caddy's own log meanwhile. Run `playbooks/edge.yml` (it gives Caddy the log and waits for the connection), then node1's agent (first row) |
| A site's visits stay at zero while it is used | Caddy sends nothing for that name: is it counted (`visits: counted` in `pulse_sites`, or one of its `other_names`)? Run `playbooks/edge.yml` after a change |
| Every country is "Not known" | no table yet: `ls -l /var/lib/pulse-visits/countries-v4.txt` on node1, then `sudo systemctl start pulse-countries` and `journalctl -u pulse-countries` |
| The security map never shows a ban | check `fail2ban-client status sshd` actually bans on that node first; then `systemctl is-active pulse-fail2ban.timer` and `journalctl -u pulse-fail2ban -n 20` on it, and `cat /run/pulse-fail2ban/security.json` |
| Over WireGuard only the public sites show | the dashboard was opened by its public name: open `http://10.44.0.4:8088/sites` |
| The receiver does not start | `sudo docker logs pulse-receiver` on node4. It validates the catalog and the hardware profiles at startup, and stops on a bad entry. Fix `pulse.yml` and run the playbook |
| A temperature is missing after a reboot | hwmon numbers follow probe order. Run the playbook, which finds the sensor again. The same after a kernel or hardware change |
| "Commit these first" | The role refuses uncommitted changes to the receiver or the dashboard |
| The public name answers 502 | The dashboard on node4 is down, or node4 is off `wg1` |

Not yet proven: that the stack and the agents come back after a reboot of node4 (stage 2).
