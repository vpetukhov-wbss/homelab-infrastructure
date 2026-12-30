# Ansible

All machine and service configuration lives here. The roles are idempotent and **check
their own effect**: they assert the live state (`sshd -T`, iptables, replication status,
Sentinel quorum) instead of trusting that a task ran.

## Running

~~~bash
cd ansible                                   # ansible.cfg points at ../inventory/hosts.yml
V=~/homelab/.venv/bin
$V/ansible homelab -m ping                   # host keys are pinned, so there are no prompts
$V/ansible-playbook playbooks/site.yml       # every layer, in order
$V/ansible-playbook playbooks/edge.yml       # or a single layer
~~~

- **Inventory and secrets.** The real inventory (`inventory/hosts.yml`) and the secrets
  (`inventory/group_vars/homelab/*.yml`, ansible-vault) are git-ignored. To start from
  scratch, copy [`inventory/hosts.example.yml`](../inventory/hosts.example.yml) and
  follow [`inventory/secrets.example.yml`](../inventory/secrets.example.yml).
- **Vault password.** Read from `~/.homelab_vault_pass` (see `ansible.cfg`). Change it
  with `scripts/set-homelab-password.sh`.
- **Image versions** are pinned in
  [`inventory/group_vars/all/images.yml`](../inventory/group_vars/all/images.yml).
- **Host keys** are pinned in `~/.ssh/known_hosts` under the inventory name
  (`HostKeyAlias`), and `host_key_checking` is on.

## Inventory groups

| Group | Host | Installed there |
|---|---|---|
| `edge` | node1-gateway | Caddy, Vault, SFTP, RabbitMQ, Sentinel, backup job |
| `data_primary` | node2 | PostgreSQL primary + Redis, Sentinel |
| `data_replica` | node3-data | PostgreSQL standby + Redis, Sentinel, app host, Gitea + runner, sync account |
| `ci` | node1-ci (planned: the former gateway) | CI only: the rootless daemon with the Gitea and GitHub runners ([runbook](../docs/runbooks/ci-node.md)) |
| `controller` | node4-laptop (local connection) | Firewall, SSH hardening, Fail2Ban and the persistent session, until node4 is onboarded (roadmap M3) |

A group name says which role was **installed** on the host. Failover moves the live
roles; today the Redis master is on node3. That is why the roles discover the topology
instead of trusting names.

## Playbooks, in `site.yml` order

| Playbook | Hosts | Roles | Notes |
|---|---|---|---|
| `base.yml` | node2 and node4; node1–4; node4 | `docker`; `base_packages`, `host_hardening`, `lxd_disabled`; `wifi_power_save` | Docker was preinstalled on node1 and node3. On node4 the account stays out of the `docker` group |
| `lan.yml` | node1–4 | `lan_address` | Only hosts with `lan_address` set (node1–3; node4 is static in NetworkManager). Tagged `disruptive`: reconfigures the interface under a dead-man timer |
| `overlay.yml` | node1–4 | `wireguard` | One play, so every peer's key is known before templating; `--limit` does not work. Reloads `wg1`, never restarts it |
| `security.yml` | node1–4 | `firewall`, `ssh_hardening` | Asserts the live rules, the overlay guard and `sshd -T`. On node4 follow [the runbook](../docs/runbooks/firewall-with-rollback.md) |
| `fail2ban.yml` | node1–4 | `fail2ban` | Includes the laptop: its SSH is forwarded from the Internet |
| `alerts.yml` | node1–4 | `alerts` | The five-minute check and the ntfy sender. The run ends with a real check, so whatever is wrong at that moment is sent once |
| `netconsole.yml` | node1–3 | `netconsole` | node1 and node2 send kernel messages to node3. One play, so the receiver's address and MAC are known; it ends with a probe line that must reach node3's journal |
| `data-primary.yml` | node2 | `redis_topology`, `postgres_primary` | Finds the live Redis master first |
| `data-replica.yml` | node3 | `redis_topology`, `postgres_replica` | Same; bootstraps the standby with `pg_basebackup` |
| `sentinels.yml` | node1–3 | `redis_topology`, `redis_sentinel` | One Sentinel at a time, then a quorum check |
| `seq.yml` | node4 | `seq` | Seq, the log server, on the overlay only. Needs the vault file that `scripts/create-seq-secrets.sh` makes once, and refuses to run without `seq_accept_eula: true`. Sets Seq up through its API, so a second run changes nothing; asserts the published ports and the process's own capabilities ([runbook](../docs/runbooks/seq.md#deploy)) |
| `studio.yml` | node4 | `studio` | WBSS Content Studio: the private repository's release built on node4, the project's own Compose stack under ceilings, `studio-deploy` and `studio-acceptance`. In `site.yml` before `edge.yml` (the edge checks each private name through its upstream) with its own check through the edge off, and again after it with the check on. The first run stops until the owner has added the printed read-only deploy key on GitHub ([runbook](../docs/runbooks/studio.md#deploy)) |
| `edge.yml` | node1 | `edge` | Restarts Caddy when the Caddyfile changes |
| `vault-autounseal.yml` | node3, node4; node1 | `vault_autounseal` | Tang servers, then Clevis and the unseal timer on the gateway (needs `edge.yml`). The owner enrols the key once: `vault-autounseal-enroll.yml` |
| `app-host.yml` | node3 | `app_host` | |
| `rabbitmq.yml` | node1 | `rabbitmq` | |
| `gitea.yml` | node3 | `gitea` | Gitea only. The pin is 28.4.0 (planned): a run on a node that still runs 1.22.6 stops at the upgrade guard and changes nothing until `-e gitea_upgrade_confirmed=true` ([runbook](../docs/runbooks/gitea-upgrade.md)). The old runner leaves with that upgrade; its replacement is the planned `ci_docker` role |
| `gitea-repos.yml` | node3 | `gitea_repos` | Planned, inert (`gitea_repos_stage: none`). Stage `org`: the two machine accounts and the organisation with its read-only team ([runbook](../docs/runbooks/gitea-repos.md)) |
| `gitea-migrate.yml` | node3 | `gitea_repos` (stage `migrate`) | Planned, **not in `site.yml`**: it asks for the GitHub token on a hidden prompt and is run by the owner, one repository per run (`-e gitea_repos_only=<name>`). Migrates code, tags, releases and the wiki, protects `main`, compares refs with GitHub ([runbook](../docs/runbooks/gitea-migration.md)) |
| `ci-node-clean.yml` | node1-ci | tasks in the play | Planned, **not in `site.yml`**, one way: cleans the former gateway after the move, keeping the OS. Refuses until the new gateway has a later backup on its stick, and on a node already set up for CI ([runbook](../docs/runbooks/ci-node.md)) |
| `github-runner-register.yml` | node1-ci | `ci_docker` (task file `github_register`) | Planned, **not in `site.yml`**: registers the GitHub runner of the owner's organisation; asks for GitHub's one-hour token on a hidden prompt |
| `ci.yml` | node1-ci | `ci_docker` | Planned, inert (`ci_docker_stage: none`). Stage `base`: the `ci` account, the egress guard, slice limits and the rootless daemon, no runner; stage `runner`: the `ci-base` image, the registered runner and the cleanup timer. Needs the Caddy lock first ([runbook](../docs/runbooks/ci-docker.md)) |
| `ci-egress-remove.yml` | node1-ci | `ci_egress` (task file `remove`) | Planned, **not in `site.yml`**, disruptive: the rollback of the CI egress guard. Fails unless `-e ci_egress_remove_confirmed=true`, and the script refuses while the CI user manager or any process of the account runs ([runbook](../docs/runbooks/ci-egress-guard.md)) |
| `repo-sync-check.yml` | node4 | `repo_sync_check` | Planned, inert (`repo_sync_check_enabled: false`). A `homelab-check` drop-in that compares heads and tags of GitHub and Gitea for every repository in `gitea_repos_list` and alerts after two differing runs in a row ([runbook](../docs/runbooks/repo-sync-check.md)) |
| `sftp-mirror.yml` | node3; node1 | `node_exports`; `sftp_mirror` | Sync account and exports first, then the mirror (needs `edge.yml`) |
| `mongodb.yml` | node4 | `mongodb` | Single-node replica set, no HA. Before `backup.yml`, which dumps it once its backup password is in the vault |
| `backup.yml` | node1 | `backup` | Runs after every service: it snapshots what they created |
| `company-backup.yml` | node4, node3 | `company_backup` | The company site's database to node3's drop box |
| `bulgaria.yml` | node4 | `bulgaria_archive` | TheBulgariaWeLost; needs `edge.yml` and the company's mail settings ([runbook](../docs/runbooks/bulgaria-archive.md)) |
| `bulgaria-backup.yml` | node4 | `bulgaria_backup` | Its nightly copy, through the same drop box; the run takes one copy |
| `localstack.yml` | node4 | `localstack` | On a rootless Docker daemon of its own account; ends with an S3, SQS, Lambda and EventBridge smoke test |
| `seq-backup.yml` | node4 | `seq_backup` | Seq's configuration, never its events, copied to node3 every night at 23:50 UTC, encrypted, through the drop box and intake of `company-backup.yml` ([runbook](../docs/runbooks/seq.md#backup)) |
| `studio-backup.yml` | node4 | `studio_backup` | Studio's data and its keys with the settings, two encrypted files copied to node3 every night at about 23:00 UTC, through the drop box and intake of `company-backup.yml`; the app is paused for the few seconds it takes ([runbook](../docs/runbooks/studio.md#backup)) |
| `pulse.yml` | node1–4; node4 | `pulse_agent`; `pulse_server` | Run it whole: the first play reads each node's hardware for the second. Builds from the commit, refuses uncommitted changes ([runbook](../docs/runbooks/pulse.md)) |
| `controller.yml` | node4 | `persistent_session`, `restore_drill_schedule` | The drill's schedule is a system unit and takes node4's become password from the vault |
| `restore-drill.yml` | node4 | `restore_drill` | Not in `site.yml`: deploys nothing. Monthly, by a timer on node4. `--tags seq` runs the Seq step ([runbook](../docs/runbooks/seq.md#restore)), `--tags studio` Studio's ([runbook](../docs/runbooks/studio.md#backup)) |
| `recovery-bundle.yml` | node4 | tasks in the play | Not in `site.yml`. The controller's encrypted bundle, `/etc/wireguard` included |

On a machine built from scratch, this order matters. node3's exports snapshot Gitea and
the app host's SQLite, and the backup pulls those exports.

## Roles

| Role | What it does |
|---|---|
| `base_packages` | WireGuard, ufw, rsync, lsyncd, chrony; IPv4 forwarding |
| `host_hardening` | See [`host_hardening`](#host_hardening) below |
| `docker` | Docker Engine + Compose from Docker's apt repository |
| `wireguard` | The `wg1` full mesh. Keys are generated on each node and never leave it. The owner's devices peer with every node from their own range (`wg_remote_cidr`), which the role routes into `wg1`. The old laptop tunnel `wg0` stays absent |
| `alerts` | `homelab-check.timer` on every node: boot, failed units, containers, disk, SMART, `wg1`, replication, Sentinel, Vault, backup age. One message per change, to the ntfy topic in ansible-vault ([runbook](../docs/runbooks/alerts.md)) |
| `netconsole` | Senders: a configfs netconsole target, unicast to the receiver's MAC. Receiver: one systemd socket per sender, written to the journal (`journalctl -t netconsole-<host>`), and a ufw rule for that sender alone |
| `firewall` | See [`firewall`](#firewall) below |
| `ssh_hardening` | Key-only SSH and no forwarding. The drop-in is named `00-` so cloud-init cannot override it. Asserts `sshd -T` |
| `fail2ban` | sshd jail via ufw; the port is read from `sshd -T`; only loopback, the overlay and the controller are exempt |
| `redis_topology` | Asks every Sentinel who the master is, and fails unless they agree |
| `postgres_primary` | PostgreSQL 16 primary (tuned for HDD, slot capped) plus this node's Redis. Its `tasks/redis.yml` is shared with the replica |
| `postgres_replica` | PostgreSQL standby (`pg_basebackup`, slot `node3_slot`, its own `pg_hba`) plus Redis |
| `redis_sentinel` | Sentinel at quorum 2. Config seeded once; tunables set through `SENTINEL SET` |
| `vault_autounseal` | Vault unseals itself after a restart: Tang on node3 and node4 (overlay only, gateway only), the encrypted key and a timer on the gateway |
| `edge` | Caddy (the only public listener), Vault (loopback until initialised), SFTP |
| `sftp_mirror` | lsyncd to the rrsync-confined `homelab-sync` account on node3, verified with a canary file |
| `node_exports` | On node3: the sync account, plus SQLite and Gitea snapshots published for the backup. Backup copies pushed by node1 move at once from the drop box to `/srv/homelab-backups`, outside the account's reach |
| `app_host` | nginx + SQLite for applications, on the overlay only |
| `localstack` | On node4: LocalStack (AWS emulator, last free release) on a rootless Docker daemon, overlay only |
| `seq` | On node4: Seq, the structured log server, in one container with a read-only root, an unprivileged uid and one capability, overlay only. The ingest keys (one per source), signals and retention rules are set through Seq's API by `seq-reconcile`; asserts the published ports and the process's own capabilities ([runbook](../docs/runbooks/seq.md#deploy)) |
| `seq_backup` | On node4: a nightly copy of Seq's configuration (no events), encrypted, decrypted again to check it, and pushed to node3's drop box. node3's check (role `alerts`) fires when the newest copy is older than 26 hours ([runbook](../docs/runbooks/seq.md#backup)) |
| `studio` | On node4: WBSS Content Studio. The project's own `init.sh` and Compose file with ceilings from an override, the image built from Git under a BuildKit ceiling, a read-only deploy key, `studio-deploy` (backup, switch, check, and the way back) and `studio-acceptance`. The overlay guard lets only node1 reach its port (`overlay_guard_port_sources`); the role asserts the effective state of the running containers ([runbook](../docs/runbooks/studio.md)) |
| `studio_backup` | On node4: a nightly, encrypted, decrypted-again copy of Studio's data and keys, pushed to node3's drop box. node3's check (role `alerts`) fires when the newest data file is older than 26 hours |
| `pulse_agent` | HomeLab Pulse's collector on every node: systemd timers, a per-node token, SMART and Docker producers with their own accounts |
| `pulse_server` | On node4: Pulse's receiver and dashboard, built from the committed tree and tagged by its hash, overlay only. Asserts the publish addresses, the hidden ingest and that every node reports |
| `rabbitmq` | RabbitMQ 3.13 + management UI, on the overlay only, with an absolute memory cap |
| `gitea` | Gitea, pinned at 28.4.0 (planned; the live one is still 1.22.6): upgrade guard, a tar taken before the upgrade, hardening asserted back from `app.ini`, and an optional homelab-check drop-in. The old runner leaves with the upgrade; its replacement is the planned `ci_docker` role |
| `gitea_repos` | Planned, inert by default. Stage `org`: the two machine accounts (the deployer Bot and the provisioner) and the organisation with its read-only team. Stage `migrate` (Phase 1): migration of the repositories from GitHub, branch protection and verification that refs are identical; used only through `gitea-migrate.yml` |
| `ci_docker` | Planned, inert by default. A rootless Docker daemon for the account `ci` on node1-ci with per-uid cgroup limits, a GitHub runner for an organisation's private repositories (`ci_docker_github_org`), the `ci-base` image, the Gitea runner at organisation scope inside that daemon, a cleanup timer and `homelab-check` drop-in. Root writes nothing inside the account's tree: configuration and user units are root-owned under `/etc/ci-docker` and `/etc/systemd/user` |
| `ci_egress` | Planned, not applied. The egress guard of the CI account (iptables-nft `raw OUTPUT` by uid) and the proof that it started before the user manager. Included by `ci_docker`, not run on its own |
| `repo_sync_check` | Planned, inert by default. The divergence guard between GitHub and Gitea: token files under `/etc/homelab-repo-sync` (root only), a `homelab-check` drop-in on node4, state in `/var/lib/homelab-repo-sync` |
| `backup` | See [`backup`](#backup) below |
| `wifi_power_save` | On node4: Wi-Fi power saving off, bound to the interface. Asserts the live setting |
| `lan_address` | Pins the address a server already holds as static (netplan `90-homelab-lan.yaml`), because the router cannot reserve addresses. Moves the hand-written files it replaces aside as `*.pre-homelab` and installs `/usr/local/sbin/homelab-lan-rollback`, which puts them back. Applies under a dead-man timer that runs that script if the host stops answering, reconnects over the address from the controller, and asserts no DHCP lease, a static default route and the resolvers |
| `lxd_disabled` | On every node: empties the `lxd` group, masks the installer socket, disables the LXD snap (never one with instances). Asserts all |
| `restore_drill_schedule` | On node4: the monthly system timer that runs `restore-drill.yml` from `main` |
| `restore_drill` | Restores the newest archive into throwaway containers without a network, in a RAM mount, and checks every part ([runbook](../docs/runbooks/backup-restore.md)) |
| `persistent_session` | On node4: every interactive SSH login attaches to the tmux session `main`, which outlives the connection and looks like a plain terminal (no status bar, mouse left to the client). Asserts that logind does not kill it and that the running session shows no bar |

### `host_hardening`

- smartd;
- a hardware watchdog (iTCO, falling back to softdog), fed by systemd; the boot loader
  names the driver that owns the device;
- sysctls that panic on a lockup or an oops;
- Docker daemon settings: log rotation and `live-restore`, keeping the data root and
  image store dockerd runs on, and asserting that a restart keeps the store;
- Docker starts after `wg1`.

### `firewall`

- ufw default deny;
- SSH allowed only from the LAN and `wg1`, on the port `sshd -T` reports. The one exception is
  node4, open to any source until roadmap M4 (`inventory/group_vars/controller/firewall.yml`);
- `wg1` trusted only from the servers' range; the devices' range gets SSH alone;
- the **overlay guard**: a `raw`-table drop of overlay traffic that did not arrive on
  `wg1`, plus an `unreachable` route for the address range that collides with the ISP.

### `backup`

- runs nightly and writes an encrypted archive that it verifies itself;
- discovers the PostgreSQL primary and Redis master at run time, and dumps every database;
- archives what it can when a part fails, and then fails the run;
- copies the archive to node3.

## Conventions

- **Never `0.0.0.0`.** Services bind the overlay address, and roles that publish ports
  assert it.
- **Mount directories, not single files,** for anything that a service or `template`
  rewrites. A rename onto a single-file mount fails, or lands on an inode the container
  never sees.
- **Seed once, then let the service own the config** (Redis, Sentinel). Change tunables
  through the service's API.
- **Restart from a handler when a bind-mounted config changes.** `docker compose up -d`
  does not recreate the container for that.
- **Discover, don't assume.** The PostgreSQL primary and the Redis master are queried at
  run time.
- **Debugging traps:** [`docs/PROJECT-CONTEXT.md` §7](../docs/PROJECT-CONTEXT.md#7-traps-discovered-the-hard-way)
  lists the ones that cost real time.
