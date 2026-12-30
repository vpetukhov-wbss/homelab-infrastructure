# Runbook: alerts

**State:** deployed on all four machines on 2026-12-04 (role `alerts`, `playbooks/alerts.yml`).
Messages reach ntfy.sh. On 2026-12-05 a test message sent from node4 arrived on the
owner's iPhone. The alerts provoked on 2026-12-04 were sent before the phone subscribed.

This is the stopgap of plan R2. HomeLab Pulse replaces it once it can send the same alerts
(roadmap M5).

## How it works

`homelab-check.timer` runs `/usr/local/sbin/homelab-check` on every node every five minutes,
and three minutes after boot. Each check records a problem. A **new** problem sends one
message, and a problem that is **gone** sends one "recovered" message. Nothing is sent while
the state stays the same. If a message cannot be sent (no Internet), it is retried on the
next run, and the run fails.

Messages go to one ntfy topic on `https://ntfy.sh`. The topic name is the only secret:
whoever knows it can read and post. It lives in ansible-vault as `vault_ntfy_topic`
(`inventory/group_vars/homelab/db_secrets.yml`). On each node it is only in
`/etc/homelab-alerts/ntfy.env` (root, 0600). Messages carry host names, unit names and
numbers, never a path in a home directory, a journal line or a user name.

| Check | Where | Problem when |
|---|---|---|
| New boot | every node | the boot ID changed; the message names the time of the last journal line before it, so a freeze shows as a gap |
| Failed unit | every node | `systemctl --failed` lists it |
| Container | every node | a container with a restart policy is not running, or its health check says unhealthy |
| Root filesystem | every node | above 80 % |
| SMART | every node | the verdict is not PASSED, or reallocated (5) or pending (197) sectors above 0 |
| `wg1` | every node | no handshake with a server for 3 minutes, or `wg1` down. This is how a dead node is reported: by the others. The owner's devices are left out |
| PostgreSQL | the primary, found at run time | no standby streaming, or more than 64 MB behind, or (key `pg:replay-lag`, planned, not yet applied) the standby's `replay_lag` above 30 s: bytes are blind on a small database |
| Redis, Sentinel | the master, found at run time | no replica online, or more than 10 s behind (from the master's `INFO`); `SENTINEL CKQUORUM` not OK |
| Vault | node1 | sealed, or not answering |
| Tang | node1, where automatic unsealing is installed | a Tang server (node3, node4) does not answer |
| Backup age | node1; node3 | the newest archive (node1), copy or export (node3) older than 26 h |
| Seq copy age | node3, only where the Seq secrets exist (`vault_seq_secret_key` is defined) | the newest `seq-config-*.seqbac.enc` in `/srv/company-backups` older than 26 h |
| Studio copy age | node3, only once Content Studio is switched on (`deploy_studio_enabled`) | the newest `studio-data-*.tar.enc` in `/srv/company-backups` older than 26 h. The container check also covers Studio's two containers; one that falls inside the few seconds of the app's nightly pause (about 23:00 UTC) is reported as **paused**, and then as recovered ([studio](studio.md#backup)) |

**Not covered:** silence from the whole house (power, Internet). That needs an outside
heartbeat such as healthchecks.io, which the owner has not decided on (plan R2.1).

Cost: a shell script every five minutes. On the data nodes it runs a few `docker exec`
calls, well under a second of CPU. No resident memory; the state is a few small files in
`/var/lib/homelab-check`.

## Drop-ins (planned, not yet applied)

A role can add its own checks without editing `homelab-check`: it installs a file in
`/etc/homelab-check.d/`. The loader (role `alerts`, template `homelab-check.sh.j2`, section
"Drop-ins") runs them just before "Send what changed", so they use the same open/recovered
state, the same sender and the same retry as the built-in checks.

**Protocol.**

- The directory `/etc/homelab-check.d` is root:root 0700. A drop-in is a regular file
  `<name>.sh`, owned by root, never group- or other-writable (installed 0700). A symlink,
  another owner, a writable file or a writable directory is refused: the loader does not run
  it and raises `dropin:<name>` (or `dropin:dir`).
- It runs as `bash <file>` in a subprocess (never sourced) with an empty environment
  (`PATH`, `HOME`, `LC_ALL` only), stdin `/dev/null` and stderr discarded. It cannot change
  the loader's variables or state.
- It prints zero or more lines `KEY|MESSAGE` on stdout. `KEY` matches
  `^[A-Za-z0-9._:@-]{1,64}$` (and is not only dots). The same key is the same problem: one
  alert while it stays, one "recovered" when it stops being printed. `MESSAGE` is one line of
  plain text without secrets. The loader keeps printable ASCII only, cuts a message at 300
  characters, and passes it to the sender as an argument, never through a shell.
- The exit status is ignored when it printed something. Exit non-zero with no output raises
  `dropin:<name>`. A drop-in that cannot decide must say so with its own `<ns>:probe` key,
  never print nothing silently.
- Limits, all role defaults in `alerts` (`alerts_dropin_*`): 60 s per drop-in, 150 s for all
  of them together (the service allows `TimeoutStartSec=240` and the built-in checks take
  seconds; the rest is the sender's retries), 64 KiB of output (the same cap applies to any
  file the drop-in writes), 20 lines per drop-in. A drop-in that hangs is killed with its
  children; one that floods is ignored; later drop-ins still run. When the budget is spent
  the remaining ones are skipped with a message.
- A drop-in that fails as a whole (timeout, flood, refused, silent non-zero exit) keeps its
  previous problems open: a hang is not reported as "recovered" and then "again".
  A drop-in that is removed recovers its problems normally.

**Who installs what.**

| File | Role | Status |
|---|---|---|
| `gitea.sh` | `gitea` (`tasks/monitoring.yml`, only when `gitea_monitor_enabled: true`) | planned, not applied |
| `ci-docker.sh`, `ci-egress.sh`, `exports.sh` | `ci_docker`, `ci_egress`, the exports role | planned, not applied (each is installed by its own role's stage: `ci_docker`, `ci_egress`, `node_exports`) |

Each role creates the directory itself (`file: state=directory mode=0700`); the `alerts` role
owns the loader and creates it too.

**Test one.**

~~~bash
sudo bash /etc/homelab-check.d/gitea.sh          # what it prints now; no output = healthy
sudo systemctl start homelab-check               # the real path: loader, state, sender
sudo ls /var/lib/homelab-check/open/ /var/lib/homelab-check/dropin/   # the state directory is root 0700
~~~

Offline, in the repository (no root, no network beyond 127.0.0.1):
`scripts/test-homelab-check-dropins.sh` (the loader: timeouts, floods, permissions,
metacharacters, recovery) and `scripts/test-gitea-check-dropin.sh` (the Gitea checks against
fixture databases in the 1.22 and 28.x shapes, including a database locked by a writer).
The loader test renders the role template with sandbox paths and proves that the render
differs from the production one only in those variables. Not covered offline: the owner
check of a drop-in file (needs root); the real node.

**Add one.** Write `templates/homelab-check-<role>.sh.j2` that prints `KEY|MESSAGE` lines
under a namespace of its own (`<ns>:<what>`), install it with `ansible.builtin.template`
(root, 0700, `validate: bash -n %s`) after creating the directory, assert its mode and run
it once. Keep thresholds as role defaults. Read state read-only, set your own short
timeouts, and test it with a fixture.

## What goes live with the next `site.yml`

The loader itself is not staged. The next normal `site.yml` run replaces
`/usr/local/sbin/homelab-check` and `homelab-alert` and creates `/etc/homelab-check.d/` on all
four nodes (the dry run shows changed=2 per node). Only the drop-ins are staged: each is
installed by its own role when that role's stage runs. The template task refuses a loader that
fails `bash -n` before it replaces the live file, but `bash -n` proves syntax only. To limit the
blast radius, roll the loader out to one node first and look at it before the rest:

~~~bash
cd ansible && ansible-playbook playbooks/alerts.yml --limit node4-laptop
sudo systemctl start homelab-check && journalctl -u homelab-check -n 20 --no-pager   # on that node
ansible-playbook playbooks/alerts.yml --limit 'homelab:!node4-laptop'
~~~

## Gitea and CI alerts (planned, not applied)

All come from `/etc/homelab-check.d/gitea.sh` on node3 (role `gitea`). Thresholds are role
variables (`gitea_monitor_*`) with the starting values below; they are to be tuned against
a measured baseline. Nothing here is deployed.

| Key | Problem when | Variable, default |
|---|---|---|
| `gitea:health` | `/api/healthz` on the overlay address does not answer 200 (two tries, 5 s apart) | `gitea_monitor_health_url` |
| `ci:runner-offline` | at least one non-deleted, non-disabled runner row exists and none was seen in the last 2 min. No rows: no alert | `gitea_monitor_runner_offline` (**false** until the new runner is registered), `gitea_monitor_runner_online_s: 120` |
| `ci:queue` | the oldest job waiting for a runner (status 5) is older than 15 min | `gitea_monitor_queue_max_min: 15` |
| `ci:failures` | at least 5 of the newest 10 finished jobs (success, failure, cancelled) of the last hour failed | `gitea_monitor_failures_min: 5`, `_sample: 10`, `_window_s: 3600` |
| `gitea:probe` | the database file or schema cannot be read, a table or column is missing, or a job has a status outside 0-9. The state checks above are then not trustworthy | none |
| `pg:standby` | the PostgreSQL primary: no standby is streaming (built-in check, role `alerts`, deployed; the existing `pg:lag` covers bytes behind) | none |
| `exports:probe` | node3: the published export set is missing or unreadable, or `EXPORT_STATS` holds no readable `gitea_dump_seconds` (drop-in `exports.sh`, role `node_exports`; planned, not applied). The drop-in is installed only after the first run of the new exporter, so it does not fire before `EXPORT_STATS` exists | none |
| `pg:replay-lag` | the PostgreSQL primary: standby `replay_lag` above 30 s (built-in check, role `alerts`) | `alerts_max_pg_replay_lag_s: 30` |

Why `gitea_monitor_runner_offline` is off by default: node3 holds two rows of the old
`act_runner` (kept until the Gitea upgrade removes the container and a later step deletes the
rows), so an enabled check would alert from the upgrade until then. Turn it on when the new
runner is registered.

The state checks read Gitea's SQLite file read-only (`mode=ro`, `PRAGMA query_only`, 2 s
lock wait, 5 s hard deadline) and never the API: its runner and job listings need an
organisation owner's token. Status numbers (Gitea 28.4.0, `models/actions/status.go`):
1 success, 2 failure, 3 cancelled, 4 skipped, 5 waiting for a runner, 6 running, 7 blocked,
8 cancelling, 9 pending (its needs are unfinished). 1.22.6 has 0-7 only. A drop-in cannot
open the database while another process holds an exclusive lock: it then reports
`gitea:probe` after about 3 s instead of waiting.

## Runtime budget

The check runs every five minutes under `TimeoutStartSec=240`. Built-in checks take a few
seconds (a few `docker exec`); drop-ins are bounded to 150 s in total. Sending is last: each
message is one `curl` of at most 20 s with two retries. A run that nears the limit is a
sign to lower `alerts_dropin_budget_s`, not to raise the service timeout.

## Subscribe (owner, once per device)

1. Install the **ntfy** app (iPhone: App Store; Android: F-Droid or Play).
2. Read the topic **in your own terminal on node4, not in a chat** (and not with `!`):

   ~~~bash
   cd ~/Projects/homelab-infrastructure/ansible
   ~/homelab/.venv/bin/ansible-vault view ../inventory/group_vars/homelab/db_secrets.yml | grep ntfy
   ~~~

3. In the app: **+**, type the topic (server `ntfy.sh`, the default), **Subscribe**.
4. Test it from any node: `sudo homelab-alert test "it works"`. The phone shows it within
   seconds.

## What to do with an alert

| Alert | First step |
|---|---|
| `nodeX booted` without a planned reboot | `journalctl -t netconsole-nodeX` on node3 (node1, node2), then [node-restart](node-restart.md) |
| `no wg1 handshake with nodeX` from two or more nodes | nodeX is down or off the network: [node-restart](node-restart.md) |
| `Vault is sealed` | [vault-init](vault-init.md), unseal |
| `the Tang server ... does not answer` | On that node: `systemctl status tangd.socket`. Vault still unseals itself while the other one answers |
| backup, copy or export too old | `systemctl status homelab-backup` (node1), `homelab-exports` (node3); [backup-restore](backup-restore.md). Seq's copy: `systemctl status seq-backup` on node4, then [backup-restore](backup-restore.md#seq) |
| PostgreSQL or Redis | [postgres-promotion](postgres-promotion.md), [redis-failover-and-reboots](redis-failover-and-reboots.md) |
| SMART | Plan a disk replacement now; check that the latest backup is complete |

Open problems on a node: `sudo ls /var/lib/homelab-check/open/`. A problem stays open until its
cause is gone; there is nothing to acknowledge.

## Test a check

The thresholds can be lowered for one run. The next normal run sends "recovered":

~~~bash
sudo MAX_DISK_PCT=0 homelab-check          # also MAX_BACKUP_HOURS=-1, MAX_WG_AGE=-1,
sudo systemctl start homelab-check         # MAX_PG_LAG_MB=-1, MAX_REDIS_LAG=-1, MAX_SMART_BAD=-1
~~~

Tested on 2026-12-04. Each of these sent one alert and one recovery:

- root filesystem, SMART sectors, PostgreSQL lag, backup age on node1, copy and export age
  on node3, and Redis lag, through lowered thresholds;
- a new boot (a fake boot ID), a failed unit (`systemd-run /bin/false`), a stopped
  container with a restart policy, and `wg1` to every server, on node4.

Two real problems were sent at once: Vault sealed on node1, and node3's
`systemd-networkd-wait-online` failure (plan R5.1).

Not provoked: SMART not PASSED, no standby streaming, no Redis replica online, Sentinel
quorum lost, Vault not answering, `wg1` down, a container unhealthy. Each would need a
real fault. The Seq copy check (2026-12-15) and the Studio copy check (2026-12-22) are not in the tests above, and
an alert from either has not been verified; the Studio one was installed with no problem open (the newest
copy was that day's).

## Rotate the topic

Generate a new name into `db_secrets.yml` (command in `inventory/secrets.example.yml`), run
`playbooks/alerts.yml`, and subscribe every device again. The old topic stays readable on
ntfy.sh for its cache time (12 hours).
