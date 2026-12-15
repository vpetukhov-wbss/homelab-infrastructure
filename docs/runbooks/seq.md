# Runbook: Seq (structured logs)

**State:** deployed on node4 on 2026-12-15 (roles `seq` and `seq_backup`, playbooks `seq.yml` and
`seq-backup.yml`). It answers on the overlay address only, and since the owner's go-ahead for
`edge.yml` the same day also under the private name `https://seq.homelab.<domain>`. Nothing sends
logs to it yet. Planned, not done: the Pulse row, the first clients, and the move of The Cunning
Bears' own Seq to this one.

## What it is and where it runs

Seq 2026.2.17886 (the image is pinned by digest as `image_seq` in
`inventory/group_vars/all/images.yml`), in Docker Compose on node4, in `/opt/homelab/seq`. The data
is in `/opt/homelab/seq/data` (owner uid 10001, mode 0700).

It runs on node4 because that is the only machine with an SSD and AVX, and Seq's store writes all
the time. The three servers have spinning disks, and disk I/O is the ceiling there. node4 is a
laptop on Wi-Fi: while it is down, a client that cannot reach Seq queues or drops its events, as that
client is set up to do.

Cost, measured on 2026-12-15: about 60 to 85 MiB of RAM when idle. 100 000 events of about 190
bytes each took about 19 MB on disk and 114 MiB of RAM, on a throwaway instance. node4 had 180 GB
free of 231 GB. The container is capped at 768 MiB of memory (swap off), one CPU and 256 processes.

The container runs as uid 10001 (no account of the host may use it, the role checks), with a
read-only root file system, all capabilities dropped except `NET_BIND_SERVICE` (the server binary
carries that file capability, and without it the exec fails), `no-new-privileges`, a small tmpfs for
`/tmp` and no core dumps. The role reads the effective state and asserts it: `docker port`, `ss` and
the process's own `/proc/1/status` (no capability in effect, no new privileges).

## Reaching it

| Port | Serves | Bound to | Used by |
|---|---|---|---|
| 8097/tcp | the web UI and the REST API | `10.44.0.4` | the servers over wg1 (tested from node3), the owner's devices over wg1 (tested from the owner's laptop and with `probe-as-device.sh`), Caddy on node1 for the name |
| 5341/tcp | ingestion only (CLEF and OTLP over HTTP, the API answers 404 here) | `10.44.0.4` | the programs that send logs (none yet) |

Docker's publishing bypasses ufw, so what keeps both private is the bind address and the overlay
guard. No ufw rule was added. Seq has a login of its own, and ingestion needs an API key.

The private name `seq.homelab.<domain>` has been live since 2026-12-15, when `playbooks/edge.yml` ran
with the owner's go-ahead (it restarts Caddy on node1, so every name dropped for a few seconds). The A
record points at node1's overlay address `10.44.0.1`, and Caddy's private listener there (overlay
and devices only) sends the name to `10.44.0.4:8097`. The wildcard certificate covers it, so none
was issued for it. In a browser use `https://`: Seq's canonical address is the name, so its session
cookie is Secure. `http://10.44.0.4:8097` still answers over WireGuard, for scripts and the API. Roll
back by removing the `seq` entry of `edge_homelab_private_sites` and running `edge.yml` again. The role
only creates DNS records, so the record `seq.homelab.<domain>` in Cloudflare is deleted by hand.

The attacker's path, tested on 2026-12-15 from node3 (a LAN machine that is also on wg1):

~~~bash
# on node3, as root
ip route add 10.44.0.4/32 via 192.168.0.35
for p in 8097 5341; do timeout 3 bash -c "</dev/tcp/10.44.0.4/$p" && echo "OPEN $p"; done
ip route del 10.44.0.4/32 via 192.168.0.35
# Expect: no OPEN line.
~~~

Over wg1 the UI's `/health` answered 200 and a post without a key got 401. Along the LAN route both
ports gave no answer, and the overlay guard's DROP counter on node4 rose from 35 to 45 packets
(`iptables -w -t raw -L HOMELAB-OVERLAY-GUARD -n -v -x`). node4's LAN address `192.168.0.35` answered
neither port.

The name, tested the same day along the same paths. From the owner's laptop (`10.44.1.11`, a device)
`https://seq.homelab.<domain>/health` answered 200 with the certificate verified, and
`scripts/probe-as-device.sh` passed 24 of 24 from `10.44.1.250`, Seq's two ports and its name among
them. From node3 along a LAN route to node1's overlay address (`ip route add 10.44.0.1/32 via <node1's
LAN address>`), ports 443 and 80 got no answer and node1's guard counted 49 dropped packets. Against
node1's public listener, 44 requests to the home's public address and 13 from node3 to node1's LAN
address got no Seq content, whatever the SNI and Host (the name with a trailing dot, in upper case,
with port suffixes, HTTP/1.0, an absolute-URI request line): with the name's SNI the handshake
completes under the wildcard certificate and Caddy closes the connection, and without an SNI the
handshake fails. Caddy was down for about 2 seconds during the restart. The lock in Caddy's private
block that should refuse clients outside the overlay does not run, for this name and for the older
ones: see the gap in [posture](../security/posture.md#known-gaps).

## Sources and keys

Ingestion needs an API key (`RequireApiKeyForWritingEvents`). The role creates these keys from the
tokens in the vault:

| Key | May | Use |
|---|---|---|
| `ansible` | what the role needs (settings, keys, signals, retention) | the role itself |
| `backup` | System only: ask for a backup, read settings | the nightly job of role `seq_backup` |
| `ingest-homelab`, `ingest-pulse`, `ingest-company`, `ingest-cunningbears` | ingest | one per source |

An ingest key stamps its own `Application` property on every event it carries, whatever the event
says, so one source cannot pass as another. To add a source, add its name to `seq_sources` (role
defaults), add a 32-digit hex token for it under `vault_seq_api_tokens` with `ansible-vault edit`, and
run `seq.yml`. The first four characters of every token must differ from all the others, because Seq
lists a key by them. The role checks it. `scripts/create-seq-secrets.sh` is only for the first
creation and refuses to overwrite.

A client sends with the header `X-Seq-ApiKey: <token>`: CLEF to `http://10.44.0.4:5341/ingest/clef`,
OTLP logs to `http://10.44.0.4:5341/ingest/otlp/v1/logs`. With Serilog, the Seq sink takes
`serverUrl: http://10.44.0.4:5341` and `apiKey: <the source's token>`.

That is for a program on a node. A program on a device (a laptop, a phone) sends only to
`https://seq.homelab.<domain>`, never over plain http. The overlay range also exists inside the ISP's
network, so a device whose tunnel is down sends towards another host there, and plain http would hand
that host the key. Over https the certificate check fails first and nothing is sent. A node has the same
risk when `wg1` is down, except where the `unreachable` overlay route is in place. On 2026-12-15 it was
missing on node2 and node4 ([gap](../security/posture.md#known-gaps)).

## Retention and size

The owner's decision of 2026-12-15: every event 14 days, Debug and Verbose events 2 days (the signal
"Debug and Verbose"), the metrics Seq derives 14 days. They are role variables
(`seq_retention_days`, `seq_retention_days_debug`, `seq_retention_days_metrics`). Seq deletes what any
rule selects. Do not add a retention rule in the UI: the role stops on a rule it does not declare.

Seq stops taking events when the volume has less than 20 GiB free (`seq_minimum_free_storage_bytes`,
Seq's own default is 4 GiB), which protects the other services on node4's disk. Check the size with
`sudo du -sh /opt/homelab/seq/data`. Events are not backed up, on purpose.

## Secrets

All in the git-ignored ansible-vault file `inventory/group_vars/homelab/seq.yml`: the admin password,
its hash, the storage key and the API tokens (names only in `inventory/secrets.example.yml`). It is
made once by `scripts/create-seq-secrets.sh`, which prints nothing secret, refuses to overwrite and
writes the file encrypted. The owner reads the admin password and the ingest tokens in their own
terminal with `scripts/show-passwords.sh`.

The admin password and the first-run values count only at the first start with an empty data
directory. If you change the admin password in the UI, put the new one into the vault too, or the
restore drill's sign-in check fails.

The storage key encrypts what Seq stores, and a restore needs it. With a wrong key on existing data
Seq still starts, but its stored secrets break. Seq nags until it is told the key is backed up. The
role does not say so by itself: `seq_secret_key_is_backed_up` is false. Set it to true in
`inventory/group_vars/all/seq.yml` once a recovery bundle (`playbooks/recovery-bundle.yml`,
`scripts/make-recovery-bundle.sh`) that holds `seq.yml` is kept somewhere other than node4. The
bundle takes every file under `inventory/`, so the next one will hold it. Whether the owner keeps a
bundle off node4 is not known.

## Deploy

From `ansible/` on node4, in this order. Each playbook can be run again.

~~~bash
cd ~/Projects/homelab-infrastructure
sudo scripts/create-seq-secrets.sh                 # once; refuses if seq.yml exists
cd ansible
~/homelab/.venv/bin/ansible-playbook playbooks/seq.yml --check
~/homelab/.venv/bin/ansible-playbook playbooks/seq.yml
~/homelab/.venv/bin/ansible-playbook playbooks/seq.yml          # again: changed=0
~/homelab/.venv/bin/ansible-playbook playbooks/company-backup.yml   # node3's intake takes the new name
~/homelab/.venv/bin/ansible-playbook playbooks/seq-backup.yml        # first copy to node3
~/homelab/.venv/bin/ansible-playbook playbooks/alerts.yml            # the age check on node3
~/homelab/.venv/bin/ansible-playbook playbooks/restore-drill.yml --tags seq
~/homelab/.venv/bin/ansible-playbook playbooks/edge.yml              # the private name; restarts Caddy on node1
~~~

`site.yml` runs `seq.yml` before `edge.yml`, because the edge checks each private name through its
upstream and fails until Seq answers. `seq-backup.yml` runs after `company-backup.yml`, because the
copy goes through that backup's drop box. `edge.yml` is the one step that drops every name for a few
seconds, so it needs the owner's go-ahead.

On 2026-12-15 this ran in this order. The second run of `seq.yml` changed nothing, and neither did a
third one after `docker restart seq`. `edge.yml` came last, at 14:52 UTC: it changed the Caddyfile
(one block), restarted Caddy and created the DNS record, and its own checks passed for `seq` (the
name resolves to `10.44.0.1`, the wildcard certificate is served, the name answers over the overlay,
and the public listener gives no answer for it on 443 and 80). A full reboot of node4 was not tested
for Seq.

## Checks

~~~bash
curl -s -o /dev/null -w '%{http_code}\n' http://10.44.0.4:8097/health      # 200, from any node or device on wg1
curl -s -o /dev/null -w '%{http_code}\n' https://seq.homelab.<domain>/health   # 200, on wg1 only; from anywhere else no answer
python3 scripts/probe-services.py --names homelab.<domain>                 # every line OK, "seq by name" included
ansible-playbook playbooks/seq.yml                                         # changed=0 and every line "ok:"
systemctl list-timers seq-backup.timer                                    # on node4
sudo ls -l /srv/company-backups/seq-config-*.seqbac.enc                    # on node3
~~~

## Backup

Only the configuration is backed up: the API keys with their tokens, signals, retention rules,
settings, users and dashboards. A copy is about 14 KB. Events are not backed up.

Seq writes its own backup into `data/Backups` on node4 every day at 23:30 UTC and keeps the last
seven (`seq_backup_utc_time`, `seq_backups_to_keep`). That copy shares node4's fate.

The copy that leaves node4 is made by `seq_backup` (timer `seq-backup.timer`, 23:50 UTC). It asks Seq
for a fresh backup through the API with the `backup` key, which has System permission only. It
requires at least 1 KiB, encrypts the file with the company backup's passphrase (AES-256-CBC, PBKDF2,
200 000 rounds), decrypts it again and compares, and pushes it with rsync to node3's `company-drop`
account. node3's intake moves it into `/srv/company-backups` (root only), keeps the name
`seq-config-<UTC timestamp>.seqbac.enc` and deletes copies older than 14 days by the date in the name.
The first copy arrived on 2026-12-15.

The alert on node3 fires when the newest copy is older than 26 hours. It exists only where
`vault_seq_secret_key` is defined.

## Restore

A restore needs three things: a Seq of exactly the version that made the copy (Seq's own restore
help says so), the storage key and the passphrase. After an image bump, take a fresh copy at once
(`seq-backup.yml`), because a copy of the old version does not restore into the new one.

The command that restores a copy is the one the drill runs, and it was tested on 2026-12-15. The
steps around it, stopping the live Seq and swapping its data directory, are written from the same
facts but have not been run on the live Seq.

1. Stop the timer, so that no fresh copy of a half-restored Seq becomes the newest name:
   `sudo systemctl stop seq-backup.timer`.
2. Choose a copy on node3 (`sudo ls /srv/company-backups`) and fetch it to node4, for example with
   `ansible node3-data -b -m fetch -a "src=/srv/company-backups/<name> dest=/var/tmp/<name> flat=true"`.
3. Decrypt it into a directory that uid 10001 can read (a copy of the passphrase is in
   `/etc/homelab-company-backup/passphrase`, root only):

   ~~~bash
   sudo install -d -m 0755 /run/seq-restore
   sudo openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass file:/etc/homelab-company-backup/passphrase \
     -in /var/tmp/<name> -out /run/seq-restore/seq.seqbac
   sudo chmod 0644 /run/seq-restore/seq.seqbac
   ~~~

4. Stop Seq and set its data aside: `cd /opt/homelab/seq && sudo docker compose stop seq`, then
   `sudo mv data data.before-restore` and `sudo install -d -o 10001 -g 10001 -m 0700 data`. On a
   rebuilt node4 there is nothing to set aside.
5. Restore. Read the storage key (`vault_seq_secret_key`) in your own terminal with
   `ansible-vault view`, put it into the variable without echo, and let Docker take it from the
   environment, so that it is not in Docker's own arguments:

   ~~~bash
   read -rs SEQ_STORAGE_SECRETKEY; export SEQ_STORAGE_SECRETKEY
   sudo --preserve-env=SEQ_STORAGE_SECRETKEY docker run --rm --user 10001:10001 \
     --cap-drop ALL --cap-add NET_BIND_SERVICE --security-opt no-new-privileges:true --read-only \
     --tmpfs "/tmp:rw,noexec,nosuid,size=64m" --network none -e ACCEPT_EULA=Y -e SEQ_STORAGE_SECRETKEY \
     -v /opt/homelab/seq/data:/data -v /run/seq-restore:/backups:ro --entrypoint sh <image_seq> \
     -c 'seqinit && exec seqsvr restore --backup=/backups/seq.seqbac --secret-key="$SEQ_STORAGE_SECRETKEY" -y'
   unset SEQ_STORAGE_SECRETKEY
   ~~~

   `seqinit` writes the configuration file that `seqsvr restore` needs. Without it the restore fails
   with "No configuration file could be found". Seq's command line takes the key only as an option, so
   for the two seconds the restore takes, the key is on that process's command line and any account on
   the host can see it. A wrong key fails with exit code 255 ("secret key is incorrect").
6. Start Seq and bring it to the declared state: `sudo docker compose up -d --wait`, then run
   `playbooks/seq.yml`. If the copy holds a retention rule that the role does not declare (made in the
   UI), the role stops and says so.
7. Clean up: `sudo rm -rf /run/seq-restore /var/tmp/<name>`, start the timer again
   (`sudo systemctl start seq-backup.timer`), and delete `data.before-restore` when you are satisfied.
   If the restore failed, stop Seq, put the old directory back and start it.

## Restore drill

`playbooks/restore-drill.yml --tags seq` runs just this step. It takes the newest copy from node3,
restores it into a throwaway Seq of the live image, with the live restrictions and no network, in a
directory under `/run` (memory, not disk), and compares the throwaway with the live Seq: keys,
signals and retention rules. It checks that the admin signs in, that the automation key opens the
restored Seq, and that a wrong storage key is refused. Only names and counts are printed.

First run, 2026-12-15, by hand against the first real copy: "restored and healthy in 17s: 7 key(s), 6
signal(s), 3 retention rule(s); the admin signs in, the automation key opens it, a wrong storage key is
refused".

The monthly timer on node4 (`homelab-restore-drill.timer`, role `restore_drill_schedule`) runs the
whole `restore-drill.yml` on the 25th at about 03:00 UTC, from the controller's checkout, so the Seq
step joins it once that checkout has this change and `seq.yml` is in the vault. The result is only in
the journal (`journalctl --user -u homelab-restore-drill`), and nothing alerts on a failure.

## Lost admin password

Stop Seq, then run a one-off container on the same data directory and the same user, with the new
password on stdin (verified on a throwaway instance):

~~~bash
cd /opt/homelab/seq && sudo docker compose stop seq
printf '%s' '<new password>' | sudo docker run --rm -i --user 10001:10001 -e ACCEPT_EULA=Y \
  -v /opt/homelab/seq/data:/data --entrypoint sh <image_seq> \
  -c 'seqinit >/dev/null && exec seqsvr auth reset --username=admin --password-stdin'
sudo docker compose up -d --wait
~~~

Seq says the password must be changed at the next sign-in. Sign in, set the real one, and put it into
the vault (`vault_seq_admin_password`). `seqsvr auth show` cannot run against a live Seq.

## Upgrade

1. Run `seq-backup.yml`, so that a copy of the running version exists.
2. Change `image_seq` in `inventory/group_vars/all/images.yml` (a new tag and its digest), run
   `seq.yml`.
3. Run `seq-backup.yml` again at once. A copy restores only into the version that made it.
4. Run the drill.

The way back is the old digest in `images.yml` and `seq.yml`. Whether Seq's store survives a downgrade
is not tested, so keep the step 1 copy until the new version has run for a few days.

## Licence

Seq's free Individual tier: one user, for the owner's own use and no one else's. The owner's
decision of 2026-12-15 is recorded as `seq_accept_eula: true` in `inventory/group_vars/all/seq.yml`.
The role and the drill refuse to start a Seq container without it.

## Rollback

`cd /opt/homelab/seq && sudo docker compose down` stops it and keeps the data. Then `sudo systemctl
disable --now seq-backup.timer`, remove the `seq` entry of `edge_homelab_private_sites` and run
`edge.yml` (it restarts Caddy), delete the DNS record `seq.homelab.<domain>` in Cloudflare by hand,
and delete `/opt/homelab/seq` and the vault file `seq.yml` by hand if the data is not wanted. The
copies on node3 age out after 14 days.

## Known gaps

- Ingest keys trust the client's timestamps. A stolen key could plant events dated far in the future,
  and retention would not remove them until that date.
- The role does not notice a second `ansible` key. To rotate that key, delete the old one in the UI
  first.
- The restore into the live data directory and a reboot of node4 are not tested (see above).
- No client sends logs yet. The Pulse receiver shipping its own logs by OTLP, the company site and
  The Cunning Bears are separate changes, and host logs (journald, Docker) are a separate decision.
