# Audit remediation plan

> Written on **2026-11-28**, after a read-only audit of all four machines made the same
> day. It lists what the audit found and the order to fix it in. It comes before the
> open milestones of [`roadmap.md`](roadmap.md) (M4 to M8): two findings break services
> at the next restart, and several change how those milestones have to be done.
>
> A box is ticked only when the result was checked on the running systems. When a stage
> is done, its lasting facts move into `PROJECT-CONTEXT.md`, `security/posture.md` and
> the roadmap. Delete this file when the last stage is done.
>
> **Progress on 2026-11-29:** the steps that needed neither the owner nor a reboot are
> done and merged (pull request #23): R0 except the owner's copy of the bundle, R1, and
> parts of R3, R4 and R7. The machines run what `main` holds.

## What the audit confirmed

The base holds. `wg1` joins all four machines. A LAN host that routes the overlay
through a node's LAN address reaches none of the 14 overlay ports. Of 28 TCP ports
probed from the Internet, none answers; 2345 was not probed and is open, as intended.
SSH is key-only everywhere, and node4's Fail2Ban does count failed logins. PostgreSQL
streams with no lag and three Sentinels hold quorum. The nightly backup ran on 26, 27
and 28 November and node3's copy matches. Every running image matches its pin, all 18
playbooks pass the syntax check and `gitleaks` finds nothing in the git history.

## How to work through it

- One stage is one branch and one pull request, made in node4's checkout.
- Every item ends with a check of the effective state. A change to exposure is also
  tested along the attacker's path.
- Nothing restarts a service, reboots a node or changes a credential without the
  owner's go-ahead. Those items are marked *disruptive* and state the impact.
- An item that waits for a decision does not hold up the rest of its stage.
- No maintenance between 23:40 and 00:20 UTC: node3's exports and the nightly backup
  run then.

## Stages

| Stage | What it does | Who | Disruptive | Waits for |
|---|---|---|---|---|
| R0 | Fix two configurations that break at the next restart; make the controller recoverable again | Claude; the owner stores a copy | no | the owner's go-ahead to change files on node2 and node3 |
| R1 | Make the documents true again; record the 2026-11-26 incident | Claude | no | R0 |
| R2 | Alerts for failures nobody saw; a trace of the next freeze | Claude | no | a decision: where alerts go |
| R3 | Backups that fail loudly and cover every database | Claude; one owner step | no | nothing |
| R4 | Close the cheap access gaps | Claude; one owner step | short restarts of Caddy and Gitea | two decisions |
| R5 | Reboot node4, node3 and node2 onto their waiting kernels | Claude and the owner | yes | R0; the owner at home for node4 and node2 |
| R6 | Bring Gitea, RabbitMQ, Vault, nginx and Docker Engine back into support | Claude; the owner unseals Vault | yes | R5 |
| R7 | Controller and repository hygiene | Claude | no | nothing |
| R8 | Make the data layer ready for a first application | Claude | partly | decisions |

R0 is first and R1 follows it. R5 starts when the owner can be at home. R2, R3, R4 and
R7 don't depend on each other. R8 can run next to the roadmap, but must be finished
before an application stores data.

## R0: Defuse what breaks at the next restart

Two files on disk are wrong while the running systems are still right. A restart
applies them. node2 is one of the two machines that freeze, so a watchdog reset can do
that at any time.

- [x] R0.1 Docker's image store on node2 and node3. The running daemon keeps images and
  containers in the containerd store (`docker info`: `overlayfs`,
  `io.containerd.snapshotter.v1`). `daemon.json` says `"storage-driver": "overlay2"`:
  `host_hardening` wrote it on 2026-11-21 and only reloaded dockerd. The next dockerd
  restart starts on an empty store, so the PostgreSQL primary, Redis, the Sentinels and
  Gitea stay down until someone repairs the file. Volumes and bind mounts survive.
  node4's journal shows this switch on 2026-11-24, when its store was still empty.
  - The role reads the live driver and writes the matching setting
    (`features.containerd-snapshotter: true`, or `storage-driver: overlay2`). It never
    changes a host's store.
  - It runs `dockerd --validate` and asserts that the file and the live driver agree.
  - Rehearse on node4, which has no containers: switch it to the containerd store with
    the new template, start a throwaway container, restart dockerd, check that the
    container and its image are still there. Then put node4 back.
  - Nothing restarts on node2 or node3. Their reboots in R5 are the proof.
  - Done 2026-11-29. On node4 the broken file survived a reload unnoticed, and the next
    restart lost the container and the image while the process kept running. With the
    role's file the same restart kept both. On node2 and node3 the role ran with a reload
    only, and every container kept its process.
- [x] R0.2 node3's watchdog loader. `homelab-watchdog-module.service` on node3 runs
  `modprobe iTCO_wdt`. The Dell's BIOS locks that timer, so the device that works is
  `softdog`. The role picks the module by whether `/dev/watchdog0` exists. On its
  second run softdog's device existed, so it wrote the hardware module. After a reboot
  node3 would have no watchdog.
  - The role takes the module from the driver that owns `watchdog0`
    (`/sys/class/watchdog/watchdog0/identity`) and asserts that the unit loads it.
  - Run it on node3: the unit says `softdog`. node3's reboot in R5 is the proof.
  - Done 2026-11-29.
- [ ] R0.3 The controller's recovery bundle. On 2026-11-28 the only bundle was on the
  installer stick and dated from 2026-11-21. It lacked node4's own become password
  (`host_vars/node4-laptop/vault.yml`), node4's `wg1` key and `~/homelab-remote`. A new
  one could not be made: `make-recovery-bundle.sh` needed `~/.homelab_recovery_pass`,
  which the restore of 2026-11-22 did not bring back.
  - Done 2026-11-29, differently from the first draft: instead of a second password file,
    `make-recovery-bundle.sh` falls back to `~/.homelab_vault_pass`, which holds the same
    password. The bundle also packs `~/homelab-remote`, and
    `playbooks/recovery-bundle.yml` adds `/etc/wireguard` through memory. A bundle built
    that day decrypts and holds what a restore needs.
  - **Left:** the owner copies the bundle off node4 to two places. It is encrypted with
    the homelab password. This ticks the open box of M2.
  - `build-installer-iso.py` treats `--recovery-bundle` as optional. The next stick
    must be built with the new bundle, or it ships without one.
  - 2026-12-25: a new bundle, on node4's disk, on its backup stick and on the installer
    stick made for the Dell. Building one had failed since the main checkout had a deleted
    tracked file; the script skips such files now, and stops if the real inventory is not
    in the repository it packs. All three copies are in the house, so the box stays open.
- [x] R0.4 The old Ansible project in node4's `~/homelab`. Its `ansible.cfg` sets
  `host_key_checking = False`, its inventory names the live machines, and its two vault
  files open with the live password. A run from that folder would apply the roles of
  2026-11-15 and send the become password to whatever answers on those addresses.
  Remove `~/homelab/ansible.cfg` and `~/homelab/inventory/hosts.yml` now. The folder
  itself goes in R7.5, because the Ansible venv lives in it. Done 2026-11-29: both are
  renamed to `*.retired-20261129`, and from that folder Ansible now sees no config and
  no host.

**Done when** the role's assertion passes on all four machines, node3's unit loads
`softdog`, a bundle made today decrypts, and the owner holds a copy of it off node4.

## R1: Make the documents true again

M1 is done only while "no deployed claim is false". The audit found sentences that are
false or stale today. The repository is public, so this stage follows R0 at once.
Done on 2026-11-29, in pull request #23 and a short follow-up to it.

- [x] R1.1 `PROJECT-CONTEXT.md`.
  - Section 8: node1's unplanned restart on 2026-11-26 at 06:20 UTC. The journal stops
    without a shutdown and the machine is back 2.5 minutes later. The cause is not
    known. Vault stayed sealed and nobody noticed for two days.
  - Sections 2 and 9: node2 has had a reboot pending since 2026-11-25. Vault is sealed.
    The bundle is stale.
  - Section 7, new traps: `daemon.json` named a store the daemon did not use; a second
    run of the watchdog task wrote the wrong module; dockerd applies log options at
    start and never on reload; the backup's `redis-cli --rdb` leaves a phantom replica
    `10.44.0.1:0` in every Sentinel; the lint tools were lost in the reinstall because
    `homelab-restore` installs only Ansible.
- [x] R1.2 `roadmap.md`. The "Done" list says more than was observed:
  - CI: job containers are configured without the Docker socket, and no job has run;
  - SMART: the disks are watched, and the warnings reach nobody;
  - Docker log rotation: not in effect for the containers on node2 and node3 until R5.

  Also a pointer to this plan before M4, the header date, the gaps of `posture.md` that
  have no item anywhere, and the changes listed under "What changes in the roadmap".
- [x] R1.3 `security/posture.md`. Add what is missing: no disk is encrypted; kernel
  reboots are pending on three nodes; Docker Engine is outside unattended-upgrades;
  Vault 1.18 and nginx 1.27 are out of support and Ubuntu 22.04 leaves standard support
  in 2027; published ports and ufw rules also cover IPv6, so "LAN only" rests on the
  router; node1's sync key can delete node3's backup copies; CI job containers can
  reach overlay services. Correct three rows: `wg0` forwards into the LAN and no role
  manages it; the LXD snap is installed on node1 and node3; Fail2Ban runs in normal
  mode, which ignores scanners that never try to log in. Add the list of admin keys
  each node accepts.
- [x] R1.4 `architecture/overview.md` and `README.md`. Port 443 is published and
  nothing listens behind it. node4 has been on `wg1` since 2026-11-24. The service
  catalog rows for Vault and the backup say what is true today.
- [x] R1.5 `security/secrets-management.md`, `runbooks/controller-recovery.md` and
  `inventory/secrets.example.yml`: the recovery password file, node4's own vault file,
  and every secret variable in use.
- [x] R1.6 `owner-checklist.md`, in Bulgarian. Add: unseal Vault; two copies of the
  bundle off node4; the stick out of node2 and the go-ahead for its reboot; the
  go-ahead for node3's reboot; the BIOS and router checks of this plan. Rewrite the
  Wi-Fi password step: node4 has only Wi-Fi, so the step as written cuts off node4,
  Claude Code and the only remote path. The new step is done at home, with node4 on a
  cable, so that it stays reachable while the key changes on the router and on node4.
- [x] R1.7 Runbooks. A new one for "a node restarted on its own": check the guard,
  `wg1`, the containers, quorum and replication, unseal Vault, record it in section 8.
  Add `vault status` to the checks after a reboot.

**Done when** every sentence the audit marked is corrected, `gitleaks` passes and
GitHub shows the result.

## R2: Know when something breaks

On 2026-11-26 node1 restarted on its own and Vault stayed sealed for two days. Nothing
told anyone. No unit has `OnFailure=`, no machine can send mail, and HomeLab Pulse runs
nowhere. This stage is a stopgap. Pulse replaces it when it can send the same alerts
(M5).

- [x] R2.1 Decision (owner): where alerts go. **ntfy, decided on 2026-12-04. The outside
  heartbeat is still open.** One HTTPS call from a shell script is
  enough: a push service (ntfy, Pushover), a chat bot (Telegram) or e-mail through a
  relay. Also an outside heartbeat (for example healthchecks.io), so that silence from
  the whole house is an alert too.
- [x] R2.2 A check script on every node, on a five-minute timer, installed by a small
  role with the topic in ansible-vault. **Done on 2026-12-04:** role `alerts`
  ([runbook](runbooks/alerts.md)), without the outside heartbeat (R2.1). Each node checks
  itself, and the others report a dead node through `wg1`. It sends one message when a
  state changes and one when it recovers. Each check that can be provoked safely was
  provoked once and arrived at ntfy.sh; the ones only a real fault can trigger are listed
  in the runbook. A test message reached the owner's iPhone on 2026-12-05; the provoked
  alerts were sent before the phone subscribed. It watches containers that should run,
  and:
  - a new boot ID;
  - Vault sealed;
  - the newest archive on node1 or node3 older than 26 hours, and node3's exports older
    than 26 hours;
  - a root filesystem above 80 %;
  - the PostgreSQL standby not streaming, or more than 64 MB behind;
  - the Redis replica link down, read from the master's `INFO` because the Sentinels
    list a phantom replica; `SENTINEL CKQUORUM` not OK;
  - SMART not PASSED, or reallocated or pending sectors above zero;
  - a `wg1` handshake older than three minutes;
  - a failed systemd unit.
- [x] R2.3 `OnFailure=` on `homelab-backup.service` and `homelab-exports.service`,
  sending to the same channel. **Covered by R2.2:** a failed run leaves the unit
  failed, and the check reports it within five minutes.
- [x] R2.4 smartd. Its warnings go to `smartd-runner`, which mails root, and no machine
  has a mailer. Point `-M exec` at a script that uses the channel. Test with `-M test`.
  **Covered by R2.2,** which reads the same verdict and sectors every five minutes.
  smartd's own messages still go nowhere.
- [x] R2.5 A trace of the next freeze. node1 stopped without a log line on 2026-11-15,
  2026-11-26 and 2026-11-30, node2 on 2026-11-18. Send kernel messages from node1 and
  node2 to node3 with netconsole, and set `kernel.panic_on_oops=1` so that an oops ends in
  a reboot. **Done on 2026-12-04:** role `netconsole` (`netconsole.yml`). A probe line from
  each sender reached node3's journal; `panic_on_oops` is live on all four.
- [ ] R2.6 Owner: memtest86+ on node1 and node2 (each is offline for hours), a look at
  the power supplies, a BIOS update if Lenovo has one. Say whether node1 was reset by
  hand on 2026-11-05, 2026-11-14 or 2026-11-30: its journal stops the same way on all
  three days. **2026-12-11:** the stops became more frequent (ten since 2026-11-05, four
  since 12-05), and the last one did not end in a reboot: node1 stayed off for 85 minutes
  until someone pressed its power button (`PROJECT-CONTEXT.md` §8). Cheapest first: another
  socket and a look at the power cable, then the power supply, then memtest86+.

**Done when** each alert was provoked once and arrived on the owner's phone, and a test
kernel message written on node1 shows up on node3. **State on 2026-12-05:** the kernel
probe reached node3; the alerts reached ntfy.sh and a test message reached the phone, but
the provoked alerts predate the phone's subscription.

## R3: Backups that fail loudly

The nightly job works, and the drill of 2026-11-24 restored 8 of 8 parts. The gaps are
in what the job does when something is missing.

- [x] R3.1 A missing part fails the run. Today the job checks only the age of node3's
  exports. If Gitea is stopped, the exports script logs a warning, exits 0 and
  publishes a set without the Gitea dump, and the archive passes. Check the archive
  against the drill's list of parts, and make the exports script exit non-zero. Done
  2026-11-29.
- [x] R3.2 One fault costs one part, not the night. If the job finds zero or two
  PostgreSQL primaries, or its Sentinel does not answer, it stops before it archives
  anything. An outage like node2's on 2026-11-18 would leave no archive of Redis, Gitea
  or SFTP for that night. Archive what can be read, then exit non-zero. Done
  2026-11-29, tested on copies of the scripts without a primary, without the SFTP tree and
  without Gitea. An incomplete run now also prunes nothing on node1.
- [x] R3.3 Every database is dumped. `backup_db_name` is `homelab`, so a second
  database gets no backup while the job and the drill both report success. Dump every
  non-template database, and make the drill compare the archive's list with the live
  primary. Done 2026-11-29; the drill passed, and failed on a database added to the live
  list.
- [ ] R3.4 The dump stops using the superuser. The owner first puts a password for a
  backup role into ansible-vault, in his own terminal. Then:
  - a login with `pg_read_all_data`, allowed from `10.44.0.1/32` only, for the probe
    and `pg_dump`;
  - globals with `--no-role-passwords`, and the drill sets role passwords from the
    vault;
  - last, `pg_hba` keeps `postgres` to local connections.

  This closes a box of M8 and a gap in `posture.md`.
- [x] R3.5 node1's key cannot delete node3's copies. One key serves the mirror, the
  exports pull and the archive push, and its rrsync root allows delete. Give the
  archive push a write-only key without delete, the exports pull a read-only key, and
  keep the lsyncd key for `sftp-mirror/`. Test that a delete is refused. **Done
  differently on 2026-12-04:** rrsync has no option against overwriting, so a write-only
  key could still replace each copy with junk. `backups/` became a drop box instead: node3
  moves each copy at once into `/srv/homelab-backups`, outside the key's reach
  (`node_exports`). An overwrite and a `--delete` from node1 with the key changed nothing
  in the store. A real backup landed there, and the drill restored from it.
- [x] R3.6 node3 keeps the newest copies whatever their age. It prunes by age only (30
  days), so a month of failed runs that nobody notices would delete every copy. Watch
  the first real prunes: node1 about 2026-12-04, node3 about 2026-12-22. Done
  2026-11-29: node3 keeps its newest 14 (tried with synthetic old copies).
- [x] R3.7 `backup.yml` passes at any hour. Its proof run wants exports younger than six
  hours and they are made at 23:40 UTC, so a daytime `site.yml` stops there. The role
  starts `homelab-exports.service` on node3 first. Done 2026-11-29, in the daytime.
- [x] R3.8 The restore drill gets a date. Nothing schedules it, and the next one is due
  about 2026-12-24. A timer on node4 runs it monthly and keeps the result line. Correct
  the runbook's "Last run" line. Done 2026-11-29; the next run is 2026-12-25.
- [ ] R3.9 The controller's bundle on a timer. Once R0.3 works, node4 builds the bundle
  every night and copies it to node3 through a confined account, like the archives.
- [ ] R3.10 Recovery targets in `backup-restore.md` (decision). Today a PostgreSQL
  mistake can cost up to 24 hours, the time since the last dump. No document says so.

**Done when** a run with one part removed exits non-zero, a run without a PostgreSQL
primary still writes the other parts, node1's key cannot delete on node3 (done
2026-12-04, R3.5), and the drill passes on the new archive.

## R4: Close the cheap access gaps

- [ ] R4.1 One managed list of admin keys per host. No role manages the admin account's
  `authorized_keys` today. node3 accepts node4's GitHub account key (no login with it in
  30 days). node4 accepts the controller key from any address on the Internet-facing
  2345. Add a task with an exclusive list per host: the GitHub key leaves node3, and on
  node4 the controller key works from loopback only. Decision: whether node2 and node3
  also accept the workstation key, as a way in when node4 is lost. Keep one session
  open and prove a new login before closing it. Test that each removed key is refused.
- [x] R4.2 Legacy `wg0` on node1 (decision; recommended: remove it now). It is up, it
  listens on 51820/udp, it forwards and masquerades into the LAN for whoever holds the
  old client key, and no role manages it. No handshake since at least 2026-11-21. Stop
  and disable `wg-quick@wg0`, remove its two ufw rules, remove node4's restored copy
  and the old tarball. Rollback: start the unit and add the rules back. **Done on
  2026-12-04** (the owner said yes):
  - the unit is stopped and disabled, and its config is removed on node1, as is
    node4's restored copy;
  - its two ufw rules are deleted (IPv4 and IPv6);
  - its `MASQUERADE` on all of `eno1` is gone. Docker masquerades its own networks.
  The `wireguard` and `firewall` roles keep all of it absent and assert that. No old
  tarball was found on node1 or node4. Rollback: the config is in that day's archives
  (`etc-wireguard.tar`).
- [x] R4.3 LXD on node1, node2 and node3. The admin account is in the `lxd` group. The
  LXD snap is installed on node1 and node3, and `lxd-installer.socket` is enabled on
  node2. That is root without a password, as it was on node4. Teach `lxd_disabled` the
  snap case and run it on all four. Done 2026-11-29: the snap is disabled (not removed),
  the socket masked, the group empty.
- [x] R4.4 Two small ones: Vault's TLS key gets mode 0640 for the group Vault runs in
  (0600 would stop Vault at its next start), and the task that handles the runner's
  registration token gets `no_log`. Done 2026-11-29; the Gitea role was not re-run,
  because `no_log` only changes its output.
- [x] R4.5 Gitea until TLS exists (a short restart of Gitea and Caddy). The LAN reaches
  the sign-in page over plain HTTP, anonymous viewing is on and any proxy is trusted.
  In Caddy, allow `/git/*` from the overlay only and redirect `/git` to `/git/`. In
  Gitea, set `REQUIRE_SIGNIN_VIEW` and trust only `10.44.0.1` as proxy. Decision: one
  canonical `ROOT_URL` (recommended: `http://10.44.0.1/git/` until M6). Today's LAN
  address ends up in clone URLs and in the address that job checkouts use.
  Done 2026-12-05: `/git` redirects to `/git/`, and `/git/*` answers the overlay and the
  owner's devices only (from node4's LAN address 404, from its overlay address 200).
  `ROOT_URL` is `http://10.44.0.1/git/`, anonymous viewing ends at the sign-in page, and
  Gitea logs the client's address, not Caddy's. It stays so after M6: Gitea is
  administration and gets no public name.
- [ ] R4.6 Caddy on IPv4 only, and not on 443, until M6. Compose publishes `80:80` and
  `443:443` on every address, IPv6 included, and nothing listens behind 443. If the ISP
  turns on IPv6, the edge could answer from the Internet without a forward. Check
  before applying that Compose recreates Caddy only: a recreated Vault re-seals.
  Note, 2026-12-07: the description above is out of date. The edge role's Compose file
  publishes 80 and 443 on node1's LAN address and its overlay address only, both IPv4,
  with Caddy listening behind each, and the router forwards TCP 443 and 80 to the LAN one
  since that day (M6).
- [x] R4.7 Fail2Ban on node1, node2 and node3 sees sshd through `_COMM=sshd` only (the
  unit there is `ssh.service`). After an upgrade to OpenSSH 9.8 or later it would see
  nothing. Use the same journal match on all four and repeat the failed-login test.
  Done 2026-11-29: one failed login counted on each of the four, none banned.
- [ ] R4.8 CI job containers cannot reach the overlay. `DOCKER-USER` is empty on node3,
  so a job can open connections to PostgreSQL, Redis and RabbitMQ, and only their
  passwords stand in the way. Before the first pipeline: a fixed job network and rules
  that drop job traffic to `10.44.0.0/24` and the LAN, except Gitea's own address.
  *Status 2026-12-09 (planned, not applied):* the design changed with the owner's decision
  to run jobs on a rootless Docker daemon of the account `ci`: its traffic never crosses
  `DOCKER-USER`, so the rules are an iptables `raw OUTPUT` chain matched by uid, plus a
  Caddy lock. Built and tested offline ([runbook](runbooks/ci-egress-guard.md), roadmap
  M10); still open until proven live along the attacker's path.
- [x] R4.9 Owner. ~~On the router: check that IPv6 inbound is off or firewalled, and that
  no UDP forward points at 51820.~~ Done on 2026-12-04: the IPv6 firewall is on, the
  provider assigns no global IPv6 address, and the UDP 51820 forward to node4, where
  nothing listened, was removed. **Done on 2026-12-05:** on GitHub the ruleset
  `protect-main` is active and blocks deletion and force pushes on `main`, because a
  deploy key with write access sits on node4. Checked through the GitHub API: the rules
  that apply to `main` are `deletion` and `non_fast_forward`, with no pull-request rule,
  so pushes from node4 still work.

**Done when** the LAN scan, the LAN-route test and a login with each removed key were
repeated and nothing new answers.

## R5: Reboots

node3 runs a kernel from June and has waited since 2026-11-02. node4 has waited since
2026-11-23 and node2 since 2026-11-25. The order is the one in
[`redis-failover-and-reboots.md`](runbooks/redis-failover-and-reboots.md): node3 before
node2, so the fix of R0.1 is proven first on the node that matters less.

Before any window: R0 is done, last night's archive is on node1 and node3, and only one
node is down at a time. All three windows are *disruptive*.

- [x] R5.1 node3 ends its boot "degraded" after two minutes of
  `systemd-networkd-wait-online`. Checked on 2026-11-29: its address came from a
  hand-written networkd file (netplan's `lan_address` file since 2026-12-04), and
  `wait-online` succeeded at once. The timeout of
  11-01 came while the link was flapping, so nothing was changed. If the next boot ends
  degraded again, restrict `wait-online` to `enp0s25`. Its boot of 2026-12-06 ended
  `running`, `wait-online` succeeded.
- [x] R5.2 Window 1, node4 (the owner is at home; checklist step 2). Impact: the
  controller and the only remote path are gone for about three minutes, and the tmux
  session ends. Afterwards: kernel -44; sshd on 2345; ufw; the Fail2Ban jail; three
  `wg1` handshakes; the guard and the unreachable route; Wi-Fi power saving off; the
  watchdog loader active. From node1: a port scan of node4, and the LAN-route test
  against `10.44.0.4` with a test listener. This ticks M3's last box.
  *Done 2026-12-07, 13:11 UTC:* each of these as listed (`sshd -T`: 2345, keys only; six
  fresh `wg1` handshakes). node1's full TCP scan of `192.168.0.35` found 2345 open and
  nothing else. The LAN-route test ran from node3 against the real listeners rather than
  a test one: 80, 443, 4566, 5080 and 8088 on `10.44.0.4` got no answer.
- [x] R5.3 Window 2, node3. First a controlled Redis failover to node2. It is the first
  since Sentinel owns its config directory: node2 must say `role:master`, node3's
  `redis.conf` must gain `replicaof`, and all three Sentinels must persist the new
  epoch. Then reboot. Impact: the standby, Gitea, the app host and the edge's backends
  are down for about four minutes. Afterwards, besides the runbook's checks:
  - `docker info` shows the containerd store and six containers are up;
  - `watchdog0` is "Software Watchdog" and active;
  - `systemctl is-system-running` says `running`;
  - the standby streams and `CKQUORUM` is OK.

  Done 2026-12-06 with the owner's go-ahead: Sentinel moved the master to node2 in 2 s,
  node3's `redis.conf` gained `replicaof 10.44.0.2`, all three Sentinels persisted epoch
  8. node3 came back on 5.15.0-204 in 68 s with every check above true (Software
  Watchdog active, containerd store, six containers), the guard, both unreachable routes,
  its static .103, and Gitea and the app answering through the edge.
- [ ] R5.4 Window 3, node2 (the USB stick is out; its address is static since
  2026-12-04, so the reboot also proves that it persists). First fail Redis back to node3.
  Impact: no PostgreSQL writes for about 1.5 minutes; two Sentinels keep quorum. Do not
  promote node3 if node2 is slow. Afterwards as for node3, three containers, plus
  `pg_stat_replication` streaming and the slot active.
- [ ] R5.5 Log rotation for the existing containers. dockerd reads log options at
  start, and a container keeps the ones it was created with, so no container on node2
  or node3 rotates its log. In each window, after the reboot, recreate the stacks one
  at a time and check each container's `LogConfig`. node3: done 2026-12-06, all six with
  `max-size:10m max-file:3`; `act_runner` lost the race to Gitea once and recovered by its
  restart policy. node1's already had them. node2 is left; there it is a second gap of a
  few seconds for PostgreSQL.
- [ ] R5.6 If Docker comes up empty anyway, the data is still in the other store. Set
  `daemon.json` to the store that holds it and restart dockerd.

**Done when** all four run their newest kernel, no `reboot-required` file is left,
every role assertion passes after boot, and the watchdog loader was seen working at
boot on node2, node3 and node4.

## R6: Versions in support

Each of these restarts a service. Each gets its own go-ahead and a fresh backup first.

- [ ] R6.1 Gitea 1.22 no longer gets fixes, and the LAN reaches it. It holds no user
  and no repository, so install the current supported line fresh, with a matching
  runner, and register the runner again. Then the owner creates the first admin
  (checklist step 1), the stale runner entry is deleted and the registration token is
  reset.
  *Status 2026-12-09 (planned, not applied):* the role, the upgrade guard and the runbook
  for Gitea 28.4.0 are written and tested offline; the owner's go-ahead phrase is
  „обнови Gitea“ ([runbook](runbooks/gitea-upgrade.md), roadmap M10). The old runner leaves
  in the same step; the new one comes with the rootless CI. Gitea is still 1.22.6.
- [ ] R6.2 RabbitMQ 3.13 is end of life. There are no queues and no clients. Change the
  pin to a 4.x line, run the play, check the user, the vhost and the permissions, run
  the drill. The broker is down for about a minute.
- [x] R6.3 Vault 1.18 is past its support window. Upgrade it while it is empty and
  before M7 puts secrets into it. The restart re-seals it, so the owner unseals
  afterwards. Add its health check in the same step. Done 2026-12-05: 2.2.2 by digest;
  `vault status` is the health check (sealed counts as answering; the alert covers the
  seal); `IPC_LOCK` is gone because `disable_mlock` is set. The upgrade changes the data
  store one way, so the data directory was copied first, to
  `/root/vault-data-1.18.5-20261205.tar` on node1. That Vault's key was lost, so it was
  reset and initialised again on 2026-12-06; the owner unsealed it the same day. The
  tar copy and the old data directory were deleted that day.
- [ ] R6.4 nginx 1.27 is a closed line. Move the pin to the current stable line.
- [ ] R6.5 Docker Engine runs four versions (29.4.2 to 29.10.0) and nothing updates it.
  Run the `docker` role on all four with one pinned version. First repair the apt
  source on node1 and node3: they use `docker.gpg`, the role writes `docker.asc`, and
  apt refuses a source listed with two keys. Then one node at a time. `live-restore`
  keeps the containers up.
- [ ] R6.6 Updates under Ansible. Template and assert the unattended-upgrades files.
  Agree a monthly window for the 27 to 55 non-security packages waiting on each node
  (decision on the cadence).
- [ ] R6.7 Ubuntu 22.04 on node1 and node3 leaves standard support in 2027 (decision:
  Ubuntu Pro, or a release upgrade).
- [ ] R6.8 Pins. A requirements file for the controller's Python tools and one for the
  collections; the CI job image in `images.yml`; no floating tag left in a role
  default. The Python tools are pinned since 2026-11-29 (`ansible/requirements.txt`).

**Done when** the end-of-life row of `posture.md` is empty or carries a date, all four
report the same Docker version, and the restore drill passes after the upgrades.

## R7: Controller and repository hygiene

- [ ] R7.1 The lint tools are back. `ansible-lint`, `yamllint` and `shellcheck` were
  lost in the reinstall, so no lint has run since 2026-11-21 and 13 roles changed
  since. Pin them, add them to `homelab-restore`, run the gates, and fix each finding
  with a live re-run of its role. On 2026-11-29: tools pinned and restored; syntax-check
  19 of 19, shellcheck and gitleaks clean, 8 old yamllint findings, ansible-lint down from
  28 to 20 old findings. **Left:** those 20.
- [ ] R7.2 `app_host` applies its own changes. It has no handler and `nginx.conf` is a
  single-file mount, so a new template never reaches the running nginx. Mount a
  directory, add `nginx -t` and a reload.
- [ ] R7.3 Health checks and memory limits where they are missing: the Sentinels, SFTP,
  Caddy, Gitea, nginx. One Sentinel at a time.
- [ ] R7.4 Clean up, with the owner's OK for each:
  - unused images, by name. Never `docker image prune -a`: the backup job, the runner
    and the drill use images that no running container holds;
  - the `edge_caddy_*` volumes on node3, left from the relocation of 2026-11-18;
  - the Pulse worktree and `~/homelab-audit` on node4, and `~/gitea-admin.sh` once the
    admin exists;
  - the plain autoinstall file in `installer/build`;
  - merged branches on GitHub.
- [ ] R7.5 Retire `~/homelab`. Move the venv, and change `homelab-restore.sh`,
  `set-homelab-password.sh`, `make-recovery-bundle.sh` and the docs in the same pull
  request, or the next restore brings the folder back.
- [ ] R7.6 The workstation's checkout is 13 commits behind `main` and holds Pulse UI
  work that exists nowhere else. When the owner asks: a branch, the Pulse checks, a
  pull request.
- [ ] R7.7 The pipeline for the quality gates stays in the roadmap's backlog. It needs
  R6.1, R4.8 and the decision on how code reaches Gitea. Its first job also proves the
  runner's limits: no Docker socket, 1 GB of memory, 512 processes.
  *Status 2026-12-09 (planned, not applied):* superseded by roadmap M10: light CI in Gitea
  on a rootless-daemon runner (the Docker-socket limit above becomes the owner's accepted
  deviation, with the egress guard as the compensating control), shadowed for two weeks
  before it gates anything.

**Done when** every gate passes on node4 from a clean checkout and `site.yml` runs end
to end at any hour.

## R8: Before the first application

PostgreSQL holds 7.7 MB today, Redis no key and RabbitMQ no queue. Zero lag and an
8-of-8 restore prove that the parts work. They say nothing about load. These items cost
least now.

- [ ] R8.1 PostgreSQL promotion was never tried. Both roles name hosts directly
  (`node2`, `node3-data`, `node3_slot`), so swapping the inventory groups, as the
  runbook says, cannot work. Make the roles follow the groups, then drill a planned
  switchover and the way back. *Disruptive.*
- [ ] R8.2 Data checksums are off on old spinning disks (decision; recommended: turn
  them on now). It takes a clean stop of the primary and a new base backup for the
  standby. *Disruptive.*
- [ ] R8.3 Point-in-time recovery (decision). There is no WAL archive. Turning it on
  needs a PostgreSQL restart.
- [ ] R8.4 One pattern per application, in the roles: its own PostgreSQL role and
  database, its own Redis ACL user, its own RabbitMQ user and vhost, its own SFTP key.
  Today each service has one account that can do everything, and the Redis password
  also opens the three Sentinels. Decide on `min-replicas-to-write` when the first
  application uses Redis.
- [ ] R8.5 A load drill with throwaway data: lag over the 100 Mb/s links, slot growth,
  a full Redis resync, how long a backup and a restore take.
- [ ] R8.6 The `docker` group on node1, node2 and node3 is root without a password. Run
  the compose tasks with become and empty the group. This protects against a leaked
  controller key only: whoever has node4's account also reads the vault password
  there.
- [ ] R8.7 One sudo password per host instead of one for three, kept in Vault (with
  M7).
- [ ] R8.8 Rebuild one server from nothing, for example node1 in a VM, and time it. The
  one installer stick is rewritten for each machine: for node4 on 2026-11-21, for the
  Dell on 2026-12-25 (decision: a stick for every server, or narrow the goal).
- [ ] R8.9 node4 holds every secret on an unencrypted disk: the vault password in a
  plain file and three SSH keys without a passphrase (decision). M4 removes the
  Internet path to it first.

## The owner's part

From anywhere:

- the decisions below;
- keep two copies of the new bundle off node4 (R0.3);
- for R3.4: put the backup role's password into ansible-vault;
- after R6.1: create the first Gitea admin (checklist step 1);
- two questions. Was node1 reset by hand on 2026-11-05 and 2026-11-14? The controller
  key was used once from two other LAN addresses, on 2026-11-08 and 2026-11-15: was
  that the old laptop?

At home:

- window 1: the reboot of node4;
- node2: pull the Windows USB stick;
- BIOS of node1, node2 and node3: power on after AC loss. Note what node1's value was.
  On node2, optionally switch SATA from IDE to AHCI: the PostgreSQL primary's disk runs
  without NCQ;
- network: move the servers to gigabit ports (node2's port offers only 10/100). The
  router cannot reserve DHCP addresses, so node2 got a static address instead; that, the
  router checks of R4.9 and the four UDP forwards of M4 were done on 2026-12-04;
- memtest86+ and the power supplies (R2.6);
- the Wi-Fi password: only by the rewritten step in the owner checklist.

## Decisions

| Decision | Options | Recommended | Blocks |
|---|---|---|---|
| Where alerts go, and the outside heartbeat | a push service, a chat bot, e-mail through a relay | a push service: one HTTPS call | R2 |
| Legacy `wg0` | remove it now, or after M4 | now: nothing uses it | R4.2 |
| The workstation key on node2 and node3 | yes, as a way in without node4; or the shortest list | yes: SSH there is open to the LAN and `wg1` only | R4.1 |
| ~~Gitea's address until TLS~~ | decided 2026-12-05 | `http://10.44.0.1/git/`, from the overlay only, also after TLS | — |
| How code reaches Gitea | push to both from node4; Gitea with a push mirror to GitHub; a pull mirror from GitHub | push to both: no mirror to keep working | R7.7 |
| Fail2Ban's aggressive mode on node4 | on, or off | off until M4: a ban of the owner's own address would cut the only remote path | nothing |
| Recovery targets and point-in-time recovery | the nightly dump (up to 24 hours lost), or a WAL archive | before the first application | R3.10, R8.3 |
| Data checksums | on now, or never | on now, while the cluster is empty | R8.2 |
| Patch cadence and one Docker version | a monthly window, or by hand | monthly, one node at a time | R6.5, R6.6 |
| Ubuntu 22.04 on node1 and node3 | Ubuntu Pro, or a release upgrade | decide by spring 2027 | R6.7 |
| Sticks for the three servers | build and test one per server, or narrow the goal to node4 | open | R8.8 |
| node4's secrets | disk encryption at the next reinstall; the vault password typed per session; accept and record | after M4 | R8.9 |
| Addresses of the owner's devices | inside `10.44.0.0/24`, or their own range with rules per port | their own range (`10.44.1.0/24`, applied 2026-12-04) | M4 |
| Still open from the roadmap | off-site backups and who holds the key: on 2026-12-06 the owner chose a USB stick in every machine, which stays in the house. Decided on 2026-12-06: LocalStack, the last community image, frozen; Pulse public behind TLS. The domain was decided on 2026-12-05 | an off-site copy as well | M5, M8 |

## What changes in the roadmap

Applied to [`roadmap.md`](roadmap.md) on 2026-11-29.

- M3: only the reboot is left. It is window 1 of R5.
- M4: the owner's devices need their own address range, or rules per port. In the plan
  of 2026-11-24 they sit at `10.44.0.11` to `.13`, inside the range that ufw (`on
  wg1`), Fail2Ban's `ignoreip` and `pg_hba` trust like servers. Remote access needs no
  DNS name, although section 9 says so. When it works: remove the router's 2345 forward
  and `group_vars/controller/firewall.yml`.
- M5, MongoDB: after window 1. The order matters: the owner adds both passwords, then
  `mongodb.yml`, then `backup.yml`, then a MongoDB step in the drill. If the backup
  password exists before MongoDB runs, every nightly backup fails.
- M5, Pulse: it needs a receiver role on node4, a `pulse_agents` group, tokens in the
  vault, collectors for backup age, Vault's seal, Sentinel quorum and replication lag,
  and something that sends. Then the check script of R2 goes. On 2026-12-07 the receiver
  role, the tokens and the agents on all four arrived, through `playbooks/pulse.yml`
  rather than a `pulse_agents` group; the collectors and the sender are still open.
- M5, both: `mongodb.yml` and `pulse-agent.yml` join `site.yml` when each is deployed.
  The latter, renamed `pulse.yml`, joined it on 2026-12-07.
- M6: with TLS come the redirect, HSTS, port 443 published again, Gitea's `ROOT_URL` on
  the HTTPS name, and `/git/` open to the LAN again.
- M7: Vault is upgraded first (R6.3). Then the policy and identity, the root token
  revoked, a raft snapshot in the nightly backup with a restore drill, and the sudo
  passwords of R8.7.
- M8: node3's reboot moves to R5 and the `pg_read_all_data` role to R3.4. The off-site
  copy and the offline key stay.
- Backlog: the quality-gate pipeline (R7.7).
