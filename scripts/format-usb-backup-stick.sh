#!/usr/bin/env bash
# Format the one Kingston DataTraveler backup stick on THIS node: GPT, one ext4 partition
# labelled HLBACKUP. Destroys what is on the stick.
#
# Usage (from ansible/, on the controller, after the owner's exact go-ahead
# "форматирай флашките", see .claude/skills/usb-backup/SKILL.md):
#   ansible homelab -b -m script -a "../scripts/format-usb-backup-stick.sh"            # checks only
#   ansible homelab -b -m script -a "../scripts/format-usb-backup-stick.sh --format"   # formats
#
# Without --format it only runs the checks below and says what it would format.
#
# It refuses, and changes nothing, unless all of these hold:
#   - exactly one Kingston DataTraveler 3.0 stick is attached (a Windows installer or any
#     other stick is never touched);
#   - it is a USB disk of 25 to 70 GB (the sticks are 32 or 64 GB) with nothing mounted;
#   - no filesystem labelled HLBACKUP exists yet (a second run is a no-op error).
# Afterwards it checks that the label resolves to the new partition and to nothing else.
set -Eeuo pipefail
shopt -s nullglob

case "${1:-}" in
  -h | --help) sed -n '2,/^set -E/p' "$0" | sed -n 's/^# \{0,1\}//p'; exit 0 ;;
  --format) go=1 ;;
  "") go=0 ;;
  *) echo "usage: $0 [--format | --help]" >&2; exit 2 ;;
esac

ids=(/dev/disk/by-id/usb-Kingston_DataTraveler_3.0_*-0:0)
[ ${#ids[@]} -eq 1 ] || { echo "ERROR: expected exactly one Kingston stick, found ${#ids[@]}"; exit 1; }
id=${ids[0]}
dev=$(readlink -f "$id")

[ "$(lsblk -dno TRAN "$dev")" = usb ] || { echo "ERROR: $dev is not a USB disk"; exit 1; }
if lsblk -rno MOUNTPOINTS "$dev" | grep -q .; then
  echo "ERROR: $dev has a mounted filesystem"; exit 1
fi
if blkid -L HLBACKUP >/dev/null 2>&1; then
  echo "ERROR: a filesystem labelled HLBACKUP already exists"; exit 1
fi
size=$(lsblk -dbno SIZE "$dev")
if [ "$size" -le 25000000000 ] || [ "$size" -ge 70000000000 ]; then
  echo "ERROR: unexpected size $size bytes"; exit 1
fi

if [ "$go" -eq 0 ]; then
  echo "CHECKS PASSED: would format $id -> $dev ($size bytes); run with --format to do it"
  exit 0
fi
echo "formatting $id -> $dev ($size bytes)"
wipefs -a "$dev" >/dev/null
parted -s "$dev" mklabel gpt mkpart HLBACKUP ext4 1MiB 100%
partprobe "$dev"
udevadm settle

part="${id}-part1"
for _ in 1 2 3 4 5 6 7 8 9 10; do
  [ -e "$part" ] && break
  sleep 1
done
[ -e "$part" ] || { echo "ERROR: the partition did not appear"; exit 1; }

mkfs.ext4 -q -L HLBACKUP -m 0 "$part"
udevadm settle

found=$(blkid -L HLBACKUP)
[ "$(readlink -f "$found")" = "$(readlink -f "$part")" ] ||
  { echo "ERROR: the label resolves to $found, not to $part"; exit 1; }
echo "OK: HLBACKUP -> $found ($(lsblk -no SIZE,FSTYPE,LABEL "$found" | tr -s ' '))"
