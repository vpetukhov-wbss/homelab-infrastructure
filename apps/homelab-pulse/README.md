# HomeLab Pulse

My own monitoring for the homelab. A small agent on every Linux machine measures the
host and the services on it, and sends the readings over WireGuard to a private .NET
receiver. The receiver keeps the history and drives a live dashboard.

> The Python agent, .NET receiver and Angular dashboard are in this repository.
> Deployed on 2026-12-07: an agent on every machine (five since 2026-12-31), the receiver and the dashboard
> on node4, on the overlay only ([runbook](../../docs/runbooks/pulse.md)). The public name
> goes through Caddy on node1; the router forwards TCP 443 and 80 there since 2026-12-07
> (checked through the forward from inside the home, not yet from outside).

| Part | Where | State |
|---|---|---|
| Agent: Python 3.10+, standard library only | [`agent/`](agent/) | written, unit-tested |
| Contracts: JSON Schema | [`contracts/`](contracts/) | version 1 |
| Deployment: Ansible roles and a playbook | [`pulse_agent`](../../ansible/roles/pulse_agent/), [`pulse_server`](../../ansible/roles/pulse_server/), [`pulse.yml`](../../ansible/playbooks/pulse.yml) | applied to all four machines on 2026-12-07; part of `site.yml` |
| Receiver: .NET ingest, SQLite and retention | [`backend/`](backend/) | integration-tested; deployed on node4 |
| Public snapshots, history and SignalR | [`backend/`](backend/) | integration-tested; deployed on node4 |
| Angular PWA | [`frontend/`](frontend/) | deployed on node4, served by nginx |
| Visitor counter: unique visitors, the latest 10 with masked addresses | [`backend/`](backend/README.md#visitors), [`frontend/`](frontend/) | deployed 2026-12-13 ([runbook](../../docs/runbooks/pulse.md#visitors)) |
| Sites: every portal and site checked every 15 s, with one view for the owner and another for everybody else | [`agent/`](agent/), [`backend/`](backend/README.md#sites), [`frontend/`](frontend/) | deployed 2026-12-21 ([runbook](../../docs/runbooks/pulse.md#sites)) |

## Run it locally

Needs Docker with Compose v2. From this directory:

~~~bash
docker compose up --build      # dashboard: http://127.0.0.1:8088
docker compose down            # add -v to drop the database and the demo credential
~~~

[`compose.yaml`](compose.yaml) starts the receiver, the dashboard behind NGINX, and the
production agent code reporting this machine as `demo-edge`. CPU and network rates need
two samples, so they appear after about 30 seconds. Ports are published on loopback only.
The agent credential is random and generated on the first start.

For frontend work with live reload, keep the stack running and start `npm start` in
[`frontend/`](frontend/): its proxy already points at the receiver on port 5080. After a
backend change, run `docker compose up --build receiver`.

This stack is for development. The homelab runs the receiver and the dashboard through
the `pulse_server` role instead ([runbook](../../docs/runbooks/pulse.md)).

## How it fits together

~~~mermaid
flowchart TB
    subgraph host ["one Linux machine"]
        t2(["pulse-smart.timer<br/>every 60 s"]) --> smart["pulse-smart.service<br/>root · no network<br/>only the listed disks"]
        smart -- "smartctl -j -i -H -A" --> disks[("approved disks")]
        smart -- "normalized JSON<br/>atomic write" --> snap[("/run/pulse-smart")]
        t1(["pulse-agent.timer<br/>every 15 s"]) --> agent["pulse-agent.service<br/>user pulse-agent · starts only while<br/>wg1 and the overlay guard are active"]
        kernel[("/proc · /sys · statvfs")] --> agent
        snap --> agent
        agent -- "one file per sample" --> outbox[("outbox<br/>/var/lib/pulse-agent")]
    end
    optional["optional probes, enabled per machine<br/>NGINX stub_status · SQLite file sizes<br/>Redis INFO, own ACL user<br/>PostgreSQL statistics, own read-only role"] --> agent
    outbox -- "POST /internal/v1/telemetry<br/>bearer token · over wg1" --> api["receiver (.NET)<br/>validated ingest · SQLite"]
~~~

Each machine runs two separate pieces:

- the **agent** is networked and unprivileged;
- the **SMART producer** may read the disks, but has no network and cannot read the
  agent's credentials.

They share only a directory of normalized snapshots.

## One collection cycle

~~~mermaid
sequenceDiagram
    autonumber
    participant T as systemd timer
    participant A as pulse-agent tick
    participant C as collectors
    participant O as outbox
    participant R as receiver (.NET)
    T->>A: start, every 15 s
    A->>O: take the sender lock<br/>(non-blocking)
    opt the previous tick is still running
        A-->>T: exit 0, skip this cycle
    end
    A->>C: collect host + probes
    C-->>A: values, per probe:<br/>available, unavailable or stale
    A->>O: write the sample file<br/>(temp, fsync, rename)
    Note over A,O: if collection failed,<br/>the backlog is still delivered
    A->>O: prune: over 512 files<br/>or older than 24 h
    loop the newest sample, then up to 3 of the oldest
        A->>R: POST sample with the bearer token<br/>2 s timeout, no proxy, no redirects
        alt 204, stored or already accepted
            R-->>A: 204
            A->>O: delete the file
        else 400, 413 or 422, an invalid sample
            R-->>A: rejected
            Note over A,R: a sample with newer sections is first<br/>sent without them, the newest first
            A->>O: log the sample ID, delete the file
        else any other answer, or none
            R-->>A: error or timeout
            A-->>T: exit 1, queue kept for the next cycle
        end
    end
~~~

## What happens to a queued sample

~~~mermaid
flowchart TD
    start(["tick starts"]) --> lock{"sender lock free?"}
    lock -- no --> skip(["exit 0: another tick is running"])
    lock -- yes --> collect["collect one host sample"]
    collect -- ok --> write["write the sample file<br/>temp file → fsync → rename"]
    collect -- fails --> flag["note the failure for the exit code"]
    write --> prune
    flag --> prune["prune: drop files beyond 512<br/>or older than 24 h"]
    prune --> pick["order: newest first,<br/>then up to 3 of the oldest"]
    pick --> next{"another file?"}
    next -- no --> done(["exit 0, or 1 after a failed collection"])
    next -- yes --> size{"larger than 64 KiB?"}
    size -- yes --> drop["delete it"] --> next
    size -- no --> send["POST it to the receiver"]
    send --> answer{"answer"}
    answer -- "204" --> ack["delete it"] --> next
    answer -- "400 · 413 · 422" --> rejected["log the sample ID, delete it<br/>(after a try without each newer group of sections)"] --> next
    answer -- "anything else, or a timeout" --> keep(["exit 1: the samples stay queued"])
~~~

Delivery is at least once: a sample can arrive twice when an answer is lost on the way
back. The receiver deduplicates by the authenticated agent and the sample ID, and orders
readings by their observation time. An outage longer than a day, or more than 512 queued
samples, loses the oldest readings rather than filling the disk.

## SMART readings

~~~mermaid
sequenceDiagram
    autonumber
    participant T as pulse-smart.timer
    participant P as SMART producer
    participant D as smartctl
    participant F as /run/pulse-smart
    participant A as pulse-agent
    T->>P: every 60 s, as root,<br/>without network
    loop each approved disk
        P->>D: smartctl -j -i -H -A<br/>5 s limit, SATA in standby not woken
        D-->>P: JSON report
        Note right of P: keep health, temperature,<br/>wear, error counters<br/>drop serials, paths,<br/>raw attributes
        P->>F: replace alias.json<br/>atomically, mode 0640
    end
    Note over A: every tick
    A->>F: read the snapshot
    alt younger than 3 minutes
        F-->>A: values, original<br/>observation time
    else older
        F-->>A: status stale, no values
    else missing, malformed or failed
        F-->>A: status unavailable
    end
~~~

A snapshot dated in the future also counts as unavailable.

## Redis and PostgreSQL probes

~~~mermaid
sequenceDiagram
    autonumber
    participant A as pulse-agent tick
    participant K as probe cache in the state directory
    participant S as Redis or PostgreSQL
    A->>K: a reading of the same target younger than 30 s?
    alt yes
        K-->>A: reuse it, with its original observation time
    else no
        A->>S: Redis: INFO as its own ACL user, 1 s deadline<br/>PostgreSQL: statistics in a read-only transaction, 1 s statement timeout
        alt it answers
            S-->>A: metrics
        else an error or a timeout
            S-->>A: nothing, reported as unavailable
        end
        A->>K: save the new reading
    end
~~~

Each probe expects its own account:

- a Redis ACL user that may run `INFO` and touch no keys;
- a PostgreSQL login in `pg_monitor`, whose statistics cover every database.

The agent refuses the `postgres` superuser and any address that is not loopback or
private (RFC 1918 or IPv6 unique-local). Role `pulse_monitoring` creates both accounts.

## Applications and releases

On the controller the Docker producer also groups containers by Compose project, so the
dashboard shows each application as one row (containers, memory, CPU, restarts) and charts
the host's memory by application. The agent reads what the
[deployer](../../docs/runbooks/deploy-after-merge.md) recorded, so each application shows
the release that runs and a release log. Nothing but public aliases, counts and shortened
commits is published ([runbook](../../docs/runbooks/pulse.md#applications-releases-and-memory-by-application)).

## Hardware inventory

~~~mermaid
flowchart TB
    owner(["pulse.yml on each node,<br/>or the owner by hand"]) --> inventory["pulse_agent inventory<br/>no token, nothing is sent"]
    dmi["sudo dmidecode --type 17<br/>optional: RAM modules"] -. "stdin" .-> inventory
    disks["disk aliases from agent.ini<br/>optional"] -.-> inventory
    inventory --> profile["hardware-profile.v1 JSON on stdout<br/>no serials, UUIDs, asset tags or hostnames"]
    profile --> review{"the receiver checks it<br/>at startup"}
    review --> catalog["dashboard hardware catalog"]
~~~

## Deployment

~~~mermaid
flowchart TD
    run["ansible-playbook playbooks/pulse.yml<br/>play 1, hosts: homelab (all four)"] --> asserts{"the node in pulse_nodes and<br/>its token in the vault?"}
    asserts -- no --> stop(["fails before changing anything"])
    asserts -- yes --> found["finds the LAN interface and<br/>the CPU temperature sensor"]
    found --> account["system user pulse-agent<br/>agent source in /opt/pulse-agent"]
    account --> token["ingest token in a root-only file,<br/>handed over by systemd LoadCredential"]
    token --> smartq{"SMART disks listed?"}
    smartq -- yes --> smartyes["requires smartctl · writes the device list<br/>installs and starts pulse-smart.timer"]
    smartq -- no --> smartno["stops and disables an earlier SMART timer"]
    smartyes --> creds
    smartno --> creds["Redis password and PostgreSQL pgpass<br/>only for the probes that are enabled"]
    creds --> config["renders agent.ini · installs the units<br/>starts pulse-agent.timer"]
    config --> verify["reads back systemctl is-active pulse-agent.timer"]
    verify --> hw["reads the hardware profile"]
    hw --> server["play 2, node4: pulse_server<br/>images built from the commit · receiver and dashboard"]
    server --> checks["asserts: overlay-only ports · 401 without a token ·<br/>no ingest or health on the public origin · every node reports"]
~~~

## Security boundaries

- **Unprivileged and fenced.** The agent runs as the `pulse-agent` system user under
  `ProtectSystem=strict`, `ProtectHome`, `PrivateTmp` and `NoNewPrivileges`, and starts
  only while `wg1` and the overlay guard are active.
- **Secrets stay out of the command line and the environment.** The ingest token, the
  Redis password and the PostgreSQL password file are root-only files (mode 0600) that
  systemd hands to the service as credentials.
- **Only the SMART producer is privileged, and it has no network.** It runs as root
  with `PrivateNetwork`, may open only the listed disks, read-only, keeps
  `CAP_SYS_RAWIO` (plus `CAP_SYS_ADMIN` for NVMe), and cannot see the agent's
  credentials or queue.
- **The Docker producer has the `docker` group, which is root on the host.** It runs as
  its own user, gets the group only while it runs, has no network and no capabilities,
  and inspects only an allowlist of containers. This is an accepted risk
  ([posture](../../docs/security/posture.md#homelab-pulse-agents)).
- **Only private targets.** Probe addresses must be loopback or private literals. HTTP
  requests bypass proxies and refuse redirects.
- **Nothing identifying leaves the machine.** Samples carry the owner's aliases, not
  device paths, serials or hostnames, and are capped at 64 KiB.

## More

- Configuration and every collector: [agent/README.md](agent/README.md).
- Request format: [contracts/telemetry-sample.v1.schema.json](contracts/telemetry-sample.v1.schema.json).
- Hardware profile: [contracts/hardware-profile.v1.schema.json](contracts/hardware-profile.v1.schema.json).
