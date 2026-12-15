# The Cunning Bears, a test copy on node4

> **Status: live since 2026-12-13, public.** A test copy of The Cunning Bears, a street-food
> ordering site the owner builds: Stripe in test mode, no backup, data that may be thrown away.
> Still open:
>
> - the first administrator's sign-in with an authenticator (the owner's step, below);
> - the menu is empty until an administrator adds products;
> - it is started by hand from the application's own repository; no role here builds or
>   starts it.

The application lives in its own repository. Its `deploy/README.md`, section 6, has the
stack's own steps: the overlay `docker-compose.homelab-test.yml`, its Caddyfile, the images
and the migrations. This runbook covers only how the homelab carries it.

## How it is carried

| Name | Where | Path |
|---|---|---|
| `cunningbears.<homelab_names>` | the Internet | node1's public listener → `10.44.0.4:8096` over the overlay → the stack's Caddy → the web site |
| `cunningbears-api.<homelab_names>` | the Internet | the same → the API (product images, the Stripe webhook) |
| `cunningbears-seq.<homelab_names>` | WireGuard only | node1's private listener → the same → Seq, the application's logs |

- Five containers, Compose project `thecunningbears-test`, in
  `/srv/deploy/thecunningbears-test` (root, 0750): its Caddy, the API, the web site,
  PostgreSQL 18 and Seq. Only its Caddy is published, on `10.44.0.4:8096`, plain HTTP inside
  WireGuard. It is Docker-published, so the overlay guard is what keeps it off the LAN. The
  database and Seq sit on the stack's internal network (`172.31.10.0/24`).
- Its Caddy believes `X-Forwarded-For` from `10.44.0.1` only, read from the right, so the
  API's per-visitor limits see the visitor's address. It answers `cunningbears-seq.` only when
  that address is in `10.44.0.0/24` or `10.44.1.0/24` (`client_ip`, which is the visitor the
  edge names in `X-Forwarded-For`, and not the socket peer, which is always the edge), so Seq
  stays closed even if node1 ever served its name publicly. Any other name, the bare
  address among them, gets no answer. Checked on 2026-12-15 from node4's Docker host to this
  Caddy's container address, a source in neither range: its Seq name, a made-up Seq name and
  the bare address got no reply. The path through node1 was not tried.
- The names fall under the homelab's wildcard, so there is no new certificate. The two
  public names are in `homelab-ddns`; `cunningbears-seq.` is an A record on `10.44.0.1`, like
  the other private names.
- The images are copied from the owner's computer (`docker save`, then `docker load` on
  node4): the packages on ghcr.io are private, and node4 keeps no registry token.
- Cost, measured on 2026-12-13 just after the start: about 320 MB of RAM (the containers'
  ceilings add up to 2 GB), 0.2 GB in its directory, about 1.4 GB of images.

## On and off

`edge_cunning_bears_test` in `ansible/roles/edge/defaults/main.yml` adds the three routes to
node1 and the two public names to `homelab-ddns`. From `ansible/` on node4:

~~~bash
~/homelab/.venv/bin/ansible-playbook playbooks/edge.yml                                           # on
~/homelab/.venv/bin/ansible-playbook playbooks/edge.yml -e '{"edge_cunning_bears_test": false}'   # off
~~~

Either run restarts node1's Caddy, so every name on node1 drops for a few seconds. The
role's check fails for these names while the stack is down (node1 answers 502): start the
stack first, then run `edge.yml`.

## Secrets

All in `/srv/deploy/thecunningbears-test/.env` (root, 0600), outside this repository and
outside ansible-vault: the database password, the API's signing key, Seq's admin password
hash, a Stripe **test** key and the signing secret of the test webhook endpoint. The first
administrator's password and Seq's admin password wait in `first-sign-in.txt` next to it
(root, 0600) until the owner reads and deletes it. They are test values: if node4's disk is
lost, the copy is set up again with new ones and an empty database.

The API's and the web site's key rings (`dataprotection-keys`, `dataprotection-keys-web`,
owner 1654, 0700) are in the same directory. Without the API's ring, the administrators set
up their authenticator again.

## The first administrator

Once, in the owner's own terminal on node4:

~~~bash
sudo cat /srv/deploy/thecunningbears-test/first-sign-in.txt
~~~

Sign in at `https://cunningbears.<homelab_names>/admin` with the e-mail address and the
password shown, set up the authenticator and keep the recovery codes. Then delete the file
and empty `BOOTSTRAP_ADMIN_EMAIL` and `BOOTSTRAP_ADMIN_PASSWORD` in `.env`. The account is in
the database by then, and the API makes one only while no staff account exists.

## Checks

From anywhere:

~~~bash
curl -fsS https://cunningbears.<homelab_names>/alive          # 200
curl -fsS https://cunningbears-api.<homelab_names>/health     # 200, the database included
curl -s -o /dev/null -w '%{http_code}\n' -X POST \
  https://cunningbears-api.<homelab_names>/api/payments/stripe/webhook   # 400, no signature
~~~

Checked on 2026-12-13 from a network outside the home: both public names 200 with a valid
certificate and the security headers; the web site's live connection (a WebSocket) through
both proxies; a webhook with a wrong signature 400; `cunningbears-seq.` at the public
address, on 443 and 80, no answer; the bare public address no answer; plain HTTP a 308 to
HTTPS. Seven failed sign-ins from one address got 400 five times and then 429, while node4,
through the public name at the same moment, still got 400: each visitor has a limit of
their own. Seven sign-ins, each with a new made-up `X-Forwarded-For`, also got 429 after
five: node1 replaces that header, and the copy's Caddy reads it from the right. Along the LAN route (node3 sending to `10.44.0.4:8096` through
`192.168.0.35`, for that port only), no answer, and node4's overlay guard counted the
dropped packets; the same request over WireGuard got 200.

## Stripe

One webhook endpoint in the Stripe test account, made on 2026-12-13 with the API's own test
key, sends the four `checkout.session.*` events the API reads to
`https://cunningbears-api.<homelab_names>/api/payments/stripe/webhook`. Stripe sends every
test event of that account there, also those of the owner's local runs; the API answers
200 to a session it does not know.

## A new version

The application's `deploy/README.md`, section 6: copy the new images, set the commit in
`.env`, run the migrations, then recreate the API and the web site. Nothing changes on the
homelab side.

## Taking it down

As root (`sudo -i`):

~~~bash
cd /srv/deploy/thecunningbears-test && docker compose down    # stops it, keeps the data
~~~

To remove it for good, also: switch it off on node1 (above), delete
`/srv/deploy/thecunningbears-test` and the two `thecunningbears-*` images, and delete the
webhook endpoint in the Stripe Dashboard.
