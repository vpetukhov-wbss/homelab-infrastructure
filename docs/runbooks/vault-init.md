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

The key is produced exactly once. On 2026-11-21 the owner ran `vault operator init` by
hand, and the key never reached paper: by 2026-12-05 nobody had it. Vault was still empty,
so it was reset (below) and initialised again with a script that does not let the
owner continue until the key is written down correctly. The owner ran it on 2026-12-06:
the read-back passed and the setup finished with the root token revoked. After Vault was
published on the overlay, which re-sealed it, the paper key unsealed it.

From node4, in a tmux window of its own that Claude opens (see below), never the one that
runs Claude Code:

~~~bash
bash ~/Projects/homelab-infrastructure/scripts/vault-init.sh
~~~

`scripts/vault-init.sh` stops unless Vault answers and is not initialised yet, so anyone
else's init is noticed. Then it:
1. initialises with one key, and shows only the key, in 11 groups of four, until the
   owner has it on paper and in the password manager;
2. clears it from the screen and from the tmux history (tmux keeps a cleared screen
   there, `scroll-on-clear`);
3. asks for it back from paper at a hidden prompt, and names the first group that
   differs, so a bad copy shows now and not at the next restart;
4. unseals with it through `sys/unseal` on standard input. `vault operator unseal` reads
   only from a terminal, and an argument would show in node1's process list;
5. runs `scripts/vault-bootstrap.sh` with the root token in its environment, and retries
   it on a typo in the new password. The bootstrap revokes the token, so it is never
   shown and nobody has to keep it.

Never put the key in the repository, a chat, a ticket or a file on a node. Losing it means
losing everything Vault holds.

`Ctrl-b` does not reach tmux from the owner's SSH client, so the owner never opens a
window. Claude opens it with `tmux new-window -n vault-init '<command>'`, without `-d`: the
attached client switches to it, and the window closes when the command ends, which
brings the owner back to Claude. Claude never reads that window. On 2026-12-06 a window
opened with `-d`, plus an instruction to press `Ctrl-b`, left the owner stuck.

Tested before the owner ran it: 14 checks against a throwaway Vault 2.2.2 on node1, with
no network, run inside a separate tmux server the way the owner runs it. They covered:
- the key shown in 11 groups, and absent from the tmux history after Enter and after
  `show`;
- the root token never on screen;
- a wrong character in group 5 reported as group 5;
- the right key accepted with its spaces, and Vault unsealed;
- differing passwords offering a retry;
- the full setup: checks, revocation and the AppRole saved in ansible-vault;
- a second run refusing, because Vault is already initialised.

### Reset an empty Vault (as on 2026-12-05)

Only while Vault holds nothing. The owner's go-ahead is needed, in their own words.

~~~bash
# on node1: stop it and keep the old data, in case the old key turns up
cd ~/stacks/edge && docker compose stop vault
mv vault-data vault-data.lost-key-$(date +%Y%m%d)
# on node4: a fresh data dir, Vault back on loopback until init
cd ~/Projects/homelab-infrastructure/ansible
~/homelab/.venv/bin/ansible-playbook playbooks/edge.yml -e vault_publish_ip=127.0.0.1
# Expect on node1: Initialized false; ss -tln shows 127.0.0.1:8200 only;
# from node4, https://10.44.0.1:8200 does not answer
~~~

After the owner's init, run `playbooks/edge.yml` without the override, which publishes
Vault on the overlay again. That recreates the container, so Vault seals, and the owner
unseals it once more with `scripts/vault-unseal.sh`, which tests the paper copy against
Vault itself. The old data directory is owned by uid 100: remove it with `sudo rm -rf`
once it is clear that the old key is gone for good. Done 2026-12-06, with the owner's
go-ahead, together with the 1.18.5 tar copy of the same Vault.

## The web UI

`https://10.44.0.1:8200/ui`, over WireGuard; method Username, user `vpetukhov`. Type the
`https://`: plain `http://` gets no page. The certificate is self-signed, so the browser
warns once ("Advanced", then continue). Vault no longer asks the browser for a client
certificate (`tls_disable_client_certs`): on 2026-12-06 the owner's Windows browser
offered one that Vault could not parse (negative serial number), and the page failed
with "This site can't provide a secure connection".

## Unseal

From node4, in a tmux window of its own that Claude opens (see above), never the one that
runs Claude Code:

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
  the listener addresses, `tls_disable_client_certs` or `api_addr` still needs a restart,
  and then the owner's unseal. For `tls_disable_client_certs` the edge role checks the
  running listener and fails until that restart.
  A single-file mount, as before, kept the old file inside the container.
- An upgrade changes the data store one way. Stop the container and copy `vault-data`
  first. The 1.18.5 copy (`/root/vault-data-1.18.5-20261205.tar`) was of the Vault
  whose key was lost; it was deleted on 2026-12-06.

## Then

1. Publish it to the overlay: `vault_publish_ip: "{{ wg_overlay_ip }}"` for
   `node1-gateway` (already in `inventory/host_vars`), run `playbooks/edge.yml`, and
   confirm with `ss -tln | grep 8200` → `10.44.0.1:8200`. The recreated container is
   sealed: the owner unseals it. Then test the attacker's path from node4 (as root): with
   `ip route add 10.44.0.1/32 via 192.168.0.101`, ports 8200 and 8201 must not answer;
   delete the route afterwards. Done 2026-12-06: both blocked.
2. The set-up is already done by `vault-init.sh` (next section).
3. The raft snapshot is in the nightly backup since 2026-12-06 (`vault.snap`, taken with
   the AppRole that the setup creates; [backup-restore.md](backup-restore.md)).

## Set up for use (once, after the first unseal)

`vault-init.sh` runs this step itself, with the root token it has just received. Run it
alone only to repeat it, for example after a rebuild of node1. **Who:** the owner, in a
tmux window of their own on node4, with a root token made with the paper key (Break
glass, below).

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
Vaults: a secret written before the snapshot read back after the restore.

The nightly archive holds `vault.snap` (since 2026-12-06). On node1, as root:

~~~bash
openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass file:/etc/homelab/backup.pass \
  -in /home/vpetukhov/backups/<archive> | tar -xzOf - ./vault.snap > /root/vault.snap
~~~

Into a rebuilt node1: start an empty Vault, initialise it with a throwaway key, unseal it,
then `docker cp /root/vault.snap vault:/tmp/` and, with the throwaway root token,
`vault operator raft snapshot restore -force /tmp/vault.snap`. Vault seals; the owner
unseals it with the paper key. Delete both copies of the snapshot afterwards. Keep the
node ID (`node1`) and `cluster_addr` of the old node, so that the restored Raft
configuration names this node as its only voter.

### Restore drill with the paper key

The monthly drill checks the snapshot only as far as it can without the key
(`raft snapshot inspect`). The whole way back, with the owner:

~~~bash
# 1. Claude, from ansible/ on node4: a throwaway Vault `vault-drill` on node1, without a
#    network and with its data in RAM, holding the newest archive's snapshot, sealed
ansible edge -b -m script -a ../scripts/vault/restore-drill-prepare.sh
# 2. The owner, in a tmux window of their own on node4: the paper key, at a hidden prompt
sh ~/Projects/homelab-infrastructure/scripts/vault-unseal.sh vault-drill
# 3. Claude: the drill Vault's cluster ID must be the live one's; then it is removed
ansible edge -b -m script -a "../scripts/vault/restore-drill-prepare.sh --check"
~~~

Step 1 also checks that the throwaway key no longer opens the restored Vault. The same
sequence (restore, the own key refused, the original key accepted, the cluster ID kept)
passed on throwaway Vaults on 2026-12-06. Step 1 then ran against the archive of
2026-12-06 10:47 UTC.

**First run, 2026-12-06: not passed.** The drill Vault refused the owner's key four times,
while the key typed in the same window a minute later unsealed the live Vault. The drill
was removed at the owner's request. What was checked afterwards:

- the same steps with a test key, on two throwaway Vaults with the drill's exact
  configuration: the restored copy opened with the original key and kept its cluster ID;
- the backup's AppRole, written at 10:04, still logs in to the live Vault, so the 10:47
  snapshot came from the current Vault and not from an earlier one.

So the key typed for the drill most likely differed from the one that opened the live
Vault, for example one misread character on the paper copy. Before the next run, find out
which copy each key came from (paper or Bitwarden) and compare the paper with Bitwarden.
The first run also showed that `--check` removed a still-sealed drill; it now keeps it.

## Rollback

Before any secret is stored, a bad init is undone by stopping the container, removing
`vault-data` and initialising again. After secrets are stored there is no rollback —
only the raft snapshot in the backups (above).
