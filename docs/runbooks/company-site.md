# The company's site behind the edge

> **Status: prepared, not live.** The edge role carries the configuration behind
> `edge_company_site` (off). The site itself runs on node4 as a development server on the
> LAN. Nothing below has been done on the real names yet.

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
- No URI is logged on node1: the portal's addresses carry invitation tokens. The company
  names have no access log, and the global log filter deletes `request>uri` from Caddy's
  own messages.
- The administration is under the homelab wildcard, so its name is not in Certificate
  Transparency logs and it has no route on the public listener at all.

Cost on node4, measured as the development server: about 330 MB of RAM for the five
containers. Disk is the database and its dumps.

## Go-live

Every step needs the owner's go-ahead; the switch changes the company's public names.

1. **Owner inputs**, typed in a window, never in chat: the four `COMPANY_*` values and the
   Zoho app password. `EMAIL_HOST` is `smtp.zoho.eu`.
2. **Database:** the development data is kept as a dump (`scripts/backup.sh`), then the
   production server starts from an empty database. The owner decides this explicitly.
3. **Settings** on node4 (`~/wbss`, `settings.env`): `PUBLIC_HOST=<domain>`,
   `PORTAL_HOST=portal.<domain>`, `ADMIN_HOST=admin.<homelab_names>`, `TLS_MODE=upstream`,
   `BIND_ADDRESS=10.44.0.4`, `TRUSTED_PROXIES=10.44.0.1/32`. Then `scripts/deploy.sh`.
4. **Edge:** `edge_company_site: true` in the inventory, then
   `ansible-playbook playbooks/edge.yml`. The role creates the DNS records (the public
   three through `homelab-ddns`, the administration on the overlay address), waits for the
   certificates and checks every name along the visitor's path and the outsider's.
5. **Backup:** the kit's daily dump goes into the homelab's nightly archive and off the
   machine, and one restore is done before the names are announced.
6. **The kit's own gates** (its `docs/deployment.md`, "Before launch"), then
   `scripts/check.sh` from outside against the real names.

## Checks

- From node1's public listener: `<domain>` 200, `www.<domain>` 308, `portal.<domain>`
  below 500; `admin.<homelab_names>` gets no answer (`000`) on 443 and 80.
- Over the overlay: `admin.<homelab_names>` answers with the real certificate.
- From the LAN: `10.44.0.4:443` gets no answer (the overlay guard).
- The kit sees the visitor's address, not `10.44.0.1`.

## Rollback

`edge_company_site: false` and `playbooks/edge.yml`: the public listener drops the three
names (no answer) and node1 stops trusting the kit's root. The A records stay until they
are deleted in Cloudflare; they lead to a listener that does not answer for them. On
node4, `scripts/rollback.sh` in `~/wbss` returns the kit to its previous version.
