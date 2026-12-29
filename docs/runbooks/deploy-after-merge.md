# Deploy after merge

> **Status: live for HomeLab Pulse since 2026-12-07** (M9 in the [roadmap](../roadmap.md)).
> Its first real deploy, the signed merge `025d9ec`, came after CI passed. The company site
> joined on 2026-12-07: its live directory moved (the hold point, below) and its first
> release is the signed commit `772571a`. WBSS Content Studio joined on 2026-12-22 (enrolled at its
> release `cc19596`); its first release through the deployer, the signed commit `44a1a4e`, went live on 2026-12-29
(see [Releasing](#releasing)), and `03d2f45`, built from the one repository with the client in it, the same evening.

node4 looks at each app's live branch every five minutes and deploys a new commit by
itself, but only one that it can trust. Nothing pushes into the homelab: there is no
inbound port, no CI runner with a key to the servers, and no homelab credential in GitHub.

| App | Live branch | Deploys when | Deploy | Back on a failure |
|---|---|---|---|---|
| HomeLab Pulse (receiver and dashboard) | this repository's `main` | the commit changes what they are built from (`paths` in the role's defaults) and `.github/workflows/pulse.yml` passed | `playbooks/pulse-server.yml`: node4 only, with the hardware profiles the receiver already has; its role asserts health | the same playbook at the previous commit (its images are still on disk, tagged by tree) |
| Company site | its repository's `main` | any new commit; `.github/workflows/build.yml` and `validate-setup.yml` passed | the kit's `scripts/deploy.sh`: a dump first, migrations, new containers, its own check | the kit's `scripts/rollback.sh <previous version>`; the database is not rolled back (the kit's rule: a migration leaves the previous version working) |
| WBSS Content Studio | its private repository's `main` | any new commit; `.github/workflows/server.yml`, `homelab.yml` and `web.yml` passed | `/usr/local/sbin/studio-deploy` ([runbook](studio.md#deploy)): builds the image if node4 has none, refuses a `compose.yaml` that is not the reviewed one, waits for an idle moment, dumps the database, switches, and checks inside the container and through node1's Caddy | the same program puts the old image and files back, and the dump when the migrations changed and the old release is not healthy on them; it then fails, so the commit is refused |

The Pulse agents on the four nodes are not deployed this way: they run as root there, so
they stay a manual run of `playbooks/pulse.yml`.

TheBulgariaWeLost is not deployed this way either: a merge into its `main` changes nothing
on node4. Its release is pinned in `bulgaria_release` and moves by hand
([runbook](bulgaria-archive.md#deploy)), after a copy.

## What a commit must be

`/usr/local/sbin/homelab-deploy <app>` (role `deploy_after_merge`), started by
`homelab-deploy@<app>.timer`, takes the tip of the live branch and deploys it only if it is:

1. **a descendant of the commit running.** A force push, or an older signed commit pushed
   again, is refused.
2. **signed by the release key, and that key signs release merges only.** The commit must
   carry an SSH signature that `git verify-commit` accepts against
   `/etc/homelab-deploy/allowed_signers`, which holds that one key (GnuPG and X.509
   signatures are not even checked). The deploy runs code from the repository as root on
   the controller, which holds every secret. Without this check, whoever got into the
   GitHub account (a stolen browser session is enough) would own the homelab five minutes
   later. With it they also need node4's key, and because ordinary commits are not signed
   (`commit.gpgsign` is off), moving `main` on GitHub to some pushed branch commit does not
   deploy it either. A merge made in GitHub's web page is signed by GitHub and is not
   deployed. The key has no passphrase: any process running as the owner on node4 can sign
   a release, which is no more than that account can do already (it has sudo and the
   vault password).
3. **green.** Every required workflow file has a push run for that exact commit on the
   live branch, and its newest attempt succeeded. A run still going means wait for the
   next look. A red one is said once and checked again on every look, so a re-run that
   passes deploys. A token GitHub refuses (401, 403) fails the unit on every look; any
   other trouble reaching GitHub means wait.

A refused commit (not a descendant, not signed by the key, or a deploy that failed) is said
once: the unit fails and the journal has the reason; later looks stay quiet until a newer
commit arrives. A deploy is bounded (40 minutes, systemd's 45 as the backstop), and one
that was cut off by a timeout, a kill or a reboot is rolled back at the next look.
`/var/lib/homelab-deploy/<app>/status` holds the last decision (`current`, `skipped`,
`waiting`, `ci-failed`, `deployed`, `refused`, `rolled-back`, `rollback-failed`) and
`deployed` the commit counted as running. While a deploy runs, `status` still shows the
decision before it (`current <old commit>`, or `waiting`): that the unit is running
(`systemctl is-active homelab-deploy@<app>` says `activating`, and the timer's NEXT column
is empty) and the `attempt` file are what show a deploy going on.

## What it records

Besides `status` and `deployed`, each app's directory holds, for HomeLab Pulse
([runbook](pulse.md#applications-releases-and-memory-by-application) and
[pipelines](pulse.md#pipelines)):

| File | Holds | Written |
|---|---|---|
| `checked` | when it last looked | after every successful fetch, and when a deploy or a rollback ends |
| `released` | `<UTC> <commit>`: the last commit it actually deployed | after a successful deploy only; a skipped commit (nothing it is built from changed) leaves it |
| `history` | the last 20 events: `deployed`, `refused` (with `unsigned`, `untrusted-key` or `not-descendant`), `ci-failed`, `rolled-back`, `rollback-failed` | when each happens |
| `attempt-at` | `<UTC>`: when the deploy that is running began, beside the marker `attempt` | when a deploy starts; removed when it ends |
| `runs` | the last 30 deploy attempts, one line each: `<UTC end> <commit> <seconds it took> deployed\|failed` | when an attempt ends in a deploy or a failed one. An attempt that was cut off (a reboot) has no end to measure and leaves no line |

A failed write of these never stops a deploy. On 2026-12-09 the role started `released` and
`history` from the journal, so the releases before that date show too. `attempt-at` and `runs`
(the deploy time on the Pipelines screen) came with the Pipelines screen; the deployer was installed
again with them on 2026-12-09 (`playbooks/deploy-after-merge.yml`) and its first deploy after that wrote
the first line of `runs` (92 s). Until a deploy has been recorded the screen shows no deploy times and no count. `scripts/test-homelab-deploy.sh` runs the deployer against a
local origin and checks every case.

Each app deploys from a clean checkout of its own under `/srv/deploy/`, never from a
working tree. The Pulse checkout gets the real inventory and the ansible-vault files as
links (git-ignored, and excluded in the checkout). Every checkout uses
`--no-overwrite-ignore`: a commit that starts tracking such a path stops the deploy instead
of replacing the link. The fetch checks every object (`transfer.fsckObjects`) and needs
2 GB free. Neither clone takes submodules.

Running the role (`playbooks/deploy-after-merge.yml`) looks once at the end, as the timer
would, so it can deploy a signed, green commit. A manual `playbooks/pulse.yml` or
`pulse-server.yml` replaces the receiver without the deployer knowing: stop the timer first
(`systemctl stop homelab-deploy@pulse.timer`) and start it after. A run of
`playbooks/deploy-after-merge.yml` from a worktree would leave the Pulse checkout's links pointing into
that worktree: give it the real inventory with `-e deploy_inventory_source=<main checkout>/inventory`.

## Releasing

Merges into `main` are made on node4 and signed with the release key there; nothing else
is signed with it:

```sh
git checkout main && git merge --no-ff -S <branch> && git push origin main
git log -1 --show-signature          # Good "git" signature for homelab-release
```

For the company site, work is merged into `dev` (pull requests in GitHub are fine there);
a release is a merge of `dev` into `main`, made on node4 in `~/wbss`:

```sh
cd ~/wbss && git fetch origin && git switch main && git merge --ff-only origin/main
git merge --no-ff -S origin/dev && git push origin main
```

A merge into `main` made in GitHub's web page is signed by GitHub, not by the release key,
so it is refused ("no SSH signature") and nothing deploys; this is what happened to PRs
#152 to #163 on 2026-12-07. When `main` already holds everything (so there is nothing left
to merge), release its tip with a signed commit on top, without touching the working tree:

```sh
c=$(git commit-tree -S -p origin/main -m "release: main at <short>" 'origin/main^{tree}')
git verify-commit "$c" && git push origin "$c:refs/heads/main"
```

**WBSS Content Studio** is different in one way: its repository's own merges are made in GitHub's page and signed by
GitHub, so every one of them is refused. A release is the signed commit above, with the tree of `main`'s tip, on top of it, and
node4 needs a write deploy key for that repository to push it. `scripts/studio-release.sh setup` makes the key
and prints its public half (the owner adds it in the browser, with write access), and `scripts/studio-release.sh release`
shows what goes live, signs, checks the signature against `allowed_signers` and pushes without force
([runbook](studio.md#releasing)). Studio's deploy also builds an image, so it takes about six minutes after CI turns green.

Then watch it:

```sh
systemctl list-timers 'homelab-deploy@*'
journalctl -u homelab-deploy@pulse -n 20 --no-pager
cat /var/lib/homelab-deploy/pulse/status
```

A deploy happens within about five minutes of the CI passing.

To try a refused commit again (after fixing what made it fail):

```sh
sudo rm /var/lib/homelab-deploy/pulse/refused && sudo systemctl start homelab-deploy@pulse.service
cat /var/lib/homelab-deploy/pulse/status      # deployed <commit>
```

The second, `02ff22f` (a dashboard fix), deployed by itself at 11:51 UTC the same day.
The first deploy, on 2026-12-07, failed at sudo: the checkout lacked node4's own
`host_vars` (its sudo password), now linked too. Its rollback failed as well, because the
commit running then predates `pulse-server.yml`; both stopped before changing anything,
and the retry deployed.

The third, on 2026-12-09, was the signed merge `a445278` (applications and releases in
Pulse). It was pushed at 07:23:54 UTC; the look at 07:25:02 found CI green and deployed,
and `deployed a445278` was written at 07:27:07, three minutes after the push, without a
manual run. The new deployer script had been installed before the push, by
`playbooks/deploy-after-merge.yml` from the controller's checkout; afterwards, with the
timer stopped, `playbooks/pulse.yml` updated the agents (the receiver and dashboard were
already the new ones).

## Credentials (all on node4)

| What | Where | Can |
|---|---|---|
| GitHub token, fine-grained | ansible-vault `vault_github_actions_token`, deployed to `/etc/homelab-deploy/github-token` (root, 0600). Pulse's `pulse-pipelines.service` reads it too, as a systemd credential ([Pipelines](pulse.md#pipelines)) | read Actions; nothing else (Contents, Issues and Pull requests answered 403 on 2026-12-22). **On every repository of the owner's account** (31 on that day), not on the three it serves: [gap](../security/posture.md#known-gaps). It expires (`github_actions_token_expires`); replace it with `scripts/set-github-token.sh`, after making the new one for the chosen repositories only |
| Release key | `~/.ssh/homelab-release` in the owner's account | sign commits; the deployer trusts its public half only |
| Company deploy key | `/root/.ssh/deploy-company`, used through the `github-deploy-company` host alias | read the company repository; nothing else |
| Studio deploy key | `/root/.ssh/deploy-studio`, used through the `github-deploy-studio` host alias (role `studio` makes it) | read Studio's private repository; nothing else |
| Studio release key for pushes (made 2026-12-28, added in GitHub with write access, first used 2026-12-29) | `~/.ssh/github-studio-release` in the owner's account, host alias `github-studio-release` (`scripts/studio-release.sh setup`) | **push** to Studio's repository, that one only; a push deploys nothing without the release key's signature and green CI |

GitHub's SSH host keys are pinned for root from GitHub's API over verified TLS, not
scanned.

## Hold point: the company site's live directory (passed 2026-12-07)

The kit ran from `~/wbss/deploy`, which is also a working tree. Before the company site
deploys itself, its live directory moves into a clean checkout (the owner's go-ahead
first; the sites restart once, for seconds). Done on 2026-12-07 at `a774698`, after the
owner's „деплойни main“: the settings, `.state` and the dumps are in `/var/lib/wbss` (root
0700), linked from `/srv/deploy/company/deploy`; the kit's own check passed 18 of 18 there,
and the nightly copy to node3 ran from the new directory (it needed `find -H`, since
`backups` is now a link). The copies in `~/wbss/deploy` stay until step 6.

1. The owner adds root's public key (the role prints it) to the company repository as a
   deploy key, **without** write access.
2. Its PR #153 is merged into `dev` once its CI passed, then `dev` into `main` with `-S`.
3. `deploy_company_enabled: true` and `deploy_company_version` (the full commit of
   `~/wbss/deploy/.state/current`), then `playbooks/deploy-after-merge.yml`: the role
   clones the repository at that commit into `/srv/deploy/company` and counts it as
   deployed.
4. The settings, `.state/` and the dumps stay outside the checkout (`/var/lib/wbss/`,
   linked from `deploy/`), so no commit can replace them; then the kit's
   `scripts/deploy.sh` there, at that commit (its images exist, so nothing is built). The
   project name `wbss-production` and its volumes do not change.
5. `company_backup_kit_dir` to the new directory, then `playbooks/company-backup.yml`.
6. Remove the copies of the settings and dumps from `~/wbss/deploy` once the site is
   checked.

## Tested (2026-12-07)

Against a local origin, a throwaway signing key and a stubbed GitHub API, as root on
node4, every case gave the expected decision: nothing new (`current`); an unsigned commit
refused, then quiet; a commit signed by another key refused; CI running (`waiting`); CI
red (`ci-failed`), quiet on the next look, and deployed once a re-run passed; CI green
deployed by the command; a change outside the paths skipped with the checkout moved; a
green commit whose deploy failed rolled back, with the checkout and the counted commit
back on the previous one; a deploy cut off by a reboot rolled back at the next look; a
token GitHub refused (401) failing the unit; a force push of a signed side commit refused
as not a descendant. A security review (2026-12-07) found no critical or high issue; its
two medium ones (every commit was signed, so moving `main` to a pushed branch commit
deployed it; a hung deploy was retried forever) and the low ones are fixed above.

## Rollback of the mechanism

`systemctl disable --now 'homelab-deploy@*.timer'` stops every automatic deploy; deploying
by hand is as before. The role's other changes, to undo by hand if it is removed: the
script, the units and `/etc/homelab-deploy/`; `/var/lib/homelab-deploy/`; the checkouts
under `/srv/deploy/` (the Pulse one holds only links besides what is in GitHub); the
release key's git settings in the two working repositories; the `github-deploy-company` and
`github-deploy-studio` blocks in `/root/.ssh/config` and GitHub's keys in root's `known_hosts`.
