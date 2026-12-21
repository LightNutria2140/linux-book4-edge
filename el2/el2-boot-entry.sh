#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# Optional, after install-el2.sh with AUTOBOOT=1: a firmware boot entry that starts the EL2
# loader directly (\EFI\el2\Shell.efi running \el2boot.nsh), skipping the first GRUB menu.
# After slbounce the loader's own GRUB (\EFI\el2\grub.cfg) boots the EL2 kernel by itself.
# It goes first in the boot order; the distribution's own entry stays next, and in the
# firmware's boot menu (F10 on the Galaxy Book4 Edge).
#
#   sudo bash el2-boot-entry.sh add       add the entry (first in the boot order)
#   sudo bash el2-boot-entry.sh remove    delete it; the boot order is as before
#   sudo bash el2-boot-entry.sh show      list the firmware's boot entries
#   ESP=/boot/efi  or  ESP_DEV=/dev/sdX1  the EFI partition with \EFI\el2 (default: found
#                  among mounted ones; ESP_DEV is mounted read-only just for the check)
#   LABEL=...      entry name (default: "<NAME from os-release> EL2 (KVM)")
#   DRY=1          only print the efibootmgr command
# Only the firmware's boot list changes (needs efibootmgr; works with efi=noruntime on the
# Snapdragon X, where the variables go through the TrustZone app).
set -euo pipefail
. /etc/os-release 2>/dev/null || true
LABEL=${LABEL:-${NAME:-Linux} EL2 (KVM)}
LOADER='\EFI\el2\Shell.efi'
ARGS='Shell.efi el2boot.nsh'	# the shell's own name first, as when GRUB starts it
stop() { echo "STOP: $*"; exit 1; }
ours() { efibootmgr | awk -v l="$LABEL" -F'\t' '{ n=$1; sub(/^Boot/,"",n); sub(/\*? .*/,"",n); t=$1; sub(/^Boot[0-9A-F]{4}\*? /,"",t) } $1 ~ /^Boot[0-9A-F]{4}/ && t==l {print n}'; }
case "${1:-}" in add|remove|show) ;; *) sed -n 3,17p "$0"; exit 1 ;; esac
[ "${DRY:-0}" = 1 ] || [ "$(id -u)" = 0 ] || stop "run with sudo"
command -v efibootmgr >/dev/null || stop "efibootmgr is not installed"
[ -d /sys/firmware/efi/efivars ] || stop "firmware settings not available"
echo "== boot list:"; efibootmgr | sed 's/^/   /'
case $1 in
show) exit 0 ;;
remove)
	N=$(ours); [ -n "$N" ] || { echo "== no '$LABEL' entry"; exit 0; }
	for n in $N; do efibootmgr -q -b $n -B; echo "   removed Boot$n"; done
	;;
add)
	[ -z "$(ours)" ] || stop "'$LABEL' already exists"
	M=""; PART=""
	trap '[ -z "$M" ] || { ! mountpoint -q "$M" || umount "$M"; rmdir "$M"; }' EXIT
	if [ -n "${ESP_DEV:-}" ]; then
		PART=$(readlink -f "$ESP_DEV"); [ -b "$PART" ] || stop "$ESP_DEV is not a partition"
		ROOT=$(findmnt -rno TARGET -S "$PART" | head -1)
		[ -n "$ROOT" ] || { M=$(mktemp -d); mount -o ro,nosuid,nodev,noexec "$PART" "$M"; ROOT=$M; }
	else
		for d in ${ESP:-/boot/efi /efi /boot}; do
			[ -f "$d/EFI/el2/el2-target.txt" ] || continue
			ROOT=$d; PART=$(findmnt -no SOURCE --target "$d"); break
		done
		[ -n "$PART" ] || stop "no mounted EFI partition with \\EFI\\el2 (run install-el2.sh first, or give ESP_DEV=)"
	fi
	for f in EFI/el2/Shell.efi EFI/el2/slbounce.efi EFI/el2/el2-target.txt EFI/el2/grubaa64.efi EFI/el2/grub.cfg el2boot.nsh tcblaunch.exe; do
		[ -s "$ROOT/$f" ] || stop "missing $f on the EFI partition (run install-el2.sh first)"
	done
	DISK=/dev/$(lsblk -no PKNAME "$PART"); PN=$(lsblk -no PARTN "$PART")
	[ -b "$DISK" ] && [ -n "$PN" ] || stop "can't find the disk of $PART"
	if [ "${DRY:-0}" = 1 ]; then echo "would run: efibootmgr -c -d $DISK -p $PN -L '$LABEL' -l '$LOADER' -u '$ARGS'"; exit 0; fi
	efibootmgr -q -c -d "$DISK" -p "$PN" -L "$LABEL" -l "$LOADER" -u "$ARGS"
	N=$(ours); [ "$(wc -w <<< "$N")" = 1 ] || stop "entry not created as expected"
	efibootmgr | grep -q "^BootOrder: $N," || echo "note: Boot$N isn't first in the boot order"
	;;
esac
echo "== after:"; efibootmgr | sed 's/^/   /'
