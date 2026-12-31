# Runbook — move the gateway to another machine

The gateway is Caddy (the public and the private edge), Vault, SFTP, RabbitMQ, a Redis Sentinel, the
nightly backup job and the `wg1` identity `10.44.0.1`. In the inventory it is `node1-gateway`, the
name of the role, not of a machine.

This moves the role from one machine to another **with its identity**: the LAN address
`192.168.0.101` (the router forwards TCP 443 and 80 and UDP 51821 to it), the `wg1` key, Vault's
data, Caddy's certificates, the SFTP files and host keys, the Sentinel's id, the visit counts and the
backup archives.
The router, DNS, the other nodes and the owner's devices are not changed. SSH to `10.44.0.1` then
meets the new machine's host key once; SFTP keeps its old one. RabbitMQ starts empty (it held no
queues or definitions of its own at the last check).

**Status:** run on 2026-12-29, from node1 (Lenovo) to node5 (Dell Latitude E6410): the Dell is the
gateway, the Lenovo was parked (cleaned for CI on 2026-12-31). The move play took 4 minutes and the converge 17; the public names
were down about 7 minutes (19:27 to 19:34 UTC). Every name and port answered as before, and the
SFTP host keys and certificates are the same. The first backup from the Dell, through its systemd unit,
and its copy on the stick were verified on 2026-12-30. Rolling back has not been tried.

## Machines

The git-ignored `inventory/local.yml` names the two machines, each with its own host-key alias and a
park address. `ansible_host` must be the address the machine has **now**; change it after each move.

| Name | Machine | Park address |
|---|---|---|
| `node1-lenovo` | Lenovo, the gateway until 2026-12-29 | `192.168.0.105` |
| `node5-gateway` | Dell Latitude E6410, the gateway since | `192.168.0.106` |

## Before

1. Prepare the new machine: `playbooks/gateway-stage.yml` (with `-i ../inventory/local.yml`). It
   ends by moving the machine to its park address: set that as `ansible_host` in `local.yml`.
   Then reboot it and check that it comes back with that address, its SSH port, the guard's
   routes, no sleep and Docker running.
2. New machine's BIOS: power on when AC returns ("Wake on AC").
3. The owner is at home: the USB stick moves by hand and Vault needs their unseal key.
4. Vault on the old machine is unsealed: the last backup takes its snapshot and fails without it.
5. The branch is committed (`pulse.yml` builds from the commit).
6. Not between 23:00 and 00:59 UTC (node3's exports, then the backup).
7. Dry-run what the converge applies to every machine, and read what would change outside the
   gateway (from `ansible/`):
   `for f in overlay fail2ban netconsole alerts sftp-mirror sentinels pulse; do ~/homelab/.venv/bin/ansible-playbook playbooks/$f.yml --check; done`.
   `sftp-mirror` and `sentinels` end with a failed wait in a dry run: the thing they wait for was
   not done. `sftp-mirror` also resets the mode of node3's mirror directory, which rsync sets back.

The public names and every private name are down from the start of step 1 below until `edge.yml`
finishes in step 2: about 7 minutes on 2026-12-29.

## Move

From `ansible/`:

```bash
P=~/homelab/.venv/bin/ansible-playbook

# 1. Quiesce, carry the state, park the old machine, give the new one the address.
$P -i ../inventory/hosts.yml -i ../inventory/local.yml playbooks/gateway-move.yml \
  -e gateway_from=node1-lenovo -e gateway_to=node5-gateway -e gateway_confirmed=true

# 2. Bring the services up from the repository (normal inventory).
$P playbooks/gateway-converge.yml
```

3. The owner unseals Vault, in their own terminal: `scripts/vault-unseal.sh`.
4. The owner moves the `HLBACKUP` stick from the old machine to the new one.
5. Back up from the new machine, and put the copies on the stick:

```bash
$P playbooks/backup.yml
$P playbooks/usb-backup.yml --limit node1-gateway
```

Until this step the new gateway has no backup timer, and the move has disabled the old one: a night in
between has no backup (the night of 2026-12-30 had none). `backup.yml` runs the script by hand, so
prove the units as well: `sudo systemctl start homelab-backup.service`, then
`homelab-usb-backup.service` and `homelab-usb-company.service`, and find the newest archive on the stick.

Then set `ansible_host` in `inventory/local.yml`: `node1-lenovo` `.105`, `node5-gateway` `.101`.

## Verify

- `scripts/probe-as-device.sh`: every service on `10.44.0.1` and every private name answers from a
  device's address.
- `edge.yml` (part of the converge) has already asked each public and private name along its path and
  that no private name answers on the public listener.
- `ssh -i ~/.ssh/homelab-controller -o HostKeyAlias=node1-gateway -p 2222 vpetukhov@192.168.0.101 hostname`
  names the new machine.
- Vault is unsealed and `systemctl --failed` is empty on the new machine.

## Roll back

**Since 2026-12-31 there is no way back to the Lenovo:** it was cleaned and is the CI machine
([ci-node](ci-node.md)). What follows is how it was possible before that.

The parked machine keeps its data: its containers, timers and services are stopped, `wg1` is masked
(the converge unmasks it) and it sits on its park address. Data written on the new machine after the
move (Vault secrets, SFTP files, messages) stays there unless it is copied back.

With `inventory/local.yml` naming the current addresses (if the new machine is dead, see below):

```bash
$P -i ../inventory/hosts.yml -i ../inventory/local.yml playbooks/gateway-move.yml \
  -e gateway_from=node5-gateway -e gateway_to=node1-lenovo -e gateway_confirmed=true \
  -e gateway_copy_state=false      # true only to carry newer data back from a healthy machine
# The old machine's SFTP files overwrite node3's mirror of the newer ones: keep that first.
~/homelab/.venv/bin/ansible node3-data -b -m command \
  -a 'cp -a /srv/homelab-sync/data/sftp-mirror /srv/homelab-sync/data/sftp-mirror.before-rollback'
$P playbooks/gateway-converge.yml
# Now the owner unseals Vault (the backup fails on a sealed one) and moves the stick back.
$P playbooks/backup.yml            # the move disabled the backup and USB timers
$P playbooks/usb-backup.yml --limit node1-gateway
```

### If the new machine is dead

The move play needs both machines. Power the new one off first, so that it cannot come back with
the address; then give the address back and pin the old machine's key under the role's name:

```bash
$P -i ../inventory/hosts.yml -i ../inventory/local.yml playbooks/lan.yml --limit node1-lenovo \
  -e lan_address=192.168.0.101/24 -e lan_address_move=true
ssh-keygen -R node1-gateway
ssh-keygen -F node1-lenovo | awk '!/^#/ { $1 = "node1-gateway"; print }' >> ~/.ssh/known_hosts
# node3's mirror may be the only copy of the SFTP files changed since the move: keep it.
~/homelab/.venv/bin/ansible node3-data -b -m command \
  -a 'cp -a /srv/homelab-sync/data/sftp-mirror /srv/homelab-sync/data/sftp-mirror.before-rollback'
$P playbooks/gateway-converge.yml
# Now the owner unseals Vault and moves the stick back.
$P playbooks/backup.yml
$P playbooks/usb-backup.yml --limit node1-gateway
```

The old machine has its data from the moment of the move.

## If the move stops half-way

See which machine holds `192.168.0.101` first. A network change that cannot be reached is undone by
its own timer after three minutes.

| Stopped | State | Recover |
|---|---|---|
| before "Stop everything that writes" | nothing changed | fix and run again |
| after it, before parking | old machine still on `.101`, containers stopped | `gateway-converge.yml`, then (Vault unsealed) `backup.yml` and `usb-backup.yml --limit node1-gateway` start everything again |
| old machine parked, new one not on `.101` | nobody holds `.101` | set `node1-lenovo` `ansible_host` to `.105`, then the command below, then the three of the row above |
| new machine on `.101`, converge failed | the move itself is done | fix and run `gateway-converge.yml` again, or roll back |

```bash
$P -i ../inventory/hosts.yml -i ../inventory/local.yml playbooks/lan.yml --limit node1-lenovo \
  -e lan_address=192.168.0.101/24 -e lan_address_move=true
```

The keys pinned as `node1-gateway` follow the machine right after it takes the address. If SSH
refuses the new machine under that name all the same, run the two `ssh-keygen` lines above with
`node5-gateway` in place of `node1-lenovo`.
