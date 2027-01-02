# Security Posture

> **Status:** verified by direct inspection, last updated **2026-11-29** (a full audit on
> 2026-11-28, fixes on 2026-11-29). Every control
> below was checked against the running systems, not against the Ansible roles that are
> supposed to produce them. The two had diverged more than once — see
> [the overlay binding that protected nothing](#the-overlay-binding-that-protected-nothing)
> and [the sshd override](#the-sshd-override-worth-understanding).
>
> [`SECURITY.md`](../../SECURITY.md) states the policy. This document records what is
> actually enforced, and where it is not.

## Exposure map

What each machine listens on, and from where it can be reached.

| Host | Reachable from the LAN | Overlay only (`10.44.0.x`, via `wg1`) | Loopback only |
|---|---|---|---|
| node1-gateway | 2222 SSH (LAN subnet only); 443 + 80 Caddy's public listener on the LAN address only (router: TCP 443 and 80 since 2026-12-07, so from the Internet too; public names, today `pulse.homelab.<domain>`, the company's `<domain>`, `portal.<domain>` and `www.<domain>`, the last only a redirect, and since 2026-12-13 The Cunning Bears' test copy, `cunningbears.` and `cunningbears-api.homelab.<domain>`; 80 only redirects them); 51821/udp WireGuard (router: 51821) | 443 + 80 Caddy's private listener (the private names, the company's `admin.homelab.<domain>`, Seq's `seq.homelab.<domain>` since 2026-12-15, The Cunning Bears' `cunningbears-seq.homelab.<domain>`, Content Studio's `studio.homelab.<domain>` and the owner's name for Pulse, `my.homelab.<domain>`, since 2026-12-22 among them), 2022 SFTP, 8200 Vault, 26379 Sentinel, 5672 + 15672 RabbitMQ | — |
| node2-data-replica | 22 SSH (LAN subnet only); 51821/udp WireGuard (router: 51822) | 5432 PostgreSQL, 6379 Redis, 26379 Sentinel | — |
| node3-data | 22 SSH (LAN subnet only); 51821/udp WireGuard (router: 51823); 6666 + 6667/udp netconsole, each from one sender's address (node1, node2) | 5432 PostgreSQL, 6379 Redis, 26379 Sentinel, 8080 nginx, 3000 + 2223 Gitea | — |
| node4 (laptop) | 2345 SSH from any source, including the router forward (the tracked exception), 51821/udp WireGuard (router: 51824) | 4566 LocalStack (since 2026-12-06; no authentication: WireGuard is its only gate; rootless Docker, so ufw applies); 5080 Pulse receiver (ingest needs a per-node token; the API and `/health/*` are open) and 8088 Pulse dashboard (since 2026-12-07; Docker-published, so the guard keeps them off the LAN); 443 + 80 the company site's own Caddy (since 2026-12-07; Docker-published, so the guard keeps them off the LAN; the public names reach it through node1's Caddy); 8095 TheBulgariaWeLost's Caddy (since 2026-12-07; plain HTTP inside WireGuard, Docker-published, so the guard keeps it off the LAN); 8096 The Cunning Bears' test copy, its Caddy (since 2026-12-13; the same, and its public names reach it through node1's Caddy); 8097 Seq's web UI and REST API and 5341 its ingestion (CLEF and OTLP over HTTP), both TCP (since 2026-12-15; reached over `wg1`; Docker-published on `10.44.0.4`, so the guard keeps them off the LAN and no ufw rule exists; the UI has a login and ingestion needs an API key); 5187 WBSS Content Studio, TCP (since 2026-12-22; plain HTTP over `wg1`, Docker-published on `10.44.0.4`, so the guard keeps it off the LAN and no ufw rule exists; **only node1's Caddy may reach it**: the guard drops every other source on `wg1`, the servers and the owner's devices included, and the app admits that one peer and its own name as a second lock; sign-in with an access code; [below](#content-studio)); 27017 MongoDB (since 2026-12-07; password; on the host network, so ufw applies too) | 27017 MongoDB, also on the overlay |

node4 was reinstalled on 2026-11-22. Since 2026-11-24 it has `ufw` (default deny),
Fail2Ban, the overlay guard with its unreachable route, and the same sshd hardening as
the servers. Verified: from node1, 2345 is open and a listener on another port is blocked;
`sshd -T`; a new login from outside. It joined `wg1` the same day: a test listener on
`10.44.0.4` answered node2 over the tunnel and was blocked over the LAN, with the guard's
drop counter rising. A reboot has not yet proven that the controls come back (roadmap M3).

The audit of 2026-11-28 repeated the tests: from a LAN host only SSH and node1's `:80`
answer, the LAN-route attack reaches none of the 14 overlay ports, and of 28 TCP ports
probed from the Internet none answered (2345, open by design, was left out). The ufw
rules and Docker's published ports cover IPv6 too, so "LAN only" relies on the router and
on the machines having no global IPv6 address.

**The router** (Technicolor, 2015 firmware) forwards TCP 2345 → node4 and UDP 51821–51824 →
`wg1` on node1–node4 (read on 2026-12-04, when a stale UDP 51820 → node4 forward was
removed), and since 2026-12-07 TCP 443 and 80 → node1's LAN address, where only Caddy's
public listener answers (added by the owner in its web page, over WireGuard; see
[PROJECT-CONTEXT §7](../PROJECT-CONTEXT.md#7-traps-discovered-the-hard-way)). Nothing else.
UPnP and remote management are off, and its IPv6 firewall is on; the provider assigns no global IPv6 address. WireGuard sends nothing to a packet that does not
come from a known key, so the four UDP ports answer only the owner's device keys. On
2026-12-05 the Windows laptop and the iPhone shook hands with all four nodes from outside
the building. The router cannot reserve DHCP addresses:
the servers set their own, and its pool (.110–.254) holds none of them, so a forward
cannot land on another machine.

**LocalStack on node4** (2026-12-06) has no login of its own, so the overlay binding, the
guard and ufw are all that stand in front of it. It runs Lambda functions, which needs a
Docker socket inside it, and the root daemon's socket would be root on the controller,
where every key of the homelab lives. So LocalStack runs on a rootless Docker daemon of
its own, as the unprivileged system user `localstack` (subordinate ids 165536–231071,
lingering, no sudo, not in the `docker` group), and gets that daemon's socket: a break-out
reaches that user. Its port is published by rootlesskit, a host process, so unlike the
Docker-published ports it passes ufw's INPUT chain: the servers' range was accepted on
`wg1` already, and one rule admits the devices' range to `10.44.0.4:4566`. Tested the same
day: from node1 along a LAN route to `10.44.0.4`, and on node4's LAN address, `:4566` timed
out; over `wg1` it answered node1, node3 and the devices' range, and a Lambda function ran
from each. Lambda containers can reach whatever node4 can, as any overlay client can.

**Seq on node4** (2026-12-15, [runbook](../runbooks/seq.md)) publishes two ports on
`10.44.0.4` only: 8097 for the web UI and the REST API, and 5341 for ingestion (CLEF and OTLP
over HTTP; the API answers 404 there). Docker-published ports bypass ufw, and no ufw rule was
added. The bind address and the overlay guard are what keep both off the LAN. Authentication is
on, and ingestion needs an API key (a post without one gets 401). An ingest key stamps its own
`Application` on every event it carries, so one source cannot pass as another. The container
runs as the unprivileged uid 10001 with a read-only root. The role reads its effective state from
the process's own `/proc/1/status` and asserts that no capability is in effect and `NoNewPrivs`
is 1. Tested the same day from node3, a LAN host that is also on `wg1`: over `wg1` the UI's
`/health` answered 200 and a post without a key got 401. After a LAN route to `10.44.0.4`, 8097
and 5341 got no answer, and the guard's drop counter on node4 rose from 35 to 45 packets.
node4's LAN address answers neither port. Seq's restore takes the storage key only as a
command-line option, so for the two seconds a restore takes, any account on the host can read the
key in the process table ([secrets](secrets-management.md#where-every-secret-lives)). The private
name `seq.homelab.<domain>` has been live since the same day, when `playbooks/edge.yml` ran with
the owner's go-ahead (it restarts Caddy on node1, which was down for about 2 seconds). It is one
more block on the private listener (`10.44.0.1:443`, overlay and devices only), under the existing
wildcard certificate, and a private name has no route on the public listener. The play's own
checks for it passed: the A record resolves to `10.44.0.1` at 1.1.1.1, the name answers over the
overlay, and the public listener (node1's LAN address) gives no answer for it on 443 or 80.
Tested along the other paths: from the owner's laptop (`10.44.1.11`, a device) the name answered
200 with the certificate verified, and `scripts/probe-as-device.sh` passed 24 of 24 from
`10.44.1.250`. From node3 along a LAN route to `10.44.0.1`, ports 443 and 80 got no answer and
node1's overlay guard counted 49 dropped packets. Against node1's public listener, 44 requests to
the home's public address and 13 from node3 to the LAN address (with the SNI and Host variants:
trailing dot, upper case, port suffixes, HTTP/1.0, absolute URI) got no Seq content: with the
name's SNI the handshake completes under the wildcard certificate and Caddy closes the connection,
and without an SNI the handshake fails. One part of the design did not hold: Caddy's `remote_ip`
lock on the private listener does not run (a gap, below). It was already so for the older private
names.

**HomeLab Pulse on node4** (2026-12-07, [runbook](../runbooks/pulse.md)) publishes two
ports on `10.44.0.4` only, and the role asserts both addresses on every run:

| Port | Serves | Who reaches it |
|---|---|---|
| 5080 | the receiver: the agents' ingest `/internal/v1/telemetry` (bearer token per node; without one, 401), the read API, `/health/*` | the overlay and the owner's devices; never behind a public name |
| 8088 | the dashboard's nginx, the public origin: `/`, `/api/`, `/hubs/` (SignalR). `/internal/*` and `/health/*` answer 404 | the overlay and the devices; Caddy on node1 proxies `pulse.homelab.<domain>` here |

Tested the same day: from node3 along a LAN route to `10.44.0.4`, 5080, 8088 and 4566 got
no answer; over `wg1`, 8088 answered 200. On node1's public listener (from the LAN,
before the router forwarded 443) `/` answered 200 with a
Content-Security-Policy, HSTS, `nosniff` and exactly one `X-Frame-Options: DENY`, while
`/internal/v1/telemetry` and `/health/ready` answered 404. Since the router's forward of
443 and 80 the same day the dashboard is public, by the owner's decision (2026-12-06):
through that forward, from inside the home, `pulse.homelab.<domain>` answered 200 and 80
redirected (308) to HTTPS. Not yet checked from a network outside the home. It shows node
aliases (`gateway`, `data-1`, `data-2`, `controller`), metrics, hardware models and which
services run and in what state; never host names or serial numbers. Since 2026-12-09 it
also shows node4's applications by public alias (never the Compose project or container
names): containers, memory, CPU, restarts and their memory over time; and releases: a
7-character commit and its time. For this public repository also refused commits (with one
of three fixed reasons), failed CI and rollbacks; for the private repositories (the company's and,
since 2026-12-22, Content Studio's) only successful releases. A signal such as "has not looked for releases" can show for both. The
nginx in front:
- trusts `X-Forwarded-For` only from private ranges;
- limits each visitor to 10 requests/s (burst 40) on `/api/` and `/hubs/`, and to 10 hub
  connections;
- sends a strict CSP (`script-src 'self'`, no inline script) and a Permissions-Policy.

**Visitor counter** (deployed 2026-12-13; a forged `X-Forwarded-For` through the edge checked,
[runbook](../runbooks/pulse.md#visitors)). It adds the first public endpoint that writes:
`POST /api/v1/visits` records the visitor's IP address in the receiver's SQLite file.
- **Which address is recorded.** The address comes from `X-Forwarded-For`, and it is
  trusted along this chain only:
  - Caddy on node1 replaces whatever a visitor sends in that header with the address it
    saw;
  - nginx believes the header only from private ranges;
  - the receiver believes it only from the same ranges.

  A visitor cannot pass for the owner's network. One who sends a private address in the
  header is still recorded, and sees, under their real address. Anything that reaches 8088
  or 5080 from a private range can name any address, though. That includes the owner's
  devices and the containers on node4, among them the company site's and LocalStack's
  Lambdas. Such a client can record any address as a visitor, or hide one for 7 days.
- **What the public sees.** Only the network part of each address (`a.b.x.x`; IPv6 the
  first 32 bits), how long ago, a browser label, and a page-load count. Full addresses go
  only to a request from the owner's networks: the overlay, the LAN, and also anything on
  node4 that can reach 8088 or 5080 from a Docker bridge. The `pulse_server` role asserts
  that a public address gets masked addresses.
- **What a forged report can do.** The body carries one flag, `owner`. It hides the
  sender's own address and nothing else.
- **How much is stored.** One row per address, kept 30 days after the last visit. The
  `User-Agent` is reduced to a short label, and the receiver logs nothing about visitors.
  nginx accepts at most 5 reports a second from all visitors together (burst 20), so many
  addresses at once cannot hold the database long enough to stall the agents' ingest.
- **What the proxies log.** Nothing of the visitors since 2026-12-22, by the owner's decision.
  nginx on node4 keeps no access log and writes no error message below `crit`: nginx names the
  visitor's address and the link in those (13 in the six hours measured that morning, a live
  connection cut or the receiver restarting). Caddy on node1 keeps no access log of its own
  (*Caddy's logs*, under the visits counter below). Until then both kept every request's full
  address, link and `User-Agent` in Docker's json-file logs (3 × 10 MB). The deploy asserts it for
  nginx: its own checks come as `192.0.2.1`, which nginx must have written nowhere. In a
  throwaway nginx 1.30.8 the old file wrote four access lines and three error messages with the
  address and the links for a page, a failed API call, a missing file and a live connection; the
  new one wrote nothing. Live after the deploy of `e4ae895`, the same requests through the public
  name and with a forged address over the overlay left nothing either.

**Sites page** (live since 2026-12-21, [runbook](../runbooks/pulse.md#sites)). The same public origin gives two
different answers, so what decides between them is a security control:
- **What a stranger gets.** The four sites that are open to the Internet anyway, and since 2026-12-23 a fifth that is
  not: Content Studio, a private site the owner chose to show (`listed`; it answers over WireGuard only, and is shown as
  private, under its own heading, with no link). Of the company's site and portal, and of the studio: whether they work,
  how fast, the uptime, the outages without their cause and the certificate's expiry; not the address, the machine, memory,
  version, start or containers. The receiver refuses to start with a listed site that shows more than its status. Any
  other private site's alias answers the same 404 as a name that does not exist. Versions of other people's programs are left out everywhere. One class decides all of it
  (`SitePublicView`), for the routes and for the live connection, where owner and strangers are in separate groups.
- **What it does not change.** This holds for the Sites pages, their routes and their event. The Services and
  Machines pages show everyone the containers and applications listed for them, as decided when the dashboard became public (above):
  among them Vault, RabbitMQ, Gitea, the archive and the company's containers with their state, restarts, memory and
  processor. So a stranger can still learn there that these run. The owner decided on 2026-12-21 to keep them so: the
  lab is there to be shown.
- **Who is the owner.** A request from the WireGuard overlays only; the home's LAN is a stranger. The address comes along
  the chain described for the visitor counter. The request must also name one of our own hosts or an IP address
  (against DNS rebinding) and, when it has an `Origin`, come from the same host (against another page in the
  owner's browser opening the live connection). Every answer is `no-store`. Our own hosts are the sites' names and,
  since 2026-12-22, the owner's own name for the dashboard, `my.homelab.<domain>` (`Dashboard:OwnerNames`): a name
  of node1's private listener only, so the owner's browser reaches the dashboard by a name over the tunnel, where the
  public name `pulse.` always arrives from the Internet. The name grants nothing by itself: from outside the
  WireGuard ranges it gets the stranger's view, which the role checks on every deploy.
- **What is accepted.** Whatever reaches 8088 or 5080 from a private range can name an overlay address and read the
  owner's view: names, state, versions and memory of the private sites, no content and no secret. That
  includes the containers on node4, as for the visitor counter.
- **The visits** (since 2026-12-22, [runbook](../runbooks/pulse.md#sites-visits-and-the-map)). A stranger gets the
  counts of the two sites shown in full, Pulse and The Cunning Bears: requests by result, visits, people's
  countries and hours, and the requests of the last minutes (time, result, duration, whether a person, a program
  or the lab asked, the country). Since the globe (2026-12-22) every visitor's request has its country, a
  program's too, where before only the first request of a person's visit had one: with the time to the
  millisecond, a stranger can count the requests from one country in a minute, not tell who made them. Of the
  company's site and of the recipients' portal (counted since 2026-12-22) nothing, on the globe as anywhere. No
  address, link or browser's name is in any of it; what is kept, and where the shortened line can land, is under
  the [visits counter](#homelab-pulse-agents).
- **What is checked.** The `pulse_server` role asks as a stranger on every deploy and fails if a private name, or
  anything of the owner's about the company's two sites (the visits included, on its page and in its history), is
  in the list of sites. The page's own code holds no
  list of sites: it draws what the receiver tells it. On 2026-12-21 the list, the routes and the live connection
  were asked live as a stranger, as the owner, and as the owner's browser with another page's `Origin`; then the
  same through the public name, the router's port forward and node1's Caddy, where a forged `X-Forwarded-For` or
  `Origin` changed nothing.

Both containers run with a read-only root, no capabilities, `no-new-privileges`, memory and
pids limits, as unprivileged users. The nginx base image is pinned by digest.

**The company's site on node4** (2026-12-07, [runbook](../runbooks/company-site.md)) is a
deployment kit of its own (its Caddy, a public site, an administration, a recipients'
portal and PostgreSQL 18), not managed by this repository. Its Caddy is published on
`10.44.0.4:80` and `:443` only and serves the names with certificates of its own
authority. node1's Caddy carries `<domain>` and `portal.<domain>` on the public listener,
`www.<domain>` as a redirect, and the administration, `admin.homelab.<domain>`, on the
private listener only: the public listener has no route for it, and its name is under the
homelab wildcard, so it is not in Certificate Transparency logs. node1 checks the kit's
certificates against its root (`company-root.crt`, read from the kit's container), so the
second hop is encrypted and verified, not skipped.

- **Visitors' addresses.** The kit takes `X-Forwarded-For` only from `10.44.0.1`
  (`TRUSTED_PROXIES=10.44.0.1/32`), so its per-visitor limits count visitors. Docker keeps
  the source address: the kit's proxy sees node1's connections as `10.44.0.1`. In a
  throwaway copy of that proxy, a visitor's address sent by node1 reached the site, and one
  forged from node3 was ignored (the site got `10.44.0.3`).
- **No URI in node1's logs.** The portal's addresses carry invitation tokens. No name on node1
  has an access log of its own (the company's never had one; the count's line has no link), and
  Caddy's own log deletes `request>uri` for every site and, since 2026-12-22, the headers too: a
  `Referer` can hold a portal link, and in a throwaway Caddy 2.11.9 a failed request's line kept it.
- **Headers.** The kit sends its own security headers, so node1 adds none to the company's
  public names and only removes `Server`. On the private listener `X-Frame-Options` is set
  only when the upstream sent none, so the administration's `DENY` stays.
- **Timeouts**, for every site on node1: request headers within 10 s, idle connections
  closed after 2 m.

Tested the same day: on node1's public listener (from the LAN, as for Pulse) the apex 200 with its page (6.9 KB and the kit's headers), `www` 308 to the apex, `portal` 404 with its page at `/` (its sign-in has its own path), the administration `000` on 443; over the overlay the administration answered 302 to its sign-in. After the router's forward, through it from inside the home: the apex 200 with its page, `www` 308 to the apex, `portal` 404 with its page at `/`, 80 redirecting each (308) to HTTPS, and `admin.`, `vault.`, `git.` and `rabbitmq.homelab.<domain>` no answer (`000`) on 443 and 80; from a network outside the home not yet. On node4's
LAN address 80 and 443 do not answer, and from node3 along a LAN route to `10.44.0.4` neither
did. The owner made the
first administration account (two passkeys) on 2026-12-07; the database's nightly copy off
node4 is [below](#company-site-database-backup).

**MongoDB and TheBulgariaWeLost on node4** (2026-12-07). MongoDB requires a password and
binds loopback and `10.44.0.4` on the host network; ufw admits the owner's devices to
27017, as the servers already were. The archive ([runbook](../runbooks/bulgaria-archive.md))
publishes only its own Caddy, on `10.44.0.4:8095`; its database (no password), search and
file store are on internal Docker networks. `bulgaria.homelab.<domain>` exists on node1's
private listener only, under the wildcard. Tested the same day: from node3 along a LAN route
to `10.44.0.4`, 27017 and 8095 got no answer, and over `wg1` both answered;
`scripts/probe-as-device.sh` passed 21 of 21 from the devices' range, these two among them;
node1's public listener does not serve the name.

**The Cunning Bears' test copy on node4** (2026-12-13,
[runbook](../runbooks/cunning-bears-test.md)) is public: node1's public listener serves
`cunningbears.` and `cunningbears-api.homelab.<domain>` and proxies them to its Caddy on
`10.44.0.4:8096`. Its database and its own Seq are on the stack's internal network; Seq's name is
on the private listener only, the copy's Caddy answers it only for the WireGuard ranges,
and Seq's own login is behind that. Its Caddy trusts `X-Forwarded-For` from `10.44.0.1`
alone and reads it from the right, so the API limits sign-ins and orders per visitor (a
made-up header did not get around the limit). Stripe is in test mode, and the webhook checks Stripe's signature. Tested the same
day: from node3 along a LAN route to `10.44.0.4`, 8096 got no answer and over `wg1` it
answered; from a network outside the home, the private name and the bare address got no
answer.

**The owner's devices** (the Windows laptop and the iPhone since 2026-12-05; the Mac's key is
in, its tunnel not yet) come in on `wg1` from their own range,
`10.44.1.0/24`. On the hosts, ufw lets them reach SSH, and on node4 LocalStack and MongoDB, and nothing else. The
Docker-published overlay ports bypass ufw, so a device reaches them as a server would,
and only each service's login stops it. Since 2026-12-06 that includes PostgreSQL, whose
`pg_hba` admits `10.44.1.0/24` too (below). A lost device must be removed at once
([runbook](../runbooks/remote-access.md)). The Mac's and the iPhone's private keys were made
on the Windows laptop and reached the devices through the owner's own e-mail; that e-mail
and the laptop's `homelab-wg` folder are to be deleted once both devices work.

## The overlay guard — the control that actually keeps services private

Every database, broker, Vault and application port is published by Docker on a
`10.44.0.x` address. **That binding alone does not keep it off the LAN.** Docker's DNAT
rules match the destination address on *any* ingress interface, Linux accepts packets
for its own overlay address arriving on `eno1`, and DNAT'd traffic never passes ufw's
INPUT chain. A LAN host only has to add a route:

~~~bash
ip route add 10.44.0.3/32 via 192.168.0.103   # then connect to 10.44.0.3:<port>
~~~

On 2026-11-21 that reached **14 of 14** overlay-published ports from the laptop —
Vault, RabbitMQ, SFTP, all Sentinels, both PostgreSQL servers, both Redis servers,
Gitea and the app host.

The fix is `homelab-overlay-guard` (firewall role): a `raw`-table chain, evaluated before
any NAT, that drops every packet for `10.44.0.0/24` unless it arrived on `wg1`, loopback
or a Docker bridge. Re-tested the same way afterwards: **14 of 14 blocked**, and
PostgreSQL replication, Redis replication, Sentinel and Caddy's proxying all unaffected.

On 2026-12-06 the owner's devices (`10.44.1.0/24`, over `wg1`) were admitted to every
service: PostgreSQL's `pg_hba` on both servers (scram-sha-256, as for the servers'
range), and SFTP for the owner's laptop key. WireGuard pins each of those addresses to one
device key. Re-tested along the attacker's path the same day with
`scripts/probe-services.py`, which speaks each protocol instead of only connecting:
**0 of 15** answered over the LAN routes, **15 of 15** over `wg1` from each of the four
machines, and 15 of 15 from the devices' range itself: `scripts/probe-as-device.sh` peers a
throwaway key at `10.44.1.250` with every node for the minute of the probe, then removes it
and checks that it is gone. SFTP's host keys now live on node1 (`~/stacks/edge/sftp_hostkeys`, root only),
so a recreated container keeps its identity.

The same unit installs `unreachable 10.44.0.0/24 metric 4000`. The overlay range also
exists inside the ISP's network (`10.44.0.1` answers from about six hops away), so
without that route a node whose `wg1` is down would send overlay traffic — including
Redis `AUTH` — towards the ISP. `wg1`'s own route (metric 0) wins whenever it is up.
`systemd-networkd` would remove the route at its next restart, so the role sets
`ManageForeignRoutes=no` ([known gap](#known-gaps), which hosts have it).

Since 2026-12-22 the guard can also narrow one port to one source (`overlay_guard_port_sources`, a node's
`group_vars`): `-i wg1 -d <own overlay address> -p tcp --dport <port> ! -s <source> -j DROP`, written before the
generic `RETURN` for `wg1`, so it runs before Docker's NAT like the rest. The rule is for a service that sits behind
the edge and has no business being asked by the other members of the overlay: WBSS Content Studio on node4 is the first,
and only node1's Caddy may reach it. Traffic from the node's own containers and from the node itself is not touched (it
arrives on a bridge or on loopback). The role asserts that each such rule is in the live chain. Only a node whose variables name one gets a rule: a check run
of the firewall role on node1–3 showed no difference. Along the attacker's path:
node3 asking `10.44.0.4:5187` over `wg1` got no answer while its control, `:8095` (open to the overlay), answered 200;
a LAN route from node3 to node4's overlay address got no answer for either port, and the chain's drop counter rose.

## The LAN is not a trust boundary

Packet capture on the wired segment shows ARP traffic from other subscribers' CPE
devices in the ISP's `10.209.0.0/16` range, leaking through the cable modem. Treat the
LAN as semi-public: no control in this platform may rest on "only our devices are on
this network".

## Verified controls

### SSH

Key-only on every machine, verified against `sshd -T` and a real password attempt.
Since 2026-11-21 also: `X11Forwarding no`, `AllowAgentForwarding no`,
`AllowTcpForwarding local`, `MaxAuthTries 3`. ufw accepts SSH only from the LAN subnet
and `wg1` — never "Anywhere" — so an accidental router forward cannot expose it. The
exception is node4's 2345, open to any source until M4.

Admin keys that each node accepts for `vpetukhov` (2026-11-28). No role manages this
list yet (plan R4.1):

| Node | Keys |
|---|---|
| node1 | the owner's workstation key, the controller key |
| node2 | the controller key |
| node3 | the controller key, node4's GitHub account key (to be removed) |
| node4 | the owner's workstation key, the controller key |

### Ansible verifies host keys

`host_key_checking = True`. Keys are pinned in `~/.ssh/known_hosts` under the inventory
name (`HostKeyAlias`), so verification does not depend on a host's address (node1 had
two until 2026-12-04). The pinned keys were checked against each host's own key file over an
authenticated session, and a deliberately wrong key is refused
(`REMOTE HOST IDENTIFICATION HAS CHANGED`).

### Firewall

`ufw` default-deny inbound and default-deny routed on all three nodes (node1 had drifted
to "allow routed"). Inbound:

- SSH from the LAN subnet;
- the WireGuard port;
- on `wg1`, everything from the servers' range `10.44.0.0/24`. Since 2026-12-04 this is
  scoped to that range; before, `wg1` was trusted from any source.
- on `wg1`, SSH only from the devices' range `10.44.1.0/24`.

Beyond that, node1 opens 80/443 through Docker's publishing (ufw does not decide them):
the public listener on the LAN address, which the router forwards to since 2026-12-07, the
private one on the overlay address. The legacy `wg0` port and its SSH rule were removed on
2026-12-04.

### Geoblock (Israel and Cato Networks)

Added 2026-12-21 on the owner's order. Every packet whose **source** is an Israeli address
(the RIPE NCC registry) or one of Cato Networks' ranges (published in its PoP guide, or
announced by its autonomous systems in BGP) is dropped before
anything else sees it: a separate nftables table, `inet homelab_geoblock`, hooked at the
raw priority, ahead of conntrack, ufw and Docker's DNAT (so it also covers the ports
Docker publishes, which ufw does not decide). Role `geoblock`, unit `homelab-geoblock`,
lists in `ansible/roles/geoblock/files/`, runbook [`geoblock.md`](../runbooks/geoblock.md).

- **Deployed:** all four nodes. node1, the one machine facing the Internet, got it on
  2026-12-21 at 16:03 UTC, hours after the others: its network cable was out
  ([what happened](../PROJECT-CONTEXT.md#2026-12-21-node1-without-its-network-for-eight-hours)).
- **Verified:** the table and its hook are read back from the kernel; on node4 a packet
  with an Israeli source and one with a Cato source, sent from a network namespace, were
  dropped (the counters rose by 3 and 3) and a neutral source got its replies; on node1
  the same two sources were dropped the same way (3 and 3). The role
  refuses to load while a WireGuard peer's public address is on a list. On 2026-12-29, after
  the Cato list grew (below), `scripts/test-geoblock-path.sh` ran on each of the four nodes: ten
  sources inside the added networks were dropped (the counters rose by one each, each address a
  member of `cato_v4`), and ten sources one step outside them or on no list were answered. The
  four nodes hold the same sets (48 Cato elements after the kernel merged neighbours, 719 + 161
  Israeli).
- **Survives a reboot:** seen, though not by a planned test. node2 (boot 2026-12-27 09:48 UTC) and node1
  (boots 2026-12-28 04:30 and 20:48 UTC, after hard stops that left no shutdown in the journal) came back with
  the table and its hook: the same 719 + 161 Israeli and 40 Cato elements, the unit enabled and active, read
  back on 2026-12-28. node3 and node4 have not been rebooted since the deploy, so their boot is still unseen.
- **Limits:** it is a source filter, not a country detector. A Cato customer's dedicated
  egress addresses are not published: one inside a range Cato announces is dropped, one
  elsewhere gets through. A network Cato starts to announce reaches the list only with the next
  refresh, and Cato announces no IPv6, so there is no Cato IPv6 list. An Israeli
  user behind a VPN or a non-Israeli address does too. Replies from a listed address to
  an outgoing connection of ours are dropped as well. Lists age: rebuild with
  `scripts/refresh-geoblock-lists.py` (nothing does it on a schedule yet).
- **The gap of 2026-12-28, closed on 2026-12-29.** The list held only the guide's section of owned
  ranges. The guide's per-PoP table also names two /29s outside them (124.105.152.64/29 in the
  Philippines, 189.206.87.104/29 in Mexico) and two Israeli addresses that the Israeli list already
  covered, and Cato's two autonomous systems (AS13150, AS138627) announced seven /24s that were on
  neither list: six registered in India and 135.84.0.0/24. The refresh script now reads the per-PoP table
  and RIPEstat's announced prefixes as well: `cato-v4.txt` went from 40 to 44 entries, and
  `cato-bgp-v4.txt` holds the announced blocks the guide does not list (six entries, seven /24s). Before
  the change, on node3, sources in those networks were answered, so the gap was real. Checked on
  2026-12-28 against everything that keeps an address (Pulse's visitor list, Caddy's /24s, node4's SSH
  journal, fail2ban's bans): no visit had come from a Cato range, listed or not.

### netconsole (node3)

node1 and node2 send their kernel console messages to node3 (UDP 6666 and 6667), so a
freeze that never reaches their disks leaves its last lines in node3's journal. Each port
is open on node3's LAN interface only, from its own sender's address only. The senders
send unicast to node3's MAC address, never the broadcast default. The traffic is clear
text on the LAN and carries kernel messages, nothing secret. A LAN host that forges a
sender's address can only add lines to that journal tag.

### Redis and Sentinel

Redis requires a password. Since 2026-11-21 **Sentinel does too** (`requirepass` plus
`sentinel-pass` between Sentinels); before that anyone who could reach port 26379 could
force a failover or point clients — and the backup job, carrying the Redis password — at
a host of their choosing. Healthchecks and tooling authenticate through `REDISCLI_AUTH`,
never `-a <password>` on a command line.

### CI runner

Jobs run in containers **without** the Docker socket (`container.docker_host: "-"`),
capped at 1 GB / 1 CPU / 512 PIDs, one at a time. The `:host` label is gone. Only the
runner daemon itself holds the socket, which it needs to start job containers.

**On node1-ci (the former gateway, cleaned in place).** The owner accepted
on 2026-12-09 a deviation from "jobs without the Docker socket": jobs get a Docker socket, but of a **rootless daemon of the
unprivileged account `ci`**, because the site's tests need containers (Testcontainers). Root
inside such a job is uid `ci` on the host, in a user namespace. It can still read the
runner's own credential and start units in `ci`'s lingering user manager, so the risk is
accepted only with these compensating controls (live since 2026-12-31; those about the runner wait for a runner):

- **Egress guard by uid** (iptables `raw` `OUTPUT`, `--uid-owner`): the jobs reach the
  internet, Gitea through Caddy and DNS, and not the overlay, the LAN, the router, or the
  other nodes. A rootless daemon's traffic never crosses `DOCKER-USER`, so that is the only
  place the filter works ([runbook](../runbooks/ci-egress-guard.md)). The guard starts
  before `user@<uid>.service` (that unit `Requires=` it), so no guard means no daemon; a
  once-a-minute recheck re-applies it and alerts. Known limits: reserved non-routable
  ranges are not dropped, the self-address check runs at role time only, the boot-order
  proof weakens if `user@<uid>` is restarted by hand, alerts are rate limited per kind
  (900 s), and a deleted jump leaves the uid unfiltered for up to a minute.
- **Caddy lock:** the runner's overlay address may reach only the `git` name on Caddy
  (`edge_git_only_hosts`); the guard role refuses to allow job traffic to Caddy without it.
  The existing `abort @outside_overlay` is not a lock for named sites (measured); a fix is a
  separate planned change.
- `ci` has **no supplementary groups**, a nologin shell and a home of mode 0700 outside the
  owner's home; `user-<uid>.slice` caps memory, I/O and CPU.
- The runner is registered at **organisation scope**, its registration token never lies on
  disk, in argv or in a compose file and is reset in the UI afterwards; the job token is set
  to "Restricted" in the UI with access between repositories off (no ini key exists for it).
- **Alert on foreign processes or listeners of `ci`** (`ci:foreign`) and on a missing guard
  (`ci:guard`), by `homelab-check` drop-ins.
- **Root writes nothing inside the account's tree.** Jobs hold the daemon socket and can
  bind-mount any path `ci` owns, so they can plant symlinks; Ansible as root therefore never
  creates, chowns, chmods or follows paths there. The runner's configuration, compose file,
  `daemon.json`, the Dockerfile and the user units are root-owned under `/etc/ci-docker` and
  `/etc/systemd/user` (the runner reads its configuration read-only, so that file is
  world-readable and holds no secret), and each stage run asserts that the daemon's unit is
  exactly that file (no drop-ins) with the pinned command line. Between runs the account can
  still shadow its own unit; root never executes it, and that is the accepted deviation. An
  offline scan guards the rule (`ansible/roles/ci_docker/tests/test-no-root-writes.sh`).
- **GitHub runner, private repositories only.** One runner for the owner's organisation.
  Every run asks GitHub without credentials and refuses an organisation with a public repository
  other than `.github`, the profile README (a fork's pull request could run code here); between runs only GitHub's runner group setting (public
  repositories off, the default, set by hand and not checked by Ansible) keeps one out. The runner
  starts only for the url it was registered with. It runs in the same daemon as the Gitea runner, so
  all jobs and both runners are **one trust domain**: a job can read either runner's credential and
  what other repositories left in the work volume. The registration token
  is typed at a hidden prompt and passed on stdin, never in argv, a file or a container's
  configuration ([runbook](../runbooks/ci-node.md)).
- **AND-gate for deploys:** the site deploys only when CI is green in Gitea **and** in
  GitHub; Gitea holds the code and the runner's credential, so it is not an independent
  witness. Owner's decision A of 2026-12-09 is a default, not yet confirmed.

Accepted gap: the CI data root has **no hard disk cap**. It shares node1-ci's root
file system, which holds nothing else that matters, and one job can fill it
with build cache or with containers started through the socket. The controls only react:
`ci:disk` at 25 GB (measured by a role timer every 6 hours, because a check cannot run a
slow measurement), the runner's health check at 4 GB free, and a weekly cleanup. A real cap
needs a dedicated loop-mounted file system or logical volume, which is the owner's decision.
The pre-flight read check scans only the listed paths (`/etc/ssh`, `/var/backups` and the
rest are not scanned: they hold world-readable public files, and an allow list can only be
tuned on the live host).

Seen on node1-ci on 2026-12-31: from inside containers (bridge and the daemon's own network) the
LAN, the router, the overlay and the host's addresses are dropped and the DROP counters grow;
Gitea through Caddy, DNS through the stub and GitHub answer; Vault and RabbitMQ through Caddy do
not; after a reboot the role's boot-order assertion passed and a container started. `hidepid`
stays on: runc gets the one line it needs from a root-owned `busctl` wrapper
([runbook](../runbooks/ci-node.md#hidepid-and-runc)). Still UNVERIFIED (plan step 0.4д): the
full matrix from a real job and Testcontainers against the rootless daemon.

### Gitea hardening and the homelab-check drop-ins (planned, not applied)

The planned Gitea 28.4.0 role renders a hardening block into the compose environment and
asserts every key with a value back from the generated `app.ini`: sign-in required to view
anything, registration off, private default visibility for users and organisations,
`FORCE_PRIVATE`, `DISABLE_WEBHOOKS`, `DISABLE_QUERY_AUTH_TOKEN`, no packages or projects,
no mirrors, workflows read from `.gitea/workflows` only, run, log and artifact
retention (30, 30 and 7 days), new repositories start without Actions and pull requests,
and migrations in `EGRESS_MODE=strict` to a short host list (a pilot value, UNVERIFIED until the
first real migration). Two-factor is not enforced, because the machine accounts use tokens.
The accounts are the non-admin `homelab-provisioner` (owner of the organisation) and the
restricted read-only Bot `homelab-deployer`; no site-admin token exists anywhere.

The drop-in loader runs every file in `/etc/homelab-check.d/` **as root** every five
minutes. The directory and the files must be root-owned and not group- or other-writable;
the loader refuses symlinks and other owners, so a gap would need root-level write access
already. Drop-in output is untrusted text (printable ASCII, 300 characters, passed as an
argument), and the alert sender now neutralises a body that starts with `@`.
The Gitea drop-in opens Gitea's database read-only with a 5 s deadline.

### HomeLab Pulse agents

On every node the agent runs as `pulse-agent`, unprivileged, under `ProtectSystem=strict`,
`ProtectHome`, `PrivateTmp` and `NoNewPrivileges`, with the Docker socket hidden. It starts
only while `wg1` and the overlay guard are active. Its ingest token is a root-only file
(0600), handed over by systemd `LoadCredential`.

Two producers do the privileged reads, and neither has a network:
- `pulse-smart` runs as root and opens only the listed disk;
- `pulse-docker` runs as the system user `pulse-docker` (no shell, no home), which gets the
  `docker` group only while the unit runs (`SupplementaryGroups=docker`). **That group is
  root on the host: an accepted risk** (see Known gaps).

Its compensating controls (`pulse-docker.service`):
- no network: `PrivateNetwork=true`, and only `AF_UNIX` sockets;
- no capabilities (empty `CapabilityBoundingSet`), `NoNewPrivileges`;
- a read-only system (`ProtectSystem=strict`), no home directories, private `/dev` and
  `/tmp`; the agent's config, state and SMART snapshots are hidden from it;
- it reads an allowlist of container names and Compose project names (root 0600, through
  `LoadCredential`), inspects only those containers and the projects' members (found by
  their labels), and writes normalized snapshots to `/run/pulse-docker`.

It takes no input from the network; what it reads comes from Docker's own API.

On node4 the unprivileged agent also reads the deployer's records in
`/var/lib/homelab-deploy/<app>` (world-readable, no secrets), and sends only fixed words,
times and 7-character commits from them, never the deployer's free text.

**Pipelines producer** (live since 2026-12-09, [runbook](../runbooks/pulse.md#pipelines)). `pulse-pipelines.service` on node4 was the first Pulse
unit to reach the Internet (the table of countries below is the second): HTTPS to `api.github.com`, every 15 s, read-only, to list the
Actions runs of the deployer's apps. It holds the deployer's GitHub token, which reads Actions
and nothing else, on every repository of the owner's account (31 on 2026-12-22; see the gap
"The deployer's GitHub token reaches every repository"; an Actions read token on a private repository also
reads its run logs and artifacts, and it is the deployer's own token, so they share GitHub's
rate budget and one revocation). Its controls, checked on 2026-12-09 first in a throwaway unit with
the same settings and then on the live unit's own file and account (`pulse-pipelines`, group
`pulse-agent`):
- an account of its own (`pulse-pipelines`), the token only as a systemd credential (the
  original stays root 0600, and the account gets `EACCES` on it), no access to the agent's
  configuration and state or the Docker socket, a read-only system but `/run/pulse-pipelines`;
- the network sandbox: IPv4 sockets only (`RestrictAddressFamilies=AF_INET`; the IPv6 sockets
  cannot even be created), `IPAddressDeny` for loopback, LAN, overlay, link-local, shared and
  multicast ranges, with only the resolver stub allowed. From inside,
  the receiver (`10.44.0.4:5080`), node1's overlay address, the LAN router and loopback got no
  answer, and connected without the filter; the code asks `api.github.com` only, follows no
  redirect (the token goes in a header that a redirect would copy), and refuses an answer over
  4 MiB;
- no capabilities, no new privileges, a system-call filter, `MemoryMax=128M`; exposure 1.6 by
  `systemd-analyze security`; the checkouts of the private company repository (`/srv`,
  `/opt/homelab`) and the deployer's records are hidden from it (`EACCES` from inside), and
  the world-readable deployer settings are the only files of the deployer it can still read;
- what it writes is checked again by the agent, field by field, before it leaves the machine: one
  thing out of place makes the reading unavailable; only fixed words, numbers, times and
  7-character commits go on, and of GitHub's own strings only the names of jobs and steps,
  reduced to printable ASCII (64 characters at most), and for a private repository not even
  those. The workflow names are the deployer's own file names.

**Accepted:** every public address is reachable from it at the IP level (GitHub's ranges move,
so only the code restricts it to GitHub), and the account that holds the token is the one that
parses GitHub's answers. A flaw there yields a read-only Actions token for the owner's repositories,
no network beyond the Internet, and no private file on this machine: the unit sees neither the
company's checkout nor the agent's state.

**Sites producer** (live since 2026-12-21, [runbook](../runbooks/pulse.md#sites)). `pulse-sites.service` on node4 asks every portal
and site for one page every 15 s. It holds no secret: its settings are names and addresses, and it presents no login.
- an account of its own (`pulse-sites`), no capabilities, no new privileges, a system-call filter, a read-only
  system but `/run/pulse-sites`, `MemoryMax=96M`; the other producers' output, the agent's settings and state, the
  Docker socket, `/srv` and `/opt/homelab` are hidden from it; exposure 1.2 by `systemd-analyze security`;
- `IPAddressDeny=any`, IPv4 only. Open are the resolver's stub, the edge's two addresses, the overlay
  addresses of the machines with sites, and Docker's ranges, because a port published on the same machine is
  already translated to the container's address when the filter sees the packet. So it can reach any container
  on node4: more than it needs, and it cannot be narrowed while Docker picks the addresses. Not reachable: the Internet, the LAN and loopback;
- it validates certificates in full (the company proxy's own authority is trusted for the direct question
  only), follows no redirect and keeps no body; the agent checks its output again, field by field;
- checked from inside the live unit on 2026-12-21: the Internet, the router, loopback and node2 give no answer, the
  hidden paths and the deployer's GitHub token give `EACCES`, `/usr` is read-only, no IPv6 and no capabilities.

**Visits counter** (live since 2026-12-22, [runbook](../runbooks/pulse.md#sites-visits-and-the-map)). Caddy on node1
sends a line for each request to a counted name to `pulse-visits.service` on the same node. The promise to the owner:
the count keeps neither visitors' addresses nor the links they open. Since 2026-12-22 it is also the only access
log on node1 (*Caddy's logs*, below), and Pulse's nginx on node4 keeps none (*What the proxies log*, above).
- **What Caddy sends.** Its filter cuts the line where it is made: the link, every header but the browser's name,
  the TLS details and the port are deleted, and the address is cut to its /24 (IPv6 /48). Left: the time, the
  name, method and protocol, the status, the size, the duration, the /24 and the `User-Agent`. The lab's own
  checks go to the counter only, never to a site's own access log; it does not count them, but they keep Caddy
  connected, and while it is not, the count says it is unavailable rather than show zeros nobody counted. Every
  public name sends, the recipients' portal included since 2026-12-22 (the owner's „да, брой и портала“): its
  addresses hold invitation tokens, but the line's link is already stripped for every site above, so counting it
  too names no invitation. On the private listener every name sends.
- **The way.** A Unix socket, `0600` and the counter's own, in a `0700` directory that is the only thing of the
  counter mounted into Caddy's container (Caddy runs as root there). No port, nothing on disk.
- **The counter.** An account of its own (`pulse-visits`), no network at all (`PrivateNetwork=true`, Unix sockets
  only), no capabilities, no new privileges, a system-call filter, no writable or executable memory, a read-only
  system but its two directories, the agent's settings and state and the other producers' output hidden,
  `MemoryMax=128M`. It keeps counts; a visitor is told apart by a digest of the /24 and the browser's name, salted
  with a secret made at midnight and never written. On disk only today's counts. The agent checks what it writes
  again, field by field.
- **Where the shortened line can still land.** While the counter is away, Caddy writes the same line to its own
  log (Docker's json-file, 3 × 10 MB): the /24 and the browser's name, never the link. The checks' lines land
  there too, about 40 a minute, so a long absence pushes Caddy's own older messages out sooner. Seen on
  2026-12-22: a deploy's restart of the counter put 11 lines there, none with a link.
- **The table of countries.** `pulse-countries.service`, once a month, is the second Pulse unit that reaches the
  Internet: HTTPS to the five registries' public lists, no secret, the same network sandbox as the pipelines
  producer (IPv4 only, every private range denied but the resolver's stub), the counter's account and directory.
  A flaw in reading those lists could change a visitor's country, nothing more.
- **Places** (*live on node1 since 2026-12-29*, on the owner's go-ahead; [runbook](../runbooks/pulse.md#sites-visits-and-the-map),
  *Visits by city and kind of network*). With `pulse_visit_places: true` the counter also counts each visit by the
  city its address is listed in and the kind of network, from DB-IP's free lists, a count a day for each site and
  place with no address and no browser's name, in `/var/lib/pulse-visits/places/`. What changes in the posture:
  one more unit that reaches the Internet, `pulse-places.service` (HTTPS to DB-IP's download server, no secret,
  the sandbox of the table of countries); a 45 MB table the counter maps read-only (its digest is checked before
  it is believed, and a damaged one is refused, not half used); and counts that are finer than a country. They stay
  on node1, are read there by root only, and reach neither the receiver nor any page: at city level a count of one
  on a small site points at a person, so they must not be put on a public page without a floor of visits.
- **Checked live** (2026-12-22): Caddy is connected to the counter; the counter's two files hold no address,
  link, browser's name or host name; a stranger gets `null` for the visits and requests of the company's site,
  over HTTP and over the live connection alike, no traffic of the recipients' portal and a 404 for a private site;
  the checks are gone from every access log. After a restart of the counter Caddy was back in 5.5 s with the
  checks alone, and the count said it was unavailable meanwhile. `systemd-analyze security`: 0.4 for the
  counter, 1.3 for the table's unit.
- **Caddy's logs** (since 2026-12-22, the owner's decision). No site on node1 has an access log of its own:
  Pulse and The Cunning Bears had one, with each request's full address and link, up to 30 MB; its lines were
  cleared from the container's log. The edge role adapts the Caddyfile and fails before Caddy restarts onto it if
  a site gets one again. Caddy's own messages, a failed request among them, keep no link and no header, and the
  address cut to its /24 (IPv6 /48). Checked live: requests to `pulse.` over the LAN left no line in Caddy's log
  and were counted; a request to the private listener under a name it does not serve left one line from Caddy's
  default logger, with `10.44.0.0`, no link and no header.

The containers' memory and processor need no new right: the Docker producer names the cgroup of an allowlisted container,
and the unprivileged agent reads its world-readable files.

The public screen shows CI of the public repository in full (including failures, workflow, job
and step names) and, for the private repositories (the company's, Content Studio's), only successful runs, their durations
and what went live: the receiver's projection nulls the rest, so it is in neither the REST answer
nor the hub's push. Two things a watcher can still infer, accepted: the producer keeps the last 8
pushes before the receiver drops the unsuccessful ones, so fewer than 8 rows beside a larger count
of successes says that some recent pushes did not succeed; and a `deploying` state that ends on
the same commit says that a deploy failed and was rolled back.

On node2 and node3 the agent also reads its node's PostgreSQL and Redis over the overlay,
as `pulse-monitor` (2026-12-07, role `pulse_monitoring`, created without a restart):
- on PostgreSQL a login in `pg_monitor`, statistics only, at most 3 connections, no
  superuser; created on the primary, the standby has it by replication;
- on each Redis a user with `-@all +info`: the role asserts that it reads `INFO` and that
  `GET` and `CONFIG GET` are refused. Redis keeps only the password's SHA-256 in
  `redis.conf`; ACL users do not replicate, so each node has its own, and a Sentinel
  failover keeps them (it rewrites the file, users included).

### Deploy after merge (node4)

Since 2026-12-07 `homelab-deploy@pulse.timer` on node4 deploys the Pulse receiver and
dashboard from GitHub's `main` by itself ([runbook](../runbooks/deploy-after-merge.md)).
Nothing pushes into the homelab: no inbound port, no runner with a key to the servers, no
homelab credential in GitHub. A commit deploys only if:
- it descends from the one running;
- it carries an SSH signature by node4's release key, which signs release merges only
  (`commit.gpgsign` is off, so moving `main` on GitHub to some pushed commit deploys
  nothing; GnuPG and X.509 signatures are not even checked);
- its own push run of every required workflow passed.

**Accepted:** the release key has no passphrase, so any process running as the owner on
node4 can sign a release. That account already has sudo and the vault password, so it is
no escalation. The deploy runs as the owner (Pulse) or root (the company site, not on yet).
The GitHub token can read Actions and nothing else (Contents, Issues and Pull requests answered 403 on 2026-12-22),
but on every repository of the owner's account, not only the ones the deployer watches ([gap](#known-gaps)).
A security review on 2026-12-07 found no critical or high issue; its findings are applied.
Since 2026-12-09 it also records each release and refusal in its state directory, for
Pulse; a failed write never stops a deploy.

### Content Studio

WBSS Content Studio, the owner's video studio (one user, one worker, its own PostgreSQL 17), has run on node4 since
2026-12-22 at the private repository's release `cc19596`, and since 2026-12-29 at `03d2f45` ([runbook](../runbooks/studio.md)).
What stands in front of it, checked on the live system on 2026-12-22:

- **One port, one peer.** `10.44.0.4:5187/tcp`, Docker-published. The [overlay guard](#the-overlay-guard--the-control-that-actually-keeps-services-private)
  drops every source on `wg1` but node1's Caddy; ufw has no rule for it (Docker's publishing bypasses ufw). The app's own check
  is the second lock: it admits that one peer and the exact `Host` (`studio.homelab.<domain>`), so the bare overlay address
  answers 400 (tested from node1). The name is served by node1's private listener only: the public listener aborts it and
  port 80 does not serve it (the edge role checks that it resolves to `10.44.0.1`, answers over the overlay and is not
  served on the public 443 or 80). The database publishes no port.
- **Sign-in.** One access code, made on node4 by the project's own `init.sh` into `/srv/studio/login.env` (root, 0600, in a
  0700 directory). Nothing in this repository holds it and none of the automation prints it: the owner reads it in their own
  terminal. The sessions' keys are in a volume of their own.
- **Containers.** Not privileged, no Docker socket, no host network, no published database. The app runs as a non-root user
  with `cap_drop: ALL`, `no-new-privileges`, 2 CPUs, 2048 MiB with swap off and 1024 pids; the database has 1 CPU, 512 MiB and
  256 pids. The role reads those settings back from the running containers and fails if one differs. The release's
  `compose.yaml` is pinned by its sha256: a release that changes it is refused until the owner has read the change, so a
  commit cannot widen what is published or loosen a restriction by itself.
- **Egress (since 2026-12-28).** Rules in `DOCKER-USER` and `INPUT` for the project's own bridge refuse the containers'
  new connections to the overlay, the LAN and node4's own addresses (replies pass; a private DNS server and the Internet stay).
  `studio-egress probe` tries it from inside the app container against a control from node4 for each target
  ([runbook](../runbooks/studio.md#egress-guard)). Like for like on the live container, before and after: node1's Caddy, node3's
  PostgreSQL, node2's Redis, node4's sshd (overlay, bridge and LAN address) and the router's port 80 went from open to refused. The
  first application of this guard failed and took Studio down for six minutes (the runbook's
  [Tested (2026-12-28)](../runbooks/studio.md#tested-2026-12-28)); it left no weaker state behind: the guard was inert on
  the wrong bridge for those minutes, and no control was switched off.
- **Build.** No Node.js and no .NET SDK on node4: the project's own build runs in containers under a BuildKit ceiling, and
  while it runs it reaches the package and container registries. The source, backend and client, is the one private commit
  (since 2026-12-29 no public repository is read at build time). Its cache is a volume kept to at most 6 GB.
- **Source and release.** Root clones the private repository through a read-only deploy key (`/root/.ssh/deploy-studio`, the
  host alias `github-deploy-studio`, GitHub's host keys pinned). The deployer takes a commit of its `main` only under the
  three conditions [above](#deploy-after-merge-node4) (a descendant, the release key's signature, green `server.yml`,
  `homelab.yml` and `web.yml`). A switch that fails puts the old files and image back and, when the new release had migrated the
  database and the old one is not healthy on it, the dump taken before; four such failures were made with commits that
  never existed in the repository and each came back to the commit that had been running.
- **Backups.** Every night two files, the data and the keys with the settings, each encrypted (AES-256-CBC, PBKDF2 with
  200 000 rounds) with the company's passphrase, to node3's intake (a name check, 14 days) and from there to the four USB
  sticks. The shop's short-lived session (`storage-state.json`) is in no backup on purpose. The drill restores a pair into
  throwaway containers on a network of its own, compares the media byte for byte, and checks that a wrong passphrase opens
  nothing.
- **Pulse.** A private site, `listed` since 2026-12-23 (the owner's decision): the owner's view lists it with its two
  containers' memory; a visitor's list has it, as private, with whether it works, its speed, uptime and outages and nothing
  else (no address, no node, no containers, no visits), and no way to reach it, which stays WireGuard-only. Before the
  change a visitor's list did not have it and its page answered 404 (tested with a forged `X-Forwarded-For`). Its application, release and pipeline do show on the
  public Services and Pipelines screens under the alias `studio` (containers, memory, a 7-character commit, successful
  releases only), as the company site's do. The Compose project and container names show only in the owner's view.

**In use since 2026-12-29:** the private repository's own merges are made in GitHub's page and signed by GitHub, which the
deployer refuses, so a release is a signed commit with `main`'s tree on top, pushed by `scripts/studio-release.sh` with a
**write** deploy key for that one repository (`~/.ssh/github-studio-release`, no passphrase, the owner's account). The owner
added its public half on 2026-12-29, so any process of that account can push to that repository's `main`; the release key's signature
and CI still gate what deploys, and the key reaches no other repository. The same account already holds the release key, the
vault password and sudo, so this is no new reach on node4.

**Accepted:** Studio is one machine on Wi-Fi with no standby, and no HA is claimed. Its real recording (the restricted
ElevenLabs key and a test shop's session in `/srv/studio/private/`) is not set up. What its containers can reach inward is
closed (above); the gaps that remain are below.

### Vault

Initialised with **one unseal key** (single owner), the current one on 2026-12-06. The key
is on paper and in the owner's password manager, never on a node in clear, in the repository
or in a chat. The root token was used by the setup script and revoked in the same run, without
being shown; the owner logs in as `vpetukhov` (policy `admin`). Only after init was it
moved from `127.0.0.1` to the overlay (`10.44.0.1:8200`): it answers over `wg1`, and the
LAN-route test from node4 is blocked for 8200 and 8201 (2026-12-06), as for every other
overlay port. Vault seals on every restart. Since 2026-12-30 the gateway can unseal it
itself with Clevis and Tang ([runbook](../runbooks/vault-init.md#unsealing-by-itself-clevis-and-tang));
until the owner enrols the key, it is unsealed by hand. It was sealed
by node1's restart on 2026-11-26, and the upgrade to 2.2.2 on 2026-12-05 restarted it
sealed. Since that day its config is a directory mount: a setting Vault can reload changes
by SIGHUP without re-sealing it. Since 2026-11-29 its TLS key is mode 0640:
its owner and the group Vault runs in can read it (the role checks that).

The first init's output was pasted into a chat transcript, and the second init's key never
reached paper. Vault was still empty each time, so it was reset (data directory replaced)
and initialised again; the old keys open nothing. See `docs/runbooks/vault-init.md`.

### Secrets

No credential is committed. Ansible secrets are `ansible-vault`-encrypted in git-ignored
files; the vault password lives outside the repository at mode `0600`. Tasks that render
secrets use `no_log`/`diff: false`, so `--diff` and `-v` do not print them. Files that
held passwords at `0644` (the old single-file Redis and Sentinel configs) were removed.

### Fail2Ban

sshd jail active on all four, banning through `ufw` (the role asserts the action). Since
2026-11-29 all four read `ssh.service`, `sshd` and `sshd-session` from the journal (the
role asserts it), and on that day one failed login from another node was counted on each
of the four. No ban has been triggered as a test. The jail runs in normal mode: it counts
failed authentication attempts, not scanners that disconnect before trying. `ignoreip` is
loopback, the overlay and the controller's own address — **not** the whole LAN, which is
hostile and must be bannable. The role fails the play if that policy does not hold.

### Public map of fail2ban's own bans (Pulse)

Since 2026-12-22 the Sites page shows a world map of the sshd jail's own recent bans, as an
arc from the banned address's country to the lab, like a SOC wall display. It is **public**:
the same page content for the owner and a stranger, by the owner's own choice (the homelab is
there to be shown, on the same footing as the machines' CPU and memory). What it is built from,
and what it deliberately leaves out:

- **Source: fail2ban's `sshd` jail log only.** A new account, `pulse-fail2ban`, reads
  `/var/log/fail2ban.log` (group `adm`, granted through `SupplementaryGroups=`, the same
  mechanism `pulse-docker` uses for the Docker socket — no change to `/etc/group`) and keeps,
  in `/run/pulse-fail2ban/security.json`, only each recent ban's jail name, the country the
  banned address is registered to, and the time: never the address.
- **Geoblock is not on this map, and must not be.** Role `geoblock` drops Israel and Cato
  Networks addresses by a standing policy decision, not because they attacked anything;
  labelling that traffic "attacked" on a public page would be false and needlessly
  provocative. Only genuine jail bans are shown.
- **No other intrusion detection exists today.** Caddy and the sites behind it have no
  request-rate or pattern detection of their own, so the map can only ever be as busy as real
  SSH scanning makes it — it is meant to be sparse and honest, not a constant show.
- **Kept 6 hours, in memory only**, at the receiver (`SecurityPublication`); nothing is
  written to the database, and a restart of the receiver loses the backlog. The frontend never
  animates what was already on the map when it was opened, only what arrives afterward.
- No counter-attack, no active response: this map only shows what fail2ban and `ufw` already
  decided on their own; nothing here acts back toward an address.

### LXD

Ubuntu's installer puts the first account in the `lxd` group. Where
`lxd-installer.socket` exists it installs LXD for that group on request, and LXD starts
privileged containers for it: root without a password. Since 2026-11-29 (role
`lxd_disabled`, asserted on every run) the group is empty on all four, the installer
socket is masked on node2 and node4, and the LXD snap is disabled on node1 and node3.

### Backups

AES-256 encrypted (openssl, pbkdf2, 200k iterations), verified by decrypting and listing
before the archive is given its name, and **copied to node3's disk** after every run.
Credentials reach the tools through environment variables, never argv. Since 2026-11-29
every PostgreSQL database is dumped, a missing part fails the run, and an incomplete run
prunes nothing. A monthly timer on node4 restores the newest archive (see
[the runbook](../runbooks/backup-restore.md)). The company site's database has copies of
its own on node3 since 2026-12-07, kept 14 days ([below](#company-site-database-backup)).

**USB sticks** (since 2026-12-19, role `usb_backup`). A stick in every node holds the newest
archives, **encrypted** as everywhere else; the passphrase never goes onto it. Whoever takes a
stick gets what whoever takes node1's disk gets: ciphertext (AES-256, 200k iterations) and the
file names and times, which show when the backups ran. The sticks are not encrypted themselves
and sit beside the machines, so theft or fire in the house takes the copies with the machines;
that is what the off-site copy is for. Since 2026-12-19 every stick also holds the copies of the
company site's database, TheBulgariaWeLost and Seq's configuration (14 days, encrypted). node1, the machine that faces the Internet, holds the nightly archive's passphrase, so these
three have **one of their own**, which only node4 and the owner have. Copies made before the
switch that day still open with the archive's until they expire (14 days). New access: node1, node2 and node4 log in to node3 as the
account `homelab-usb` (no docker, no sudo), each with a key limited to its own overlay address
and forced to `rrsync -ro` on a directory that holds only encrypted archives and their checksums;
node3's host key is pinned on them. node3's store is not reachable with those keys. The job
refuses to write unless the filesystem labelled `HLBACKUP` is mounted, and an empty mount point is
immutable, so a missing stick cannot fill the system disk.

**A stick in the CI machine** (since 2027-01-02, the owner's decision). `node1-ci` holds a stick
and one more such key (from 10.44.0.5). The key, the job and the mount are root-only, and the
account the CI jobs run under cannot read them. Accepted risk: a job that becomes root on node1-ci
gets every archive on the stick and in node3's feed, as ciphertext; no passphrase is on that
machine.

**The recovery bundle on sticks** (since 2026-12-25). node4's stick also holds the controller's
[recovery bundle](secrets-management.md) in `/srv/usb-backup/recovery/` (root only), and so does
the installer stick. It holds every key of the platform and is encrypted with the homelab
password, so its safety is that password's strength. The installer stick also carries the
Wi-Fi network's key in a readable file: whoever finds it near the house can join the LAN. Wipe
it, or keep it locked away.

### Sync key (SFTP mirror and backup)

One dedicated ed25519 key, generated on node1. On node3 it is accepted only for the
unprivileged `homelab-sync` account (no `docker`, no `sudo`), only from `10.44.0.1`, and
only as `rrsync /srv/homelab-sync/data`:

~~~
restrict,from="10.44.0.1",command="/usr/bin/rrsync /srv/homelab-sync/data" ssh-ed25519 …
~~~

The account's `authorized_keys` is root-owned and outside the rrsync root. The role
proves a shell command is refused. Before 2026-11-21 the key logged in as `vpetukhov` —
root through the `docker` group — so root on node1 meant root on node3.

rrsync allows delete and overwrite inside its root, and rsync 3.2.8's rrsync has no
option against overwriting. A write-only key without delete would therefore still let
root on node1 replace every copy with junk under the same name. Instead, since
2026-12-04, `backups/` is a drop box: `homelab-backup-intake.path` on node3 moves each
archive at once into `/srv/homelab-backups` (root, 0700, outside the rrsync root). It
refuses a name the store already holds, and anything that is not a regular file with a
single link. Tested along the attacker's path, as root on node1 with the sync key:

- listing `backups/` shows an empty drop box;
- `../../homelab-backups/` is refused by rrsync;
- a junk file pushed under the newest copy's name was refused by the intake, and the
  stored copy's checksum is unchanged;
- `--delete` on `backups/` finds nothing to delete.

The same key can still tamper with `sftp-mirror/` and `exports/` (node3's SQLite and
Gitea snapshots, pulled into the next archive).

### Company site database backup

Since 2026-12-07 (role `company_backup`). node4 pushes the site's encrypted dump to node3
with a key of its own, `/root/.ssh/company-drop`. On node3 that key is accepted only for
the system account `company-drop` (no password, no `docker`, no `sudo`), only from
`10.44.0.4`, and only as a write-only rrsync into the drop box:

~~~
restrict,from="10.44.0.4",command="/usr/bin/rrsync -wo /srv/company-drop/in" ssh-ed25519 …
~~~

`authorized_keys` is root's and outside the rrsync root. node4 trusts node3's host key as
Ansible read it from node3's own file, not as scanned over the network.
`company-backup-intake.path` moves each arrival at once into `/srv/company-backups` (root,
0700, the same filesystem), refusing any name but `company-wbss-<UTC stamp>.dump.enc`,
TheBulgariaWeLost's `archive-bulgaria-<UTC stamp>.tar.enc` and Seq's
`seq-config-<UTC stamp>.seqbac.enc`, a name the store already holds, links and hard links; it
prunes all three after 14 days by the date in the name. TheBulgariaWeLost
uses the same drop box and key (since 2026-12-07; wrong names and an old date were re-tested
against the changed intake), and so does Seq's configuration copy (since 2026-12-15,
[runbook](../runbooks/seq.md#backup); what was checked then is that node3's intake takes the new
name). Tested along the attacker's path, as root on node4 with that key:

- a shell command is refused (`SSH_ORIGINAL_COMMAND does not run rsync`);
- listing and reading are refused (`reading from write-only server is not allowed`);
- `../.ssh/authorized_keys` is refused by rrsync, and the file is unchanged;
- a file pushed under another name was refused by the intake.

The copies are encrypted with a passphrase of their own (since 2026-12-19), in
`/etc/homelab-company-backup/passphrase` on node4 (root, 0600). node4 is the controller and
already holds every ansible-vault secret, so this adds no new holder.

## Known gaps

| Gap | Risk | Fix |
|---|---|---|
| **No outside heartbeat** | Since 2026-12-04 every node sends alerts through ntfy, and a dead node is reported by the others. A power or Internet cut of the whole house sends nothing. Whoever learns the ntfy topic can read the alerts | An outside heartbeat (plan R2.1, owner's decision); later HomeLab Pulse |
| **Vault holds nothing yet** | Secrets still sit in ansible-vault files. Since 2026-12-05 the paper unseal key alone can make a new root token: anyone on the overlay can start or cancel a `generate-root` attempt, and only the key finishes it | The restore drill with the paper key, then the first consumers (roadmap M7). The nightly Raft snapshot runs since 2026-12-06 |
| **Vault can unseal itself** | With the key enrolled, the unseal key lies on the gateway encrypted to Tang on node3 and node4. A disk or a machine taken away cannot decrypt it; all the machines together, the stolen gateway on the home network, or root on the running gateway can | Accepted by the owner on 2026-12-30 in place of unsealing by hand after each restart. Delete `key.jwe` to withdraw it |
| **Cloudflare token on node1** | Since 2026-12-07 Caddy (DNS-01) and `homelab-ddns` hold a token that can edit every record of the company's zone. Whoever owns node1 can repoint the mail (MX) or any name, or get certificates for the zone. Cloudflare cannot scope a token to some records only | Move `_acme-challenge` for `homelab.` to a zone of its own (CNAME delegation) and give node1 a token for that zone only; the DDNS records would then need the same. Until then: node1 is already the security boundary, and the token is in the leak runbook |
| **Public ingress not yet checked from outside** | Changed 2026-12-07: the router forwards TCP 443 and 80 to node1, so the public names (the Pulse dashboard with HSTS, and the company's apex, `www` and portal with the kit's own headers) are on the Internet. Through that forward, from inside the home, they answered and the private names did not; the attacker's own path, from a network outside the home, has not been tested yet | The check from outside without WireGuard (for example mobile data): public names HTTPS-only, private names and every administrative port no answer (roadmap M6) |
| **The company site's secrets have no backup** | Changed 2026-12-07: the site's database is copied to node3 every night and its restore was drilled ([above](#company-site-database-backup)), but the kit's `settings.env` (its database passwords, the keys for the administration's recovery codes and the portal's verification, the Zoho app password) is on node4's disk only. Losing that disk brings the data back without the keys it depends on. Nothing alerts on a missed night either | The kit's secrets into ansible-vault or the recovery bundle; a Pulse check on the newest copy's age ([runbook](../runbooks/company-site.md)) |
| **TheBulgariaWeLost holds the company's mail password** | It sends through the company's Zoho account (the owner's choice, 2026-12-07), so a flaw in the younger application could send mail as the company | An app password of its own in Zoho, so that it can be revoked without touching the site |
| **Backup key next to the archives** | Whoever takes node1's disk can decrypt its archives | Encrypt to an `age` public key; keep the identity offline |
| **No off-site backup** | Both copies are in the same building | Weekly copy off site |
| **No disk is encrypted** | Whoever takes node4's disk gets the vault password file and three SSH keys without a passphrase | Owner's decision: disk encryption at a reinstall, a typed vault password, or accept it |
| **node4's account is root on every node** | The vault password file opens the sudo passwords; the account takes logins from the Internet | M4 removes the Internet path; plan R8.9 |
| **`docker` group = root** | The admin SSH key alone is root on node1–3; node4's account is in neither `docker` nor `lxd` | Move compose tasks to `become`, drop the group |
| **Pulse's pipelines producer reaches the Internet** | Live since 2026-12-09 with the Pipelines screen: `pulse-pipelines.service` on node4 asks GitHub's API every 15 s with the deployer's read-only Actions token. Any public address is reachable at the IP level; a flaw in parsing GitHub's answers is in a unit with that token | Accepted. Compensating: its own account, the token only as a credential, every private address cut off by the unit's network sandbox (checked from inside the live unit's account and settings on 2026-12-09), no capabilities, a read-only system, strict re-validation in the agent ([above](#homelab-pulse-agents)) |
| **Pulse keeps visitors' IP addresses** | Since the visitor counter (deployed 2026-12-13), the receiver stores each public visitor's address, with times and a browser label, for 30 days after the last visit. IP addresses are personal data. The public sees only the network part; the owner's networks see them in full | Accepted by the owner's decision (2026-12-12: masked publicly, full over WireGuard). Compensating: 30-day retention, no `User-Agent` and no log in the receiver, the page says what is kept, and the database is not copied anywhere ([above](#exposure-map)). Open: anything on node4 that reaches 8088 or 5080 sees full addresses and can name any address (the proxies' access logs, which kept them too, are gone since 2026-12-22) |
| **The Services page tells everyone what the Sites page hides** | Found on 2026-12-21: `/api/v1/services.json` lists Vault, RabbitMQ, Gitea, the archive and the company's containers for every visitor, with state, restarts, memory and processor, since the dashboard became public (2026-12-07); since 2026-12-22 also Content Studio's two containers (as the application `studio`), release and pipeline. The Sites pages, built later, show a stranger the public sites only | Accepted by the owner's decision (2026-12-21): they stay public, since the lab is there to be shown ([above](#exposure-map)) |
| **Pulse's Docker producer holds the `docker` group** | `pulse-docker.service` on every node runs with the `docker` group while it inspects containers, which is root on that host. A flaw in the producer could be used as root | Accepted (2026-12-07). Compensating: no network, no capabilities, a read-only system and an allowlist of container names ([above](#homelab-pulse-agents)) |
| **Seq's ingest keys trust the client's timestamps** | A stolen ingest key could plant events dated far in the future, and retention would not remove them until their date | No fix yet. For now no client sends logs, and both ports are on the overlay only ([runbook](../runbooks/seq.md#sources-and-keys)) |
| **Seq: a rotated `ansible` key is not detected** | The role does not notice a second API key named `ansible`, so a leftover old key after a rotation would go unreported. The key has not been rotated yet | Delete the old key in Seq's UI before rotating ([runbook](../runbooks/seq.md#sources-and-keys)) |
| **Seq: a restore into the live data directory and a reboot of node4 are untested** | The drill proves the restore command in a throwaway directory, not the swap on the live one (stop the container, set the data aside, restore, start). For a restart only `docker restart seq` was tried, followed by a playbook run with `changed=0` | Planned, not done ([restore](../runbooks/seq.md#restore), [deploy](../runbooks/seq.md#deploy)) |
| **Seq's storage key may exist on node4 only** | A restore needs `vault_seq_secret_key`. The recovery bundle takes every file under `inventory/`, so it will hold `seq.yml` the next time one is made, but whether the owner keeps a bundle off node4 is not known. Without the key the copies on node3 do not restore | A bundle with `seq.yml` kept off node4, then `seq_secret_key_is_backed_up` set to true in `inventory/group_vars/all/seq.yml` ([secrets-management](secrets-management.md#where-every-secret-lives)) |
| **The deployer's GitHub token reaches every repository** | Found on 2026-12-22 while adding Studio: the fine-grained token lists 31 repositories (the owner's whole account), not the two these documents named. Its permission is Actions read only (Contents, Issues and Pull requests answered 403 for Studio's repository). Whoever gets it (root on node4, or `pulse-pipelines.service`, which holds a copy) reads the run logs and artifacts of every private repository's workflows | Re-issue it with "Only select repositories": this one, the company's and Studio's. The owner does that in the browser, then runs `scripts/set-github-token.sh` ([runbook](../runbooks/deploy-after-merge.md#credentials-all-on-node4)); replacing a credential waits for the owner's go-ahead |
| **Studio's containers still reach the Internet** | Since 2026-12-28 the overlay, the LAN and node4's own addresses are refused for them ([above](#content-studio); the same connect from inside the container opened node1's Caddy, node3's PostgreSQL, node2's Redis, node4's sshd and the router before, and none after). The Internet stays open on purpose (the speech provider's API and the test shop are there), the project's network has no IPv6, and a reboot has not yet shown that the rules are back before Studio starts. So a page the headless browser renders can still make it call any public host | Accepted for now: the runner's own request gate admits only the shop's origins. A destination allowlist would have to follow the provider's and the shop's addresses, which change. A reboot in a window the owner names shows the order |
| **Studio: a reboot of node4 and a live restore are untested** | The drill proves the restore in throwaway containers, not the swap on the live database and volumes. Both containers restart by themselves (`restart: unless-stopped`, Docker and containerd enabled) but node4 was not rebooted (so neither was the order of the egress guard's rules and Docker's start): it holds the controller, the company site and MongoDB, so the owner's go-ahead comes first. Releases through GitHub have run twice since 2026-12-29 | A reboot in a window the owner names (checks in the [runbook](../runbooks/studio.md#tested-2026-12-22)); a live restore only for a real loss or a planned window |
| **Studio's database container has no `cap_drop` and no `no-new-privileges`** | The project's own compose file gives PostgreSQL neither; the app container has both. No port is published and only the app shares its network. The hash pin keeps the file as it was reviewed | Ask the project to add them and test on a copy (the image's entrypoint needs a few capabilities to start), then re-pin `studio_compose_sha256` |
| **Caddy's `remote_ip` lock on the private listener does not run** | `abort @outside_overlay` is written first in the private block, but Caddy sorts `abort` after `handle`, and a `handle` that proxies ends the request, so a routed private name (`vault`, `git`, `rabbitmq`, `bulgaria`, `seq`, `admin`, `cunningbears-seq`, and by the same construction `studio` and `my`) is answered before the abort is reached. For `my` the receiver's own check still decides: a source outside the WireGuard ranges, a container on node1's bridge among them, gets the stranger's view. Found on 2026-12-15 while Seq's name was checked: from node1's Docker bridge address, outside the overlay ranges, `seq.` and `git.` answered 200 and an unknown name was aborted. The first lock holds (bind address plus overlay guard: from node3 along a LAN route nothing answered and the guard counted the drops), so what is open is a process or container on node1 reaching every private name, and no second lock if the guard ever fails | Not fixed. Proposed: a first `handle @outside_overlay { abort }` in the private block, tested with a request from a non-overlay source. It restarts Caddy once, and callers on node1 itself would be refused too, so it needs the owner's decision ([trap](../PROJECT-CONTEXT.md#7-traps-discovered-the-hard-way)) |
| **The `unreachable` overlay route disappears on a running node** | The guard's unit installs `unreachable 10.44.0.0/24` and `10.44.1.0/24` (metric 4000), so that a node whose `wg1` is down fails locally and does not send overlay traffic towards the ISP, where the range also exists ([above](#the-overlay-guard--the-control-that-actually-keeps-services-private)). `systemd-networkd` removes routes it did not create when it restarts (an update of systemd) or configures a link again (`netplan apply`), while the guard's unit still reads `active`. The routes were empty on node2 and node4 on 2026-12-15 and on node3 and node4 on 2026-12-29; the cause was measured on node5 that day (the guard ran at 18:14:45, an update restarted networkd at 18:19:24, both routes were gone). While `wg1` is up nothing leaks. With it down, such a node would send overlay traffic, a Redis `AUTH` or a Seq key in clear text, out of the default route | Fixed in the `firewall` role on 2026-12-29 (`ManageForeignRoutes=no`, and a run restarts the guard when a route is missing). Verified on node5 across a networkd restart, `netplan apply` and a reboot. The gateway (the Dell, node5's hardware) has it. **Not applied to node2–4 yet:** each gets it at its next run of the role. On node4, run it from a tree that also has the guard rule of `feat/route-racoon-edge`, or that rule is removed |
| **node4 SSH is Internet-forwarded** | Besides node1's Caddy (public by design since 2026-12-07), the one public attack surface; key-only auth and Fail2Ban stand in front of it, and the firewall has to let 2345 in from anywhere | M4: remove the forward and the exception (`inventory/group_vars/controller/firewall.yml`), use WireGuard for remote access |
| **CI job containers reach overlay services** | A job can open connections to PostgreSQL, Redis and RabbitMQ; only passwords stop it. The same was measured for Studio's app container on 2026-12-22 and closed for it on 2026-12-28 ([above](#content-studio)); the jobs' network needs the same rules. **Closed for the rootless daemon on node1-ci** (2026-12-31: a uid match in `raw OUTPUT`, checked from inside containers). **Open for the old act_runner on node3**, which has the root socket until the Gitea upgrade removes it (plan R4.8); no job has run there | The guard, proven along the attacker's path with a scratch runner before Actions are enabled on any repository ([runbook](../runbooks/ci-egress-guard.md)) |
| **Plaintext pre-upgrade tar of Gitea (planned, not applied)** | The planned 1.22.6 to 28.4.0 upgrade first tars Gitea's data directory into `/srv/gitea-pre-upgrade` as the only rollback. It is unencrypted (it holds `app.ini` with Gitea's secrets and the database), root-only, on node3. Exists only from the upgrade until the owner accepts it | The runbook's retention step: delete (shred) it on acceptance ([gitea-upgrade](../runbooks/gitea-upgrade.md)) |
| **Gitea export readable by `homelab-sync` (planned design, assessed low risk, not yet confirmed by the owner)** | The nightly Gitea export (the dump and the SSH host keys, both secrets-bearing) is carried forward by the confined `homelab-sync` account: the staged set (including `gitea-ssh.tar`, the SSH host private keys) is owned by `homelab-sync`, mode 0750, because the nightly pull runs as that account; so the compromise of the sync key (node1 to node3 through `rrsync`) yields `app.ini`, the database and the SSH host keys. That account has no shell or `docker`, only `rrsync` from node1 | Assessed as low risk by the package review; the owner has not confirmed it yet. Optional hardening: a stricter mode or a separate path for `gitea-ssh.tar` ([gitea-restore](../runbooks/gitea-restore.md)) |
| **A Gitea Bot token cannot be retired (planned, UNVERIFIED)** | The read-only `homelab-deployer` is a Bot account with no password; its token can be retired only by a database row delete or a type change, unproven | Settle at the first rotation; the token is read-only ([gitea-repos](../runbooks/gitea-repos.md)) |
| **A Gitea restore keeps old secrets (planned)** | A restored dump brings back webhook secrets, Actions secrets, 2FA and sessions, and revoked tokens | The review and rotation step in [gitea-restore](../runbooks/gitea-restore.md) |
| **Reused sudo password** | node1–3 share one sudo password (node4 has its own) | Per-host passwords, kept in Vault (initialised, still empty) |
| **PostgreSQL superuser over the overlay** | Every user incl. superuser may connect from `10.44.0.0/24` | A `pg_read_all_data` role for backups; superuser local-only |
| **Kernel updates wait for reboots** | node2 runs an older kernel than installed (node3 rebooted 2026-12-06, node4 2026-12-07) | Plan R5 |
| **Docker Engine is not updated automatically** | Four different versions; unattended-upgrades skips Docker's repository | One pinned version, a monthly window (plan R6.5, R6.6) |
| **End-of-life versions** | Gitea 1.22 (the planned 28.4.0 upgrade is not applied), RabbitMQ 3.13 and nginx 1.27 no longer receive fixes (Vault went to 2.2.2 on 2026-12-05); Ubuntu 22.04 (node1, node3) leaves standard support in 2027 | Planned upgrades, after a backup (plan R6) |

## The overlay binding that protected nothing

Until 2026-11-21 this document said the overlay bind address made services
"unreachable from the LAN even with a permissive firewall", and that `node3:8080` had
been "confirmed unreachable from the LAN". Both checks had tested the *LAN* address of
the node, which was never exposed. Nobody had tested the overlay address through a LAN
route — the one path an attacker would use. The lesson is the same as the sshd one
below: **test the attacker's path, not the one you configured.**

## The sshd override, worth understanding

node1 and node2 accepted SSH **passwords** for days while the Ansible role reported
success on every run. `sshd` honours the **first** value it obtains for a keyword, and
`Include /etc/ssh/sshd_config.d/*.conf` expands **alphabetically**: Ubuntu cloud images
ship `50-cloud-init.conf` with `PasswordAuthentication yes`, which beat a hardening file
named `99-…`. The role validated with `sshd -t` (syntax only). It now writes
`00-homelab-hardening.conf` and asserts the effective configuration from `sshd -T`.

## Re-running the audit

~~~bash
cd ansible

# Effective SSH configuration on every machine
ansible all -b -m shell -a "sshd -T | grep -E '^(passwordauthentication|permitrootlogin|x11forwarding|maxauthtries) '"

# The attacker's path: from a LAN machine that is NOT on wg1, route one overlay address
# via the node's LAN IP and try every published port. Expect every attempt to fail.
sudo ip route add 10.44.0.3/32 via 192.168.0.103
for p in 3000 2223 5432 6379 8080 26379; do timeout 3 bash -c "</dev/tcp/10.44.0.3/$p" && echo "OPEN $p"; done
sudo ip route del 10.44.0.3/32 via 192.168.0.103

# The guard itself, and the fallback route
ansible edge:data_primary:data_replica -b -m shell -a "iptables -t raw -S HOMELAB-OVERLAY-GUARD; ip route show type unreachable"

# Overlay health: every peer should have a recent handshake
ansible edge:data_primary:data_replica -b -m shell -a "wg show wg1 latest-handshakes"
~~~

Re-running `playbooks/security.yml` re-applies and re-asserts SSH hardening, the firewall
and the overlay guard; it fails loudly if any of them has drifted.
