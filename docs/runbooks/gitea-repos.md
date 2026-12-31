# Gitea organisation and machine accounts (role `gitea_repos`)

Status: **planned, not yet applied.** Nothing here has run against node3. The role, the
playbook and the token script were rehearsed against a throwaway Gitea 28.4.0 on node4 (see
"How this was rehearsed"); the live Gitea on node3 still runs the old version until the
upgrade ([gitea-upgrade.md](gitea-upgrade.md)), and every live behaviour below is
`UNVERIFIED (gate: plan step 0.3)` until it is run there.

## Purpose

Five repositories are to move into Gitea under one organisation. Before any migration, Ansible
must create, reproducibly, the organisation and two machine accounts:

| Account | Kind | Purpose |
|---|---|---|
| `homelab-provisioner` | regular user, **not admin** | owns the organisation; its token drives the API tasks |
| `homelab-deployer` | **Bot, restricted, not admin** | read-only: code and Actions status of the deployed repositories |

The organisation is private. A team `deployers` (units `repo.code` and `repo.actions`, both
read, all repositories, cannot create repositories) holds `homelab-deployer` as its only member.
The organisation's name is the inventory variable `gitea_org` (documented in
`inventory/hosts.example.yml`; the real value is in the git-ignored inventory).

## Stage model

`gitea_repos_stage` is `none` by default: the role prints one line and ends, so a normal
`site.yml` run changes nothing. `org` runs the two halves below. Phase 1 (migration, deploy
keys, branch protection) is planned and **not implemented**; it will add a stage value and one
task file per concern, and reuse `tasks/api.yml` (the one authenticated API call).

| Tag | Half | Needs |
|---|---|---|
| `gitea_repos_accounts` | machine accounts through the Gitea CLI (`docker exec`) | the Gitea container only |
| `gitea_repos_org` | organisation, team, membership through the API | `vault_gitea_provisioner_token` |

The halves are separate because Gitea issues the first token: the role cannot make its own.

## Sequence (each step waits for the owner's go-ahead)

1. Accounts (Ansible):
   `cd ansible && ansible-playbook playbooks/gitea-repos.yml -e gitea_repos_stage=org --tags gitea_repos_accounts`.
   Needs `gitea_org` in the inventory. Creates the Bot (no password: a Bot cannot have one) and the
   provisioner (random password, printed once by the CLI and discarded under `no_log`, so nobody
   can sign in as it until a password is set on purpose).
2. Tokens (the owner, in their own terminal on node4; the token is never shown):
   ```
   scripts/gitea-new-token.sh homelab-provisioner vault_gitea_provisioner_token write:organization,write:repository
   scripts/gitea-new-token.sh homelab-deployer    vault_gitea_deployer_token    read:repository
   ```
   Both land ansible-vault-encrypted in `inventory/group_vars/homelab/gitea.yml` (git-ignored) with
   `gitea_provisioner_token_expires` / `gitea_deployer_token_expires`. `--dry-run` checks everything
   (inventory reach, container, account, vault write path) without issuing a token or writing.
3. Organisation (Ansible):
   `ansible-playbook playbooks/gitea-repos.yml -e gitea_repos_stage=org --tags gitea_repos_org`
   (or without `--tags` to run both halves; the second run changes nothing).

## Verification

The role asserts the effective state, not that tasks ran: both accounts exist, neither is an admin,
types are Bot and User (`gitea admin user list`); the organisation exists and is `private`; the team
grants exactly `repo.code` and `repo.actions` read, includes all repositories and cannot create
repositories; the deployer is the team's only member and reads back as `restricted: true`,
`is_admin: false`, `type: Bot`; the provisioner is an organisation member and not an admin.
An existing team that differs is **not** edited: the role fails and says so.

Manual checks (the deployer token, `read:repository`; from node4 over the overlay, never in argv):
`GET /api/v1/repos/search` answers 200, and once a repository exists
`GET /api/v1/repos/<org>/<repo>/actions/runs` answers 200 (the `repo.actions` unit is why).

## Tokens, expiry and rotation

- Gitea 28.4.0's CLI has **no expiry option** (`gitea admin user generate-access-token --help`:
  `--username --token-name --scopes --raw`). The `*_expires` dates are the owner's rotation
  deadline, 180 days by default (`--expires-days N`). The role warns when the provisioner's date has
  passed; Gitea itself does not stop the token.
- Rotation: `scripts/gitea-new-token.sh ... --rotate` issues a new token and replaces the variable.
  **It does not revoke the old one**, and the CLI has no list or delete command for tokens
  (`gitea admin user` offers create, list, change-password, delete, generate-access-token,
  must-change-password, disable-2fa, change-type). Rehearsed way to retire a provisioner token:
  set a password (`gitea admin user change-password --username homelab-provisioner --password ...`,
  in the owner's terminal), then `DELETE /api/v1/users/homelab-provisioner/tokens/<name>` with
  basic auth (answers 204 and the token then gets 401). Names are `ansible-<UTC timestamp>`;
  `GET /users/<name>/tokens` lists them. **The deployer is a Bot: it cannot have a password
  (`a bot account cannot have a password or authentication source`), so its token cannot be
  retired this way. UNVERIFIED (gate: first rotation):** options are `change-type` to a regular
  user for the rotation, or deleting the row from the database with Gitea stopped. Decide before
  the first deployer rotation; until then treat the deployer token as long-lived and read-only.

## Security notes

- **No admin token.** `POST /admin/users` needs `write:admin`; no token with site-admin reach is
  ever created. Accounts are made by the CLI, which needs the container, not a token. The script
  refuses scopes containing `admin` or `all`.
- **Restricted, read-only deployer.** A restricted user sees only what a team or collaboration
  grants it; the team gives read on code and Actions and nothing else.
- **`repo.actions` is required.** With only `repo.code` the deployer's `/actions/runs` call returns
  an error.
- The provisioner token (`write:organization,write:repository`) is the most powerful secret this role
  holds; it cannot administer the site. API calls send it in a header on the overlay/loopback
  address (plain http, WireGuard encrypts the overlay); it is never in a URL, argv, log or env
  file, and every task holding it has `no_log`.
- Emails use `gitea.invalid`, never a real domain.

## How this was rehearsed

On node4, a throwaway `gitea/gitea:28.4.0` (the digest pinned in `images.yml`; SQLite, fresh data
directory, `--memory 512m`, bound to 127.0.0.1) was driven by the real role through a scratch
playbook that is not committed: `hosts: controller`, `-e gitea_repos_container=<name>
-e gitea_repos_api=http://127.0.0.1:<port>/api/v1 -e gitea_org=example-org`, the provisioner token
issued with the same CLI command the script uses. The scratch Gitea and directory were removed
afterwards. Both halves ran twice; the second run reported `changed=0`. `scripts/test-gitea-new-token.sh`
tests the token script offline with fake `ansible`/`ansible-vault`.

## Planned for Phase 1, not implemented

Deploy-key registration per repository (read-only, create-if-absent, assert), repository
migration (code, tags, releases, wiki), branch protection on `main`, and `has_actions` off until CI is
enabled. They are separate task files behind new stage values, using the same API helper.
