# Runbook: node1-ci, the machine for the CI runners

**Status: steps 1 to 6 run on 2026-12-31** (the machine is `node1-ci`, the rootless daemon is up,
a container starts, the guard held from inside containers and after a reboot). Step 1's old data was
kept. Step 7 too: the GitHub runner was registered and online the same day. **No job has run on it,
and its return after a reboot is not proven.** The Gitea runner (step 8) is not applied.

The owner's decisions of 2026-12-29: once node5 carries the gateway, node1 (the Lenovo, Pentium
G620, 3.7 GB, one HDD) is **cleaned in place**, without a reinstall (Ubuntu 22.04.5 stays), and
runs CI only: the Gitea Actions runner and a self-hosted **GitHub runner for private repositories**.
Its inventory name is `node1-ci` (group `ci`). Gitea itself stays on node3.

The M10 runbooks ([ci-docker](ci-docker.md), [ci-egress-guard](ci-egress-guard.md)) were written
when node3 was to be the CI machine: where they say node3 about the CI account, the guard or the
runner, read node1-ci. Their facts measured on node3 (versions, sockets) are node3's.

## What runs there

```
node1-ci
  user@1200 (account ci; cannot start without the egress guard)
    └─ rootless dockerd
         ├─ ci-runner           Gitea Actions runner (stage runner), one job at a time
         ├─ gh-runner-org       for the GitHub organisation; the job runs inside it
         └─ job and service containers
```

All of it is in one slice: `MemoryHigh` 2600 MiB, `MemoryMax` 2800 MiB, no swap, 180 % CPU,
disk at most 80/60 MiB/s read/write. A GitHub job may use 1600 MiB and its service containers come
on top. These are starting values, not measured; a job killed for memory raises `ci:oom`.

**One GitHub runner, one GitHub job at a time.** A personal GitHub account allows only a runner per
repository, so the private repositories move to a free organisation (the owner's decision of
2026-12-30) and one runner serves them all. Further jobs wait in GitHub's queue. The Gitea runner is
separate and can run a job at the same time. The idle footprint is not measured.

The machine holds nothing that needs a backup: caches, images, work directories and runner
registrations, which a new token re-creates.

## `hidepid` and runc

`ci_docker` mounts `/proc` with `hidepid`, which hides from `busctl` the owner of the user bus; runc
then asks the system's systemd and no container starts (`Interactive authentication required`).
`/usr/local/libexec/ci-docker/busctl`, first in the daemon's `PATH`, adds the missing line. Every
run of `ci.yml` starts a throwaway container, so a broken daemon fails the run.

A container that does not run as root (the GitHub runner) shows on the host as a uid of `ci`'s
subordinate range, a bare number. The role's "`ci` sees only its own processes" check counts those
as its own.

## What a self-hosted job does not get

Read this before moving a workflow to `runs-on: [self-hosted, homelab]`.

- **None of the toolchains of GitHub-hosted images.** The official runner image has git, the
  Docker CLI, `curl`, `jq`, `unzip`, `openssl`, `python3` and `sudo`; Compose is the node's plugin,
  mounted in. .NET and Node come from `setup-*` actions; `shellcheck`, `psql`, PowerShell or a
  browser need a step in the workflow (`apt`, Playwright), or the workflow stays on GitHub.
- **No `container:` jobs** (expected, not tried): the runner's own programs, which such a job
  mounts, exist only inside its container. `docker compose` and `docker run -v` with the job's
  files do work: the work directory is a volume at the same path inside and outside (to prove in the
  pilot).
- **`services:` and Testcontainers** should answer on `localhost` (the runner uses the daemon's
  network namespace), but that is unproven until the pilot.
- **No AVX:** MongoDB 5 and later do not start, so TheBulgariaWeLost's contract tests stay on
  GitHub-hosted runners.
- **One trust domain.** Both runners and their jobs share one daemon: a job can read or change either
  runner's container and credential, and the GitHub runner keeps other repositories' checkouts and
  packages in its work volume. All repositories are the owner's.

## Before the first step

1. The gateway move ([gateway-move](gateway-move.md)) is done and verified, and the Dell has made a
   nightly backup that is on its stick.
2. The gateway move's branch and this one are merged.
3. The real inventory (git-ignored) has the group `ci` as in
   [`hosts.example.yml`](../../inventory/hosts.example.yml), and `edge_git_only_hosts: [node1-ci]`
   on the gateway. Names of private repositories go there only: this repository is public.
4. The host key is pinned as `node1-ci`: accept it only if its fingerprint equals the one already
   trusted for the Lenovo (`ssh-keygen -lF node1-lenovo`).

## Order

Run from `ansible/` on node4. Every live step waits for the owner's go-ahead.

| # | Step | Impact |
|---|---|---|
| 1 | On node1, look at what the gateway move did **not** take: `sudo du -sh /srv/node1-data/* ~/sftp` (on 2026-12-29: old Gitea, WireGuard, SFTP, Portainer and Jenkins data from before this repository, about 318 MB, and `~/sftp`) and `sudo docker system df -v` (volumes of no gateway stack). There is no other copy: **decide now** whether it goes | none |
| 2 | `ansible-playbook playbooks/ci-node-clean.yml -e ci_node_clean_confirmed=true` (add `-e ci_node_clean_old_data=true` to remove step 1's data too) | **One way:** deletes what the move left for a rollback: Vault, certificates, SFTP, RabbitMQ, backups, wg1's key |
| 3 | `base.yml`, `lan.yml`, each with `--limit node1-ci`; then `overlay.yml` (the whole mesh, never limited); then `security.yml` and `fail2ban.yml` with `--limit node1-ci`, `netconsole.yml` (without `--limit`: the role needs every sender), `alerts.yml --limit node1-ci` | a new key on the overlay as 10.44.0.5 |
| 4 | `edge.yml --limit node1-gateway` (the Caddy lock, [guard runbook](ci-egress-guard.md)) | Caddy restarts: every name behind it is down for seconds |
| 5 | On node1: `sudo bash scripts/test-ci-egress-rules.sh`; set `ci_docker_stage: base` for the group `ci` in the inventory; `ansible-playbook playbooks/ci.yml` | the rootless daemon; no runner |
| 6 | `sudo reboot` on node1 (the guard must be up before the account after a boot) | node1 only; nothing runs on it |
| 7 | The GitHub organisation and its runner, below | the organisation's jobs can run on node1 |
| 8 | Gitea runner: the upgrade and the organisation ([gitea-upgrade](gitea-upgrade.md), [gitea-repos](gitea-repos.md)), then `ci_docker_stage: runner` and `ci.yml` | Gitea is down for minutes during its upgrade |

Step 2 runs only once: it refuses a machine that has its CI identity. It also refuses until the
new gateway's own nightly unit has made a whole archive (not newer than it, not incomplete) and the
stick holds it; after a reboot of the gateway that means waiting for the next night. The machine's own `HLBACKUP` stick may stay
plugged in, unmounted: the play drops its `fstab` line and mount point and writes nothing to it.

Step 5 refuses to go on while the account `ci` could read files under `/srv`, `/opt` or the owner's
home (old data kept at step 2 is the likely case): remove it by hand or fix its modes.

Do not run `security.yml` on node4 from a tree without the Route Racoon edge rule: it would open
that port to the whole overlay.

Step 2 removes what is left of the gateway's Pulse agent. node1-ci has reported again since
2026-12-31, as `ci` on the public dashboard: host metrics, SMART and fail2ban bans, no containers
([pulse](pulse.md)). After the install, `ci` could not read its token or anything outside
`/opt/pulse-agent` under the paths step 5 checks.

## GitHub runner

The owner does steps 1, 2 and 4 in GitHub.

1. Create a free organisation (github.com/account/organizations/new?plan=free). Keep "Allow public
   repositories" off for its default runner group (Settings, Actions, Runner groups), as it is. The
   only public repository it may have is `.github` (the organisation page's README,
   `profile/README.md`): turn Actions off in it (its Settings, Actions, General).
2. Transfer the private repositories to it (each repository: Settings, General, Transfer ownership).
   Deploy keys, secrets and webhooks stay with a repository, and git and web addresses redirect; a
   repository on a free plan loses protected branches and Pages. **Never** create a new repository at
   an old address: it ends the redirect. Public repositories stay on the personal account.
   For a repository that node4 deploys or reads, do [Repositories that node4
   uses](#repositories-that-node4-uses) with the transfer.
3. Set `ci_docker_github_org: <organisation>` for the group `ci` in the real inventory and run
   `ansible-playbook playbooks/ci.yml`: it refuses an organisation with a public repository, then
   prepares the compose file, the volumes and the image.
4. In the organisation: Settings, Actions, Runners, **New runner** (Linux, x64). Copy only the token
   after `--token`; it works for one hour.
5. `ansible-playbook playbooks/github-runner-register.yml`, in your own terminal: it asks for the
   token (hidden). It ends when the runner says `Listening for Jobs`.
6. In a workflow: `runs-on: [self-hosted, homelab]`.

### Repositories that node4 uses

The company site and Content Studio deploy themselves from GitHub, and Pulse reads their pipelines,
with a fine-grained token of the personal account. Such a token reaches one owner's repositories only,
so after their transfer it is not expected to reach them (GitHub's documents do not say it outright).

1. Before: create a fine-grained token with the **organisation** as resource owner, Actions read-only,
   and keep the old one until step 3 is verified.
2. In the real inventory, change `deploy_company_repo`, `deploy_studio_repo` and `route_racoon_repo`
   to `<organisation>/<name>`; store the new token with `scripts/set-github-token.sh`.
3. Run `deploy-after-merge.yml` and `pulse.yml`, then check that the deployer and Pulse read the
   pipelines of both repositories.

Security of the runner:

- **Private repositories only.** Every run asks GitHub without credentials for the organisation's
  public repositories; if there is one besides `.github`, it removes the runner's container and fails. It runs only when
  the playbook runs; between runs GitHub's runner group setting of step 1 is what keeps public
  repositories off the runner.
- The runner starts only for the url it was registered with (the registration play records it). After
  changing the organisation, register again.
- The job's network is the CI account's: the internet, `git.<names>` and DNS, and not the LAN, the
  router, the overlay or the other nodes.
- The registration token is never in argv, a file or a container's configuration. The runner keeps
  its own credential in its volume, which jobs can read (one trust domain).
- The runner updates itself from GitHub.

**Removing the runner:** empty `ci_docker_github_org` and run `ci.yml` (removes the container); delete
the runner in the organisation's settings. Its volumes go with the weekly cleanup, or as `ci`:
`docker volume rm gh-runner-org-state gh-runner-org-work`. A full disk (`ci:disk`) is most likely the
work volume (SDKs, packages, checkouts).

## Checks

`homelab-check` alerts `ci:gh-runner-org` (not running), `ci:disk`, `ci:oom`, `ci:psi-io`,
`ci:psi-mem`, `ci:foreign`, `ci:limits` and `ci:guard`. Pulse does not see the rootless
containers. Offline tests: `ansible/roles/ci_docker/tests/`.

## Rollback

GitHub runner: empty `ci_docker_github_org`, run `ci.yml`, remove it on GitHub. The rest of the CI:
[ci-docker](ci-docker.md) and `playbooks/ci-egress-remove.yml`. Step 2 has no rollback.
