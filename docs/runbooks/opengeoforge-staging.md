# OpenGeoForge private staging

> **Status (2026-12-22): planned, NOT deployed.** The preflight on 2026-12-22 found no
> machine with proven capacity, so nothing was installed. This page records the evidence,
> the host decision still open, and the procedure to run once a host qualifies. Nothing
> below describes a running service.

The project is [`vpetukhov-wbss/opengeoforge`](https://github.com/vpetukhov-wbss/opengeoforge).
Its own guide, `docs/deployment/homelab-staging.md`, is the authority for the stack
(.NET Gateway, PostGIS 18, GeoServer + GeoWebCache, Redis, Caddy, two web clients) and
for `scripts/staging/{up,check,down}.sh`. Do not build a parallel implementation.

## Reviewed commit

`3c5759ffeba1619fb579b3d0668227ccd438d0d3` is the head of `main` on 2026-12-22, and its
four GitHub checks (`verify`, `verify-stack`, `verify-staging`, `required-files`) are
`success`. Re-check `main` and its checks before deploying; deploy only a reviewed
commit from `main`, never an open PR.

## Preflight, measured 2026-12-22

`up.sh` refuses to start below 4 GiB `MemAvailable` (2 GiB for a rebuild) or below 10 GiB
free disk. The container ceilings alone total about 3.7 GiB (GeoServer 2 GiB, Gateway
512 MiB, Redis 256 MiB, PostGIS, Caddy 128 MiB), plus Node 24.23.0 builds.

| Host | RAM total / available | Swap used | Load | Disk free | Verdict |
|---|---|---|---|---|---|
| node1-gateway | 3.7 GB / 2.9 GB | 0 | 0.2 | 198 G HDD | no: smaller than the ceilings; edge and Vault live here |
| node2 | 3.7 GB / 3.1 GB | 0 | 0.3 | 208 G HDD | no: PostgreSQL primary, single spindle, smaller than the ceilings |
| node3-data | 3.7 GB / 2.9 GB | 0 | 0.1 | 420 G HDD | no: smaller than the ceilings; PostgreSQL standby; Gitea and CI planned here ([M10](../roadmap.md)) |
| node4 | 7.3 GB / 3.1 GB | 2.4 GB | 1.4 | 172 G SSD | no: below the 4 GiB floor and already swapping; hosts the controller, Pulse, the company site, MongoDB, the archive and LocalStack |

Also missing on node4: Node 24.23.0, and the deployment account is not in the `docker`
group. The Fujitsu and Dell machines the task mentions are not in the inventory, not
reachable and not documented, so they were not counted.

**Decision: do not weaken the guard, stop other applications, or squeeze onto a node.**
Install when a machine with an SSD and enough RAM (the project recommends 16 GiB) is
added through [`bootstrap-node`](../claude-code.md) and the inventory.

## Procedure once a host exists (planned)

1. Confirm `MemAvailable` ≥ 4 GiB, ≥ 10 GiB free on Docker's filesystem, port 18095 free,
   Docker Compose 5.8.1, Python 3.10+, OpenSSL, Git, Node 24.23.0 (install through Ansible,
   not by hand), deploy user in `docker`.
2. Dedicated checkout on the data disk, then:
   ```bash
   git clone https://github.com/vpetukhov-wbss/opengeoforge.git opengeoforge-staging
   cd opengeoforge-staging && git checkout --detach <reviewed-commit>
   export COMPOSE_PROJECT_NAME=opengeoforge-staging
   bash scripts/staging/up.sh
   ```
   Expected: ends with "Private staging ready" after `check.py` passes. On failure the edge
   stays stopped; diagnose and rerun the same command.
3. Access: Caddy binds `127.0.0.1:18095` only. From the owner's device over WireGuard:
   `ssh -N -L 18095:127.0.0.1:18095 <user>@<host>`, then `/admin` and `/map/`.
   PostgreSQL, Redis and GeoServer administration have no port mappings; verify with
   `docker compose ps` and a scan from another node.
4. Sign-in: `python3 scripts/staging/auth.py issue platform staging-owner --minutes 30`
   (and `workspace workspace-demo`). Read the `.jwt` file in the owner's own terminal; never
   print tokens in reports or chat.
5. Acceptance (the owner's list): Super Admin sign-in, create a workspace, delegate a
   Workspace Admin (issuer `https://opengeoforge-staging.invalid`, subject `workspace-demo`),
   create and edit a layer, permission checks and the audit view, map load, isolation between
   two workspaces, data present after `down.sh` + `up.sh`. Record results here with date.

## Private HTTPS name (proposal, needs the owner's approval)

A name under `homelab.<domain>` on node1's **private** Caddy listener, reached over
WireGuard only, with the overlay guard reviewed for the new binding. No public listener,
Cloudflare tunnel or router change. The upstream is the staging host's overlay address and
port 18095, which then has to bind the overlay address instead of loopback; that is an
exposure change and goes through `/security-review` first.

## CI/CD (proposal)

Approved commit on `main` → GitHub checks green (heavy CI stays in GitHub, as for the other
projects) → **manual approval** → backup (below) → `up.sh` with the new SHA → `check.py`.
Reuse the `deploy_after_merge` pattern (M9) but with a manual trigger instead of an
automatic one. `up.sh` refuses edited or downgraded migration history; no downgrade
migration is ever run. If the schema changed, rollback means restoring into a new isolated
project, not an older SHA.

## Backup and monitoring (proposal, not integrated)

- Before every release and daily: custom-format `pg_dump` of PostGIS plus roles, the
  GeoServer data directory, the SHA in `.local/staging/release`, and both credential
  directories under `.local/`. Encrypt with the homelab backup key and ship to another node
  through the existing `backup` role; Redis and tiles are rebuildable.
- A backup is incomplete until a restore into a different Compose project has been tested.
- Never `docker compose down --volumes`; `down.sh` retains volumes.
- Monitoring: a Pulse agent check for the container set and `check.py`'s health result.

## Open

- Which machine (blocks everything above).
- Owner approval of the private name and the CI/CD gate.
- Cost against `PROJECT-CONTEXT.md` §2: about 3.7 GiB of container ceilings, which no
  current node can carry.
