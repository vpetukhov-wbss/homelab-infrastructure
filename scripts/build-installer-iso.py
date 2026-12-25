#!/usr/bin/env python3
"""Build a node-specific Ubuntu Server autoinstall ISO.

Renders installer/autoinstall/autoinstall.template.yaml for one machine,
validates it against the installer's autoinstall JSON schema, and embeds it as
/autoinstall.yaml in a copy of an official, already-verified Ubuntu Server ISO.
The boot records are replayed unchanged, so the image boots exactly like the
original (BIOS and UEFI, Secure Boot shim intact).

The stick installs on one machine only, named in one of two ways:
  --disk-serial       the machine has a disk with this serial. The safest guard, when the
                      machine can be asked first.
  --only-on MODEL     the machine calls itself MODEL (SMBIOS product name) and has exactly
                      one internal disk. For a machine that nobody can log in to yet: the
                      stick reads the disk's serial itself (installer/homelab-pick-disk.sh)
                      and from there on behaves like one built with --disk-serial.

Optional:
  --wifi-*            the INSTALLED system joins a WPA2-PSK network on first boot (the
                      install itself runs offline from the ISO unless a cable is in).
                      Give the 64-hex PSK (derived from passphrase + SSID), never the
                      passphrase: it grants network access but does not reveal it.
  --wifi-iface auto   use the first Wi-Fi card found during the install, whatever its name;
                      without one, no Wi-Fi is configured.
  --wifi-address      with --wifi-gateway and --wifi-dns: a static IPv4 address for that
                      Wi-Fi instead of DHCP. Use the machine's current static address
                      when a router forward points at it, so the forward still reaches
                      the machine after the reinstall.
  --recovery-bundle   embed an ENCRYPTED controller bundle plus the homelab-restore
                      tool; after the first login, `sudo homelab-restore` asks for the
                      password and rebuilds keys, vault, inventory and repository.
  --bundle-on-stick-only
                      carry that bundle on the stick, but do not copy it to the installed
                      machine: for a node that is not the controller.
  --ssh-port          listen on this port instead of 22 (e.g. the port the router
                      forwards), so remote access survives the reinstall.

The rendered config holds real inventory (disk serial, keys, Wi-Fi PSK), so it
goes to installer/build/ (git-ignored, mode 600). Writing the image to a USB
stick is deliberately NOT done here — see scripts/write-installer-usb.sh.

Example:
  scripts/build-installer-iso.py \\
    --source-iso ~/homelab-iso/download/ubuntu-26.04.1-live-server-amd64.iso \\
    --sha256sums ~/homelab-iso/download/SHA256SUMS \\
    --schema ~/homelab-iso/schema/autoinstall-schema.json \\
    --name node4 --disk-serial <DISK_SERIAL> \\
    --ssh-key ~/.ssh/homelab-controller.pub \\
    --wifi-ssid MyNet --wifi-psk-hex-file /path/psk.hex \\
    --wifi-address 192.0.2.35/24 --wifi-gateway 192.0.2.1 --wifi-dns 192.0.2.1 \\
    --recovery-bundle ~/homelab-recovery/homelab-recovery-YYYYMMDD-HHMM.tar.gpg
"""

from __future__ import annotations

import argparse
import hashlib
import ipaddress
import json
import os
import re
import shlex
import subprocess
import sys
from pathlib import Path

import yaml

REPO = Path(__file__).resolve().parent.parent
TEMPLATE = REPO / "installer" / "autoinstall" / "autoinstall.template.yaml"
RESTORE_TOOL = REPO / "installer" / "homelab-restore.sh"
RESTORE_HINT = REPO / "installer" / "homelab-restore-hint.sh"
PICK_DISK = REPO / "installer" / "homelab-pick-disk.sh"
BUILD_DIR = REPO / "installer" / "build"
WIFI_ON_ISO = "/homelab/wifi.yaml"
WIFI_ON_TARGET = "/target/etc/netplan/60-homelab-wifi.yaml"
WIFI_IFACE_MARK = "WIFI_IFACE"  # replaced by the card's name during the install
SERIAL_MARK = "@DISK_SERIAL@"
SERIAL_RE = re.compile(r"^[A-Za-z0-9._-]{4,64}$")
MODEL_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9 ._()/+-]{1,62}$")
NAME_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,30}$")
IFACE_RE = re.compile(r"^[a-z0-9]{2,15}$")
HEXPSK_RE = re.compile(r"^[0-9a-f]{64}$")
PUBKEY_RE = re.compile(r"^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com) [A-Za-z0-9+/=]+( .*)?$")


def die(msg: str) -> None:
    print(f"error: {msg}", file=sys.stderr)
    sys.exit(1)


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(8 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def verify_source(iso: Path, sums: Path | None) -> None:
    if sums is None:
        print("warning: --sha256sums not given; source ISO integrity NOT checked", file=sys.stderr)
        return
    wanted = None
    for line in sums.read_text().splitlines():
        parts = line.split()
        if len(parts) == 2 and parts[1].lstrip("*") == iso.name:
            wanted = parts[0].lower()
    if wanted is None:
        die(f"{iso.name} is not listed in {sums}")
    print(f"checking sha256 of {iso.name} ...")
    if sha256(iso) != wanted:
        die("source ISO checksum MISMATCH - re-download it")
    print("source ISO checksum OK (verify SHA256SUMS.gpg separately, see installer/README.md)")


def read_pubkey(path: Path) -> str:
    text = path.read_text()
    if "PRIVATE KEY" in text:
        die(f"{path} is a PRIVATE key - pass the .pub file")
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
    if len(lines) != 1 or not PUBKEY_RE.match(lines[0]):
        die(f"{path} must contain exactly one OpenSSH public key line")
    subprocess.run(["ssh-keygen", "-lf", str(path)], check=True, stdout=subprocess.DEVNULL)
    return lines[0]


def wifi_netplan(wifi: dict) -> str:
    """The installed system's netplan file for the Wi-Fi; it holds the network's key."""
    iface: dict = {"dhcp4": True, "dhcp6": False}
    if wifi.get("address"):
        # The machine's previous static address: a router forward that points at it
        # keeps working, with no DHCP reservation needed.
        iface = {
            "dhcp4": False,
            "dhcp6": False,
            "addresses": [wifi["address"]],
            "routes": [{"to": "default", "via": wifi["gateway"]}],
            "nameservers": {"addresses": wifi["dns"]},
        }
    iface["access-points"] = {wifi["ssid"]: {"password": wifi["psk"]}}
    name = wifi["iface"]
    if name == "auto":
        name = WIFI_IFACE_MARK
        iface["optional"] = True  # the cable is the main link here: do not wait for Wi-Fi at boot
    return yaml.safe_dump({"network": {"version": 2, "wifis": {name: iface}}}, sort_keys=False)


def render(serial: str | None, only_on: str | None, keys: list[str], schema: Path | None, wifi: dict | None,
           recovery: bool, ssh_port: int = 22) -> str:
    text = TEMPLATE.read_text()
    leftover = set(re.findall(r"@[A-Z_]+@", text)) - {SERIAL_MARK}
    if leftover:
        die(f"unrendered placeholders: {sorted(leftover)}")
    if serial:
        text = text.replace(SERIAL_MARK, serial)
    data = yaml.safe_load(text)
    ai = data["autoinstall"]
    ai["ssh"]["authorized-keys"] = keys

    if only_on:
        # The serial's place stays marked. This command refuses any other machine, or fills
        # it in: the installer reads the file again after the early-commands. If it did not
        # run, no disk would match the mark and the install would stop.
        ai["early-commands"] = [f"bash /cdrom/homelab/pick-disk {shlex.quote(only_on)}"]

    if wifi:
        # Wi-Fi is configured for the INSTALLED system only, never in the live installer:
        # an autoinstall `network:` section is applied there with `netplan apply`, which
        # synchronously starts netplan-regdom.service (`iw reg set`; iw is not on the ISO)
        # and netplan-wpa-*.service (wpa_supplicant is only added to the live session after
        # the card is detected). Either failing aborts the whole install - found in a VM
        # test on 2026-11-21. Without a cable the install runs offline from the ISO pool,
        # and the machine joins Wi-Fi on its first boot.
        #
        # The config travels as a file (wifi_netplan) and not inside the command: the
        # installer shows every late-command on the screen and keeps it in its logs.
        copy = f"install -m 600 /cdrom{WIFI_ON_ISO} {WIFI_ON_TARGET}"
        if wifi["iface"] == "auto":
            copy = (f'for c in /sys/class/net/*/wireless; do [ -d "$c" ] || continue; i=${{c%/wireless}}; {copy} && '
                    f'sed -i "s/{WIFI_IFACE_MARK}/${{i##*/}}/" {WIFI_ON_TARGET} || exit 1; break; done')
        ai["late-commands"] += [
            copy,
            # Regulatory domain without iw: cfg80211 reads it at module load and
            # wireless-regdb (in the server image) supplies the rules.
            f"printf 'options cfg80211 ieee80211_regdom={wifi['country']}\\n' > /target/etc/modprobe.d/homelab-regdom.conf",
        ]
        # Not in the server image; the ISO's offline pool has it and its dependencies.
        ai.setdefault("packages", [])
        if "wpasupplicant" not in ai["packages"]:
            ai["packages"].append("wpasupplicant")

    if recovery:
        # /var/lib/homelab-restore is 0711 so the login hint can see the marker files;
        # the bundle itself stays root-only.
        ai["late-commands"] += [
            "install -d -m 0711 /target/var/lib/homelab-restore",
            "install -m 0600 /cdrom/homelab/recovery.tar.gpg /target/var/lib/homelab-restore/recovery.tar.gpg",
            "install -m 0755 /cdrom/homelab/homelab-restore /target/usr/local/sbin/homelab-restore",
            "install -m 0644 /cdrom/homelab/homelab-restore-hint.sh /target/etc/profile.d/zz-homelab-restore.sh",
        ]

    # Keep idle sessions alive through NAT (the owner works over the router forward) until
    # ssh_hardening converges the host; its 00-homelab-hardening.conf carries the same values.
    ai["late-commands"] += [
        "printf 'ClientAliveInterval 30\\nClientAliveCountMax 10\\n'"
        " > /target/etc/ssh/sshd_config.d/00-homelab-keepalive.conf",
    ]

    if ssh_port != 22:
        # Classic ssh.service instead of socket activation, so sshd itself reads Port and
        # nothing depends on the socket generator - the same setup the laptop ran before.
        ai["late-commands"] += [
            f"printf 'Port {ssh_port}\\n' > /target/etc/ssh/sshd_config.d/00-homelab-port.conf",
            "curtin in-target --target=/target -- systemctl disable ssh.socket",
            "curtin in-target --target=/target -- systemctl enable ssh.service",
        ]

    if schema is None:
        print("warning: --schema not given; autoinstall NOT schema-validated", file=sys.stderr)
    else:
        import jsonschema  # only needed when validating

        jsonschema.validate(ai, json.loads(schema.read_text()))
        print(f"autoinstall config valid against {schema.name}")

    header = "# GENERATED by scripts/build-installer-iso.py - do not edit, do not commit.\n"
    return header + yaml.safe_dump(data, sort_keys=False, default_flow_style=False, width=1000)


def write_private(path: Path, text: str) -> None:
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(text)
    os.chmod(path, 0o600)


def build_iso(src: Path, config: Path, out: Path, extra: list[tuple[Path, str]]) -> None:
    write_private(out, "")  # the image holds the Wi-Fi key as well
    cmd = ["xorriso", "-indev", str(src), "-outdev", str(out), "-map", str(config), "/autoinstall.yaml"]
    for local, iso_path in extra:
        cmd += ["-map", str(local), iso_path]
    cmd += ["-boot_image", "any", "replay"]
    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    # Read every embedded file back out of the new image and compare byte for byte.
    for local, iso_path in [(config, "/autoinstall.yaml")] + extra:
        check = out.with_suffix(".check")
        subprocess.run(
            ["xorriso", "-osirrox", "on", "-indev", str(out), "-extract", iso_path, str(check)],
            check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        same = check.read_bytes() == local.read_bytes()
        check.unlink()
        if not same:
            die(f"{iso_path} inside the built ISO differs from {local}")
    print(f"embedded and verified: {', '.join(p for _, p in [(config, '/autoinstall.yaml')] + extra)}")

    def boot_report(iso: Path) -> list[str]:
        r = subprocess.run(["xorriso", "-indev", str(iso), "-report_el_torito", "plain"],
                           check=True, capture_output=True, text=True)
        return [ln for ln in r.stdout.splitlines() if ln.startswith("El Torito boot img")]

    if len(boot_report(out)) != len(boot_report(src)) or not boot_report(out):
        die("boot records of the built ISO do not match the source ISO")
    print(f"boot records replayed: {len(boot_report(out))} El Torito image(s), same as source")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--source-iso", type=Path, required=True)
    ap.add_argument("--sha256sums", type=Path, help="gpg-verified SHA256SUMS listing the source ISO")
    ap.add_argument("--schema", type=Path, help="autoinstall-schema.json of the same subiquity release")
    ap.add_argument("--name", required=True, help="node name, used only for output file names")
    guard = ap.add_mutually_exclusive_group(required=True)
    guard.add_argument("--disk-serial", help="serial (ID_SERIAL_SHORT) of the ONLY disk allowed")
    guard.add_argument("--only-on", metavar="MODEL", help="install only on this model (exact SMBIOS product name), "
                                                          "on its only internal disk")
    ap.add_argument("--ssh-key", type=Path, action="append", required=True, help="public key file (repeatable)")
    ap.add_argument("--wifi-ssid", help="WPA2-PSK network to join")
    ap.add_argument("--wifi-psk-hex-file", type=Path, help="file holding the 64-hex PSK for --wifi-ssid")
    ap.add_argument("--wifi-iface", default="wlp5s0", help="Wi-Fi interface name (networkd cannot match Wi-Fi by "
                                                           "glob), or auto: the card found during the install")
    ap.add_argument("--wifi-country", default="BG", help="regulatory domain")
    ap.add_argument("--wifi-address", help="static IPv4 address/prefix for the Wi-Fi instead of DHCP")
    ap.add_argument("--wifi-gateway", help="default gateway for --wifi-address")
    ap.add_argument("--wifi-dns", help="comma-separated DNS servers for --wifi-address")
    ap.add_argument("--recovery-bundle", type=Path, help="ENCRYPTED controller bundle (.tar.gpg) to embed")
    ap.add_argument("--bundle-on-stick-only", action="store_true",
                    help="keep the bundle on the stick; do not copy it to the installed machine")
    ap.add_argument("--ssh-port", type=int, default=22, help="sshd port on the installed system (default 22)")
    args = ap.parse_args()

    if not NAME_RE.match(args.name):
        die("--name must be lowercase letters, digits and dashes")
    if not 1 <= args.ssh_port <= 65535:
        die("--ssh-port must be 1-65535")
    if args.disk_serial is not None and not SERIAL_RE.match(args.disk_serial):
        die("--disk-serial has unexpected characters")
    if args.only_on is not None and not MODEL_RE.match(args.only_on):
        die("--only-on has unexpected characters")
    if args.bundle_on_stick_only and not args.recovery_bundle:
        die("--bundle-on-stick-only needs --recovery-bundle")
    src = args.source_iso.expanduser().resolve()
    if not src.is_file():
        die(f"{src} not found")

    wifi = None
    if args.wifi_ssid or args.wifi_psk_hex_file:
        if not (args.wifi_ssid and args.wifi_psk_hex_file):
            die("--wifi-ssid and --wifi-psk-hex-file go together")
        psk = args.wifi_psk_hex_file.expanduser().read_text().strip()
        if not HEXPSK_RE.match(psk):
            die("--wifi-psk-hex-file must hold exactly 64 lowercase hex characters (a derived PSK, not a passphrase)")
        if not IFACE_RE.match(args.wifi_iface):
            die("--wifi-iface looks wrong")
        wifi = {"ssid": args.wifi_ssid, "psk": psk, "iface": args.wifi_iface, "country": args.wifi_country}

    static = (args.wifi_address, args.wifi_gateway, args.wifi_dns)
    if any(static):
        if wifi is None or not all(static):
            die("--wifi-address, --wifi-gateway and --wifi-dns go together, with --wifi-ssid")
        try:
            addr = ipaddress.IPv4Interface(args.wifi_address)
            gw = ipaddress.IPv4Address(args.wifi_gateway)
            dns = [str(ipaddress.IPv4Address(d.strip())) for d in args.wifi_dns.split(",") if d.strip()]
        except ValueError as e:
            die(f"static Wi-Fi settings: {e}")
        net = addr.network
        if "/" not in args.wifi_address or net.prefixlen > 30 or addr.ip in (net.network_address, net.broadcast_address):
            die("--wifi-address must be a host address with its prefix, e.g. 192.168.0.35/24")
        if gw not in net or gw == addr.ip:
            die("--wifi-gateway must be another address inside the --wifi-address subnet")
        if not dns:
            die("--wifi-dns needs at least one address")
        wifi.update(address=str(addr), gateway=str(gw), dns=dns)

    extra: list[tuple[Path, str]] = []
    if args.only_on:
        extra.append((PICK_DISK, "/homelab/pick-disk"))
    if args.recovery_bundle:
        bundle = args.recovery_bundle.expanduser().resolve()
        with bundle.open("rb") as f:
            head = f.read(512)
        # A tar carries "ustar" at offset 257; an OpenPGP message starts with a packet
        # tag byte that has the high bit set. Refuse anything that is not encrypted.
        if head[257:262] == b"ustar" or not head or not head[0] & 0x80:
            die("--recovery-bundle is not an OpenPGP (gpg) message - it must be the encrypted .tar.gpg")
        extra += [
            (bundle, "/homelab/recovery.tar.gpg"),
            (RESTORE_TOOL, "/homelab/homelab-restore"),
            (RESTORE_HINT, "/homelab/homelab-restore-hint.sh"),
        ]

    verify_source(src, args.sha256sums.expanduser() if args.sha256sums else None)
    keys = [read_pubkey(p.expanduser()) for p in args.ssh_key]

    BUILD_DIR.mkdir(parents=True, exist_ok=True)
    config = BUILD_DIR / f"{args.name}.autoinstall.yaml"
    write_private(config, render(args.disk_serial, args.only_on, keys,
                                 args.schema.expanduser() if args.schema else None, wifi,
                                 bool(args.recovery_bundle) and not args.bundle_on_stick_only, args.ssh_port))
    if wifi:
        wifi_file = BUILD_DIR / f"{args.name}.wifi.yaml"
        write_private(wifi_file, wifi_netplan(wifi))
        extra.append((wifi_file, WIFI_ON_ISO))
    out = BUILD_DIR / f"{src.stem}-{args.name}.iso"
    print(f"building {out.name} ...")
    build_iso(src, config, out, extra)
    print(f"config : {config}")
    print(f"image  : {out}")
    print(f"sha256 : {sha256(out)}")


if __name__ == "__main__":
    main()
