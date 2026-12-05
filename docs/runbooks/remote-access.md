# Runbook — remote access over WireGuard

**State:** working for the Windows laptop (`.11`) and the iPhone (`.13`) since 2026-12-05,
tested from outside the house. The Mac's (`.12`) key is in and its file is made, not yet
imported. node4's SSH on port 2345 is still forwarded.

A device peers with every node directly. No node forwards traffic, so each stays reachable
when another is down.

Devices have their own range, `10.44.1.0/24` (`wg_remote_cidr`): laptop `.11`, Mac `.12`,
iPhone `.13`. The servers' range `10.44.0.0/24` stays the servers' alone, so whatever
trusts it does not trust a device, and WireGuard accepts from a device only its own
address. Over the tunnel a device reaches:

- **SSH on every node**: ufw allows only that from the devices' range on `wg1`;
- **ping**, which ufw lets in everywhere;
- **every Docker-published overlay port** (Caddy, Gitea, Vault, Redis, RabbitMQ,
  PostgreSQL). Docker's DNAT bypasses ufw, so each service's own login decides. PostgreSQL
  refuses a device outright: `pg_hba` admits only `10.44.0.0/24`.

A lost device must therefore be removed at once. Fail2Ban does not exempt the devices'
range.

## 1. Router (once; done on 2026-12-04)

Forward UDP, external port to internal address and port:

| External | To | Port |
|---|---|---|
| 51821 | node1, 192.168.0.101 | 51821 |
| 51822 | node2, 192.168.0.28 | 51821 |
| 51823 | node3, 192.168.0.103 | 51821 |
| 51824 | node4, 192.168.0.35 | 51821 |

The router cannot reserve DHCP addresses, so each server keeps a fixed address of its
own (the `lan_address` role on node1–node3, NetworkManager on node4). The router's DHCP pool, .110–.254, holds
none of them, so a forward cannot point at the wrong machine. Nothing may forward
UDP 51820.

## 2. Linux or macOS

Install WireGuard (`sudo apt install wireguard-tools`, `brew install wireguard-tools`),
then run on the device itself:

~~~bash
scp -P 2345 '<user>@<home-address>:homelab-remote/*' .
sh make-wg-client.sh linux 10.44.1.11 <home-address>      # macOS: mac 10.44.1.12
~~~

It prints a public key. Only that goes to the controller. Start it on Linux with
`sudo install -m 600 hl-linux.conf /etc/wireguard/ && sudo wg-quick up hl-linux`, on macOS
by importing the file in the WireGuard app.

## 3. iPhone

On the Mac, `sh make-wg-client.sh iphone 10.44.1.13 <home-address>`, then
`qrencode -t ansiutf8 < hl-iphone.conf` and scan it in the WireGuard app. Nobody else may
see that screen: the QR holds the private key. Delete the file afterwards.

## 3b. From a Windows laptop (what ran on 2026-12-05)

The owner had only a Windows laptop at hand, so all three keys were made there with
`C:\Program Files\WireGuard\wg.exe` from WireGuard for Windows. For each device the
controller wrote `<device>-peers.txt` into `~/homelab-remote/` on node4: the device's
`Address` line and the `[Peer]` blocks of `peers.conf` with the home address filled in.
In PowerShell (not cmd), per device:

~~~powershell
$wg = "C:\Program Files\WireGuard\wg.exe"
$key = & $wg genkey
$key | & $wg pubkey | Set-Content mac.pub          # only this goes to the controller
@("[Interface]", "PrivateKey = $key") + (Get-Content mac-peers.txt) | Set-Content hl-mac.conf
~~~

The laptop imports its own file in the WireGuard app. Another device's file has to
travel: on 2026-12-05 it went by the owner's own e-mail, and the iPhone imported the
attachment (Share, WireGuard). Delete the e-mail and the folder once the device works.
Hand the owner one short `scp` and one script rather than a pasted block
([PROJECT-CONTEXT §7](../PROJECT-CONTEXT.md#7-traps-discovered-the-hard-way)).

## 4. Controller

Add each device to `wg_remote_peers` in `inventory/hosts.yml`
(see `inventory/hosts.example.yml`), then:

~~~bash
cd ~/Projects/homelab-infrastructure/ansible
~/homelab/.venv/bin/ansible-playbook playbooks/overlay.yml --check    # only wg1.conf changes
~/homelab/.venv/bin/ansible-playbook playbooks/overlay.yml
~~~

## 5. Verify from outside (mobile data, not the home Wi-Fi)

`ping 10.44.0.1` to `10.44.0.4`, `http://10.44.0.1/git/`, `ssh -p 2222 <user>@10.44.0.1`.
Expected: `nc -vz 10.44.0.2 22` connects; `nc -vz 10.44.0.2 9999`, like any port that is
neither SSH nor a published service, times out; `psql -h 10.44.0.2` ends in "no
pg_hba.conf entry".

On 2026-12-05 the laptop and the iPhone shook hands with all four nodes from outside the
house, and the iPhone's request reached Caddy on node1. It asked for `/git` without the
slash, which then fell through to the app host and returned 404. Since the same day
Caddy redirects `/git` to `/git/`.

At home the same tunnel should work: the router loops connections to its own public
address back into the LAN. That was tested over TCP from node1 on 2026-12-05; WireGuard's
UDP from inside the house is not tested yet.

## Remove a device

Delete its entry and run `overlay.yml`. The reload drops the peer on every node at once,
and the role fails if it is still live.
