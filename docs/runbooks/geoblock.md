# Runbook — geoblock (Israel and Cato Networks)

**What it does:** drops every packet from the listed source addresses on all four nodes,
before ufw and before Docker. Design and limits: [posture](../security/posture.md#geoblock-israel-and-cato-networks).

## Apply or update

~~~bash
cd ~/Projects/homelab-infrastructure/ansible
~/homelab/.venv/bin/ansible-playbook playbooks/geoblock.yml            # all four
~/homelab/.venv/bin/ansible-playbook playbooks/geoblock.yml --limit node1-gateway
~~~

The play refuses to load if a WireGuard peer's public address of that host is on a list.
On node4, whose SSH is the owner's only remote path, arm a rollback first
([firewall-with-rollback](firewall-with-rollback.md) step 1, with
`/usr/sbin/nft delete table inet homelab_geoblock` as the command).

## Check

~~~bash
sudo nft list table inet homelab_geoblock | grep counter     # packets/bytes per rule
systemctl is-active homelab-geoblock; systemctl is-enabled homelab-geoblock
~~~

A rising counter is a source that tried and was dropped (the path test below adds its own
packets to the counters). Test along the packet's path, on every node after a change:

~~~bash
cd ~/Projects/homelab-infrastructure/ansible
~/homelab/.venv/bin/ansible homelab -b -m script -a ../scripts/test-geoblock-path.sh
# Expect on each: "all 10 listed sources dropped, all 10 others answered"
~~~

A network namespace joined to the host by a veth pair sends one echo from each source that
must be dropped (its counter must rise by exactly one, and the address must be a member of the
set) and up to three from each that must be answered (the counters must stay still). The default
sources are the edges of the networks added on 2026-12-29; give others with `--drop ADDRESS`
and `--pass ADDRESS`. It leaves nothing behind. On 2026-12-29 a first run right after a reload
twice lost a single echo with no drop counted (node3, node1), and a rerun passed: hence the three
tries for a source that must be answered.

## Refresh the lists

~~~bash
python3 -I scripts/refresh-geoblock-lists.py     # both; or give `il` or `cato`
git diff --stat ansible/roles/geoblock/files     # read it: a big change is a parse problem
~~~

| File | Source |
|---|---|
| `il-v4.txt`, `il-v6.txt` | the RIPE NCC registry's delegations for Israel |
| `cato-v4.txt` | Cato's Production PoP Guide: the section of ranges it owns and every range or address of its per-PoP table |
| `cato-bgp-v4.txt` | what AS13150 and AS138627 announce in BGP (RIPEstat's announced prefixes) and the guide does not list |

Both Cato files make the one set `cato_v4`. Then commit, run the playbook (node4 with its
rollback armed) and the path test on every node. The script stops on an empty list, one that
shrank by half, a block wider than a /16, or fewer than 100 announced prefixes (262 + 5 on
2026-12-29).

## Allow a source again

Take the range out of `ansible/roles/geoblock/files/*.txt` (the script would put an
Israeli range back; to keep an exception, give the script an exclusion first) and run the
playbook. For a quick, temporary exception on one host:

~~~bash
sudo nft insert rule inet homelab_geoblock prerouting ip saddr 203.0.113.0/24 accept   # example, undone by a reload
~~~

The rule goes to the top of the chain, so it is read before the lists. Do not use
`nft add element`: that puts the range on the blocked list. (An element already covered
by a larger listed block cannot be removed on its own.)

## Rollback

~~~bash
sudo systemctl disable --now homelab-geoblock     # drops the table; stays off after a reboot
~~~

Re-enable with `sudo systemctl enable --now homelab-geoblock`.
