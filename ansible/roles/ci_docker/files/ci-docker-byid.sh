#!/bin/bash
# Print the stable /dev/disk/by-id name of a whole disk (role ci_docker, read-only), or nothing.
# usage: ci-docker-byid.sh /dev/sdX [by-id directory]
# Kernel names (sda, sdb) follow the enumeration order, so a USB backup stick plugged in at boot
# can take the HDD's name; a by-id name follows the device. Whole-disk links only (no -part), in a
# fixed preference order so that two runs choose the same name: ata-, scsi-, nvme-, wwn-, other.
set -Eeuo pipefail
case "${1:-}" in -h|--help|"") echo "usage: $0 /dev/DISK [by-id-dir]"; [ -n "${1:-}" ] && exit 0; exit 2 ;; esac
dev=$(readlink -f -- "$1")
dir=${2:-/dev/disk/by-id}
[ -d "$dir" ] || exit 0
best=""; best_rank=99
for link in "$dir"/*; do
  [ -L "$link" ] || continue
  name=${link##*/}
  case "$name" in *-part[0-9]*) continue ;; esac
  [ "$(readlink -f -- "$link")" = "$dev" ] || continue
  case "$name" in ata-*) rank=1 ;; scsi-*) rank=2 ;; nvme-*) rank=3 ;; wwn-*) rank=4 ;; usb-*) rank=5 ;; *) rank=6 ;; esac
  if [ "$rank" -lt "$best_rank" ] || { [ "$rank" -eq "$best_rank" ] && [[ "$link" < "$best" ]]; }; then best=$link; best_rank=$rank; fi
done
[ -z "$best" ] || printf '%s\n' "$best"
