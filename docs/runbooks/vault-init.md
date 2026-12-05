# Runbook — initialise Vault

**When:** once, before anything stores secrets in Vault. **Who:** a human. The unseal keys
and root token are produced exactly once; an agent must never see or store them.

**Why it is urgent:** whoever runs `operator init` on a reachable, uninitialised Vault
owns it. Until init, the edge role publishes Vault on `127.0.0.1` only
(`vault_publish_ip`), so only someone already on node1 can do it.

## Preconditions

~~~bash
ssh -p 2222 -i ~/.ssh/homelab-controller -o HostKeyAlias=node1-gateway vpetukhov@<node1>
docker exec vault vault status -address=https://127.0.0.1:8200 -ca-cert=/vault/tls/vault.crt
# Expect: Initialized false, Sealed true
~~~

The admin user is in the `docker` group on node1. Elsewhere, prefix `sudo`.

If it says `Initialized true` and you did not do it: **treat it as a compromise.** Vault
holds nothing yet, so stop it, move `~/stacks/edge/vault-data` aside, start it again and
initialise.

## Initialise

**One owner, one unseal key.** Shamir key shares exist to split trust between several
people. With a single owner they only multiply what must be kept safe, so this lab
uses one key, written down twice and kept in two places. With several operators, use
the defaults instead (`-key-shares=5 -key-threshold=3`, then unseal with three keys).

~~~bash
docker exec -it vault vault operator init -key-shares=1 -key-threshold=1 \
  -address=https://127.0.0.1:8200 -ca-cert=/vault/tls/vault.crt
~~~

The output contains **the unseal key and the initial root token**. Do not copy it
anywhere — not into a chat with an assistant either: write it down, then run `clear`. Store both offline
right now, in a password manager *and* on paper. Never put them in the repository, a
chat, a ticket, or a file on node1. Losing the unseal key means losing everything Vault
will ever hold.

## Unseal

From node4, in a tmux window of its own (Ctrl-b c), never the one that runs Claude Code:

~~~bash
sh ~/Projects/homelab-infrastructure/scripts/vault-unseal.sh
# type the unseal key at the hidden prompt; the status it prints must say Sealed false
~~~

By hand, on node1:

~~~bash
docker exec -it vault vault operator unseal -address=https://127.0.0.1:8200 -ca-cert=/vault/tls/vault.crt
# paste the unseal key at the hidden prompt
docker exec vault vault status -address=https://127.0.0.1:8200 -ca-cert=/vault/tls/vault.crt
# Expect: Initialized true, Sealed false
~~~

Vault **re-seals on every restart**, including node1 reboots: after each, unseal again.

## Version notes (2.x, since 2026-12-05)

- The image runs as `vault` (uid 100) from the start and has no `curl` or `wget`. The
  Compose health check uses `vault status`; its exit code 2 (sealed) still counts as
  healthy, because the seal is alerted separately.
- `disable_mlock = true` must stay explicit with Raft storage; `IPC_LOCK` is not granted.
- `sys/generate-root` and `sys/rekey` need a token since 2.0, unless
  `enable_unauthenticated_access` lists them. Decided 2026-12-05: `generate-root` is
  listed, so the paper unseal key alone makes a new root token; `rekey` is not.
- The config is a directory mount, `~/stacks/edge/vault-config/`. The edge role's
  `Reload vault` handler sends SIGHUP, which applies what Vault can reload (log level, the
  TLS files, `enable_unauthenticated_access`) without re-sealing it. A change to storage,
  the listener addresses or `api_addr` still needs a restart, and then the owner's unseal.
  A single-file mount, as before, kept the old file inside the container.
- An upgrade changes the data store one way. Stop the container and copy `vault-data`
  first; the 1.18.5 copy is `/root/vault-data-1.18.5-20261205.tar` on node1.

## Then

1. Publish it to the overlay: in the inventory set `vault_publish_ip: "{{ wg_overlay_ip }}"`
   for `node1-gateway`, run `playbooks/edge.yml`, and confirm with
   `ss -tln | grep 8200` → `10.44.0.1:8200`.
2. Set it up for use: the next section.
3. Add a raft snapshot to the backup job (`vault operator raft snapshot save`), with the
   AppRole that the setup creates.

## Set up for use (once, after the first unseal)

**Who:** the owner, in a tmux window of their own on node4, with the root token from paper.

~~~bash
bash ~/Projects/homelab-infrastructure/scripts/vault-bootstrap.sh
# asks for the root token, then a new password twice, at hidden prompts
# Expect: four steps, three checks, "revoked", then "OK. Vault is set up."
~~~

It writes the policies `admin` (`scripts/vault/admin.hcl`) and `backup-snapshot`, and
enables `userpass`, `approle` and a kv-v2 store at `secret/`. Then it creates:
- the owner's login, `vpetukhov`: policy `admin`, tokens for 1 h, renewable up to 8 h;
- the AppRole `backup`: snapshot only, usable only from inside the Vault container.

It checks that the new password logs in as admin, that the AppRole takes a snapshot that
reads back, and that `generate-root` answers without a token. It then encrypts the
AppRole's credentials into `inventory/group_vars/homelab/vault_approle.yml` and only then
revokes the root token. A failure before that point revokes nothing.

A re-run, for example after a rebuild of node1, needs a root token made with the paper key
(below). It replaces the AppRole's secret ID (the old one stops working), sets the password
again and revokes that token.

Tested on 2026-12-05 against throwaway Raft Vaults 2.2.2 on node1, with no network, using
the script unchanged:
- the setup, the checks and the revocation passed;
- a re-run replaced the secret ID;
- the backup's role took a snapshot but could not read a secret.

## Break glass: a new root token from the paper key

For a forgotten password, or a re-run of the setup. Since 2026-12-05 `generate-root` needs
no token (`enable_unauthenticated_access`), only the unseal key. On node1:

~~~bash
v() { docker exec -it vault vault "$@" -address=https://127.0.0.1:8200 -ca-cert=/vault/tls/vault.crt; }
v operator generate-root -init          # prints a Nonce and an OTP; keep both on screen
v operator generate-root -nonce=<Nonce> # asks for the unseal key; prints an Encoded Token
v operator generate-root -decode=<Encoded Token> -otp=<OTP>   # prints the root token
~~~

Use it for the one task, for example the setup script, which revokes it. Otherwise end with
`VAULT_TOKEN=<token> vault token revoke -self` inside the container. Tested on 2026-12-05
on a throwaway Vault, with no token present.

## Restore from a snapshot

`vault operator raft snapshot restore -force <file>` into a Vault that is running and
unsealed, even a freshly initialised one, replaces all of its data. That Vault seals
itself, and it then unseals with the **original** paper key, not its own. The owner's
login and the secrets from the snapshot work again. Tested on 2026-12-05 on throwaway
Vaults: a secret written before the snapshot read back after the restore. The nightly job
does not take snapshots yet (step 3 above).

## Rollback

Before any secret is stored, a bad init is undone by stopping the container, removing
`vault-data` and initialising again. After secrets are stored there is no rollback —
only the raft snapshot in the backups.
