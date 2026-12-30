#!/bin/bash
# Offline test of files/ci-docker-byid.sh against a fake /dev/disk/by-id tree: the stable name of
# the HDD is chosen whatever its kernel name is, partitions are never chosen, and a disk with no
# shellcheck disable=SC2016,SC2034  # the check bodies are single-quoted on purpose (eval'd)
# by-id name gives no answer (the role then warns loudly). Usage: tests/test-byid.sh
set -Eeuo pipefail
[ "${1:-}" != "--help" ] || { sed -n '2,4p' "$0"; exit 0; }
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/by-id" "$work/dev"
touch "$work/dev"/{sda,sdb,sda1}
fail=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
ln -s "$work/dev/sda" "$work/by-id/wwn-0x5000"
ln -s "$work/dev/sda" "$work/by-id/scsi-1ATA_X"
ln -s "$work/dev/sda" "$work/by-id/ata-X"
ln -s "$work/dev/sda1" "$work/by-id/ata-X-part1"
ln -s "$work/dev/sdb" "$work/by-id/usb-STICK-0:0"
check "ata- name preferred, never a partition" '[ "$(bash "$here/files/ci-docker-byid.sh" "$work/dev/sda" "$work/by-id")" = "$work/by-id/ata-X" ]'
check "the stick gets its own name, not the disk one" '[ "$(bash "$here/files/ci-docker-byid.sh" "$work/dev/sdb" "$work/by-id")" = "$work/by-id/usb-STICK-0:0" ]'
# the same HDD enumerated as sdb after a boot with a stick first: the by-id link follows the device
rm "$work/by-id/"*; ln -s "$work/dev/sdb" "$work/by-id/ata-X"
check "the name follows the device when the kernel name changes" '[ "$(bash "$here/files/ci-docker-byid.sh" "$work/dev/sdb" "$work/by-id")" = "$work/by-id/ata-X" ]'
check "no by-id name: empty answer" '[ -z "$(bash "$here/files/ci-docker-byid.sh" "$work/dev/sda" "$work/by-id")" ]'
check "missing directory: empty answer" '[ -z "$(bash "$here/files/ci-docker-byid.sh" "$work/dev/sda" "$work/none")" ]'
check "--help" 'bash "$here/files/ci-docker-byid.sh" --help | grep -q usage'
exit "$fail"
