#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# Set up EL2 (KVM) boot for the Samsung Galaxy Book4 Edge 16" on one boot drive.
# See el2/README.md. Run as root.
#
# Boot flow it creates (no second USB stick needed):
#   GRUB "EL2 / KVM: load qebspil + slbounce"
#     -> \EFI\el2\Shell.efi runs \EFI\el2\startup.nsh
#     -> load qebspilaa64.efi (starts ADSP/CDSP), load slbounce.efi (EL2 via tcblaunch.exe)
#     -> \EFI\fedora\grubaa64.efi again -> pick "Fedora EL2 (KVM)"
#
# It only ADDS files (and refuses to overwrite files it did not write):
#   $ESP/EFI/el2/{Shell.efi,slbounce.efi,qebspilaa64.efi,startup.nsh,el2-target.txt}
#   $ESP/tcblaunch.exe, $ESP/firmware/... (qebspil looks there)
#   $BOOT/$DTB                     the EL2 device tree
#   <grub config dir>/custom.cfg   the two menu entries (grub.cfg sources it; grub.cfg
#                                  itself is not regenerated). The GRUB menu is shown for
#                                  5 s so the entries can be picked.
#
# Inputs (environment variables):
#   SRC      directory with Shell.efi slbounce.efi qebspilaa64.efi tcblaunch.exe and
#            optionally firmware/qcom/x1e80100/SAMSUNG/galaxy-book4-edge/*   (default: ./files)
#   EL2_DTB  the built EL2 device tree, e.g. arch/arm64/boot/dts/qcom/
#            x1e80100-samsung-galaxy-book4-edge-16-el2.dtb                    (required)
#   ESP      mounted EFI partition                                            (default: /boot/efi)
#   BOOT     mounted /boot partition (must be a separate partition)          (default: /boot)
#   KVER     kernel version with /vmlinuz-$KVER and /initramfs-$KVER.img in BOOT (default: uname -r)
#   CMDLINE  kernel options                     (default: the running kernel's, without BOOT_IMAGE)
#   DTB      file name for the EL2 dtb in BOOT                     (default: book4edge16-el2.dtb)
#
#   sudo EL2_DTB=... bash install-el2.sh            install
#   sudo bash install-el2.sh remove                 remove everything it added
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
SRC=${SRC:-$HERE/files}
ESP=${ESP:-/boot/efi}
BOOT=${BOOT:-/boot}
KVER=${KVER:-$(uname -r)}
DTB=${DTB:-book4edge16-el2.dtb}
CMDLINE=${CMDLINE:-$(sed 's/^BOOT_IMAGE=[^ ]* //' /proc/cmdline)}
TAG="# book4e-el2"

[ "$(id -u)" = 0 ] || { echo "run as root"; exit 1; }
mountpoint -q "$ESP" || { echo "STOP: ESP=$ESP is not a mount point"; exit 1; }
mountpoint -q "$BOOT" || { echo "STOP: BOOT=$BOOT is not a separate mounted partition"; exit 1; }
ESP_UUID=$(findmnt -no UUID "$ESP")
BOOT_UUID=$(findmnt -no UUID "$BOOT")

# GRUB reads custom.cfg from the directory of the grub.cfg it loads. On some installs
# that is the full grub.cfg on the ESP (EFI/fedora, EFI/BOOT), on others /boot/grub2.
# Write custom.cfg next to every full grub.cfg (an extra copy is harmless).
CFGDIRS=""
for d in "$ESP/EFI/fedora" "$ESP/EFI/BOOT" "$BOOT/grub2"; do
	if [ -f "$d/grub.cfg" ] && grep -q 'BEGIN /etc/grub.d/00_header' "$d/grub.cfg"; then CFGDIRS="$CFGDIRS $d"; fi
done
[ -n "$CFGDIRS" ] || { echo "STOP: no grub.cfg made by grub2-mkconfig found"; exit 1; }

ours() { [ ! -e "$1" ] || grep -q -e "$TAG" -e "book4e-patches/el2" "$1"; }

if [ "${1:-}" = remove ]; then
	for d in $CFGDIRS; do ours "$d/custom.cfg" && rm -fv "$d/custom.cfg"; done
	rm -fv "$ESP"/EFI/el2/{Shell.efi,slbounce.efi,qebspilaa64.efi,startup.nsh,el2-target.txt}
	rmdir -v "$ESP/EFI/el2" 2>/dev/null || true
	rm -fv "$ESP/tcblaunch.exe" "$BOOT/$DTB"
	rm -rfv "$ESP/firmware/qcom/x1e80100/SAMSUNG/galaxy-book4-edge"
	sync; echo "== removed"; exit 0
fi

echo "== checks"
: "${EL2_DTB:?set EL2_DTB to the built x1e80100-samsung-galaxy-book4-edge-16-el2.dtb}"
[ -f "$EL2_DTB" ] || { echo "STOP: $EL2_DTB missing"; exit 1; }
for f in Shell.efi slbounce.efi tcblaunch.exe; do [ -f "$SRC/$f" ] || { echo "STOP: $SRC/$f missing"; exit 1; }; done
strings -e l "$SRC/tcblaunch.exe" | grep -qx tcblaunch.exe || { echo "STOP: $SRC/tcblaunch.exe is not Microsoft's tcblaunch.exe"; exit 1; }
[ -f "$ESP/EFI/fedora/grubaa64.efi" ] || { echo "STOP: $ESP/EFI/fedora/grubaa64.efi missing (startup.nsh starts it)"; exit 1; }
for f in "$BOOT/vmlinuz-$KVER" "$BOOT/initramfs-$KVER.img"; do [ -f "$f" ] || { echo "STOP: $f missing"; exit 1; }; done
for d in $CFGDIRS; do
	grep -q 'custom.cfg' "$d/grub.cfg" || { echo "STOP: $d/grub.cfg does not source custom.cfg"; exit 1; }
	ours "$d/custom.cfg" || { echo "STOP: $d/custom.cfg exists and was not written by this script"; exit 1; }
done
[ ! -e "$ESP/EFI/el2/el2-target.txt" ] || grep -q book4e "$ESP/EFI/el2/el2-target.txt" || { echo "STOP: foreign $ESP/EFI/el2"; exit 1; }
case "$CMDLINE" in *root=*) ;; *) echo "STOP: CMDLINE has no root="; exit 1 ;; esac
CMDLINE="$(echo "$CMDLINE" | sed 's/ *id_aa64mmfr0.ecv=1//') id_aa64mmfr0.ecv=1"
echo "   ESP=$ESP ($ESP_UUID)  BOOT=$BOOT ($BOOT_UUID)  KVER=$KVER"
echo "   GRUB config dir(s):$CFGDIRS"
echo "   options: $CMDLINE"

echo "== copying"
mkdir -p "$ESP/EFI/el2"
cp "$SRC/Shell.efi" "$SRC/slbounce.efi" "$ESP/EFI/el2/"
[ -f "$SRC/qebspilaa64.efi" ] && cp "$SRC/qebspilaa64.efi" "$ESP/EFI/el2/"
cp "$HERE/startup.nsh" "$ESP/EFI/el2/startup.nsh"
printf 'book4e-el2 target: EL2 loader files for this boot drive\r\n' > "$ESP/EFI/el2/el2-target.txt"
cp "$SRC/tcblaunch.exe" "$ESP/tcblaunch.exe"
if [ -d "$SRC/firmware" ]; then mkdir -p "$ESP/firmware"; cp -r "$SRC/firmware/." "$ESP/firmware/"; fi
cp "$EL2_DTB" "$BOOT/$DTB"; chmod 0644 "$BOOT/$DTB"

CFG=$(mktemp)
cat > "$CFG" <<EOF
$TAG: EL2/KVM entries for the Galaxy Book4 Edge 16 (el2/README.md). Delete this file to remove them.
# Show the menu so the EL2 entries can be picked (the default entry is not changed).
set timeout_style=menu
if [ "\${timeout}" = 0 -o "\${timeout}" = 1 ]; then set timeout=5; fi
menuentry 'EL2 / KVM: load qebspil + slbounce (then pick Fedora EL2)' {
	insmod part_gpt
	insmod fat
	insmod chain
	search --no-floppy --fs-uuid --set=root $ESP_UUID
	chainloader /EFI/el2/Shell.efi
}
menuentry 'Fedora EL2 (KVM) $KVER (only after the entry above)' {
	load_video
	set gfxpayload=keep
	insmod gzio
	insmod part_gpt
	insmod ext2
	search --no-floppy --fs-uuid --set=root $BOOT_UUID
	linux /vmlinuz-$KVER $CMDLINE
	initrd /initramfs-$KVER.img
	devicetree /$DTB
}
EOF
for d in $CFGDIRS; do cp "$CFG" "$d/custom.cfg"; chmod 0644 "$d/custom.cfg" 2>/dev/null || true; done
rm -f "$CFG"
sync
echo "== installed:"
find "$ESP/EFI/el2" "$ESP/tcblaunch.exe" "$BOOT/$DTB" -maxdepth 1 -type f -printf '   %p\n'
[ -d "$ESP/firmware" ] && find "$ESP/firmware" -type f -printf '   %p\n'
for d in $CFGDIRS; do echo "   $d/custom.cfg:"; grep menuentry "$d/custom.cfg" | sed 's/^/      /'; done
echo "== done. Reboot, pick 'EL2 / KVM: load qebspil + slbounce', then 'Fedora EL2 (KVM)'."
