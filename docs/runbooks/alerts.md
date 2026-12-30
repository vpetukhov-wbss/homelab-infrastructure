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
| PostgreSQL | the primary, found at run time | no standby streaming, or more than 64 MB behind |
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

Open problems on a node: `ls /var/lib/homelab-check/open/`. A problem stays open until its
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
