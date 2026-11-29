# Runbook — a node restarted on its own

**When:** a node's uptime is lower than expected, or it was away for a while. node1 did
this on 2026-11-26 and Vault stayed sealed for two days before anyone noticed. Nothing
alerts yet.

## 1. What happened

On the node:

~~~bash
uptime -s
journalctl --list-boots | tail -3
journalctl -b -1 -n 50 --no-pager          # a clean shutdown says so at the end
last -x -F reboot shutdown | head -5
cat /sys/class/watchdog/watchdog0/bootstatus
ls /sys/fs/pstore                          # a kernel panic leaves a record here
~~~

A journal that stops on routine lines, with no shutdown record, means a hang, a reset or a
power cut. `bootstatus` 0 does not rule the watchdog out.

## 2. Are the controls back?

~~~bash
sudo iptables -t raw -S HOMELAB-OVERLAY-GUARD
ip route show type unreachable             # 10.44.0.0/24 metric 4000
sudo ufw status | head -3
sudo fail2ban-client status sshd
sudo wg show wg1 latest-handshakes         # every peer recent
cat /sys/class/watchdog/watchdog0/state    # active
systemctl --failed
sudo docker ps -a                          # every container Up
~~~

If Docker lists no containers, **do not recreate them**. Check `docker info` and
`/etc/docker/daemon.json` first: dockerd may have started on the other image store while
the old processes still run (`PROJECT-CONTEXT.md` §7).

## 3. The services of that node

| Node | Check |
|---|---|
| node1 | `docker exec vault vault status -address=https://127.0.0.1:8200 -ca-cert=/vault/tls/vault.crt`. It is sealed after every restart: the owner unseals it ([vault-init](vault-init.md)). RabbitMQ `rabbitmq-diagnostics -q check_running`; `systemctl list-timers homelab-backup.timer`; `lsyncd` active |
| node2, node3 | PostgreSQL standby `streaming`, Redis role and link, `SENTINEL CKQUORUM` ([redis-failover](redis-failover-and-reboots.md)). Do not promote PostgreSQL because a node is late |
| node3 | Gitea `/api/healthz`; `systemctl list-timers homelab-exports.timer` |
| node4 | the tmux session is gone: `claude --continue`; `systemctl --user list-timers` |

If node2 or node3 was away, a Redis failover may have happened. That is normal; do not
move the master back without a reason.

## 4. Record it

Add the time, what the journal showed, what came back by itself and what did not to
`PROJECT-CONTEXT.md` §8.
