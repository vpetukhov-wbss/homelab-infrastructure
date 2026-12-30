# Repository divergence guard

**State: planned, not applied.** The role `repo_sync_check`, `playbooks/repo-sync-check.yml` and
`scripts/test-repo-sync-check.sh` exist and pass offline tests; nothing is installed on node4,
the playbook is not in `site.yml`, and the role does nothing until `repo_sync_check_enabled: true`.
Every claim about live behaviour below is **UNVERIFIED (gate: first run on node4)** unless it says
the offline test proves it.

## What it is

A `homelab-check` drop-in (`/etc/homelab-check.d/repo-sync.sh`, root 0700, contract in
[alerts.md](alerts.md#drop-ins-planned-not-yet-applied)) on node4. On every loader run (about every
5 minutes) it lists the heads and tags of each migrated repository on GitHub and on Gitea with
`git ls-remote` and compares them. After the Phase 1 migration the two must hold the same refs; a
web merge on GitHub or a push to one side only breaks that silently, and Gitea is the backed-up
copy.

Compared: the branches listed for the repository (`branches`, default `main`) and all tags
(annotated tags by both the tag object and the peeled commit). Not compared: other branches,
`refs/pull/*`, releases, wiki, issues.

## Alerts

| Key | Meaning | What to do |
|---|---|---|
| `repo:diverged:<name>` | a listed branch or a tag has another SHA (or exists on one side only) on two runs in a row. The message names the first such ref, both short SHAs (`ABSENT` = not there) and how many more | find out which side is ahead (`git ls-remote` both). A GitHub-only commit: push it to Gitea from the working copy. A Gitea-only commit: push it to GitHub first (the dual-push order is GitHub, then Gitea). Never overwrite either side with a forced update to make them equal |
| `repo:missing:<name>` | the repository does not exist on GitHub or Gitea (named in the message), on two runs in a row | renamed or deleted on one side, or `gitea_repos_list` is wrong |
| `repo:probe` | one or both sides cannot be read: timeout, refused (token, rate limit), unreadable token file, or "not found" for every repository of a side (an expired or wrong token looks like that on a private repository, so it is never reported as "missing"). The message names the first repository and the cause | check the token expiry (`github_sync_token_expires`), that Gitea is reachable over WireGuard, GitHub status. A probe also means the comparison did NOT run: divergence alerts are paused while it lasts |

Design points, proven by the offline test unless marked:

- A difference, a missing repository and a probe are each reported only when the **same** state was
  seen on the previous run (state in `/var/lib/homelab-repo-sync/`, one hash per repository). A
  push that reaches GitHub first and Gitea seconds later does not alert; a changed difference
  restarts the count. A first run can therefore never alert; the alert comes about 5 minutes later.
- With a single repository in the list, "not found" is always a probe (there is no second
  repository to prove the token works). That is the conservative choice.
- A repository that cannot be read keeps its previous divergence state; a recovered difference
  removes its state file and the loader sends one "recovered".
- Budget: calls run in parallel (6 at once), the per-call timeout shrinks with the list so that the
  run stays near 40 s (loader limit 60 s); at most 15 repositories (one output line each plus the
  probe line, loader limit 20). In the offline test five repositories with a hanging Gitea finish in
  about 16 s and 15 diverged repositories print 15 lines. Real latency: UNVERIFIED.
- Two runs at once are serialised by a lock (5 s wait, then a `repo:probe`).
- Tokens reach git only through `GIT_CONFIG_COUNT/KEY_n/VALUE_n` (`http.extraHeader`, Basic
  `x-access-token:<token>`), never argv or a URL; redirects are off (a renamed GitHub repository
  shows as a probe rather than sending the header elsewhere). The test records every child's argv.
  That GitHub and Gitea accept this header form on `git ls-remote`: UNVERIFIED (gate: first run).

## Owner step: the permanent read-only token

1. GitHub, Settings, Developer settings, Fine-grained tokens: resource owner the account that owns
   the repositories, **only the migrated repositories**, permission **Contents: Read-only** (nothing
   else), and the longest expiry you will remember to rotate (note the date).
2. Put it into ansible-vault from `ansible/` in your own terminal. There is no `ansible.cfg` at the
   repository root, so run from `ansible/` or the vault password file is not found (this is the open
   question in the [roadmap](../roadmap.md) about `scripts/set-github-token.sh`, UNVERIFIED):

   ~~~bash
   cd ~/Projects/homelab-infrastructure/ansible
   ansible-vault encrypt_string --prompt --name vault_github_sync_token
   ~~~

   Paste the token at the hidden prompt, then Ctrl-D. Put the printed `!vault` block, and
   `github_sync_token_expires: "YYYY-MM-DD"`, into `inventory/group_vars/homelab/github_sync.yml`
   (git-ignored). The variable names are in `inventory/secrets.example.yml`.
3. `vault_gitea_deployer_token` (the read-only bot) already comes from the Gitea steps.
4. In `inventory/hosts.yml`: `gitea_org` and `gitea_repos_list` (shape in `hosts.example.yml`).

## Enable

~~~bash
cd ~/Projects/homelab-infrastructure/ansible
ansible-playbook playbooks/repo-sync-check.yml -e repo_sync_check_enabled=true --check   # dry run
ansible-playbook playbooks/repo-sync-check.yml -e repo_sync_check_enabled=true
~~~

The role refuses (no change) without the inputs, with a malformed or expired token, or with more than
15 repositories. It installs the tokens (`/etc/homelab-repo-sync/`, root 0600), the drop-in and the
state directory, asserts the real modes, runs the drop-in once and shows its output. To keep it on,
set `repo_sync_check_enabled: true` in the inventory (the playbook is not in `site.yml` yet).

## Test a provoked divergence

Use a throwaway repository, not a real one: create it on GitHub and in the Gitea organisation, add
it to `gitea_repos_list` temporarily, push one commit to GitHub only, then:

~~~bash
sudo bash /etc/homelab-check.d/repo-sync.sh    # run 1: silent, records the difference
sudo bash /etc/homelab-check.d/repo-sync.sh    # run 2: repo:diverged:<name>|...
~~~

Push the same commit to Gitea and run again: silent. The real path (loader, ntfy, "recovered") is
`sudo systemctl start homelab-check` twice. Remove the throwaway repository from the list afterwards.

## Rotation

Create the new token first, run `ansible-vault encrypt_string` again, replace the block and the date,
rerun the playbook (it rewrites the token files), then revoke the old token in GitHub. The same for the
Gitea deployer token. A token about to expire is not alerted separately: expiry shows as `repo:probe`,
and the role refuses to install an already expired date.

## Rollback

Set `repo_sync_check_enabled: false`. The role never acts when disabled, so it does not remove files:
delete them by hand.

~~~bash
sudo rm -f /etc/homelab-check.d/repo-sync.sh
sudo rm -rf /etc/homelab-repo-sync /var/lib/homelab-repo-sync
~~~

The loader then recovers any open `repo:*` problems. Revoke the GitHub token if it is not coming back.

## Tests and limits

`scripts/test-repo-sync-check.sh` (offline, about 45 s) renders the drop-in with fake values and
local bare repositories as "remotes", through a recording `git` wrapper. It proves the behaviours
above and runs two mutation checks (a drop-in without the two-run rule, and one with the token in
argv, must fail their assertions). It does **not** prove: GitHub's and Gitea's real HTTP answers
(rate-limit text, 404 for a bad token, the header form, redirects), the loader running it as root with
an empty environment on node4, or real latency. State files of a repository removed from the list stay
until deleted by hand (harmless).
