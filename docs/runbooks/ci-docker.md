# Runbook: rootless Docker CI (plan step 0.4)

> **2026-12-29: the CI machine is node1-ci (the Lenovo that carried the gateway), not node3.** Where
> this runbook says node3 about the CI account, its daemon, the runner or the slice, read node1-ci;
> Gitea stays on node3. The order of work, the machine's budget and the GitHub runners are in
> [ci-node](ci-node.md). Facts measured on node3 (versions, sockets, the CPU) are node3's.

**Status: stage `base` applied on node1-ci on 2026-12-31** ([ci-node](ci-node.md)); this page was written for node3 and its `UNVERIFIED` marks have not been revisited. Stage `runner` (the Gitea runner) is not applied. The role
(`ansible/roles/ci_docker`), the playbook (`ansible/playbooks/ci.yml`) and the tests exist and
were checked offline. Every statement about live behaviour is marked `UNVERIFIED (gate: 0.4д)`
(or the gate that decides it) until the step has run. The playbook is in `site.yml` and inert at
stage `none` (the default), which changes nothing. **Verified on Ubuntu 22.04 only** (node3,
kernel 5.15): the role refuses 24.04 and later while `kernel.apparmor_restrict_unprivileged_userns`
is 1 (AppArmor then blocks the user namespaces rootlesskit needs; the fix is the sysctl set to 0 or
an AppArmor profile for rootlesskit, proved by hand, then the gate extended). Not tried on a 24.04
host: `UNVERIFIED`.

## Purpose and architecture

Gitea Actions jobs need Docker (Testcontainers starts a PostgreSQL for the integration tests).
Handing a job the root daemon's socket would be root on node3, so the jobs get a **second
Docker daemon**, rootless, owned by an unprivileged account:

- account `ci`, uid 1200, home `/var/lib/ci-docker` (0700, outside `/home/<owner>`), nologin, no
  supplementary groups, subuid/subgid `ci:165536:65536`;
- the daemon runs in the lingering user manager `user@1200.service` as the user unit
  `ci-docker.service`; socket `/run/user/1200/docker.sock`; data root `/var/lib/ci-docker/docker`;
- **root writes nothing inside the account's tree.** Jobs hold the socket and can plant symlinks in
  any path the account owns, so a root-run Ansible task that creates, chowns or follows a path
  there would turn a job into root-owned files. Everything the role templates is root-owned
  outside it: `/etc/ci-docker/` (runner config and health script, compose file, `daemon.json`,
  the `ci-base` Dockerfile) and `/etc/systemd/user/` (`ci-docker.service`,
  `ci-docker-cleanup.*`; the name is not `docker.service`, which would collide with LocalStack's
  user unit). The runner reads its config from a read-only directory mount. What the account
  owns (data root, volumes, `.runner`) is only read or fixed *as the account* (`runuser`). The
  guard `tests/test-no-root-writes.sh` fails the build when a task regresses this;
- the runner (`gitea/runner`, the renamed act_runner) is a container inside that daemon and
  mounts that socket; every job container is created through it;
- the whole account is capped by the slice `user-1200.slice` (memory, CPU, tasks, I/O);
- everything the account sends leaves through the egress guard (role `ci_egress`,
  [`ci-egress-guard.md`](ci-egress-guard.md)); the Caddy lock on node1 lets it reach the `git`
  name only.

```
Gitea (root daemon, node3) <-- https://git.<names> via Caddy on node1 --+
                                                                        |
user@1200.service  (starts only after homelab-ci-egress.service)        |
  `- ci-docker.service (rootless: rootlesskit + slirp4netns, port driver none)
       |- ci-runner  (gitea/runner, socket mounted, 256 MB)  -----------+
       `- job containers (850 MB, 1 CPU, 512 pids), image ci-base:local
```

### The accepted deviation, and what contains it

`.claude/agents/cicd-engineer.md` says jobs get no Docker. The owner accepted the deviation
(plan decision 3, 2026-12-09), conditional on the Testcontainers pilot (step 0.4д): if the
pilot fails, this goes back to the owner.

A job with the daemon's socket is **root in a user namespace, which is uid 1200 on the host**.
It can read the runner's credential, create containers with any mount the account can reach,
and start units in the account's lingering user manager. It is not root on the host. What
contains it: the egress guard (private ranges dropped by uid, DNS and Caddy:443 allowed), the
Caddy lock, an account with no groups and a 0700 home, `hidepid=2` on `/proc` (the account sees no
other uid's process or command line), a pre-flight read check of a listed set of paths (regular
files, depth 6: it catches known mistakes, it is neither exhaustive nor a boundary), the slice limits, the `ci:foreign` alert, an org-scope runner whose token is
reset after registration, the "Restricted" job token, and gate A (the site deploys only when
Gitea CI **and** GitHub CI are green). All repositories belong to the owner and pull requests
stay on GitHub, so the residual risk is accepted by the owner.

**Residual, also accepted:** the guard filters network traffic only. As uid 1200 a job still reaches
the host's world-connectable unix sockets and abstract sockets (`dockerd-rootless.sh` copies up `/etc`
and `/run`, which are symlinks to the host's `/run`, and there is no PID namespace), can bind-mount
any host path the account can read into a sibling container started through the socket, and can run
units in the account's own user manager (`systemd-run --user` through `/run/user/1200/bus`, in the
init network namespace). `snapd`'s socket is world-writable and its API is root-equivalent: whether
`snapd` is disabled on node3 (`systemctl disable --now snapd.socket snapd.service`) is a separate
owner decision that the pilot probe below informs. `UNVERIFIED (gate: 0.4д)`.

## Budget (node1-ci: 2 cores, 3.7 GB, one HDD, no other service)

| Item | Value | Why |
|---|---|---|
| Slice `user-1200.slice` | `MemoryHigh` 2600 MiB, `MemoryMax` 2800 MiB, `MemorySwapMax` 0 | starting values, not measured: about 0.35 GB for the idle stack, 1.6 GB for a job, 0.25 GB for a Testcontainers PostgreSQL; about 0.9 GB stays for the system |
| Gitea job container | 1600 MiB with swap, 2 CPUs, 1024 pids | runner config `container.options` |
| Gitea runner container | 256 MB, 256 pids | compose |
| GitHub runner container | 1600 MiB, 2 CPUs, 1024 pids; its job runs inside | compose ([ci-node](ci-node.md)) |
| `CPUQuota` | 180% | SSH and monitoring answer while a job builds |
| `TasksMax` | 4096 | |
| `io.max` | 80 MiB/s read, 60 MiB/s write on the physical disk | starting values, tune by measuring |
| Disk | images 5-10 GB; alert at 25 GB of data root | the limit is HDD throughput, not space |

The pilot (0.4д) measures the idle stack and the peak (`memory.current`, `memory.peak` of the slice)
and records them here. A pilot that runs throttled (`ci:psi-mem`, a slow first job) is the signal to
change `ci_docker_slice_memory_high_mib` and `..._max_mib`. The numbers are not changed without that
measurement.

`IOWeight` is **not** used: it needs bfq or iocost and the disk runs `mq-deadline`, so a
weight would be accepted and silently ignored. Absolute `io.max` limits on the whole disk are
the only I/O control that works there. The role resolves the disk at apply time (filesystem
of the home, through LVM to the single physical disk) and refuses anything but exactly one
`disk`. The limit is bound to the disk's **stable `/dev/disk/by-id` name** (`ata-` first), not to
`sda`: with a USB backup stick in the machine the kernel may name the stick `sda` and the HDD `sdb`,
and a kernel name would put the throttle on the stick. Without a by-id name the run prints a loud
WARNING and binds the kernel name. The role asserts that the major:minor in the slice's `io.max`
is the backing disk's, and the `ci:limits` alert of the drop-in re-checks on every
`homelab-check` run that `io.max` still names the configured device at the configured rates.
`UNVERIFIED (gate: 0.4в)`: that systemd 249 accepts a by-id symlink in `IOReadBandwidthMax=` and
prints it back as given (the assertion also accepts the kernel name). The values are role variables (`ci_docker_slice_*`, `ci_docker_io_*`).

## Variables and stages

`ci_docker_stage`: `none` (default) | `base` | `runner`. Defaults are in
`ansible/roles/ci_docker/defaults/main.yml`, all prefixed `ci_docker_`.

| Stage | Does | Does not |
|---|---|---|
| `none` | prints one line | everything else |
| `base` | OS gate, account, subids, `hidepid=2` on `/proc`, pre-flight read check, guard (`ci_egress`), slice and delegation drop-ins, linger, rootless daemon, the `ci-docker.sh` alert drop-in | no image, no runner: nothing can run a job |
| `runner` | `base`, then preconditions, the ci-base image, the test PostgreSQL image, runner registration and start, cleanup timer | |

Tags: `ci_prep`, `ci_guard`, `ci_slice`, `ci_daemon`, `ci_image`, `ci_runner`, `ci_monitor`;
`disruptive` on every task that restarts `user@1200` or the daemon, or builds the image. Every
phase after the guard re-asserts the guard from the kernel first, so `--tags ci_daemon` cannot
get past a missing guard. Keep running with `-e ci_docker_stage=runner` after the runner exists:
the `ci:runner-container` check of the drop-in is rendered only at that stage.

The port driver is `ci_docker_port_driver: none`: nothing a job runs can publish a port on the
host. `builtin` is **not a working fallback**: while the egress guard is on, a published port of
the rootless daemon cannot serve a loopback or private peer, because the guard drops every reply
(SYN-ACK and data) of a socket owned by uid 1200 to those ranges. The pilot question (step 0.4д)
is therefore whether Testcontainers can reach its containers on the rootless bridge gateway
**inside the daemon's own network namespace** (no host socket involved), not "none or builtin".
A failed pilot is never fixed by loosening 127/8 or 10/8 in the guard; it goes back to the owner
(accepted deviation). Record the decision here. `UNVERIFIED (gate: 0.4д)`:
`--port-driver=none` with Docker 29.4.2 and Testcontainers; that the guard drops the replies.

## Order of steps (plan 0.4)

By-hand commands as the CI account use this function. `runuser` keeps the caller's working
directory, which the account cannot stat (the caller's home or the repository), and the account's
`HOME` is not the caller's: hence `cd /` and `HOME`. The role does the same (`chdir:`, `HOME=`).

~~~bash
ci() { sudo sh -c 'cd / && exec runuser -u ci -- env HOME=/var/lib/ci-docker XDG_RUNTIME_DIR=/run/user/1200 DOCKER_HOST=unix:///run/user/1200/docker.sock "$@"' sh "$@"; }
~~~

Each step: what, command, expected result, verification, rollback, and the owner's phrase.
Run from `ansible/` on node4 (`~/homelab/.venv/bin` on `PATH`). The real inventory defines
`gitea_org` and `edge_git_only_hosts` (see `inventory/hosts.example.yml`).

### Before everything: gate 0.0 and the owner's task

- Gate 0.0 (`scripts/ci-feasibility-gate.sh`) decides whether Node 24 and the .NET SDK start on
  node3's CPU (no SSE4.2, POPCNT or AVX). The role's image smoke test repeats it inside
  `ci-base`; nothing here claims they run. If the gate fails, stop and revise the plan.
- **Owner-only prerequisite (plan 0.4a):** `/opt/redis/*` are world-readable (0664, owner the
  login user; `redis.conf` may hold a password). The owner reads them and runs `chmod 0600` or
  deletes what is not needed, by hand, **before the stage**. The same applies to
  `/opt/node3/docker-compose.yml` (0644; a read-only look found 4 lines matching
  pass/secret/token/key: check them). The role never changes other people's modes; its
  pre-flight fails and names the files. The check covers a listed set of paths only
  (`ci_docker_forbidden_read_paths`: `/opt`, the owner's home, `/srv`, `/etc/wireguard`,
  `/etc/homelab-alerts`, `/etc/homelab`, `/root`, `/mnt`, `/etc/ssh`, `/var/backups`, and the state
  directories of `homelab-check`, `pulse-agent`, `fail2ban`, `docker`, `containerd` under
  `/var/lib`), regular files, depth 6, minus an allow list of public material. It is neither
  exhaustive (sockets, devices, other paths, deeper files) nor a security boundary: a pass means
  "nothing found in those paths". The same look by hand:

~~~bash
sudo -u nobody find /opt /srv /etc/wireguard /etc/homelab-alerts /root -xdev -type f -readable 2>/dev/null | head
~~~

### a) Preparation. Phrase: „приложи ci на node3“

Covers a), b) and c): everything up to the reboot. No runner, no Actions on any repository, so
nothing can start a job.

1. Offline tests of the guard on node3 itself, as root, **before the first apply** (gate 0.4b):
   `sudo bash scripts/test-ci-egress-rules.sh`. `UNVERIFIED (gate: 0.4b)` on iptables 1.8.7.
2. The Caddy lock on node1, under a rollback timer: see
   [`ci-egress-guard.md`](ci-egress-guard.md), section "Applying it". It sets
   `edge_git_only_hosts` and runs `edge.yml`, which **restarts Caddy** (`admin off`): every
   name behind it, the public site included, is down for a few seconds. The `ci_egress` role
   refuses to run unless the lock names this host.
3. Dry look (reads only, changes nothing; the first run has no account yet, so the check-mode
   result is only partial: steps that need the account or its daemon are skipped):

~~~bash
ansible-playbook playbooks/ci.yml -e ci_docker_stage=base --check --diff
~~~

4. Apply the base stage, under a rollback timer as in
   [`firewall-with-rollback.md`](firewall-with-rollback.md):

~~~bash
ansible-playbook playbooks/ci.yml -e ci_docker_stage=base
~~~

Order inside the stage is load-bearing: OS gate -> prep (packages, account, subids, read check) -> hidepid -> guard
(`ci_egress`) -> kernel check of the guard -> slice and delegation drop-ins -> linger (starts
`user@1200` at once) -> unit and `daemon.json` -> daemon -> assertions -> drop-in.

**Alerts to expect at the live gates:** the role runs its own client calls (`docker build`, `pull`,
`run`, registration, `compose up`) in a transient system scope made by root (`systemd-run --scope`,
cgroup `/system.slice/run-*.scope`), which the `ci:foreign` check recognises by the whole path, so a
long build does not raise a false alert. The detector stays strict for everything else: a process of
uid 1200 anywhere else (a shell, a look-alike scope in the account's own manager) still alerts. If one
`ci:foreign` and its `recovered` still appear during a build or registration, it is a client call
that escaped the scope: look at `/proc/<pid>/cgroup` before dismissing it. `UNVERIFIED (gate: 0.4д)`:
that `systemd-run --scope` places the call at that path on systemd 249.

**Expected and verified by the role, from the kernel and systemd, not from Ansible:**

| Check | Reads |
|---|---|
| OS | `/etc/os-release` is Ubuntu 22.04, or a later Ubuntu where `kernel.apparmor_restrict_unprivileged_userns` is 0 or absent |
| `/proc` hidden | `findmnt -no OPTIONS /proc` has `hidepid=2` (or `invisible`); `ps` as `ci` lists only `ci` |
| guard first | `systemctl show user@1200.service` has `homelab-ci-egress.service` in `Requires` and `After`; `iptables -w -t raw -S` (and v6) via `ci_egress`'s assert |
| limits loaded | `systemctl show user-1200.slice`: `MemoryHigh/Max`, `MemorySwapMax`, `TasksMax`, `CPUQuotaPerSecUSec`, `IORead/WriteBandwidthMax`; `DelegateControllers` of the manager |
| limits enforced | cgroup files of the slice: `memory.max`, `memory.high`, `memory.swap.max`, `cpu.max`, `io.max` (major:minor of the backing disk, found through its by-id name), `pids.max`; `cgroup.controllers` of `user@1200.service` contain `cpu io memory pids` |
| rootless, cgroup v2 | `docker info --format json` as `ci`: `name=rootless`, `CgroupVersion 2`, storage driver `overlayfs`/`overlay2`, no "No cpu/memory/pids limit support" warning |
| pinned flags | `/proc/<rootlesskit>/cmdline` has `--net=slirp4netns --port-driver=none --slirp4netns-sandbox=true --slirp4netns-seccomp=true --disable-host-loopback`; `/proc/<slirp4netns>/cmdline` has `--enable-sandbox --enable-seccomp --disable-host-loopback` |
| nothing published | `ss -ltnHe` shows no listener with `uid:1200` |
| root daemon untouched | `docker ps -aq` of the root daemon is identical before and after |

By hand, the same, as an independent check:

~~~bash
sudo systemctl show user@1200.service -p Requires -p After
sudo iptables -w -t raw -S OUTPUT | sed -n 2p        # the first rule: the jump for uid 1200
sudo cat /sys/fs/cgroup/user.slice/user-1200.slice/{memory.max,memory.high,memory.swap.max,cpu.max,pids.max,io.max}
ci docker info | grep -Ei 'rootless|cgroup|storage driver|warning|No '
sudo ss -ltnHe | grep 'uid:1200' || echo "no listener of ci"
~~~

`UNVERIFIED (gate: 0.4в)`: all of the above on node3, including that slirp4netns 1.0.1 (2021,
libslirp 4.6.1) accepts the three pinned flags (the flags exist since 0.4.0 and the role's
assertion proves it), and that the rootless overlay storage works on kernel 5.15.

**hidepid on `/proc` (stage `base`, before the daemon can start).** The role writes
`proc /proc proc defaults,hidepid=2 0 0` to `/etc/fstab`, remounts `/proc` live, and asserts from the
kernel's side: `findmnt -no OPTIONS /proc` shows `hidepid=2` and `ps -eo pid,user` run as `ci` lists
no process of another uid. Why: Ansible's `environment:` puts `KEY=value` into the argv of the module
wrapper (seen on the controller), `/proc` is mounted without hidepid on node3, so any local uid reads
every `/proc/<pid>/cmdline`; the CI account is the first hostile local uid. Persistence across a boot
relies on `systemd-remount-fs.service` applying the fstab options of `/proc` (systemd 249):
`UNVERIFIED (gate: 0.4г)`, the reboot proves it (`findmnt -no OPTIONS /proc` after the boot).
No `gid=` exemption was needed: read-only on node3 (2026-12-10) the processes of non-root users are
`lxd`, `systemd-network`, `systemd-resolve`, `_chrony`, `syslog`, `messagebus` and one
`netconsole-*` receiver, and the Pulse agent reads only global files of `/proc` (`meminfo`,
`stat`, ...) from the agent source; root (Ansible `become`, Docker, fail2ban, `homelab-check`) keeps
ptrace access and sees everything. What only a live gate can show (`UNVERIFIED (gate: 0.4в)`):
after the remount, `systemctl --failed` is empty, `loginctl list-sessions` and a new `sudo` work,
`systemctl status pulse-agent chrony fail2ban rsyslog systemd-resolved` are active, `docker ps`
works, and `sudo systemctl start homelab-check` runs clean. Roll back with
`sudo mount -o remount,hidepid=0 /proc` and delete the `proc /proc` line of `/etc/fstab`. If one
service really needs to see other uids, set `ci_docker_hidepid_gid` to a group holding only that
service's account (the option is `hidepid=2,gid=<number>`), never to a group the CI account is in.
Other nodes are unchanged; a fleet-wide `hidepid` is a candidate for the owner, not a task.

**Rollback (base):** stop the daemon and the user manager, then remove the guard, never the
other way round:

~~~bash
ci systemctl --user stop ci-docker
sudo systemctl stop user@1200.service
sudo loginctl disable-linger ci
# then remove the guard (destructive, refuses without the confirmation):
#   ansible-playbook playbooks/ci-egress-remove.yml -e ci_egress_remove_confirmed=true
# (written by the guard's own work package; see ci-egress-guard.md)
~~~

The plan says the guard stays while the daemon exists. Removing the account and its home
(`/var/lib/ci-docker`) is a separate, manual decision (it deletes the data root).
The root-owned files stay until removed by hand: `/etc/ci-docker/`, `/etc/systemd/user/ci-docker.service`,
`ci-docker-cleanup.{service,timer}`, `/etc/systemd/system/homelab-ci-disk.{service,timer}` (disable
the timer first), `/usr/local/libexec/homelab-ci-*`, `/etc/homelab-check.d/ci-docker.sh`
(or set `ci_docker_monitor_enabled: false` and run the stage, which removes the monitoring files).

### d) Reboot proof. Phrase: „рестартирай node3“

> For node1-ci this is a plain `sudo reboot`: it holds no data and runs nothing else
> ([ci-node](ci-node.md), step 6). The rest of this section is about node3's standby and Redis.

Before the phrase can be used, the Redis failover and the order for node1 must be done per
[`redis-failover-and-reboots.md`](redis-failover-and-reboots.md) and
[`node-restart.md`](node-restart.md): the runner will reach Gitea through Caddy on node1, and
node3 holds the PostgreSQL standby and a Redis replica. A data-node reboot needs the owner's
exact phrase, with impact and rollback stated first.

After the reboot, nothing may need a hand: the guard, the user manager (linger), the daemon.
The proof (contract K4, `ci_egress` `assert_boot_proof`) is asserted by stage `runner` before
it registers anything:

- the current boot id differs from `/var/lib/homelab-ci/egress-installed-boot-id`;
- in this boot `homelab-ci-egress.service` became active before `user@1200.service` ran its
  first process (monotonic timestamps);
- the chain and the jump exist now.

~~~bash
sudo systemctl show homelab-ci-egress.service -p ActiveEnterTimestampMonotonic
sudo systemctl show user@1200.service -p ExecMainStartTimestampMonotonic   # must be larger
sudo systemctl is-active user@1200.service; ci systemctl --user is-active ci-docker
~~~

`UNVERIFIED (gate: 0.4г)`. If the guard started after the user manager, the proof fails: do not
continue; fix the unit ordering first.

### e) Scratch runner and scratch repository (plan 0.4д). Same phrase as a), after d)

Preconditions, asserted by the stage in this order, each failing with a message that says what
to do: `gitea_org` is defined and well-formed; Gitea answers through Caddy (see below). That the
organisation exists is **not** probed separately: the token command is, and when it yields no
token the stage stops with a fixed message (organisation missing, create it with
`gitea-repos.yml`, stage `org`, [`gitea-repos.md`](gitea-repos.md); Gitea container name; config
path). The command's own output is hidden because it is the token; Gitea answers through Caddy (`/api/healthz`, as root and as
`ci`); **the Caddy lock is effective in the kernel's and Caddy's view**: from node3, `curl
--resolve <name>.<names>:443:<edge overlay ip>` to `vault`, `rabbitmq`, `bulgaria`, `admin` (the
list `ci_docker_locked_names`; adapt it to `edge_private_sites`) and to a name that does not
exist must all fail with an empty reply (000), while the `git` name answers; the K4 boot proof.

~~~bash
ansible-playbook playbooks/ci.yml -e ci_docker_stage=runner --tags ci_image   # at a quiet hour: heavy on the one disk
ansible-playbook playbooks/ci.yml -e ci_docker_stage=runner
~~~

1. **The image `ci-base`** (one image for the labels `ubuntu-24.04` and `ubuntu-latest`): built
   inside the rootless daemon from a context that holds only the Dockerfile. `FROM`
   `ci_base_image_ubuntu` (digest-pinned in `images.yml`), `ca-certificates curl git jq unzip
   xz-utils tzdata python3 libicu74 libssl3t64`, Node `24.24.0` from the official tarball
   (SHA256 pinned), .NET SDK `10.0.403` from the official tarball (SHA512 pinned); no docker CLI,
   no sudo. Checksums were looked up on 2026-12-09 from the vendors' files and computed locally.
   The SDK is the one the plan names (the company site's `global.json`); 10.0.405 was the
   newest that day. A local image has no registry digest and its apt layer floats on every rebuild,
   so the image is **trust-on-first-build**: after the first build the role prints a ready-to-paste
   line `ci_docker_base_image_id: sha256:...`. The owner accepts the image and pins that line in the
   real inventory **before the first job**; the ID is asserted on every later run (a rebuild with
   different packages then stops the run for a decision). It is rebuilt only when the hash
   label (the Dockerfile with every version and checksum) changes. Changing the SDK: build the
   image first, then merge the repository's `global.json`. Size measured on node4 (plain
   `docker build`, a different CPU): 1.08 GB uncompressed; `node --version` and `dotnet
   --list-sdks` ran there. That proves nothing for node3's CPU: `UNVERIFIED (gate: 0.0)`.
   The role then runs a smoke test in the image and fails loudly if the binaries do not start.
2. **The test image** `ci_test_image_postgres` is pulled ahead of any job, at a quiet hour
   (`--tags ci_image`): a pull hits the one disk together with the standby. `nice`/`ionice` on
   the client are symbolic (the daemon writes); the real limit is `io.max`.
3. **The runner** (`ci_runner_image`, pinned in `images.yml`), run **inside** the rootless daemon
   with `docker compose` as `ci`; the account's socket is mounted as `/var/run/docker.sock`
   (the one accepted socket mount); named volumes `ci-runner-data` and `ci-nuget`;
   `restart: unless-stopped`; 256 MB; `cap_drop: ALL` and `no-new-privileges`
   (`UNVERIFIED (gate: 0.4д)` that the runner works without capabilities; if not, relax them and
   say so here). The config directory is mounted as a **directory**; a changed config or
   health script restarts the runner from a handler.
4. **Registration, without the token touching argv, a file, compose or the log.** The token comes
   from `docker exec -u git gitea gitea --config /data/gitea/conf/app.ini actions
   generate-runner-token --scope <gitea_org>` on the **root** daemon's container. It goes through
   Ansible memory, the module's stdin, a shell variable of the `ci` process, and `docker run
   --rm -e GITEA_RUNNER_REGISTRATION_TOKEN` into a one-shot `gitea-runner register` container;
   the tasks have `no_log`. Only when `.runner` is absent from the data volume (asked as `ci`; a
   symlink there stops the stage). The one-shot container has a fixed name
   (`ci-runner-register`) and is removed in an `always` step; a leftover from a killed run is
   removed at the next run, but until then it holds the token in `docker inspect`: **if a run
   was interrupted during registration, reset the token in the Gitea UI before anything else**. This is
   deliberately **not** a compose `environment:` entry: compose resolves it into the container's
   config, where every `docker inspect` (any job has the socket) would read it for the life of
   the container. Nothing needs the token after registration, and the compose file has none.
   `GITEA_INSTANCE_URL` is `https://git.<names>` (the guard allows Caddy:443 and nothing else;
   not the overlay URL).
5. **Reset the registration token** in the Gitea UI (organisation, Actions, Runners): the
   token is long-lived and is not consumed by registration, so the value that passed through the
   run must be made dead. The registered runner continues with its own credential.
6. **Assertions of the stage:** the runner container runs and is not restarting after 30 s
   (restart count 0); `.runner` exists in the volume with mode 0600, owned by `ci`; the runner
   logged `declare successfully`; the container's image is the pinned one; a throwaway
   container with `--cpus=1 --memory=64m` reads `cpu.max` `100000 100000` and `memory.max`
   `67108864` (**proves cpu and memory delegation works**); `docker ps -a` shows only the
   runner, `docker volume ls` only `ci-nuget` and `ci-runner-data`, `docker network ls` only
   `bridge host none`.
7. **The cleanup timer** (see Day 2).

Then the scratch repository (a repository of the organisation with Actions enabled **for it
only**), per plan 0.4д:

- the egress matrix `scripts/ci-egress-matrix.sh`
  ([`ci-egress-guard.md`](ci-egress-guard.md), section "The in-job matrix"): PostgreSQL, Redis,
  RabbitMQ, Vault, SSH, the router, the bridge IP blocked; Caddy closes
  vault/rabbitmq/bulgaria/admin; DNS and Gitea work. Each block is confirmed by the DROP rule's
  counter, since a closed port looks blocked too;
- repeat it after a restart of the root Docker, `ufw reload`, `systemctl restart user@1200`,
  stopping the guard (`user@1200` must stop) and the node3 reboot;
- the **Testcontainers pilot** (П10), with the job environment set by the runner config
  (`TESTCONTAINERS_RYUK_DISABLED=true`, `DOTNET_gcServer=0`, `DOTNET_TieredPGO=0`,
  `DOTNET_CLI_TELEMETRY_OPTOUT=1`, `DOTNET_NOLOGO=1`, `MSBUILDDISABLENODEREUSE=1`,
  `NUGET_XMLDOC_MODE=skip`, `NUGET_PACKAGES=/nuget`), `dotnet build -m:1` and `dotnet test
  --max-parallel-test-modules 1`. Pass criteria: one integration test class passes; afterwards
  `docker ps -a`, `docker volume ls`, `docker network ls` are clean; the job's `cpu.max` and
  `memory.max` match its limits; during the run `ss -ltn` shows the PostgreSQL port and access
  from the LAN and the overlay fails; the standby's replay lag is unchanged. If it can reach
  the PostgreSQL container only through a published host port, it fails: with the guard on, `builtin`
  cannot serve loopback or private peers (see Variables and stages), and the guard is not loosened.
  Record the decision here; if it fails, go back to the owner (accepted deviation);
- the **host-surface probe** (a probe, not an automated row; its outcome decides whether `snapd` is
  disabled on node3, a separate owner decision): from a job-started container with the host's
  `/run` mounted, `docker run --rm -v /run:/h <image> curl --unix-socket /h/snapd.socket
  http://localhost/v2/system-info`. A JSON answer means a job can reach the root-equivalent snapd API
  as uid 1200; record the outcome here. Also record the measured idle stack and the peak of
  `memory.current`/`memory.peak` of the slice (see Budget);
- also: leftover containers are removed after a cancelled job, `actions/checkout@<SHA>` from
  github.com works, the format of `path`, a re-run is one record with `run_attempt` 2.
  `UNVERIFIED (gate: 0.4д)` for all of it.

**Rollback (runner):** stop the runner, then the daemon, then the user manager (guard stays):

~~~bash
ci docker compose -f /etc/ci-docker/runner/docker-compose.yml down
ci systemctl --user stop ci-docker
sudo systemctl stop user@1200.service
~~~

Delete the runner in the Gitea UI so that it is not shown offline for ever, and set
`gitea_monitor_runner_offline` back to false.

### f) Actions on a real repository. Phrase: „пусни Actions на <репо>“

Only after d) and e). Enabling Actions on a repository is the owner's phrase per repository.
Set `gitea_monitor_enabled` and `gitea_monitor_runner_offline` to true in the inventory and run
`ansible-playbook playbooks/gitea.yml --tags gitea_monitoring`: the runner-offline,
queue and failure alerts are database checks owned by the `gitea` role and are switched on
only once the new runner has registered (earlier they would alert from the Gitea upgrade on).
`ci:runner-container` is this role's own check and is active from stage `runner`.

## Monitoring (drop-in `/etc/homelab-check.d/ci-docker.sh`)

Installed by this role (root, 0700), run by `homelab-check` as a subprocess; each key is
one alert: `ci:disk` (data root over 25 GB; `homelab-ci-disk.timer`, a role-owned unit, measures
every 6 h and the drop-in only reads `/var/lib/homelab-ci/ci-disk`. A `du` started from the check
itself never survived: `homelab-check.service` is a oneshot unit and systemd kills what is left in
its cgroup. The idle I/O class is ignored on mq-deadline, so the rarer run is the real saving. No
reading for 12 h, or none ever and a marker older than 12 h, is `ci:probe`, never silence), `ci:psi-io` (avg300 full > 15 or some > 40),
`ci:psi-mem` (avg300 some > 10 or full > 1), `ci:oom` (the slice's `oom_kill` grew within 24 h),
`ci:foreign` (a TCP listener owned by uid 1200 in the host namespace, or a host process of the
uid that is neither inside a `docker-<id>.scope` nor in the allowed set: dockerd, containerd,
rootlesskit, slirp4netns, runc and the user manager's own helpers; the cleanup service
is recognised by its cgroup, and the role's own client calls by their root-made scope
`/system.slice/run-*.scope`, matched on the whole path; the allowed comm list is deliberately not
widened with `docker`, `nice`, `env` or `sh`, so a job cannot hide behind those names),
`ci:limits` (`io.max` of the slice does not name the disk configured in the unit drop-in at the
configured rates: a device enumerated differently after a boot, or an emptied `io.max`; the
device is re-resolved to major:minor on every run), `ci:runner-container`, and `ci:probe` when a reading is
impossible (a silent drop-in must never look healthy). Thresholds are `ci_docker_monitor_*`.
Job processes appear on the host as uid 1200 (container root), which is why they are told
apart by the cgroup. `UNVERIFIED (gate: 0.4д)`: the exact cgroup path of a container under the
systemd cgroup driver of the rootless daemon; a false `ci:foreign` is loud, not silent, and
is fixed by extending the pattern. The guard has its own key `ci:guard` (role `ci_egress`).

PSI is system-wide: it also shows the PostgreSQL standby, the 22:30 Gitea dump and the backups that
share the disk, so `ci:psi-io` does not always mean CI. There is no hysteresis (a value near a
threshold can alert and recover repeatedly); a two-reading rule as in the repo-sync drop-in is a
candidate if it proves noisy. After a slice recreation, a counter that restarted above zero counts
as a recent OOM kill. The baseline looked at on node3 (avg300 io some 1.6, memory some 0.07) is far
below the thresholds.

## Day 2

- **Read the limits:** `sudo cat /sys/fs/cgroup/user.slice/user-1200.slice/{memory.current,memory.events,io.max,pids.current}`;
  pressure: `cat /proc/pressure/{io,memory}`; the account's daemon: `ci docker ps -a`.
- **Cleanup:** a user-level timer in the `ci` manager (never root's cron), weekly,
  `Sun 03:30` plus up to 30 minutes, no catch-up at boot. `/usr/local/libexec/homelab-ci-docker-cleanup`
  (root-owned) removes dangling images and build cache beyond 2 GB always, and, when no
  container but the runner runs, stopped containers (one by one, never the runner), unused
  networks and dangling volumes except `ci-nuget` and `ci-runner-data`. Idleness is re-tested
  before each destructive group; networks and volumes younger than an hour are left alone (a job
  may be starting); a removal that fails is skipped, not fatal. Never `-a`, never
  `--volumes`, never as root. Test of the selection logic with a stubbed `docker`:
  `bash ansible/roles/ci_docker/tests/test-cleanup.sh`. Run it now:
  `ci systemctl --user start ci-docker-cleanup.service`.
- **Upgrading the runner:** change `ci_runner_image` in `images.yml` (index digest), check the
  new release's `config.example.yaml` against `runner-config.yaml.j2`, run the stage. The
  compose file recreates the container; `.runner` in the volume survives.
- **Upgrading ci-base:** change the version and checksum variables, run `--tags ci_image` at a
  quiet hour; the hash label triggers the rebuild. Then pin the new image ID.
- **Re-registering** (runner deleted in the UI, or after a Gitea restore): stop the runner,
  remove `.runner` from the volume as the account (`ci rm
  /var/lib/ci-docker/docker/volumes/ci-runner-data/_data/.runner`),
  run the stage; then reset the token again. After any Gitea restore also rotate the tokens
  ([`gitea-restore.md`](gitea-restore.md)).
- **node1 is down:** the runner and the jobs reach Gitea only through Caddy on node1, so new
  commits get no CI and wait; commits that are already green are still deployed because the
  deployer reaches Gitea directly. Nothing to do on node3; the runner reconnects. Do not
  "fix" it by adding an overlay or LAN address to the guard.
- **Out of memory kill:** `ci:oom`; look at `memory.events` and at which job; lower the job's
  parallelism before raising limits.

## Known limits and `UNVERIFIED` items

- **No hard disk cap (accepted risk).** The data root sits on node3's one root filesystem, shared
  with the PostgreSQL standby, Gitea and the backups. A job can fill it (build cache, or containers
  started through the socket). The controls only react: `ci:disk` (25 GB, measured every 6 h), the
  runner health check (min free 4096 MB stops new jobs only) and the weekly cleanup. A real cap
  needs a dedicated loop-mounted or LV filesystem for the data root: a decision for the owner,
  not part of this stage.
- The pre-flight read check scans a listed set of paths (regular files, depth 6) and is neither
  exhaustive nor a boundary (see step a). `/var/lib` as a whole is not scanned: 3683 files there are
  world-readable by design (measured on node3), so only the credential-holding state directories
  are listed; `/etc/ci-docker` is left out because its files are the role's own and secret-free.
  A readable secret elsewhere is not found.
- Node/.NET on node3's CPU: gate 0.0. The role smoke-tests them and fails loudly.
- `--port-driver=none` and Testcontainers; the fallback and its trade-off above (gate 0.4д).
- The rootless daemon's storage on kernel 5.15 and `slirp4netns` 1.0.1: gate 0.4в.
- `/proc/pressure` readable inside the runner container (the health script then only
  checks free space); `cap_drop: ALL` for the runner; the socket mount path under rootlesskit's
  `/run` copy-up (the documented source is `$XDG_RUNTIME_DIR/docker.sock`).
- `docker_host: ""` mounts the socket into the jobs (that is the point); `"-"` would not.
- Upstream facts checked at the pinned versions: `gitea-runner` v6.2.0 (`register
  --no-interactive --instance --name`, the `GITEA_RUNNER_REGISTRATION_TOKEN` variable, every key
  of the rendered config against its `config.example.yaml`, the `declare successfully` log
  line, `GITEA_MAX_REG_ATTEMPTS`), `dockerd-rootless.sh` of 29.4.2 on node3 (the
  `DOCKERD_ROOTLESS_ROOTLESSKIT_*` names), slirp4netns 1.0.1 flags, Gitea 28.4.0
  `actions generate-runner-token --scope <org>`.

## Offline tests

~~~bash
export PATH="$HOME/homelab/.venv/bin:$PATH"
cd ansible && ansible-playbook --syntax-check playbooks/ci.yml
ansible-lint playbooks/ci.yml roles/ci_docker; yamllint roles/ci_docker playbooks/ci.yml
bash roles/ci_docker/tests/test-cleanup.sh            # cleanup selection against a stubbed docker
bash roles/ci_docker/tests/test-ci-docker-dropin.sh   # the alert drop-in against fake /proc, cgroup and state
bash roles/ci_docker/tests/test-prep-assert.sh        # the account assertion against a fake getent result
bash roles/ci_docker/tests/test-no-root-writes.sh     # no root-run task in the account's tree; symlink refusal
bash roles/ci_docker/tests/test-byid.sh               # the stable by-id name of the throttled disk
bash roles/ci_docker/tests/test-hidepid-os.sh         # the hidepid and OS-gate assertions (stubbed findmnt, ps)
~~~
