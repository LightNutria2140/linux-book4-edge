#!/bin/bash
# Install the files prepared by wsl-prepare.sh on Linux on the Galaxy Book4 Edge 16".
# Works on Ubuntu (update-initramfs) and Fedora (dracut).
#
#   sudo ./install-on-laptop.sh             # firmware + kernel + modules + dtb
#   sudo ./install-on-laptop.sh --firmware  # firmware only
#
# It copies files into /boot, /usr/lib/modules and /usr/lib/firmware, builds an
# initramfs for the new kernel and sets the camera module option. It does NOT
# change the bootloader: it prints a GRUB entry for you to add (see INSTALL.md).
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
FW_ONLY=0
for a in "$@"; do
	case "$a" in
	--firmware) FW_ONLY=1 ;;
	-h|--help) sed -n '2,11p' "$0"; exit 0 ;;
	*) echo "unknown option: $a"; exit 1 ;;
	esac
done

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || die "run with sudo"
[ "$(uname -m)" = aarch64 ] || die "this is not an ARM64 system"
model=$(tr -d '\0' < /sys/firmware/devicetree/base/model 2>/dev/null || true)
case "$model" in
*"Galaxy Book4 Edge"*) ;;
*) echo "warning: device tree model is '${model:-none}', expected Samsung Galaxy Book4 Edge"
   read -r -p "continue anyway? [y/N] " ans; [ "$ans" = y ] || exit 1 ;;
esac

(cd "$HERE" && sha256sum --quiet -c SHA256SUMS) || die "checksum mismatch: copy the folder again"

FW_ROOT=/usr/lib/firmware; [ -d "$FW_ROOT" ] || FW_ROOT=/lib/firmware
MOD_ROOT=/usr/lib/modules; [ -d "$MOD_ROOT" ] || MOD_ROOT=/lib/modules

# ---------------------------------------------------------------- firmware
if [ -f "$HERE/firmware-book4e16.tar.gz" ]; then
	echo "==> Firmware -> $FW_ROOT/qcom/x1e80100/SAMSUNG/galaxy-book4-edge"
	tar -C "$FW_ROOT" --no-same-owner -xzf "$HERE/firmware-book4e16.tar.gz"
else
	echo "note: no firmware-book4e16.tar.gz in this folder, skipping firmware"
fi
[ "$FW_ONLY" = 1 ] && { echo "Done (firmware only). Rebuild your initramfs if your kernel loads the DSPs early."; exit 0; }

# ---------------------------------------------------------------- kernel
kimg=$(ls "$HERE"/boot/vmlinuz-* 2>/dev/null | head -1)
[ -n "$kimg" ] || die "no kernel in $HERE/boot"
KVER=${kimg##*/vmlinuz-}
[ -f "$HERE/modules-$KVER.tar.gz" ] || die "modules-$KVER.tar.gz missing"

echo "==> Kernel $KVER -> /boot"
install -m 0644 "$kimg" "/boot/vmlinuz-$KVER"
install -m 0644 "$HERE/boot/System.map-$KVER" "/boot/System.map-$KVER"
install -m 0644 "$HERE/boot/config-$KVER" "/boot/config-$KVER"
mkdir -p "/boot/dtb-$KVER"
install -m 0644 "$HERE"/boot/*.dtb "/boot/dtb-$KVER/"

echo "==> Modules -> $MOD_ROOT/$KVER"
rm -rf "${MOD_ROOT:?}/$KVER"
tar -C "$MOD_ROOT" --no-same-owner -xzf "$HERE/modules-$KVER.tar.gz"
depmod -a "$KVER"

echo "==> Camera sensor option (ov02c10 alt_pll=1)"
echo "options ov02c10 alt_pll=1" > /etc/modprobe.d/ov02c10-book4e16.conf

echo "==> initramfs"
if command -v dracut >/dev/null; then
	dracut -f "/boot/initramfs-$KVER.img" "$KVER"
	INITRD=initramfs-$KVER.img
elif command -v update-initramfs >/dev/null; then
	update-initramfs -c -k "$KVER"
	INITRD=initrd.img-$KVER
else
	die "neither dracut nor update-initramfs found: build an initramfs for $KVER yourself"
fi

# ---------------------------------------------------------------- GRUB entry
dtb=x1e80100-samsung-galaxy-book4-edge-16.dtb
# Keep the root= and other arguments this system was booted with.
args=$(sed -e 's/BOOT_IMAGE=[^ ]* *//' /proc/cmdline)
for need in clk_ignore_unused pd_ignore_unused arm64.nopauth efi=noruntime; do
	case " $args " in *" $need "*) ;; *) args="$args $need" ;; esac
done
# Path of /boot as GRUB sees it: "" if /boot is its own partition.
if [ "$(findmnt -no TARGET --target /boot)" = /boot ]; then gb=""; else gb=/boot; fi
case "$(findmnt -no FSROOT --target /boot)" in /|"") ;; *) gb="$(findmnt -no FSROOT --target /boot)$gb" ;; esac
boot_uuid=$(findmnt -no UUID --target /boot)

entry=/root/book4e16-grub-entry.cfg
cat > "$entry" <<EOF
menuentry 'Linux $KVER (Galaxy Book4 Edge 16")' {
	insmod part_gpt
	insmod fat
	insmod ext2
	insmod btrfs
	search --no-floppy --fs-uuid --set=root $boot_uuid
	linux $gb/vmlinuz-$KVER $args
	initrd $gb/$INITRD
	devicetree $gb/dtb-$KVER/$dtb
}
EOF

cat <<EOF

Done. Kernel $KVER, firmware and modules are installed.

The bootloader was NOT changed. A GRUB entry for this kernel was written to
$entry:

$(cat "$entry")

To add it (see INSTALL.md, step 6):
  sudo sh -c "cat $entry >> /etc/grub.d/40_custom"
  Ubuntu: sudo update-grub
  Fedora: sudo grub2-mkconfig -o /boot/grub2/grub.cfg
EOF
