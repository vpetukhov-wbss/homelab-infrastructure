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

A rising counter is a source that tried and was dropped. To test the path, send a packet
with a listed source from a network namespace joined to the host by a veth pair
(`ip netns exec ... ping -I <listed address>`) and read the counter; a neutral source
must still be answered.

## Refresh the lists

~~~bash
python3 -I scripts/refresh-geoblock-lists.py     # RIPE NCC for Israel, Cato's PoP guide
git diff --stat ansible/roles/geoblock/files     # read it: a big change is a parse problem
~~~

Then commit and run the playbook. The script stops on an empty list or one that shrank
by half.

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
