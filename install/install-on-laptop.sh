#!/bin/bash
# Install the files prepared by wsl-prepare.sh on Linux on the Galaxy Book4 Edge 16".
# Works on Ubuntu/Debian (update-initramfs) and Fedora/Arch (dracut).
#
#   sudo ./install-on-laptop.sh             # firmware + kernel + modules + dtb
#   sudo ./install-on-laptop.sh --grub      # the same, and add the GRUB entries for you
#   sudo ./install-on-laptop.sh --update    # install a newer build over an older one
#   sudo ./install-on-laptop.sh --firmware  # firmware only
#
# It copies files into /boot, /usr/lib/modules and /usr/lib/firmware, builds an
# initramfs for the new kernel and sets the camera module option.
#
# Without --grub/--update it does NOT change the bootloader: it prints a GRUB entry
# for you to add (see INSTALL.md).
#
# --grub and --update keep two entries in /etc/grub.d/40_custom, between
# "### BEGIN book4e16" and "### END book4e16" (nothing else in the file is touched):
#   Linux (Galaxy Book4 Edge 16")                  the kernel just installed
#   Linux, previous kernel (Galaxy Book4 Edge 16")  the one before, as a fallback
# then regenerate grub.cfg. Each build has its own kernel version, so the running
# kernel is never overwritten. Kernels older than the previous one that this script
# installed are removed. If GRUB_DEFAULT in /etc/default/grub names an entry of this
# script (also the old "Linux <version> (Galaxy Book4 Edge 16")" ones), it is
# pointed at the new first entry (backup: /etc/default/grub.before-book4e16).
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
FW_ONLY=0 GRUB=0 UPDATE=0
for a in "$@"; do
	case "$a" in
	--firmware) FW_ONLY=1 ;;
	--grub) GRUB=1 ;;
	--update) UPDATE=1 GRUB=1 ;;
	-h|--help) sed -n '2,25p' "$0"; exit 0 ;;
	*) echo "unknown option: $a"; exit 1 ;;
	esac
done

# For tests only: R is a directory standing in for /.
R=${BOOK4E_TEST_ROOT:-}
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[ -n "$R" ] || [ "$(id -u)" = 0 ] || die "run with sudo"
if [ -z "$R" ]; then
	[ "$(uname -m)" = aarch64 ] || die "this is not an ARM64 system"
	model=$(tr -d '\0' < /sys/firmware/devicetree/base/model 2>/dev/null || true)
	case "$model" in
	*"Galaxy Book4 Edge"*) ;;
	*) echo "warning: device tree model is '${model:-none}', expected Samsung Galaxy Book4 Edge"
	   read -r -p "continue anyway? [y/N] " ans; [ "$ans" = y ] || exit 1 ;;
	esac
fi

(cd "$HERE" && sha256sum --quiet -c SHA256SUMS) || die "checksum mismatch: copy the folder again"

FW_ROOT=$R/usr/lib/firmware; [ -d "$FW_ROOT" ] || FW_ROOT=$R/lib/firmware
MOD_ROOT=$R/usr/lib/modules; [ -d "$MOD_ROOT" ] || MOD_ROOT=$R/lib/modules
STATE=$R/etc/book4e16/kernels		# "current <ver>" and "previous <ver>" lines
G40=$R/etc/grub.d/40_custom
DEFAULTS=$R/etc/default/grub
TITLE='Linux (Galaxy Book4 Edge 16")'
TITLE_PREV='Linux, previous kernel (Galaxy Book4 Edge 16")'
dtb=x1e80100-samsung-galaxy-book4-edge-16.dtb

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
RUNNING=$(uname -r)
[ -n "$R" ] && RUNNING=${BOOK4E_TEST_RUNNING:-none}

cur=""; prev=""
[ ! -f "$STATE" ] || { cur=$(awk '$1=="current"{print $2}' "$STATE"); prev=$(awk '$1=="previous"{print $2}' "$STATE"); }
if [ "$KVER" = "$RUNNING" ]; then
	echo "note: $KVER is the running kernel; it is replaced in place (no fallback entry for it)"
fi
if [ "$UPDATE" = 1 ] && [ -z "$cur" ]; then
	# first update with this script: the kernel running now becomes the fallback
	case "$RUNNING" in *book4e16*)
		[ -f "$R/boot/vmlinuz-$RUNNING" ] && [ -d "$MOD_ROOT/$RUNNING" ] && cur=$RUNNING ;;
	esac
fi

echo "==> Kernel $KVER -> /boot"
install -m 0644 "$kimg" "$R/boot/vmlinuz-$KVER"
install -m 0644 "$HERE/boot/System.map-$KVER" "$R/boot/System.map-$KVER"
install -m 0644 "$HERE/boot/config-$KVER" "$R/boot/config-$KVER"
mkdir -p "$R/boot/dtb-$KVER"
install -m 0644 "$HERE"/boot/*.dtb "$R/boot/dtb-$KVER/"

echo "==> Modules -> $MOD_ROOT/$KVER"
[ "$KVER" = "$RUNNING" ] || rm -rf "${MOD_ROOT:?}/$KVER"
tar -C "$MOD_ROOT" --no-same-owner -xzf "$HERE/modules-$KVER.tar.gz"
depmod ${R:+-b "$R"} -a "$KVER"

echo "==> Camera sensor option (ov02c10 alt_pll=1)"
mkdir -p "$R/etc/modprobe.d"
echo "options ov02c10 alt_pll=1" > "$R/etc/modprobe.d/ov02c10-book4e16.conf"

echo "==> initramfs"
if command -v dracut >/dev/null; then
	dracut -f "$R/boot/initramfs-$KVER.img" "$KVER"
elif command -v update-initramfs >/dev/null; then
	if [ -f "$R/boot/initrd.img-$KVER" ]; then update-initramfs -u -k "$KVER"; else update-initramfs -c -k "$KVER"; fi
else
	die "neither dracut nor update-initramfs found: build an initramfs for $KVER yourself"
fi
initrd_of() { [ -f "$R/boot/initrd.img-$1" ] && echo "initrd.img-$1" || echo "initramfs-$1.img"; }

# ---------------------------------------------------------------- GRUB entries
# Keep the root= and other arguments this system was booted with.
args=$(sed -e 's/BOOT_IMAGE=[^ ]* *//' "${BOOK4E_TEST_CMDLINE:-/proc/cmdline}")
for need in clk_ignore_unused pd_ignore_unused arm64.nopauth efi=noruntime; do
	case " $args " in *" $need "*) ;; *) args="$args $need" ;; esac
done
# Path of /boot as GRUB sees it: "" if /boot is its own partition.
if [ -n "$R" ]; then gb=""; boot_uuid=TEST-UUID
else
	if [ "$(findmnt -no TARGET --target /boot)" = /boot ]; then gb=""; else gb=/boot; fi
	case "$(findmnt -no FSROOT --target /boot)" in /|"") ;; *) gb="$(findmnt -no FSROOT --target /boot)$gb" ;; esac
	boot_uuid=$(findmnt -no UUID --target /boot)
fi

entry() {	# title, kernel version
	cat <<EOF
menuentry '$1' {
	insmod part_gpt
	insmod fat
	insmod ext2
	insmod btrfs
	search --no-floppy --fs-uuid --set=root $boot_uuid
	linux $gb/vmlinuz-$2 $args
	initrd $gb/$(initrd_of "$2")
	devicetree $gb/dtb-$2/$dtb
}
EOF
}

if [ "$GRUB" = 0 ]; then
	out=$R/root/book4e16-grub-entry.cfg
	mkdir -p "$(dirname "$out")"
	entry "Linux $KVER (Galaxy Book4 Edge 16\")" "$KVER" > "$out"
	cat <<EOF

Done. Kernel $KVER, firmware and modules are installed.

The bootloader was NOT changed. A GRUB entry for this kernel was written to
$out:

$(cat "$out")

To add it (see INSTALL.md, step 6), either run this script again with --grub, or:
  sudo sh -c "cat $out >> /etc/grub.d/40_custom"
  Ubuntu: sudo update-grub
  Fedora: sudo grub2-mkconfig -o /boot/grub2/grub.cfg
EOF
	exit 0
fi

# the new kernel becomes current; the old current one the fallback
[ "$cur" = "$KVER" ] || { [ -z "$cur" ] || prev=$cur; cur=$KVER; }
[ "$prev" != "$cur" ] || prev=""
[ -z "$prev" ] || [ -f "$R/boot/vmlinuz-$prev" ] || prev=""

echo "==> GRUB entries in /etc/grub.d/40_custom"
[ -f "$G40" ] || die "/etc/grub.d/40_custom not found: add the entry by hand (run without --grub)"
cp -p "$G40" "$G40.before-book4e16"
{
	awk '/^### BEGIN book4e16/{skip=1} !skip{print} /^### END book4e16/{skip=0}' "$G40.before-book4e16"
	echo "### BEGIN book4e16 (install-on-laptop.sh; changes here are overwritten) ###"
	entry "$TITLE" "$cur"
	[ -z "$prev" ] || entry "$TITLE_PREV" "$prev"
	echo "### END book4e16 ###"
} > "$G40.new"
chmod --reference="$G40" "$G40.new"; mv "$G40.new" "$G40"
echo "   $TITLE: $cur"
[ -z "$prev" ] || echo "   $TITLE_PREV: $prev"

# remove kernels this script installed before and no entry uses any more
old=""
[ ! -f "$STATE" ] || old=$(awk '$1=="installed"{print $2}' "$STATE")
# entries outside our block (added by hand) that still use a kernel: keep that kernel
handmade=$(awk '/^### BEGIN book4e16/{skip=1} !skip{print} /^### END book4e16/{skip=0}' "$G40")
mkdir -p "$(dirname "$STATE")"
{
	echo "current $cur"; [ -z "$prev" ] || echo "previous $prev"
	for v in $old $cur $prev; do echo "$v"; done | sort -u | while read -r v; do
		if [ "$v" = "$cur" ] || [ "$v" = "$prev" ] || [ "$v" = "$RUNNING" ]; then echo "installed $v"; continue; fi
		if grep -q "vmlinuz-$v[[:space:]]" <<< "$handmade"; then
			echo "   note: kept old kernel $v, an entry you added to 40_custom uses it (remove that entry, and the next update removes the kernel)" >&2
			echo "installed $v"; continue
		fi
		echo "==> removing old kernel $v" >&2
		rm -rf "${R:-}/boot/vmlinuz-$v" "$R/boot/System.map-$v" "$R/boot/config-$v" "$R/boot/dtb-$v" \
			"$R/boot/initramfs-$v.img" "$R/boot/initrd.img-$v" "${MOD_ROOT:?}/$v"
	done
} > "$STATE.new"
mv "$STATE.new" "$STATE"

# GRUB_DEFAULT: follow the new entry if it named one of ours
if [ -f "$DEFAULTS" ]; then
	d=$(sed -n 's/^GRUB_DEFAULT=//p' "$DEFAULTS" | tail -1 | sed "s/^[\"']//; s/[\"']\$//")
	case "$d" in
	*'(Galaxy Book4 Edge 16'*)
		if [ "$d" != "$TITLE" ]; then
			cp -p "$DEFAULTS" "$DEFAULTS.before-book4e16"
			sed -i "s|^GRUB_DEFAULT=.*|GRUB_DEFAULT='$TITLE'|" "$DEFAULTS"
			echo "   default entry: $TITLE (was: $d)"
		fi ;;
	*) echo "   default entry not changed (GRUB_DEFAULT=${d:-unset}). To start this kernel by default, set"
	   echo "   GRUB_DEFAULT='$TITLE' in /etc/default/grub and run this script again with --grub." ;;
	esac
fi

echo "==> Regenerating grub.cfg"
if [ -n "$R" ]; then echo "   (test: skipped)"
elif command -v update-grub >/dev/null; then update-grub
elif command -v grub2-mkconfig >/dev/null && [ -f /boot/grub2/grub.cfg ]; then grub2-mkconfig -o /boot/grub2/grub.cfg
elif command -v grub-mkconfig >/dev/null && [ -f /boot/grub/grub.cfg ]; then grub-mkconfig -o /boot/grub/grub.cfg
else die "no update-grub / grub2-mkconfig found: regenerate grub.cfg yourself"
fi

cat <<EOF

Done. Kernel $KVER is installed and in the GRUB menu as "$TITLE".
EOF
[ -z "$prev" ] || echo "If it doesn't start, pick \"$TITLE_PREV\" ($prev)."
if [ "$KVER" != "$RUNNING" ]; then echo "Restart to use it."; fi
