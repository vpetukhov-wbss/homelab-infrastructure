#!/bin/bash
# homelab-pick-disk - decide which disk this stick may install on, or refuse.
#
# An early-command of a stick built with `build-installer-iso.py --only-on MODEL`, for a
# machine whose disk serial is not known when the stick is built. In this order:
#   1. the machine must call itself MODEL (SMBIOS product name);
#   2. it must have exactly one internal disk. USB, removable, memory-card and virtual
#      devices do not count, so neither does the stick itself;
#   3. the serial of that disk replaces @DISK_SERIAL@ in the autoinstall file, which the
#      installer reads again after the early-commands. From there on the stick behaves like
#      one built with --disk-serial.
# Anything unexpected is an error here, before the installer has looked at the disks:
# nothing is written. Writes only the autoinstall file, which lives in the live session's RAM.
set -Eeuo pipefail

usage() {
  cat <<'EOF'
Usage: homelab-pick-disk MODEL [AUTOINSTALL_FILE]

  MODEL             the exact SMBIOS product name, e.g. "Latitude E6410"
                    (on the machine: cat /sys/class/dmi/id/product_name)
  AUTOINSTALL_FILE  default /autoinstall.yaml
EOF
}

refuse() { echo "HomeLab: REFUSING TO INSTALL, nothing was written: $*" >&2; exit 1; }

case "${1:-}" in -h|--help) usage; exit 0 ;; esac
[[ $# -ge 1 && $# -le 2 && -n "$1" ]] || { usage >&2; exit 2; }
want="$1"
config="${2:-/autoinstall.yaml}"
dmi="${HOMELAB_DMI_PRODUCT:-/sys/class/dmi/id/product_name}"   # another file only in the tests

# 1. The right machine. Some firmware pads the name with spaces.
product="$(sed 's/^[[:space:]]*//; s/[[:space:]]*$//' "$dmi" 2>/dev/null)" || refuse "cannot read the machine's model"
[[ "$product" == "$want" ]] || refuse "this stick is for a \"$want\", and this machine is a \"$product\""

# 2. Exactly one internal disk.
udevadm settle --timeout=30 || true
field() { lsblk -dno "$1" "$2" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'; }
disks=()
while IFS= read -r dev; do
  case "$dev" in /dev/loop*|/dev/ram*|/dev/zram*|/dev/mmcblk*|/dev/sr*|/dev/fd*|/dev/dm-*|/dev/md*) continue ;; esac
  [[ "$(field TYPE "$dev")" == disk ]] || continue
  [[ "$(field TRAN "$dev")" != usb && "$(field RM "$dev")" == 0 ]] || continue
  [[ "$(lsblk -bdno SIZE "$dev" | tr -d ' ')" != 0 ]] || continue
  disks+=("$dev")
done < <(lsblk -dnpo NAME)

describe() { echo "$1 ($(field SIZE "$1"), $(field MODEL "$1"))"; }
if [[ ${#disks[@]} -eq 0 ]]; then
  refuse "no internal disk found (is SATA switched off in the BIOS, or the disk missing?)"
elif [[ ${#disks[@]} -gt 1 ]]; then
  list=""
  for d in "${disks[@]}"; do list+="${list:+, }$(describe "$d")"; done
  refuse "${#disks[@]} internal disks found, and this stick does not guess: $list"
fi
disk="${disks[0]}"

# 3. Pin that disk by serial, exactly as a stick built with --disk-serial does.
serial="$(udevadm info -q property -n "$disk" | sed -n 's/^ID_SERIAL_SHORT=//p')"
[[ "$serial" =~ ^[A-Za-z0-9._-]{4,64}$ ]] || refuse "$(describe "$disk") reports no usable serial number"
grep -q '@DISK_SERIAL@' "$config" || refuse "$config has no place for the disk serial"
sed -i "s/@DISK_SERIAL@/$serial/g" "$config"
if grep -q '@DISK_SERIAL@' "$config" || ! grep -qF "serial: '*$serial*'" "$config"; then
  refuse "could not write the disk serial into $config"
fi

echo "HomeLab: $product, target disk $(describe "$disk"), serial $serial."
echo "HomeLab: nothing is written before you choose Continue at \"Confirm destructive action\"."
