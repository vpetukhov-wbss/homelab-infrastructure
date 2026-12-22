# The company's site behind the edge

> **Status: live behind the edge since 2026-12-07, and public since the same day.**
> The kit runs on node4 in `TLS_MODE=upstream`, published on the overlay address only, and
> node1's Caddy carries its names (`edge_company_site: true`). The router forwards TCP 443
> and 80 to node1 (the owner's step, 2026-12-07), so the apex, `www` and the portal are on
> the Internet; the administration stays on the private listener. Checked through the
> forward from inside the home, not yet from a network outside it. Its database is copied
> off node4 every night since the same day, and its restore was drilled (step 5). Still open:
>
> - the check from outside the home, the kit's `scripts/check.sh` among it (step 6);
> - the kit's own "Before launch" gates (step 6);
> - the kit's secrets (`settings.env`) into ansible-vault or the recovery bundle: losing
>   node4's disk loses them, though the database comes back from node3;
> - an alert when a night's database copy is missing (Pulse does not watch it yet);
> - the company's legal details that the privacy notice shows: the registered legal form
>   with the name, and the full address (the owner's to confirm).
>
> The owner made the first administration account (two passkeys, recovery codes on paper)
> on 2026-12-07.

The company's site is its own repository and deployment kit (wbss: a public site, an
administration, a recipients' portal and PostgreSQL 18, with its own Caddy). It is not
part of this repository; this runbook covers only how the homelab carries it.

## How it is carried

| Name | Where | Path |
|---|---|---|
| `<domain>` | public | router → node1 Caddy (Let's Encrypt, DNS-01) → `10.44.0.4:443` over WireGuard |
| `www.<domain>` | public | node1 Caddy: a 308 redirect to `<domain>` |
| `portal.<domain>` | public | as the apex |
| `admin.<homelab_names>` | WireGuard only | node1's private listener → `10.44.0.4:443` |

- The kit runs with `TLS_MODE=upstream`: its Caddy serves the names with certificates of
  its own authority, published on the overlay address only. node1 checks those
  certificates against that authority's root (`company-root.crt`, read from the kit's
  container by the edge role), so the second hop is encrypted and verified, not skipped.
- The visitor's address: node1 sends it in `X-Forwarded-For`; the kit's Caddy takes it only
  from `TRUSTED_PROXIES=10.44.0.1/32` and passes the sites that one address, so the kit's
  per-visitor limits count visitors and not node1.
- The kit sends its own security headers and compresses. node1 adds nothing to the public
  names but removes `Server`. On the private listener it sets `X-Frame-Options` only when
  the upstream sent none, so the administration's `DENY` stays.
- No URI is logged on node1: the portal's addresses carry invitation tokens. No name there
  has an access log of its own (the count of the visits gets a line without the link, and the
  portal sends it none), and the global log filter deletes `request>uri` and the headers (a
  `Referer` can hold a link) from Caddy's own messages and cuts the address to its /24.
- The administration is under the homelab wildcard, so its name is not in Certificate
  Transparency logs and it has no route on the public listener at all.

Cost on node4, measured as the development server: about 330 MB of RAM for the five
containers. Disk is the database and its dumps.

## Go-live

Every step needs the owner's go-ahead; the switch changes the company's public names.

1. [x] **Owner inputs**, typed in a window, never in chat: the four `COMPANY_*` values and the
   Zoho app password. `EMAIL_HOST` is `smtp.zoho.eu`.
   *Done 2026-12-07.* The first window wrote its answers literally ("да" into an e-mail
   field), and the administration refused to start until they were typed again. The legal
   form and the full address are still to be confirmed by the owner.
2. [x] **Database:** the development data is kept as a dump (`scripts/backup.sh`), then the
   production server starts from an empty database. The owner decides this explicitly.
   *Done 2026-12-07:* the database held only its migration history, so nothing was
   dropped; the deploy took a dump first.
3. [x] **Settings** on node4 (`~/wbss`, `settings.env`): `PUBLIC_HOST=<domain>`,
   `PORTAL_HOST=portal.<domain>`, `ADMIN_HOST=admin.<homelab_names>`, `TLS_MODE=upstream`,
   `BIND_ADDRESS=10.44.0.4`, `TRUSTED_PROXIES=10.44.0.1/32`. Then `scripts/deploy.sh`.
   *Done 2026-12-07:* the kit at commit `a774698` of its branch
   `feat/behind-the-homelab-edge` (its PR #153, CI result not yet seen); its
   `scripts/check.sh` passed 18 of 18; on node4's LAN address 80 and 443 do not answer.
4. [x] **Edge:** `edge_company_site: true`, then
   `ansible-playbook playbooks/edge.yml`. The role creates the DNS records (the public
   three through `homelab-ddns`, the administration on the overlay address), waits for the
   certificates and checks every name along the visitor's path and the outsider's.
   *Done 2026-12-07* (the flag is on in the role's defaults): on node1's public listener
   the apex 200 with its page (6.9 KB and the kit's headers), `www` 308 to the apex, `portal` 404 with its page at `/` (its sign-in has its own path), the administration `000`; over the
   overlay the administration 302 to its sign-in. The first run answered an empty 200: to an
   https upstream Caddy sends the upstream's address as `Host`, which the kit does not serve,
   so the edge now sets `Host`, and its check refuses an empty 200. A second run changed nothing.
5. [x] **Backup:** the kit's daily dump goes off the machine, and one restore is done
   before the names are announced. *Done 2026-12-07* (role `company_backup`,
   `playbooks/company-backup.yml`; [backup-restore](backup-restore.md#the-company-sites-database)).
   At 23:20 UTC node4 runs the kit's own `scripts/backup.sh`, encrypts the newest dump with
   the backup passphrase, checks it decrypts back byte for byte, and pushes it to node3 as
   `company-drop` (key from `10.44.0.4` only, `rrsync -wo`). node3 moves it at once into
   `/srv/company-backups` (root only) and prunes after 14 days, the privacy notice's period;
   that is why it is not in node1's nightly archive, which keeps 30 days. Tested: the key
   gets no shell, cannot list, read or leave its directory, a badly named file is refused
   and an old-dated copy pruned. The restore drill's `company` step restored the copy into
   a throwaway PostgreSQL 18 and matched the live database (schemas 15/15, tables 26/26,
   migrations 31/31); a wrong passphrase and a cut-off copy each failed it.
6. [ ] **The kit's own gates** (its `docs/deployment.md`, "Before launch"), then
   `scripts/check.sh` from outside against the real names. The router forwards 443 and 80
   since 2026-12-07; the check from a network outside the home is still to do.

## Checks

- From node1's public listener: `<domain>` 200, `www.<domain>` 308, `portal.<domain>`
  below 500; `admin.<homelab_names>` gets no answer (`000`) on 443 and 80.
- Over the overlay: `admin.<homelab_names>` answers with the real certificate.
- From the LAN: `10.44.0.4:443` gets no answer (the overlay guard).
- The kit sees the visitor's address, not `10.44.0.1`.

On 2026-12-07 the first two passed as listed (the public listener checked from the LAN,
before the router forwarded 443). After the router's forward the same day the first passed
again through it, from inside the home (the router loops its public address back): the apex
200 with its page, `www` 308 to the apex, `portal` 404 with its page at `/`, 80 a 308 to
HTTPS for each, and the administration no answer (`000`) on 443 and 80. Not yet from a
network outside the home. For the third, node4's LAN address answers
neither 80 nor 443, and from node3 along a LAN route to `10.44.0.4` both got no answer
(`000`), so the guard holds. For the fourth: the kit's proxy
sees node1's connections as `10.44.0.1` (Docker keeps the source), and in a throwaway copy
of that proxy a visitor's address sent by node1 reached the site, while one forged from
node3 was ignored (the site got `10.44.0.3`).

## Rollback

`edge_company_site: false` and `playbooks/edge.yml`: the public listener drops the three
names (no answer) and node1 stops trusting the kit's root. On the command line pass it as
JSON, `-e '{"edge_company_site": false}'`: `-e edge_company_site=false` is the string
`"false"`, which the role's conditions refuse. The A records stay until they
are deleted in Cloudflare; they lead to a listener that does not answer for them. On
node4, `scripts/rollback.sh` in `/srv/deploy/company/deploy` (the live directory since
2026-12-07; it was `~/wbss/deploy` before) returns the kit to its previous version.
