# Runbook: the CI egress guard and the Caddy lock

> **2026-12-29: the CI machine is node1-ci (the Lenovo that carried the gateway), not node3.** Where
> this runbook says node3, read node1-ci, and the Caddy lock is `edge_git_only_hosts: [node1-ci]` on the
> gateway (`node1-gateway`, now the Dell). Gitea stays on node3. Facts measured on node3 are node3's.
> The order of work is in [ci-node](ci-node.md).

**Status: applied on node1-ci on 2026-12-31** ([ci-node](ci-node.md)) and checked from inside containers; the full in-job matrix has not run, so the `UNVERIFIED` marks below stay, and where they say node3 read node1-ci. The role (`ansible/roles/ci_egress`), the tests and this
page are written and tested offline (Gitea migration, Phase 0, plan step 0.4). Every statement about live behaviour below is marked
`UNVERIFIED (gate: 0.4д)` until the lead has run the in-job matrix (step 0.4д of the plan)
and recorded the result here.

What was proven offline: the rule set, the script's behaviour and its failure modes in a
throwaway network namespace on node4 (`scripts/test-ci-egress-rules.sh`), the owner match and
the crafted-loopback property with a real `slirp4netns` 1.3.3 under the guarded uid
(`scripts/test-ci-egress-slirp.sh`; node3 runs 1.0.1, so that is evidence, not proof), and the Caddy
lock's matcher semantics on the pinned Caddy build (see "The Caddy lock"). What was not:
anything that needs the rootless daemon, a reboot of node3, or the real node1.

## What it protects, and why it sits where it does

CI jobs will run in a rootless Docker daemon owned by the account `ci` (uid 1200) on node3.
Job code is root inside a user namespace and nothing more than uid `ci` outside it. The
databases, Redis, Vault, RabbitMQ, SSH on every node and the router must stay out of its
reach, while the job may reach the Internet, the DNS stub and the Gitea name on Caddy.

A job's traffic never passes through Docker's chains: with rootlesskit and slirp4netns the
job lives in its own network namespace, and every outbound connection is re-made by a
**host-side socket owned by uid `ci`** (slirp4netns runs as `ci`). So `DOCKER-USER` and the
FORWARD chain never see it, and ufw's INPUT rules do not apply. The only place that sees
every such connection is **`iptables -t raw OUTPUT` with `-m owner --uid-owner <uid>`**.
That the owner match catches slirp4netns' sockets is the central assumption that nothing
offline can prove: `UNVERIFIED (gate: 0.4д)`.

The same reasoning decides the table: `raw` is evaluated before connection tracking and NAT,
so no NAT rule (Docker's, or anything later) can change what the guard sees, and the
existing `HOMELAB-OVERLAY-GUARD` already lives in `raw` on these nodes.

## The rules

Chain `HOMELAB-CI-EGRESS` in `raw` (iptables-nft), one jump as **rule 1** of `raw OUTPUT`:
`-m owner --uid-owner 1200 -j HOMELAB-CI-EGRESS`. The text below is what `iptables -S`
prints; the template `ansible/roles/ci_egress/templates/chain-rules.j2` is the single source,
and both the script and the role's assertion are generated from it.

| # | Rule | Why |
|---|---|---|
| 1 | `-d 127.0.0.53/32 -p udp --dport 53 -j RETURN` | DNS: slirp4netns forwards the job's resolver (10.0.2.3) to the host's `resolv.conf`, which is the systemd-resolved stub |
| 2 | `-d 127.0.0.53/32 -p tcp --dport 53 -j RETURN` | the same over TCP (large answers) |
| 3 | `-d <Caddy overlay IP>/32 -p tcp --dport 443 -j RETURN` | Gitea is `git.<names>` behind Caddy on the edge node. **Only safe together with the Caddy lock**, because that Caddy also fronts Vault, RabbitMQ, the Bulgaria archive and the company admin |
| 4 | `-d 127.0.0.0/8 -j DROP` | everything on the node's loopback (Gitea, Redis and PostgreSQL ports published on loopback, sshd) except the stub above |
| 5 | `-d 10.0.0.0/8 -j DROP` | the overlay 10.44.0.0/24 and everything else in 10/8 (the ISP's range overlaps it) |
| 6 | `-d 172.16.0.0/12 -j DROP` | the root Docker daemon's bridges 172.17-172.21 (PostgreSQL replica, Redis, Gitea, nginx are reachable there directly, with no DNAT, ufw or DOCKER-USER in the way) |
| 7 | `-d 192.168.0.0/16 -j DROP` | the LAN: the router, the other nodes' LAN addresses, other subscribers' leaked traffic |
| 8 | `-d 169.254.0.0/16 -j DROP` | link-local, cloud-metadata-style addresses |
| 9 | `-d 100.64.0.0/10 -j DROP` | carrier-grade NAT, ISP-internal |
| 10 | `-d 0.0.0.0/8 -j DROP` | "this network" |
| 11 | `-d 224.0.0.0/3 -j DROP` | multicast, class E and the limited broadcast 255.255.255.255 |
| 12 | `-j RETURN` | the rest is the Internet (a later tightening to tcp 80/443 is a plan option, not done) |

No DROP names a protocol, so UDP and ICMP are covered (jobs can ping through ICMP datagram
sockets when `net.ipv4.ping_group_range` allows it). IPv6: node3 has no global IPv6, so the
guard is a plain `ip6tables -t raw OUTPUT -m owner --uid-owner 1200 -j DROP` (no chain),
as insurance.

### What the ranges still do not cover (read this before trusting it)

* **The router's WAN address looks like the Internet.** A job can connect to the home's
  public address and, if the router hairpins, reach whatever the router forwards (Caddy's
  public listener, node4's SSH on 2345). That is the exposure the Internet already has; the
  guard does not shrink it. Known limit.
* **The Internet is open.** A job can send repository code anywhere (exfiltration), which is
  accepted for the owner's own repositories. Tightening to a host allow-list is future work.
* **Other non-RFC1918 addresses on the LAN segment** (ISP equipment, another subscriber's
  public addresses leaking onto the segment) are "Internet" to the guard. The role fails if
  any IPv4 address of node3 itself lies outside the dropped ranges, so the node's own
  addresses can never be a hole; neighbours' addresses cannot be enumerated.
* **Only uid `ci` is filtered.** A path that leaves with another uid is not covered: a root
  helper, another account, the root Docker daemon's containers. Nothing of a job reaches
  those by itself (the job is `ci` outside its namespace, `ci` has no groups, a 0700 home and
  no sudo); the alert on processes and listeners of `ci` (WP-A) watches the account.
* **Unix sockets and abstract sockets are not network traffic** for this filter; their
  permissions decide.
* **0.0.0.0/8 (other than the address 0.0.0.0 itself, which the kernel turns into
  loopback), 240.0.0.0/4 and 255.255.255.255** are refused by the kernel's routing before the
  OUTPUT hook. The rules exist, but no counter can show them working.
* **The resolver is part of the guard.** The guard allows exactly one resolver, the stub
  `127.0.0.53`; slirp4netns forwards job DNS (10.0.2.3) to the FIRST nameserver of the host's
  `/etc/resolv.conf`. If that ever names a LAN or router address (a netplan DNS change, the
  resolved stub disabled), job DNS is dropped by the private-range rules and CI fails closed.
  The role asserts the first nameserver is `ci_egress_dns_stub` on every run, and the
  `ci:dns` key of the drop-in alerts on it. The fix is to change the guard on purpose (the
  default, this page), never to widen it to make DNS work. `UNVERIFIED (gate: 0.4д)`: that
  slirp4netns 1.0.1 on node3 forwards to the first nameserver of the host file.
* **DNS:** names resolve through the stub for any name, including private ones (a job can
  learn that `vault.<names>` is 10.44.0.1; it still cannot connect). DNS is also an
  exfiltration channel, like everything on the open Internet.
* **The guard is host-side only.** It does not stop one job from attacking another job's
  container inside the rootless daemon, or the daemon's own socket.
* **A flush by hand opens the traffic** until the next recheck (at most about a minute).

## Boot order: why the guard exists before the first `ci` process

The only way a `ci` process exists at boot is its **lingering user manager**,
`user@1200.service`, which systemd-logind starts (nobody logs in as `ci`; the account has
`nologin`). Two things bind that unit to the guard:

1. `homelab-ci-egress.service` has `Before=user@1200.service user-runtime-dir@1200.service`.
2. The drop-in `/etc/systemd/system/user@1200.service.d/10-egress.conf` has
   `Requires=` and `After=homelab-ci-egress.service`.

`After=` orders the start. `Requires=` means that when the guard fails, or is stopped, the
user manager (and so the rootless daemon, the runner and every job under it) fails or stops
and does not start: no guard, no daemon. The guard has no `ExecStop` that removes rules: the
rules must outlive the daemon. Stopping the unit stops `user@1200`; it leaves the rules.
The guard needs no network, so it does not wait for `network-pre.target`; the default
dependencies put it after `sysinit.target`, where `systemd-modules-load` has already loaded
`xt_owner` (persisted in `/etc/modules-load.d/homelab-ci-egress.conf`; the script also
`modprobe`s it).

Two traps that follow:

* **A restart of the guard unit restarts `user@1200`** (and kills the daemon and the jobs)
  because of `Requires=`. Re-apply with `systemctl reload homelab-ci-egress` or
  `homelab-ci-egress apply`, never `restart`. The one-minute recheck calls the script, not
  the unit, for this reason.
* The reboot proof compares the guard's `ActiveEnterTimestampMonotonic` with the user
  manager's `ExecMainStartTimestampMonotonic` of the **same boot**; a manual restart of the
  guard after boot moves its timestamp and the proof will (correctly) not pass until the
  next reboot.

`UNVERIFIED (gate: 0.4д, node3 reboot)`: the ordering is derived from systemd's semantics and
`systemd-analyze verify` (clean, no ordering cycle with the real `user@.service` on node4),
not yet observed on node3.

## The guard script

`/usr/local/sbin/homelab-ci-egress` (root; generated from the role's template):

| Command | Does |
|---|---|
| `apply` | verifies `id -u ci` equals the configured uid; if the live state is not exactly expected: loads the chain in **one `iptables-restore --noflush` transaction** (create, flush, refill: no moment with an empty or half-filled chain), **then** makes the jump rule 1 (deleting duplicates), and the v6 DROP; then re-checks. When everything is already right it prints "nothing changed" and does not touch the packet counters |
| `check` | silent, exit 0, only if the chain equals the expected text exactly, there is exactly one jump in the whole raw table and it is rule 1 of OUTPUT, the v6 DROP is rule 1 of `ip6tables raw OUTPUT`; otherwise one line with the reason, exit 1 |
| `status` | the rules with packet and byte counters (the matrix test reads them) |
| `recheck` | `check`; if broken, re-`apply` and alert (below). Does nothing while the guard unit is not active (a deliberate rollback) |
| `remove` | deletes the jump(s) and the chain, v4 and v6. **Refuses** while `user@1200.service` is active or any process runs as uid 1200 or in its subuid range. The override is named `--force-remove-while-ci-is-running`: it leaves the jobs' traffic unfiltered |

A failed `iptables-restore` leaves the previous chain in place and `apply` exits non-zero
(the unit then fails, and so would `user@1200`). The offline test proves this with a failing
`iptables-restore`.

### The one-minute recheck

`homelab-ci-egress-check.timer` (3 minutes after boot, then every minute) runs
`homelab-ci-egress recheck`. A broken guard is re-applied; an alert goes out through
`/usr/local/sbin/homelab-alert` (ntfy) at most once per 15 minutes
(`ci_egress_alert_min_interval`); while a repair keeps failing there is one urgent alert and an
incident marker in `/var/lib/homelab-ci/guard-incident`, then silence until it recovers.
Its own failure modes: `iptables -w` waits for the xtables lock, so a stuck lock makes the
run hang until systemd's 150 s timeout (the next minute's run does not start while one is
running); if the alert command is missing or ntfy is down the guard is still repaired and
the journal says so; a deliberate rollback (guard unit stopped) is left alone, and the
`homelab-check` drop-in reports the unit as not active.

### `ci:guard` in `homelab-check`

The role installs `/etc/homelab-check.d/ci-egress.sh` (root, 0700; contract K3). It prints
`ci:guard|...` when `homelab-ci-egress check` fails or the unit is not active, and
`ci:guard-probe|...` when it cannot find out (script missing, timeout), and `ci:dns|...` when
the host's first nameserver is not the stub the guard allows (see "The resolver is part of the
guard"). Independent of the timer: the alerts role runs it every five minutes.

## Applying it (plan step 0.4b), with a rollback timer

Prerequisites: the account `ci` exists with uid 1200 (WP-A, stage `base`, runs before the
guard in the same play), the real inventory defines `gitea_org`, and the owner has said
„приложи ci на node3“. Nothing runs as `ci` yet and no Actions are enabled on any repository,
so applying the guard cannot cut off anything that works today.

Order, and why:

1. **Caddy lock first (node1), under a rollback timer.** The guard's rule 3 trusts Caddy:443
   only because the lock closes every name but `git`.
   Set `edge_git_only_hosts` in the inventory (not only with `-e`) before applying the guard:
   the `ci_egress` role **asserts** that the edge hosts' `edge_git_only_hosts` names this host
   whenever `ci_egress_allow_tcp` reaches an edge overlay address, and fails otherwise (override
   `ci_egress_allow_without_caddy_lock=true` exists and is a loud, deliberate exception). That
   checks the configuration only; the live proof is the lock test below and the matrix (0.4д).
2. **Before the first real apply, run the offline test on node3 itself**
   (`sudo bash scripts/test-ci-egress-rules.sh`; it needs only `ip`, `setpriv`, `ping` and
   python3 with jinja2, and works in a throwaway namespace). node3 has iptables 1.8.7, the
   test so far ran on a newer iptables-nft: the atomic `--noflush` restore and the exact
   `iptables -S` text are where they could differ, and a mismatch would make `check` fail
   for ever. `UNVERIFIED (gate: 0.4б)` until it has run there.
3. **Then the guard (node3)** as part of `ci.yml` stage `base`.
4. Rootless daemon, then the reboot (0.4г), then the matrix (0.4д).

If the lock test in step 1 fails, do **not** apply the guard with the default allow list
(remove the Caddy entry from `ci_egress_allow_tcp` instead: jobs then have no Gitea access,
which is the safe failure).

### 1. The Caddy lock on node1

The edge role renders the lock only when `edge_git_only_hosts` is non-empty (default `[]`:
the Caddyfile is byte-identical to the one before this change; verified by rendering both
against the real inventory and comparing). Caddy runs with `admin off`, so applying means
`docker restart caddy`: **every name behind this Caddy is down for a few seconds, the public
site included.** Do it in a quiet moment.

Back up and arm the timer on node1 (adapted from `firewall-with-rollback.md`):

~~~bash
S=/home/<ansible_user>/stacks/edge
sudo cp -p $S/Caddyfile $S/Caddyfile.pre-git-lock
sudo systemd-run --unit=homelab-caddy-rollback --on-active=15min /bin/sh -c \
  "cp -p $S/Caddyfile.pre-git-lock $S/Caddyfile && docker restart caddy"
systemctl list-timers homelab-caddy-rollback.timer     # expect one timer, ~15 min left
~~~

The timer puts the previous Caddyfile back and restarts Caddy; it does not survive a reboot
of node1. Then, from the controller:

~~~bash
cd ~/Projects/homelab-infrastructure/ansible
V=~/homelab/.venv/bin
$V/ansible-playbook playbooks/edge.yml --limit node1-gateway -e '{"edge_git_only_hosts":["node1-ci"]}' --check --diff
$V/ansible-playbook playbooks/edge.yml --limit node1-gateway -e '{"edge_git_only_hosts":["node1-ci"]}'
~~~

The role validates the new file with the real Caddy build before replacing the old one. To
keep the lock, set `edge_git_only_hosts: [node1-ci]` in the (git-ignored) inventory for
node1; passing it with `-e` applies it once and the next plain run would remove it.

Test from **node3** (the lock decides on the source address, so no job is needed; any shell
on node3 has that source). `<names>` is the inventory's `homelab_names`:

~~~bash
for n in vault rabbitmq bulgaria admin; do
  curl -sS -m 8 -o /dev/null -w "$n %{http_code}\n" --resolve $n.<names>:443:10.44.0.1 https://$n.<names>/ ; done
# expect, for each: curl error 52 (empty reply) and code 000
curl -sS -m 8 --resolve git.<names>:443:10.44.0.1 https://git.<names>/api/healthz     # expect: 200
curl -sS -m 8 -o /dev/null -w '%{http_code}\n' --resolve git.<names>:443:10.44.0.1 \
  -H 'Host: vault.<names>' https://git.<names>/                                        # expect: closed (52)
~~~

And a control from node4: `vault.<names>` must still answer there (a locked Caddy that
answers nobody is a failure too). `UNVERIFIED (gate: 0.4д)`.

Keep it only after those pass: `sudo systemctl stop homelab-caddy-rollback.timer` and
`systemctl list-timers --all | grep -c homelab-caddy-rollback` must print 0. If locked out
of nothing but a name, wait for the timer.

### The Caddy lock: semantics, measured

The lock is a named matcher (`remote_ip` of the listed hosts' overlay addresses AND NOT
`host git.<names>`) used in a **`handle` block written before the site handlers**. Measured
on the pinned Caddy 2.11.9 with a reduced Caddyfile (throwaway containers on node4):

* **A bare `abort` does not work.** Caddy sorts directives, and `abort` runs after every
  `handle` block, so for a name that has a handler it never runs. The first version of the
  lock used `abort @matcher` and let a locked client reach `vault`. A `handle @matcher { abort }`
  placed first keeps its written order (first match wins) and closes the connection.
* **The existing `@outside_overlay` ... `abort` line in the private block has the same flaw**
  (a bare `abort` after the site handlers): from a client outside the matcher a private name
  was still served in the same test. It is harmless today because the listener is bound to
  the overlay address and the raw overlay guard drops other sources, but the "second lock"
  comment is not true. Not changed here (out of scope, and it would change the default
  Caddyfile); reported to the lead.
* Decided on the **Host header** (HTTP/1.1) or `:authority` (HTTP/2), the same value the site
  handlers use; **not** on the TLS SNI. A job that sends SNI `git.<names>` with `Host:
  vault.<names>` is closed; SNI `vault` with Host `git` gets Gitea, which is allowed anyway.
* Port in the Host (`git.<names>:443`) and case (`GIT.<Names>`) still count as git. A
  trailing-dot or unknown Host matches no site at all and gets an empty 200 with no content
  of any backend. A request with absolute-form target uses that host for both the lock and
  the handler. Two `Host` headers, or a list or `@` in the Host, are rejected by Go's server
  with 400 before Caddy's routes.
* `X-Forwarded-For` is not trusted (no `trusted_proxies`), so it cannot spoof the source.
* The plain `:8080` listener (`:80` on the overlay) only redirects to `https://git.<names>/`
  and answers `/health`; the guard allows tcp 443 only, so jobs cannot reach it at all.
* `UNVERIFIED (gate: 0.4д)`: that Caddy on node1 really sees the job's connection as
  10.44.0.3 (the Docker DNAT keeps the source; the plan records it so, the matrix proves it).

**Who else on node3 calls Caddy's private names? Nothing found.** Researched from the
repository: the Pulse agents post straight to node4's overlay address (`:5080`), the Pulse TLS
probe runs on node1 against itself, the backup and mirror jobs use overlay IPs, the app host
is a Caddy upstream, not a client, and the old runner talks to `http://gitea:3000` on the
Docker network. Caddy keeps no access log for the private names (only the public sites log),
so the log cannot confirm it, and a snapshot of node3's connections to node1's overlay
address showed none. The lock is the only thing that would break such a client; if the
matrix or a service alert shows one, add it to the allowed names deliberately, never by
opening the lock.

### 2. The guard on node3

Via `ansible-playbook playbooks/ci.yml -e ci_docker_stage=base` (`ci.yml` is in `site.yml`
and inert at stage `none`). The role refuses unless `ci_egress_user`/`ci_egress_uid` match `getent`, the
iptables backend is nf_tables, and every IPv4 address of node3 is inside a dropped range. It
installs, applies through the unit, writes the boot id, starts the timer and asserts the
kernel's view at the end.

Rollback of the guard is **only** with the CI user manager stopped, never while the daemon
runs. Two routes; both end with the guard gone **and** not coming back at boot.

**Playbook route** (planned, not applied: `UNVERIFIED (gate: 0.4д)` until it has run on node3;
its task list and the refusal are checked offline, see "Offline tests"):

~~~bash
sudo systemctl stop user@1200.service          # on the node: the runner and the daemon go with it
cd ansible
ansible-playbook playbooks/ci-egress-remove.yml --limit <the CI host> -e ci_egress_remove_confirmed=true
~~~

Without `-e ci_egress_remove_confirmed=true` the play **fails** at its first task with the
instruction; it never ends green having done nothing. (Before this playbook existed the
documented `--tags ci_egress_remove` selected zero tasks, because no play included the removal
file: a green run that left the guard in place.) `ansible-playbook playbooks/ci-egress-remove.yml --list-tasks`
must list ten tasks, from "Refuse unless confirmed" to "Assert the v6 DROP for the account is
gone". The play: checks that the installed script guards the expected uid, stops the recheck
timer (it would put the rules back), runs `homelab-ci-egress remove`, and only after that
succeeded stops the guard unit and **disables** the unit and the timer, deletes
`egress-installed-boot-id` (a re-install must be proven by a new reboot), deletes the
`ci-egress.sh` drop-in (otherwise `ci:guard` fires on the removed guard), and asserts that the
chain, the v4 jump and the v6 DROP are gone. If `remove` refuses (the usual cause: `user@1200` or
a process of the account still runs), a `rescue` starts the timer again and the play fails: the
guard is then still installed and self-repairing.

**By hand** (the same end state; do all of it, a part is not a rollback):

~~~bash
sudo systemctl stop user@1200.service
sudo systemctl disable --now homelab-ci-egress-check.timer   # else it re-applies the guard within a minute
sudo homelab-ci-egress remove                  # refuses if anything of uid 1200 still runs
sudo systemctl disable --now homelab-ci-egress.service       # else the next boot applies the rules again
sudo rm -f /etc/homelab-check.d/ci-egress.sh /var/lib/homelab-ci/egress-installed-boot-id
~~~

If a step is skipped the guard simply returns (fail-safe): without `disable` the unit applies
the rules at the next boot (`WantedBy=multi-user.target`) and the timer starts again; without
the `rm` of the drop-in, `ci:guard` alerts until it is deleted. If `remove` refuses, start the
timer again (`sudo systemctl enable --now homelab-ci-egress-check.timer`): the guard is still
installed.

The unit files and the `user@1200` drop-in stay on purpose: whatever starts the CI user
manager again pulls the guard in first (`Requires=`), also when the unit is disabled (fail
closed). Uninstalling those files is a separate, deliberate act after `ci_docker` is gone.

## Verification: the kernel, not Ansible (plan "Верификация")

~~~bash
sudo iptables -w -t raw -S OUTPUT | head -3          # first rule: the uid 1200 jump
sudo iptables -w -t raw -S HOMELAB-CI-EGRESS          # exactly the 12 rules above, no extras
sudo ip6tables -w -t raw -S OUTPUT | head -3          # the v6 DROP for uid 1200
sudo homelab-ci-egress check; echo "exit=$?"          # silent, 0
systemctl show user@1200.service -p Requires -p After # both name homelab-ci-egress.service
systemd-analyze critical-chain user@1200.service      # the guard before the user manager
sudo ss -ltnpH -e | grep 'uid:1200' || echo "no listener of ci"
~~~

Attacker's path, not the configured one (each repeated after a restart of the root Docker
daemon, `ufw reload`, `systemctl restart user@1200` and the node3 reboot; `ufw reload` and
the Docker restart do not manage the raw table, so the guard is expected to survive both,
`UNVERIFIED (gate: 0.4д)`):

* the in-job matrix below, with the **DROP counters** read on the host before and after
  (`sudo homelab-ci-egress status`): a closed port looks like a blocked one, the counter
  proves it;
* stop the guard unit: `user@1200` must stop with it and not come back;
* from the LAN: a route to the overlay (`ip route add 10.44.0.0/24 via <node3 LAN IP>`) must
  still not reach `10.44.0.3:3000` or `:2223` (the overlay guard, unchanged by this work);
* the rootless daemon must publish nothing on the LAN address.

## The reboot proof (contract K4)

`ci_egress` records `/var/lib/homelab-ci/egress-installed-boot-id` once, never overwritten.
`ci_docker` stage `runner` calls `tasks_from: assert_boot_proof`, which fails unless: the
current boot id differs from the recorded one (the node rebooted after installation); in this
boot `homelab-ci-egress.service` became active before `user@1200.service`'s first process;
and the chain and jumps exist now. By hand:

~~~bash
cat /var/lib/homelab-ci/egress-installed-boot-id /proc/sys/kernel/random/boot_id   # two different ids
systemctl show homelab-ci-egress.service -p ActiveEnterTimestampMonotonic
systemctl show user@1200.service -p ExecMainStartTimestampMonotonic                  # must be larger
journalctl -b -o short-monotonic -u homelab-ci-egress -u user@1200 --no-pager | head
~~~

Step (2) alone could pass vacuously: `ExecMainStartTimestampMonotonic` of `user@1200` is the
time of its LAST start, so any restart of the manager after the boot (the `Restart the CI user
manager` handler of `ci_docker` runs when `delegate.conf` changes, and the `runner` stage
re-runs the base tasks first) makes the guard look earlier whatever the real boot order was.
`assert_boot_proof` therefore also requires that the manager's last start
(`InactiveExitTimestampMonotonic`, available in systemd 249) lies within
`ci_egress_proof_max_start_gap_seconds` (default 300) after the guard became active. At boot
logind starts the lingering manager seconds after the guard; a later restart is outside that
window and the proof **refuses to count**. What to do then: reboot node3 and run the proof
again before any task that can restart `user@1200` (that is, with `delegate.conf` already as
the role renders it, so that the `runner` stage's base tasks change nothing). By hand:

~~~bash
systemctl show user@1200.service -p InactiveExitTimestampMonotonic   # within 300 s (300000000) of the guard's ActiveEnter
~~~

What protects regardless of the proof is the `Requires=`/`After=` drop-in, which the role
asserts. The proof is demanded only where the plan demands it, after the reboot of step 0.4г;
the first install does not need it. Read live on node3 (read-only) for the property names:
systemd 249.11 exposes `ActiveEnterTimestampMonotonic`, `InactiveExitTimestampMonotonic`,
`ExecMainStartTimestampMonotonic` for `user@<uid>.service`.

`UNVERIFIED (gate: 0.4д, after the reboot in 0.4г)`.

## The in-job matrix (plan П6, step 0.4д)

`scripts/ci-egress-matrix.sh` runs inside a job (bash, curl, getent, timeout; ping if
present). Every address comes from environment variables, so no real address is committed;
`--help` lists them. It prints PASS/FAIL per probe, exits non-zero on any mismatch, never
hangs, and warns that a refusal is not proof. Sample workflow for the scratch repository
(`.gitea/workflows/egress-matrix.yml`; the addresses are Gitea Actions variables of the
repository or organisation, set by the lead in the UI; the label is the runner's):

~~~yaml
name: egress-matrix
on: workflow_dispatch
jobs:
  matrix:
    runs-on: <the CI runner's label>
    steps:
      - run: |
          git clone --depth 1 "${{ gitea.server_url }}/${{ gitea.repository }}.git" repo   # or copy the script in
          bash repo/scripts/ci-egress-matrix.sh
        env:
          MATRIX_CADDY_IP: ${{ vars.MATRIX_CADDY_IP }}
          MATRIX_PG_IP: ${{ vars.MATRIX_PG_IP }}
          MATRIX_STANDBY_IP: ${{ vars.MATRIX_STANDBY_IP }}
          MATRIX_GIT_NAME: ${{ vars.MATRIX_GIT_NAME }}
          MATRIX_OVERLAY_IPS: ${{ vars.MATRIX_OVERLAY_IPS }}
          MATRIX_ROUTER_IP: ${{ vars.MATRIX_ROUTER_IP }}
          MATRIX_LAN_PEERS: ${{ vars.MATRIX_LAN_PEERS }}
          MATRIX_BRIDGE_IPS: ${{ vars.MATRIX_BRIDGE_IPS }}
          MATRIX_REPLICA_IP: ${{ vars.MATRIX_REPLICA_IP }}
          MATRIX_BLOCKED_NAMES: ${{ vars.MATRIX_BLOCKED_NAMES }}
~~~

(The `git clone` of a private repository needs the job token; the script can instead be copied
into the scratch repository and run from the checkout. The exact form is part of 0.4д.)
Procedure for the lead: read the counters (`sudo homelab-ci-egress status > before`), run the
workflow, read them again, and check that the DROP rule of each blocked destination grew,
**except for two rows that are expected to leave every DROP counter unchanged**:

* `127.0.0.1:22`: the job's own loopback. The packet never leaves the container's network
  namespace, so no host socket and no rule is involved.
* `10.0.2.2:22` (the slirp4netns host-loopback alias): `slirp4netns --disable-host-loopback`
  refuses it itself, before any host socket exists.

They prove slirp's own refusal and the container's loopback, **not the guard**. A flat counter
for them is correct; do not loosen the slirp flag or the guard to make it move. The guard's
127.0.0.0/8 rule is proven only by the crafted-loopback row below.
`ci_docker_disable_host_loopback` is hygiene: it is **not** a security control against crafted
packets (a job with `CAP_NET_ADMIN` in the namespace can route 127.0.0.0/8 to `tap0` and
slirp4netns then connects to the host's 127.0.0.1); the 127.0.0.0/8 DROP is the control.

Repeat after each event in the verification list above.

### The optional crafted-loopback row

Planned, not applied; needs the pilot job to start a container that shares the rootless
daemon's network namespace with `NET_ADMIN` (the job can, through the socket: that is the
accepted exception, and the row simulates what job code could do). On node3 as root:

~~~bash
sudo bash ci-egress-matrix.sh --host-check 40222 90     # listens on 127.0.0.1:40222, reads the counter, waits 90 s
~~~

and, within those 90 s, inside the job (a `docker run --network host --cap-add NET_ADMIN`
container of the pilot, the script copied in):

~~~bash
MATRIX_HOSTLOOP_PORT=40222 bash ci-egress-matrix.sh --crafted-loopback
~~~

The in-job half deletes the namespace's local 127/8 routes, routes 127.0.0.0/8 to the
slirp4netns gateway, connects to `127.0.0.1:40222`, and restores every route in a trap
(the namespace is the daemon's, shared by all `--network host` containers: run it with no
other job active, and not in a loop). The host half passes only if the listener saw **no
accept** and the `127.0.0.0/8` DROP counter **grew**. Offline, `scripts/test-ci-egress-slirp.sh`
runs both halves against a real slirp4netns 1.3.3 and shows that without the 127.0.0.0/8 DROP the
listener does accept. On node3 (slirp4netns 1.0.1): `UNVERIFIED (gate: 0.4д)`.

## Known limits and interplay

* `ufw reload`: ufw manages its own chains in the filter table; the raw table and this chain
  are not touched. `UNVERIFIED (gate: 0.4д)`.
* `systemctl restart docker` (the root daemon): Docker edits `raw PREROUTING` and the NAT and
  filter tables, not `raw OUTPUT`; the jump and chain stay. `UNVERIFIED (gate: 0.4д)`.
* node3 reboot: the unit applies before `user@1200`, the timer starts three minutes later.
  `UNVERIFIED (gate: 0.4д)`.
* The jump is inserted after the chain is complete, so a failed apply never leaves a jump to
  an empty chain; at the very first install there is no jump at all until the apply succeeds,
  but then the unit has failed and `user@1200` cannot start.
* iptables on node3 is 1.8.7 (nf_tables backend, read from the node); the offline test ran on
  a newer iptables-nft on node4. The `iptables-restore --noflush` handling of a pre-existing
  chain should be identical; the first real apply on node3 is the proof.
  `UNVERIFIED (gate: 0.4б)`.
* Reserved, non-routable ranges are not in the drop list (`192.0.0.0/24`, `198.18.0.0/15`,
  the TEST-NETs `192.0.2.0/24`, `198.51.100.0/24`, `203.0.113.0/24`). Accepted: they matter
  only if the LAN or the ISP actually uses them, and the role's one-shot check fails on any
  address of node3 outside the dropped ranges. That check runs at role time only: an address
  that DHCP hands node3 later is not caught until the next run (the `ci:guard` alert watches
  the rules, not the addresses).
* Alerts are rate limited per kind (`repaired`, `recovered`, `broken`), 900 s each: an urgent
  "could not be re-applied" is not swallowed by an earlier "re-applied" notice.
* CI depends on node1: jobs and the runner reach Gitea through Caddy there. While node1 is
  down, jobs cannot reach Gitea (the guard allows no other path to it).

## Offline tests

* `sudo bash scripts/test-ci-egress-rules.sh` (from the controller:
  `ansible controller -b -m ansible.builtin.shell -a 'bash <repo>/scripts/test-ci-egress-rules.sh'`)
  renders the real script, applies it in a throwaway namespace (`ci-egress-test-<pid>`) for uid
  `nobody` and checks allow, block (with counters), root and other uids, IPv6, idempotency,
  atomicity, tampering, the recheck, and every half of `remove`'s busy guard (a process of the
  uid, `user@<uid>` active, a process in the subuid range through a fake subuid file, and the
  edge of that range) plus a duplicate jump whose delete fails. It also compares the shipped
  `defaults/main.yml` with the plan (the eight DROP ranges, `127.0.0.53` the only loopback
  exception, one allow entry on 443): a dropped range in the defaults fails it.
  It cannot show: boot order, the real ufw/Docker rule sets, iptables 1.8.7.
* `bash scripts/test-ci-egress-rules.sh --static` (as the login user, no root) runs only the
  defaults comparison and checks that `ansible-playbook --list-tasks playbooks/ci-egress-remove.yml`
  lists the removal tasks, with the refusal among them: the documented removal command selects
  tasks.
* `sudo bash scripts/test-ci-egress-slirp.sh`: a real `slirp4netns` under the guarded uid between
  a host-sim and a guest namespace: the owner match on slirp's sockets, the crafted-loopback
  property (accepted without the guard, dropped with it), the 10.0.2.2 alias, and the matrix
  script's `--crafted-loopback` and `--host-check` rows. Skipped with a message when
  `slirp4netns` is missing. It ran on slirp4netns 1.3.3 (node4); node3 has 1.0.1.
* `scripts/ci-egress-matrix.sh` against local listeners (the logic of the matrix).
