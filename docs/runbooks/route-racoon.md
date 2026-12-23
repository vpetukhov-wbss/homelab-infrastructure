# Runbook: Route Racoon staging

**State: deployed on node4 (2026-12-23), release `965ae60`.** The role
[`route_racoon`](../../ansible/roles/route_racoon/tasks/main.yml) and
[`route-racoon.yml`](../../ansible/playbooks/route-racoon.yml) ran; the project's `check.sh` printed its seven
`ok:` lines; a second run changed nothing. Checked along the owner's path on the same day: port 18443 is
refused from node1 and node2 on both node4's LAN and overlay addresses; signing in as the first administrator
through the UI in a headless browser reached the dashboard ("Control plane connected"). Not done: signing in
from the owner's own browser through the SSH tunnel, and a restore on node4 (tried only on the development
machine). Inventory variables: [`route_racoon.yml`](../../inventory/group_vars/all/route_racoon.yml).

## What it is and where it runs

A private API gateway platform from its own private repository, run on node4 with that repository's
`deploy/staging/compose.yaml`. node4 because it has the memory and the SSD. One copy of everything, no HA.

| Part | Notes |
|---|---|
| `postgres`, `redis` | the stack's own, on its own volumes. It does not use the platform's PostgreSQL or Redis |
| `migrate` | migrates the database, makes the first administrator and exits |
| `host`, `gateway`, `ui` | three .NET 10 applications, built on node4 from the release |
| `caddy` | TLS from its own certificate authority. The only published port |
| network | its own, `172.31.240.0/24` (not used on node4 on 2026-12-23) |

Cost: about 300 MiB of memory a minute after the start, nothing under load (`docker stats` on node4,
2026-12-23), and limits of about 2.7 GiB together (`mem_limit` in the compose file). Disk for three images, the
.NET SDK image that builds them and the database. node4 had 2.3 GiB of memory available (swap 2.8 GiB in use)
and 169 GB of disk free before the build.

Exposure: `127.0.0.1:18443` only, reached through an SSH tunnel. No name on node1, nothing on the LAN, the overlay
or the Internet.

## 1. What the role does

`ansible/roles/route_racoon` and `ansible/playbooks/route-racoon.yml` (`hosts: controller`, `--tags checkout`
stops before anything is built). Written following
[`studio`](../../ansible/roles/studio/tasks/main.yml) for the private repository and
[`bulgaria_archive`](../../ansible/roles/bulgaria_archive/tasks/main.yml) for the Compose stack. The tasks, in order:

1. Assert that `route_racoon_repo` is set and `vault_route_racoon_secrets` has the six names below (`no_log`).
2. Root's deploy key and the SSH alias `route_racoon_alias`, as studio makes them, with GitHub's pinned host key.
   Ask `git ls-remote` whether the key opens the repository, and fail with step 4 below if it does not.
3. Check out `route_racoon_release` into `route_racoon_dir` (`ansible.builtin.git`, `accept_hostkey: false`).
4. Read the short commit (`git rev-parse --short HEAD`) as `route_racoon_tag`, the image tag.
5. Template `{{ route_racoon_dir }}/deploy/staging/.env` (root, 0600, `no_log`, `diff: false`):

   ```jinja
   BIND_ADDRESS={{ route_racoon_bind_address }}
   HTTPS_PORT={{ route_racoon_https_port }}
   UI_HOST={{ route_racoon_ui_host }}
   API_HOST={{ route_racoon_api_host }}
   SUBNET={{ route_racoon_subnet }}
   PROXY_ADDRESS={{ route_racoon_proxy_address }}
   RELEASE={{ route_racoon_tag }}
   PLATFORM_ADMIN_EMAIL={{ route_racoon_admin_email }}
   {% for name, value in vault_route_racoon_secrets | dictsort %}
   {{ name }}={{ value }}
   {% endfor %}
   ```

   Do not run the bundle's `init-env.sh`: it makes secrets that are in no vault.
6. If the stack's database is already running and the release changes: `bash deploy/staging/backup.sh`.
7. `build.sh` of the bundle, with no arguments, unchanged, through `/usr/local/sbin/route-racoon-build`. The bundle's
   own script has no ceiling, and node4 had 2.3 GiB of memory available with swap in use, so the program runs it
   in a BuildKit builder of its own (2000 MiB, no swap, two CPUs at most, one step at a time, as Studio's) and
   skips the build when the three images of the tag exist. A build that reaches the ceiling fails and takes
   nothing from the other services; raise `route_racoon_build_memory` then. The first run is long.
8. `bash deploy/staging/up.sh <route_racoon_tag>`. It migrates, starts and runs `check.sh`, which fails unless the
   migration exited 0, the three applications are healthy and both names answer as expected.
9. Assert that 18443 listens on `127.0.0.1` only, and check from another machine that it does not answer.

The playbook is in `site.yml`, after Studio. Every run runs the bundle's `up.sh`, which migrates again and may
restart the three applications for a few seconds.

## 2. Owner: name the repository

In the git-ignored `inventory/hosts.yml`, beside `deploy_studio_repo`:

```yaml
    route_racoon_repo: <owner>/<name>
```

## 3. Owner: make the secrets

They go into ansible-vault, like every other service's. HashiCorp Vault holds no secrets yet and Ansible does not
read it. This writes the file without showing a value, and does nothing if the file is already there:

```bash
cd ~/Projects/homelab-infrastructure/ansible
file=../inventory/group_vars/homelab/route_racoon.yml
test ! -e "$file" && {
  echo 'vault_route_racoon_secrets:'
  for name in POSTGRES_PASSWORD REDIS_PASSWORD JWT_SIGNING_KEY GATEWAY_MACHINE_SECRET GATEWAY_SERVICE_KEY; do
    printf '  %s: "%s"\n' "$name" "$(openssl rand -hex 32)"
  done
  printf '  PLATFORM_ADMIN_PASSWORD: "Aa1!%s"\n' "$(openssl rand -hex 16)"
} | ~/homelab/.venv/bin/ansible-vault encrypt --output "$file"
```

| Name | What it is |
|---|---|
| `POSTGRES_PASSWORD` | the stack's database |
| `REDIS_PASSWORD` | the stack's Redis |
| `JWT_SIGNING_KEY` | signs the sign-in tokens |
| `GATEWAY_MACHINE_SECRET` | the Gateway's own login to the Host |
| `GATEWAY_SERVICE_KEY` | calls between the applications |
| `PLATFORM_ADMIN_PASSWORD` | the first administrator |

Make them once. A new `POSTGRES_PASSWORD` does not open an existing database volume, and the administrator's
password is used only while there is no administrator. Changing the others has not been tried.

To read the administrator's password, in your own terminal:

```bash
~/homelab/.venv/bin/ansible-vault view ../inventory/group_vars/homelab/route_racoon.yml | grep PLATFORM_ADMIN_PASSWORD
```

## 4. Run it, and add the deploy key

```bash
cd ~/Projects/homelab-infrastructure/ansible
~/homelab/.venv/bin/ansible-playbook playbooks/route-racoon.yml
```

The first run stops, because GitHub does not know the key yet. Show it with
`sudo cat /root/.ssh/deploy-route-racoon.pub`, add it in the private repository under Settings → Deploy keys
**without** write access, and run the playbook again.

## 5. Check it and use it

A good run ends with seven `ok:` lines from `check.sh`. Then, from the owner's device (node4 allows local
forwarding):

```bash
ssh -N -L 18443:127.0.0.1:18443 -p 2345 <you>@<node4>
```

Open `https://rr.staging.localhost:18443` and sign in with `route_racoon_admin_email`. The API is at
`https://api.rr.staging.localhost:18443`. Browsers resolve `*.localhost` to the machine they run on. The
certificate is from the stack's own authority: accept the warning, or take its root and import it:

```bash
sudo docker exec route-racoon-staging-caddy-1 cat /data/caddy/pki/authorities/local/root.crt > route-racoon-root.crt
```

Signing in through the UI worked in a headless browser on node4 itself on 2026-12-23. Do it once from your own
browser through the tunnel.

## Releases, rollback, backup, restore

- New release: a commit of the repository's `main` with a green CI. Set `route_racoon_release` and run the playbook.
- Rollback: set the older commit and run it again. A migration is not undone.
- Backup: `backup.sh` writes `deploy/staging/backups/*.dump` in the checkout, readable by root only. Nothing copies
  the dumps off node4.
- Restore (tried on the development machine, not on node4):

```bash
sudo -i
cd /srv/route-racoon/checkout/deploy/staging
ls backups
docker compose stop host gateway ui
docker compose exec -T postgres pg_restore -U route_racoon -d route_racoon \
  --clean --if-exists --single-transaction < backups/FILE.dump
docker compose start host gateway ui
bash check.sh
```

Do not remove the volumes.

## Not done

- A name on node1 (`rr.homelab.<domain>`). The bundle serves TLS from its own authority and puts the port in its
  public address, so the application's repository has to change first. Then an entry in
  `edge_homelab_private_sites` and the overlay guard.
- The dumps are not part of the nightly backup.
- There is no password reset, because the application sends no mail. Keep the administrator's password.

