#!/usr/bin/env python3
"""Probe every overlay service by its own protocol, from wherever this runs.

Usage: python3 scripts/probe-services.py [--names SUFFIX] [--help]

A port that accepts a connection proves little: PostgreSQL accepts the TCP connection and
only then checks pg_hba. So each probe speaks the protocol far enough to see the service
answer as itself, without credentials:

- PostgreSQL: a StartupMessage; an authentication request ('R') means pg_hba admits this
  address, an error ('E') means it does not.
- Redis and Sentinel: PING; "-NOAUTH" means reachable and password-protected.
- RabbitMQ: the AMQP 0-9-1 header; the broker answers with Connection.Start.
- MongoDB: a "hello" command; mongod answers it before authentication.
- SSH-based (SFTP, Gitea SSH): the server's banner.
- HTTP(S): the status line. Vault's certificate is self-signed, so this probe does not
  verify it; it only checks that Vault answers.
- With --names SUFFIX (e.g. homelab.example.com): each private name through Caddy on the
  overlay address, with its certificate verified as a browser would. The name is sent
  as SNI and Host, so this tests the listener and the certificate, not DNS.

Prints one line per service and exits non-zero if any probe fails. To run it from the
owner's devices' range instead of a node's, use scripts/probe-as-device.sh.
"""
import socket
import ssl
import struct
import sys

SERVICES = [
    ("PostgreSQL primary", "10.44.0.2", 5432, "postgres"),
    ("PostgreSQL standby", "10.44.0.3", 5432, "postgres"),
    ("Redis node2", "10.44.0.2", 6379, "redis"),
    ("Redis node3", "10.44.0.3", 6379, "redis"),
    ("Sentinel node1", "10.44.0.1", 26379, "redis"),
    ("Sentinel node2", "10.44.0.2", 26379, "redis"),
    ("Sentinel node3", "10.44.0.3", 26379, "redis"),
    ("RabbitMQ AMQP", "10.44.0.1", 5672, "amqp"),
    ("RabbitMQ UI", "10.44.0.1", 15672, "http"),
    ("SFTP", "10.44.0.1", 2022, "ssh"),
    ("Vault", "10.44.0.1", 8200, "https"),
    ("Edge (Caddy)", "10.44.0.1", 80, "http"),
    ("Gitea web", "10.44.0.3", 3000, "http"),
    ("Gitea SSH", "10.44.0.3", 2223, "ssh"),
    ("App host", "10.44.0.3", 8080, "http"),
    ("LocalStack", "10.44.0.4", 4566, "http"),
    ("MongoDB", "10.44.0.4", 27017, "mongo"),
    ("Seq UI", "10.44.0.4", 8097, "http"),
    ("Seq ingestion", "10.44.0.4", 5341, "http"),
]
# The private names Caddy serves on node1's overlay address (edge_private_sites). Studio's own port
# (5187) is not in SERVICES on purpose: the overlay guard lets only node1 reach it, so from anywhere
# else it must not answer (docs/runbooks/studio.md); the name is the way in.
NAMES = ["vault", "git", "rabbitmq", "bulgaria", "seq", "studio", "my"]
EDGE = "10.44.0.1"
# Health endpoints, where "/" says little or nothing.
PATHS = {8200: "/v1/sys/health", 4566: "/_localstack/health", 8097: "/health"}
TIMEOUT = 4


def recv(sock, n=512):
    try:
        return sock.recv(n)
    except socket.timeout:
        return b""


def probe(host, port, kind, name=None):
    with socket.create_connection((host, port), timeout=TIMEOUT) as sock:
        sock.settimeout(TIMEOUT)
        if kind == "postgres":
            body = struct.pack("!I", 196608) + b"user\0postgres\0database\0postgres\0\0"
            sock.sendall(struct.pack("!I", len(body) + 4) + body)
            data = recv(sock)
            if data[:1] == b"R":
                return True, "asks for a password (pg_hba admits this address)"
            return False, data[5:120].replace(b"\0", b" ").decode(errors="replace").strip() or "no answer"
        if kind == "redis":
            sock.sendall(b"PING\r\n")
            data = recv(sock).decode(errors="replace").strip()
            return data.startswith("-NOAUTH") or data == "+PONG", data[:60] or "no answer"
        if kind == "amqp":
            sock.sendall(b"AMQP\x00\x00\x09\x01")
            data = recv(sock)
            return data[:1] == b"\x01", "Connection.Start" if data[:1] == b"\x01" else repr(data[:20])
        if kind == "mongo":
            # OP_MSG carrying {hello: 1, $db: "admin"}, which needs no authentication.
            fields = b"\x10hello\0" + struct.pack("<i", 1)
            fields += b"\x02$db\0" + struct.pack("<i", 6) + b"admin\0"
            body = struct.pack("<I", 0) + b"\0" + struct.pack("<i", len(fields) + 5) + fields + b"\0"
            sock.sendall(struct.pack("<iiii", len(body) + 16, 1, 0, 2013) + body)
            data = recv(sock)
            ok = len(data) >= 16 and struct.unpack("<i", data[12:16])[0] == 2013
            return ok, "answers hello" if ok else repr(data[:20])
        if kind == "ssh":
            data = recv(sock).decode(errors="replace").strip()
            return data.startswith("SSH-"), data[:40] or "no banner"
        if kind == "name":
            sock = ssl.create_default_context().wrap_socket(sock, server_hostname=name)
            sock.sendall(f"GET / HTTP/1.0\r\nHost: {name}\r\n\r\n".encode())
            line = recv(sock).split(b"\r\n", 1)[0].decode(errors="replace")
            return line.startswith("HTTP/"), f"certificate valid; {line or 'no answer'}"
        if kind in ("http", "https"):
            if kind == "https":
                ctx = ssl.create_default_context()
                ctx.check_hostname = False
                ctx.verify_mode = ssl.CERT_NONE  # self-signed; reachability only
                sock = ctx.wrap_socket(sock, server_hostname=host)
            path = PATHS.get(port, "/")
            sock.sendall(f"GET {path} HTTP/1.0\r\nHost: {host}\r\n\r\n".encode())
            line = recv(sock).split(b"\r\n", 1)[0].decode(errors="replace")
            return line.startswith("HTTP/"), line or "no answer"
    return False, "unknown kind"


def main():
    args = sys.argv[1:]
    if args[:1] in (["-h"], ["--help"]):
        print(__doc__)
        return 0
    checks = [(label, host, port, kind, None) for label, host, port, kind in SERVICES]
    if args[:1] == ["--names"] and len(args) == 2:
        checks += [(f"{n} by name", EDGE, 443, "name", f"{n}.{args[1]}") for n in NAMES]
    elif args:
        print("usage: probe-services.py [--names SUFFIX] [--help]", file=sys.stderr)
        return 2
    failed = 0
    for label, host, port, kind, name in checks:
        try:
            ok, detail = probe(host, port, kind, name)
        except (OSError, ssl.SSLError) as exc:
            ok, detail = False, str(exc)
        failed += not ok
        print(f"{'OK  ' if ok else 'FAIL'} {label:<20} {host}:{port:<6} {detail}")
    print(f"{len(checks) - failed} of {len(checks)} answer")
    return 1 if failed else 0

if __name__ == "__main__":
    sys.exit(main())
