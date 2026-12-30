# Dual push: every push goes to GitHub and to Gitea

Status: **planned, not applied.** This is Phase 1.5 of the Gitea migration. Nothing below has been
run on a real working copy. Everything that depends on the live Gitea is marked
`UNVERIFIED (gate: Phase 1.5)`. Placeholders: `example-org`, `example-repo`, `gitea.example.com`,
`<port>`; the real values live in the git-ignored inventory and the owner's notes, never here.

## What it is and the property it gives

In each working copy `remote.origin.pushurl` is set **twice**: GitHub first, Gitea second. A plain
`git push origin main` then pushes to both. Fetching still comes from GitHub, which stays
authoritative.

The property: **Gitea never holds a commit that GitHub lacks.** Git pushes the URLs in the configured
order and an unreachable URL is a fatal error that skips the rest. Gitea is reachable only over
WireGuard, so a push without WireGuard reaches GitHub, fails on Gitea, and exits non-zero. A GitHub
outage stops the push before Gitea.

This is behaviour of git, not a documented guarantee. `scripts/test-dual-push.sh` proves it offline
with the installed git (tested here: git 2.53.0; it checks the case "first URL unreachable, second
not pushed" explicitly and fails loudly if a git version ever continues instead). Re-run it after a
git upgrade.

What it does **not** give: a push that reached only GitHub leaves Gitea behind until the next push
(see below), and a change made in GitHub's web UI (merge, edit) is invisible to Gitea. The divergence
guard catches both, see the last section.

## Setup per working copy

Where the values come from:

- GitHub URL: the existing `origin` URL of the working copy.
- Gitea URL: `ssh://git@<gitea host>:<port>/<org>/<repo>.git`. Host and SSH port are the overlay
  address and Gitea SSH port from the inventory / overlay documentation (UNVERIFIED (gate: Phase 1.5):
  the final SSH port is fixed when Phase 1 is applied). The organisation is `gitea_org`.

Run on the laptop (node4) and on the Mac (the Mac needs its WireGuard profile first), per repository:

```bash
cd <repo-checkout>
# 1. dry run (default): shows the current config, the plan and the exact git config commands
~/Projects/homelab-infrastructure/scripts/dual-push-setup.sh --repo . \
  --github git@github.com:example/example-repo.git \
  --gitea ssh://git@gitea.example.com:<port>/example-org/example-repo.git
# 2. apply: add --apply (it reads the config back and asserts the order)
# 3. verify later at any time: add --check (exit 0 = fine, one line per finding)
```

The script never touches branches, refs or the network and never writes `~/.ssh/config`. It refuses
a non-work-tree, a missing remote, credentials inside a URL, an `http(s)` Gitea URL (unless
`--allow-http`) and identical URLs. `--apply` is idempotent.

### SSH entry and host-key pin (owner's step)

The script prints this snippet; add it to `~/.ssh/config` yourself:

```text
Host gitea.example.com
  HostName gitea.example.com
  Port <port>
  User git
  ConnectTimeout 5
  StrictHostKeyChecking yes
  IdentitiesOnly yes
  IdentityFile ~/.ssh/<key-registered-in-gitea>
```

`ConnectTimeout 5` is what makes a push with WireGuard down fail in five seconds instead of waiting
for a TCP timeout. Pin the host key; do **not** use `accept-new`:

1. On the Gitea node read the fingerprint yourself: `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`
   (if Gitea's built-in SSH server answers on that port, its own key is the one to compare).
2. From your machine, with WireGuard up: `ssh-keyscan -p <port> -t ed25519 gitea.example.com > gitea-hostkey`
   then `ssh-keygen -lf gitea-hostkey`.
3. Only if the two fingerprints are identical, add the line to `~/.ssh/known_hosts`.

The SSH key for Gitea is registered by the owner in the Gitea web UI (no personal access tokens, no
credentials in URLs).

## Test with a throwaway branch (WireGuard OFF, then ON)

```bash
git switch -c dual-push-test && git commit --allow-empty -m "dual push test"
```

1. WireGuard **off**: `git push origin dual-push-test`.
   Expected (UNVERIFIED (gate: Phase 1.5)): GitHub accepts the branch, then an `ssh: connect ... timed
   out` / `Connection refused` error for Gitea, `Could not read from remote repository`, and exit
   status 128. This is the normal "reached only GitHub" state.
2. WireGuard **on**: `git push origin dual-push-test` again. Expected: both URLs are pushed; Gitea
   receives the commit the first push could not deliver.
3. Compare, SHA per side must be identical:

```bash
git ls-remote git@github.com:example/example-repo.git refs/heads/dual-push-test
git ls-remote ssh://git@gitea.example.com:<port>/example-org/example-repo.git refs/heads/dual-push-test
```

4. Clean up: `git push origin --delete dual-push-test` (deletes on both), then
   `git switch main && git branch -D dual-push-test`.

Do this only on a repository that is already migrated (Phase 1.2) and protected (1.4): the protection
whitelist must allow the owner's push.

## After a push that reached only GitHub

Nothing is lost and nothing is wrong on GitHub. Push again when WireGuard is up:
`git push origin <branch>` (the missing commits are carried; there is nothing to "catch up" by hand).
Tags are not carried by a plain push: use `git push --follow-tags origin main` for annotated tags on
the pushed commits, or `git push --tags origin` for all tags. Both reach both URLs (proven offline).

## Release procedure: unchanged

`git merge --no-ff -S ... && git push origin main` stays as it is (see
[deploy-after-merge.md](deploy-after-merge.md)). The push now also feeds Gitea. node4 still deploys
signed releases; with the AND-gate planned for deploys, a green CI in both systems is needed (planned,
not applied).

## What the divergence guard catches

Planned (WP-P1c): [repo-sync-check.md](repo-sync-check.md), a check on node4 comparing heads and tags of
GitHub and Gitea for every repository and alerting through ntfy when they differ twice in a row. It
catches: a push that reached only GitHub and was never repeated, a merge or edit made in the GitHub web
UI, and a push to one side only. It does not stop anything; it only tells the owner. The runbook does
not exist yet.

## Rollback

Per working copy, instantly, no data is involved:

```bash
git config --unset-all remote.origin.pushurl
git remote -v        # push is now back to the fetch (GitHub) URL
```

Gitea keeps whatever it already received; nothing in GitHub changes.
