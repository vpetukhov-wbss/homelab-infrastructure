# Moving the repositories from GitHub into Gitea (Phase 1.1 to 1.4)

Status: **planned, not yet applied.** Nothing here has run against GitHub or against node3. The
inventory script, the `migrate` stage of the `gitea_repos` role and the playbook were written and
tested offline (stub servers, local bare repositories) and their non-migrate API calls were rehearsed
against a throwaway Gitea 28.4.0 on node4. Every live behaviour below is `UNVERIFIED` until the gate
named next to it has been passed. GitHub stays the authority throughout; nothing in GitHub is changed.

Prerequisites, all of them separate owner-approved steps: the Gitea upgrade
([gitea-upgrade.md](gitea-upgrade.md)), the organisation and the two machine accounts with their tokens
([gitea-repos.md](gitea-repos.md)), and a backup chain that has run once. The CI is **not** a prerequisite.

## What it does

| Step | Tool | Reads or writes |
|---|---|---|
| 1.1 inventory | `scripts/github-repo-inventory.sh` | reads GitHub; writes one git-ignored file on node4 |
| 1.2 migrate | `playbooks/gitea-migrate.yml`, tag `gitea_repos_migrate` | one `POST /repos/migrate` per repository, then `PATCH` and a read-back |
| 1.4 protect | same playbook, tag `gitea_repos_protect` | branch protection through the API |
| 1.3 verify | same playbook, tag `gitea_repos_verify` | reads GitHub and Gitea, runs `git fsck` in the Gitea container |

Only code, tags, releases and the wiki are migrated. Issues, pull requests, labels and milestones are
**off** (decision 1); they stay on GitHub. New repositories start with Actions, issues and pull requests
off, and the role reads that back.

## The owner's steps

1. **Create a fine-grained GitHub token for the inventory** (GitHub, Settings, Developer settings,
   Fine-grained tokens): resource owner = your account, only the repositories in question, expiry one day,
   Repository permissions, all **Read-only**: Metadata, Contents, Actions, Secrets, Webhooks,
   Administration. (`scripts/github-repo-inventory.sh --help` lists them again.)
2. **Run the inventory in your own terminal on node4** (the token is typed on a hidden prompt; it is not an
   argument, not an environment variable, not a file):
   ```
   scripts/github-repo-inventory.sh --list repos.txt        # repos.txt: one owner/name per line
   ```
   It writes `inventory/github-inventory.json` (mode 0600, git-ignored; the script refuses a path that
   `git check-ignore` does not confirm) and prints a table and the budget figure R. A section the token may
   not read shows as "no permission" and the run continues; add the missing permission and run again if
   that section matters. **Revoke the token in GitHub when it is done.**
3. **Decide the list** from the file: for each repository the Gitea name, whether LFS is used, the branches
   to protect. Put it into the git-ignored inventory (`gitea_repos_list`, `gitea_repos_owner_user`; shape in
   `inventory/hosts.example.yml`). `lfs: true` only where the inventory found `filter=lfs`.
4. **Decide the backup design from R** (next section) before the first real migration.
5. **Pilot first, the company site last.** For each repository, separately:
   - create a fresh fine-grained token, **Contents: read** and Metadata only, one repository, expiry one day
     (the migration reads releases and the wiki through the same permission; the pilot shows if more is needed);
   - run the playbook and answer the hidden prompt:
     ```
     cd ansible && ansible-playbook playbooks/gitea-migrate.yml -e gitea_repos_only=<name>
     ```
     (`--check` first reads and writes nothing; one name per run, a comma-separated batch of at most three is
     the limit, `all` needs `-e gitea_repos_confirm_all=true`);
   - **before the first protection run, give the owner write access:** make `gitea_repos_owner_user` a member of
     the organization's Owners team (Gitea UI, Organizations, Teams), or a collaborator with write access.
     Gitea silently drops whitelist users without write access, and this role never edits a rule. The role checks
     the owner's permission on every repository first and creates no rule when it is missing;
   - **revoke the token in GitHub.** Deleting it from your terminal is not enough; nothing stored it.
6. The verification runs in the same playbook run, so it uses the same token. To verify again later
   (`--tags gitea_repos_verify`) a new short-lived read-only token is needed; the permanent one for the
   divergence guard (plan 1.6) is a separate step.

Never pass the token with `-e`: it would land in the shell history and in the process list. The prompt is the
only way in.

## The backup-size rule (plan 1.7)

R is the sum of the GitHub sizes in KiB, printed by the inventory script and stored in its output under
`budget`. GitHub's `size` does not count LFS objects or release assets, so add them if the inventory shows LFS
or many releases.

- **R at or below 2 GB:** the nightly Gitea dump design stays (node1 keeps about 21 R, node3 about 31 R plus
  2 R plaintext and about 2 R temporarily; R = 1 GB is about 35 GB on node3 and 21 GB on node1).
- **R above 2 GB:** the design changes before migrating: `git clone --mirror` on node4 (SSD) refreshed by the
  divergence-guard timer, plus a small database dump only. Do not migrate into a backup chain that cannot hold it.

## What is verified (by the role, on the effective state)

| Check | How | Where |
|---|---|---|
| the repository is complete and private | `GET /repos/{org}/{repo}`: not `empty`, has a default branch, not a mirror, `private` | after migrate |
| Actions, issues, pull requests off | `PATCH`, then a `GET` that must show all three false | after migrate |
| owner may push | `GET /repos/{o}/{r}/collaborators/{owner}/permission` must say write, admin or owner, before any rule is created | protect |
| branch protection | `POST /branch_protections` (push only by `gitea_repos_owner_user`, no force push, no required signatures, no status-check contexts), then `GET` and compare | protect |
| heads and tags equal | `git ls-remote --heads --tags` on both sides from node4, compared ref by ref (the first differing ref is named) | verify |
| releases equal | published (non-draft) releases listed through both APIs, compared by tag name | verify |
| repository intact | `git fsck --connectivity-only` inside the container (timeout variable; drop the argument for a full check) | verify |
| no remote | the `config` of the bare repository and of its wiki (`<name>.wiki.git`, when present) has no `remote.*` key | verify |
| no trace of the token | the first 8 characters after the token's type prefix are searched (prefix passed by stdin) in the repository directory and the wiki directory, outside `objects/`, and in the Gitea database files | verify |

Existing things are never changed: a repository that exists and is not empty is skipped (protection and
verification still run); an existing branch protection that differs fails the run with an instruction; an
existing repository that is empty, has no default branch or is a mirror fails the run and says to delete it
in the Gitea UI. Nothing is deleted by Ansible.

`refs/pull/*` is ignored in the comparison. An **existing** repository with Actions, issues or pull requests on
**fails the run** unless the owner says which case it is: `-e gitea_repos_enforce_units=true` after an interrupted
migration (switches them off, only while the CI is not enabled), or `-e gitea_repos_keep_units=true` once the CI
stage turned Actions on on purpose (the CI stage sets it). A green run therefore never hides units left on.

## Token handling, and why

- The GitHub token is asked once (`vars_prompt`, `private: true`), exists in the controller's memory for the
  run, and is used in exactly three ways: in the body of the `POST /repos/migrate` request (sent from node4
  to the Gitea overlay address, not through SSH to node3), as a `Bearer` header to list GitHub releases, and
  in a git config file for `git ls-remote`. Every task that holds it has `no_log: true`.
- One exception, accepted: the verification's token-trace task runs on node3 and receives only the first 8
  characters after the token's type prefix (about 48 bits, no credential) on stdin of `docker exec`, through SSH and
  Ansible's temporary module payload (removed after the task; `no_log`). The full token never goes to node3.
- The git config file is `0600` in a `0700` directory that the run creates on node4 and removes in an
  `always` section. **Do not "simplify" this to `environment:`**: Ansible puts a task's `environment`
  into the command line of its `sh -c` wrapper, so the value is visible in `ps` and in `-vvv` output even
  under `no_log` (observed on this controller, ansible-core 2.22).
- The Gitea tokens are the vault variables `vault_gitea_provisioner_token` (write) and
  `vault_gitea_deployer_token` (read, for `git ls-remote`).
- GitHub endpoints are fixed by an assertion to `https://github.com` and `https://api.github.com`; only the
  offline test overrides them (`gitea_repos_allow_test_endpoints`).

## When something fails

| Symptom | Meaning and next step |
|---|---|
| migrate: `HTTP 401` or `403` | provisioner token wrong, revoked, or missing `write:repository`; check with `scripts/gitea-new-token.sh` |
| migrate: `HTTP 422` or `500`, or no answer | read `docker logs gitea` on node3. A GitHub token that cannot read the repository, a name Gitea refuses, or a host outside `ALLOWED_HOST_LIST` look alike |
| migrate: `-1`, no answer within the timeout | Gitea may still be working or may have finished. Wait a few minutes, then run the playbook again: a GET decides, the request is never repeated. If an empty or half-made repository is left, delete it in the Gitea UI first |
| "empty or incomplete" | an interrupted migration. Delete the repository in the Gitea UI (Settings, Delete this repository) and run again |
| units still on after the run, or the run fails on an existing repository with units on | the migration succeeded but the switch-off did not (or the CI enabled them). Run again with `-e gitea_repos_enforce_units=true` (only while the CI is not enabled), or switch them off in the repository settings; `-e gitea_repos_keep_units=true` if they are on on purpose |
| "has no write access" | the owner cannot push, so no rule was created. Add the owner to the Owners team or as a collaborator with write access, run again |
| refs differ | do not push to Gitea. Delete the Gitea repository in the UI and migrate again, after reading how it differs (the message names the first ref) |
| releases differ | usually an asset host missing from `ALLOWED_HOST_LIST` (next section), or a draft release; the message names the counts |
| the token's prefix was found | revoke the GitHub token at once and look with the same `grep` inside the container |

Resume a failed run with the tag of the half that failed (`--tags gitea_repos_protect`, and so on); each half
reads the state itself. The prompt appears every time.

## Interplay with `EGRESS_MODE=strict`

The Gitea role sets `[migrations] EGRESS_MODE=strict` with
`ALLOWED_HOST_LIST=github.com,api.github.com,*.githubusercontent.com`. That set is a **pilot value**: which
hosts the release assets and LFS objects use is proven by the pilot, not assumed
(`UNVERIFIED (gate: first real migration of a repository that has a release asset)`). If the pilot shows
another host (the migration fails, or the releases differ), add that host to
`gitea_hardening.migrations.ALLOWED_HOST_LIST` in `ansible/roles/gitea/defaults/main.yml` and converge the
Gitea role, nowhere else. Never relax `EGRESS_MODE` to make a migration pass.

## Rollback

- A migrated repository is removed by deleting it in the Gitea UI. GitHub is not changed by any step, so
  there is nothing to restore there and **no restore from backup is needed**.
- Branch protection is removed in the repository settings (Branches).
- Revoke the GitHub tokens (GitHub, Developer settings). Nothing else holds them.
- If the migration filled the disk or the backup chain, delete the repositories in the UI and decide R again.

## Rehearsed offline

- `scripts/test-github-repo-inventory.sh` (13 checks): stub GitHub on loopback, a `curl` shim that records
  argv and environment, a pty for the hidden prompt, 403 on one endpoint, mode 0600, no token in the output.
- `ansible/roles/gitea_repos/tests/run.sh` (20 checks): stub Gitea, local bare repositories for GitHub and
  Gitea, a docker shim, a process watcher for the token in argv or environment, `-vvv` output scanned.
- A throwaway Gitea 28.4.0 on node4 confirmed the API fields the role reads and writes (`empty`, `mirror`,
  `has_actions`, `has_issues`, `has_pull_requests`, `rule_name`, `push_whitelist_usernames`,
  `enable_force_push`, release `draft`), that a migrated repository has no `remote.*` key, the repository path
  `/data/git/repositories/<org>/<name>.git`, and that `git ls-remote` accepts the token as a basic-auth password.

## Still `UNVERIFIED` (each is a live gate)

- Gitea's migration of releases and the wiki with the pilot's token permissions, and the host set of
  assets (gate: pilot repository).
- Whether Gitea stores the migrate task's token encrypted or not at all, so that the database search can only
  show that no plaintext is left (gate: pilot, then the same search by hand).
- `private: false` in the list: Gitea is expected to keep the repository private because of
  `FORCE_PRIVATE`; the role asserts it after the migration (gate: first migration of a public repository).
- The time of `git fsck` and of the token search on a large repository on node3's disk (gate: the largest
  repository).
- Whether the owner's push is allowed by the whitelist: it holds only if the owner has write access. The role
  checks the permission endpoint first (that an organization owner reports admin there is `UNVERIFIED`, gate: first
  protection run) and the read-back shows an empty list otherwise.
- Gitea's own limit for a migration, `[git.timeout] MIGRATE` (documented default 600 s; not checked at 28.4.0, and the
  Gitea role sets none), may stop a large repository before the 3600 s client timeout and leave an abandoned
  repository (gate: the largest repository; if it bites, the Gitea role owner raises it).
