#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# Set up EL2 (KVM) boot for the Samsung Galaxy Book4 Edge 16" on one boot drive.
# See el2/README.md. Run as root. Works with any distribution that boots with GRUB
# (Fedora, Debian/Ubuntu, Arch, openSUSE...); tested on Fedora 45.
#
# Boot flow it creates (no second USB stick needed):
#   GRUB "<distro> with EL2 / KVM"
#     -> \EFI\el2\Shell.efi runs \el2boot.nsh (named on its command line: when GRUB
#        starts the shell, the shell can't find startup.nsh next to itself)
#     -> load qebspilaa64.efi (starts ADSP/CDSP), load slbounce.efi (EL2 via tcblaunch.exe)
#     -> \EFI\el2\grubaa64.efi, a copy of the distribution's GRUB -> \EFI\el2\grub.cfg,
#        which starts "<distro> EL2 (KVM)" by itself after 3 s
#   With AUTOBOOT=1 the first entry is the default too, so the laptop boots into EL2 on
#   its own. The normal entries stay in the menu (shown for 5 s).
#
# It only ADDS files (and refuses to overwrite files it did not write):
#   $ESP/EFI/el2/{Shell.efi,slbounce.efi,qebspilaa64.efi,startup.nsh,el2-target.txt,
#                 grubaa64.efi,grub.cfg}
#   $ESP/el2boot.nsh (copy of startup.nsh at the root, which is on the shell's search path)
#   $ESP/tcblaunch.exe, $ESP/firmware/... (qebspil looks there)
#   $BOOT/$DTB                     the EL2 device tree, next to the kernel
#   <grub config dir>/custom.cfg   the EL2 menu entry (grub.cfg sources it via 41_custom;
#                                  grub.cfg itself is not regenerated). The GRUB menu is
#                                  shown for 5 s so the entry can be picked.
#   only if the GRUB has no "chainloader" built in and no module dir it can use (Fedora's
#   signed GRUB): $ESP/EFI/<distro>/arm64-efi/ with the GRUB modules
#
# Inputs (environment variables), all optional except EL2_DTB:
#   EL2_DTB  the built EL2 device tree, e.g. arch/arm64/boot/dts/qcom/
#            x1e80100-samsung-galaxy-book4-edge-16-el2.dtb                      (required)
#   SRC      directory with slbounce.efi qebspilaa64.efi tcblaunch.exe [Shell.efi] and
#            optionally firmware/qcom/x1e80100/SAMSUNG/galaxy-book4-edge/*     (default: ./files)
#            Shell.efi is also looked up in the distribution's UEFI shell package.
#   ESP      mounted EFI partition                                  (default: /boot/efi, /efi)
#   BOOT     directory with the kernel and initramfs                      (default: /boot)
#   KVER     kernel version                                          (default: uname -r)
#   KERNEL   kernel file name in BOOT                            (default: vmlinuz-$KVER)
#   INITRD   initramfs file name in BOOT (default: initramfs-$KVER.img, initrd.img-$KVER,
#            initrd-$KVER or initramfs-$KVER, whichever exists)
#   CMDLINE  kernel options               (default: the running kernel's, without BOOT_IMAGE)
#   DTB      file name for the EL2 dtb in BOOT                 (default: book4edge16-el2.dtb)
#   GRUB_DIR folder of the distribution's GRUB under $ESP/EFI (default: found automatically)
#   NAME     menu entry name                     (default: NAME from /etc/os-release)
#   GRUB_MODS, GRUB_EFI  only for a GRUB without chainloader (Fedora): the GRUB modules
#            and that system's packaged grubaa64.efi they belong to (found automatically)
#   UPDATE_GRUB=1  if the ESP's grubaa64.efi is not GRUB_EFI (an older GRUB left on the
#            ESP), replace it with GRUB_EFI; the old one is kept as grubaa64.efi.before-el2
#            and put back by "remove"
#   AUTOBOOT=1     make EL2 the default boot; AUTOBOOT=0 turns that off again. Without it,
#            a rerun keeps what is set (first install: off). EL2 is only the default while its
#            kernel exists, and "grub-reboot <entry>" still wins for one boot.
#   FORCE_MODS=1   copy the GRUB modules even if the GRUB seems to have chainloader
#
# Run it again after installing a new kernel (KVER) or a GRUB update: it refreshes
# its own files, including the GRUB modules.
#
#   sudo EL2_DTB=... bash install-el2.sh                 install / refresh
#   sudo EL2_DTB=... AUTOBOOT=1 bash install-el2.sh      same, and boot EL2 by default
#   sudo EL2_DTB=... UPDATE_GRUB=1 bash install-el2.sh   same, updating an old ESP GRUB
#   sudo bash install-el2.sh remove                      remove everything it added
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
TAG="# book4e-el2"
SRC=${SRC:-$HERE/files}
BOOT=${BOOT:-/boot}
KVER=${KVER:-$(uname -r)}
KERNEL=${KERNEL:-vmlinuz-$KVER}
DTB=${DTB:-book4edge16-el2.dtb}
CMDLINE=${CMDLINE:-$(sed 's/^BOOT_IMAGE=[^ ]* //' /proc/cmdline)}
OS_ID=$( . /etc/os-release 2>/dev/null; echo "${ID:-}")
NAME=${NAME:-$( . /etc/os-release 2>/dev/null; echo "${NAME:-Linux}")}; NAME=${NAME//\'/}

[ "$(id -u)" = 0 ] || { echo "run as root"; exit 1; }

# --- EFI partition
if [ -z "${ESP:-}" ]; then
	for d in /boot/efi /efi /boot; do
		if mountpoint -q "$d" && [ "$(findmnt -no FSTYPE "$d")" = vfat ] && [ -d "$d/EFI" ]; then ESP=$d; break; fi
	done
fi
[ -n "${ESP:-}" ] && mountpoint -q "$ESP" || { echo "STOP: EFI partition not found; set ESP"; exit 1; }
ESP_UUID=$(findmnt -no UUID "$ESP")

# --- the distribution's GRUB on the ESP (the shell starts it again after slbounce)
if [ -z "${GRUB_DIR:-}" ]; then
	cands=$(cd "$ESP/EFI" && for d in */; do d=${d%/}; case "$d" in BOOT|boot|el2) continue ;; esac
		[ -f "$d/grubaa64.efi" ] && echo "$d"; done)
	if [ -n "$OS_ID" ] && echo "$cands" | grep -qix "$OS_ID"; then GRUB_DIR=$(echo "$cands" | grep -ix "$OS_ID" | head -1)
	elif [ "$(echo "$cands" | grep -c .)" = 1 ]; then GRUB_DIR=$cands
	else echo "STOP: found GRUB in:" $cands "- set GRUB_DIR to the one this system boots"; exit 1; fi
fi
GRUBEFI_PATH="$ESP/EFI/$GRUB_DIR/grubaa64.efi"
[ -f "$GRUBEFI_PATH" ] || { echo "STOP: $GRUBEFI_PATH missing"; exit 1; }
GRUBEFI_SHELL="\\EFI\\$GRUB_DIR\\grubaa64.efi"

# GRUB binaries on the ESP that may run this config (the distro one + the fallback copy)
GRUBS="$GRUBEFI_PATH"
[ -f "$ESP/EFI/BOOT/grubaa64.efi" ] && GRUBS="$GRUBS $ESP/EFI/BOOT/grubaa64.efi"

# --- GRUB config dirs: custom.cfg goes next to every full grub.cfg (an extra copy is harmless)
CFGDIRS=""
for d in "$ESP/EFI/$GRUB_DIR" "$ESP/EFI/BOOT" "$BOOT/grub2" "$BOOT/grub"; do
	[ -f "$d/grub.cfg" ] && grep -q 'BEGIN /etc/grub.d/00_header' "$d/grub.cfg" || continue
	case " $CFGDIRS " in *" $(cd "$d" && pwd -P) "*) continue ;; esac
	CFGDIRS="$CFGDIRS $(cd "$d" && pwd -P)"
done
[ -n "$CFGDIRS" ] || { echo "STOP: no grub.cfg made by grub-mkconfig/grub2-mkconfig found"; exit 1; }

# --- GRUB modules: needed only if a GRUB has no chainloader built in. If grub-install put
# the modules in /boot/grub/arm64-efi (Debian, Ubuntu, Arch, openSUSE) GRUB loads them
# from there. Fedora's signed GRUB looks next to itself on the ESP, where there are none.
GRUB_MODS=${GRUB_MODS:-/usr/lib/grub/arm64-efi}
if [ -z "${GRUB_EFI:-}" ]; then
	for g in /usr/lib/efi/grub2/*/EFI/*/grubaa64.efi /usr/lib/grub/arm64-efi-signed/grubaa64.efi.signed; do
		[ -f "$g" ] && GRUB_EFI=$g
	done
fi
MODDIRS=""
for g in $GRUBS; do
	m=$(dirname "$g")/arm64-efi
	if [ -f "$m/.book4e-el2" ]; then MODDIRS="$MODDIRS $m"; continue; fi     # ours: keep refreshing
	if [ "${FORCE_MODS:-}" != 1 ]; then
		grep -aq chainloader "$g" && continue                              # built in
		[ -f "$BOOT/grub/arm64-efi/chain.mod" ] && continue                # grub-install's modules
	fi
	[ -f "$m/chain.mod" ] && continue                                      # someone else's
	MODDIRS="$MODDIRS $m"
done

ours() { [ ! -e "$1" ] || grep -q -e "$TAG" -e "book4e-patches/el2" "$1"; }

if [ "${1:-}" = remove ]; then
	for d in $CFGDIRS; do ours "$d/custom.cfg" && rm -fv "$d/custom.cfg"; done
	rm -fv "$ESP"/EFI/el2/{Shell.efi,slbounce.efi,qebspilaa64.efi,startup.nsh,el2-target.txt,grubaa64.efi,grub.cfg}
	rmdir -v "$ESP/EFI/el2" 2>/dev/null || true
	rm -fv "$ESP/tcblaunch.exe" "$BOOT/$DTB"
	grep -qs book4e-el2 "$ESP/el2boot.nsh" && rm -fv "$ESP/el2boot.nsh"
	rm -rfv "$ESP/firmware/qcom/x1e80100/SAMSUNG/galaxy-book4-edge"
	for g in $GRUBS; do
		m=$(dirname "$g")/arm64-efi
		[ -f "$m/.book4e-el2" ] && rm -rf "$m" && echo "removed $m"
		[ -f "$g.before-el2" ] && mv -v "$g.before-el2" "$g"
	done
	sync; echo "== removed"; exit 0
fi

echo "== checks"
: "${EL2_DTB:?set EL2_DTB to the built x1e80100-samsung-galaxy-book4-edge-16-el2.dtb}"
[ -f "$EL2_DTB" ] || { echo "STOP: $EL2_DTB missing"; exit 1; }
SHELL_EFI=""
for s in "$SRC/Shell.efi" /usr/share/edk2/aarch64/Shell.efi /usr/share/efi-shell-aa64/shellaa64.efi \
	/usr/share/edk2-shell/aarch64/Shell.efi /usr/share/edk2/aarch64/shell.efi /usr/share/qemu/edk2-aarch64-shell.efi; do
	[ -f "$s" ] && { SHELL_EFI=$s; break; }
done
[ -n "$SHELL_EFI" ] || { echo "STOP: no UEFI shell. Put Shell.efi in $SRC, or install it (Fedora: edk2-shell-aa64, Debian/Ubuntu: efi-shell-aa64, Arch: edk2-shell)"; exit 1; }
for f in slbounce.efi tcblaunch.exe; do [ -f "$SRC/$f" ] || { echo "STOP: $SRC/$f missing"; exit 1; }; done
# Microsoft's file carries OriginalFilename "tcblaunch.exe" (UTF-16) in its version info
LC_ALL=C grep -aqP 'O\x00r\x00i\x00g\x00i\x00n\x00a\x00l\x00F\x00i\x00l\x00e\x00n\x00a\x00m\x00e\x00[\x00-\xff]{0,8}t\x00c\x00b\x00l\x00a\x00u\x00n\x00c\x00h\x00\.\x00e\x00x\x00e' "$SRC/tcblaunch.exe" || { echo "STOP: $SRC/tcblaunch.exe is not Microsoft's tcblaunch.exe"; exit 1; }
[ -f "$BOOT/$KERNEL" ] || { echo "STOP: $BOOT/$KERNEL missing (set KERNEL/KVER)"; exit 1; }
if [ -z "${INITRD:-}" ]; then
	for i in "initramfs-$KVER.img" "initrd.img-$KVER" "initrd-$KVER" "initramfs-$KVER"; do
		[ -f "$BOOT/$i" ] && { INITRD=$i; break; }
	done
fi
[ -n "${INITRD:-}" ] && [ -f "$BOOT/$INITRD" ] || { echo "STOP: no initramfs for $KVER in $BOOT (set INITRD)"; exit 1; }
for d in $CFGDIRS; do
	grep -q 'custom.cfg' "$d/grub.cfg" || { echo "STOP: $d/grub.cfg does not source custom.cfg"; exit 1; }
	ours "$d/custom.cfg" || { echo "STOP: $d/custom.cfg exists and was not written by this script"; exit 1; }
done
[ ! -e "$ESP/EFI/el2/el2-target.txt" ] || grep -q book4e "$ESP/EFI/el2/el2-target.txt" || { echo "STOP: foreign $ESP/EFI/el2"; exit 1; }
[ ! -e "$ESP/el2boot.nsh" ] || grep -q book4e-el2 "$ESP/el2boot.nsh" || { echo "STOP: foreign $ESP/el2boot.nsh"; exit 1; }
NEWGRUB=""
if [ -n "$MODDIRS" ]; then
	[ -f "$GRUB_MODS/chain.mod" ] && [ -f "$GRUB_MODS/moddep.lst" ] || { echo "STOP: GRUB has no chainloader and no modules in $GRUB_MODS (Fedora: grub2-efi-aa64-modules)"; exit 1; }
	[ -n "${GRUB_EFI:-}" ] && [ -f "$GRUB_EFI" ] || { echo "STOP: packaged grubaa64.efi not found; set GRUB_EFI"; exit 1; }
	for m in $MODDIRS; do
		g=$(dirname "$m")/grubaa64.efi
		cmp -s "$GRUB_EFI" "$g" && continue
		if [ "${UPDATE_GRUB:-}" = 1 ]; then NEWGRUB="$NEWGRUB $g"; continue; fi
		echo "STOP: $g is not $GRUB_EFI (older GRUB on the ESP?), so the modules would not match it."
		echo "      Rerun with UPDATE_GRUB=1 to put $GRUB_EFI there (old one kept as .before-el2)."
		exit 1
	done
fi
# The GRUB copy in \EFI\el2 must be able to tell where it was started from: Fedora's reads the
# grub.cfg next to itself (fw_path), others set $cmdpath, which custom.cfg checks.
SECOND=$GRUBEFI_PATH
case " $NEWGRUB " in *" $GRUBEFI_PATH "*) SECOND=$GRUB_EFI ;; esac
grep -aq -e fw_path -e cmdpath "$SECOND" || { echo "STOP: $SECOND knows neither fw_path nor cmdpath, so it can't find the EL2 menu"; exit 1; }
# keep the current autoboot choice on a rerun
if [ -z "${AUTOBOOT:-}" ]; then
	AUTOBOOT=0
	for d in $CFGDIRS; do grep -qs '^set book4e_autoboot=1' "$d/custom.cfg" && AUTOBOOT=1; done
fi
case "$AUTOBOOT" in 0|1) ;; *) echo "STOP: AUTOBOOT must be 0 or 1"; exit 1 ;; esac
case "$CMDLINE" in *root=*) ;; *) echo "STOP: CMDLINE has no root="; exit 1 ;; esac
CMDLINE="$(echo "$CMDLINE" | sed 's/ *id_aa64mmfr0.ecv=1//') id_aa64mmfr0.ecv=1"

# --- how GRUB finds the kernel: filesystem UUID + path inside it (handles a separate
# /boot, /boot on the root filesystem and btrfs subvolumes)
KFS_UUID=$(findmnt -no UUID -T "$BOOT")
case "$(findmnt -no FSTYPE -T "$BOOT")" in
	ext2|ext3|ext4) KFS_MOD=ext2 ;; btrfs) KFS_MOD=btrfs ;; xfs) KFS_MOD=xfs ;; vfat) KFS_MOD=fat ;; *) KFS_MOD="" ;;
esac
MKREL=$(command -v grub2-mkrelpath || command -v grub-mkrelpath || true)
if [ -n "$MKREL" ]; then KPATH=$($MKREL "$BOOT")
else KPATH=${BOOT#$(findmnt -no TARGET -T "$BOOT")}; fi
KPATH=${KPATH%/}
echo "   $NAME, GRUB: $GRUBEFI_SHELL, ESP=$ESP ($ESP_UUID)"
echo "   kernel: ($KFS_UUID)$KPATH/$KERNEL + $INITRD, KVER=$KVER"
echo "   GRUB config dir(s):$CFGDIRS"
[ -n "$MODDIRS" ] && echo "   GRUB modules for chainloader ->$MODDIRS"
echo "   options: $CMDLINE"
[ "$AUTOBOOT" = 1 ] && echo "   EL2 is the default boot (AUTOBOOT=1)" || echo "   EL2 is not the default boot (AUTOBOOT=1 changes that)"

echo "== copying"
for g in $NEWGRUB; do
	[ -e "$g.before-el2" ] || cp -p "$g" "$g.before-el2"
	cp "$GRUB_EFI" "$g.new" && mv "$g.new" "$g"
	echo "   GRUB updated: $g (old: $(basename "$g").before-el2)"
done
for m in $MODDIRS; do
	rm -rf "$m"; mkdir -p "$m"; cp "$GRUB_MODS"/*.mod "$GRUB_MODS"/*.lst "$m/"
	echo "GRUB modules from $GRUB_MODS for $GRUB_EFI (book4e-el2)" > "$m/.book4e-el2"
	echo "   GRUB modules -> $m"
done
mkdir -p "$ESP/EFI/el2"
cp "$SHELL_EFI" "$ESP/EFI/el2/Shell.efi"
cp "$SRC/slbounce.efi" "$ESP/EFI/el2/"
cp "$SECOND" "$ESP/EFI/el2/grubaa64.efi"
[ -f "$SRC/qebspilaa64.efi" ] && cp "$SRC/qebspilaa64.efi" "$ESP/EFI/el2/"
NSH=$(mktemp)
sed "s|@GRUBEFI@|$(printf '%s' "$GRUBEFI_SHELL" | sed 's/\\/\\\\/g')|" "$HERE/startup.nsh" > "$NSH"
cp "$NSH" "$ESP/EFI/el2/startup.nsh"; cp "$NSH" "$ESP/el2boot.nsh"; rm -f "$NSH"
printf 'book4e-el2 target: EL2 loader files for this boot drive\r\n' > "$ESP/EFI/el2/el2-target.txt"
cp "$SRC/tcblaunch.exe" "$ESP/tcblaunch.exe"
if [ -d "$SRC/firmware" ]; then mkdir -p "$ESP/firmware"; cp -r "$SRC/firmware/." "$ESP/firmware/"; fi
cp "$EL2_DTB" "$BOOT/$DTB"; chmod 0644 "$BOOT/$DTB"

# The main grub.cfg, for "normal menu" in the EL2 menu: the first config dir, as GRUB sees it
MAINDIR=${CFGDIRS# }; MAINDIR=${MAINDIR%% *}
case "$MAINDIR/" in
	"$(cd "$ESP" && pwd -P)"/*) MAIN_UUID=$ESP_UUID; MAIN_MOD=fat; MAIN_CFG=${MAINDIR#"$(cd "$ESP" && pwd -P)"}/grub.cfg ;;
	*) MAIN_UUID=$KFS_UUID; MAIN_MOD=$KFS_MOD; MAIN_CFG=$KPATH${MAINDIR#"$(cd "$BOOT" && pwd -P)"}/grub.cfg ;;
esac

# --- second GRUB: \EFI\el2\grub.cfg
CFG=$(mktemp)
cat > "$CFG" <<EOF
$TAG: menu of the GRUB that the EL2 loader starts after slbounce (el2/README.md)
insmod part_gpt
insmod fat
${KFS_MOD:+insmod $KFS_MOD}
set book4e_second=1
export book4e_second
set timeout_style=menu
set timeout=3
set default=book4e-el2-kernel
search --no-floppy --fs-uuid --set=book4e_k $KFS_UUID
if [ ! -f (\$book4e_k)$KPATH/$KERNEL -o ! -f (\$book4e_k)$KPATH/$INITRD -o ! -f (\$book4e_k)$KPATH/$DTB ]; then
	echo "EL2: $KERNEL, its initramfs or the EL2 dtb is gone; run install-el2.sh again."
	set default=book4e-normal
fi
menuentry '$NAME EL2 (KVM) $KVER' --id book4e-el2-kernel {
	set gfxpayload=keep
	search --no-floppy --fs-uuid --set=root $KFS_UUID
	linux $KPATH/$KERNEL $CMDLINE
	initrd $KPATH/$INITRD
	devicetree $KPATH/$DTB
}
menuentry 'Normal GRUB menu (without EL2)' --id book4e-normal {
	insmod ${MAIN_MOD:-part_gpt}
	search --no-floppy --fs-uuid --set=root $MAIN_UUID
	configfile $MAIN_CFG
}
EOF
cp "$CFG" "$ESP/EFI/el2/grub.cfg"

# --- first GRUB: custom.cfg
cat > "$CFG" <<EOF
$TAG: EL2/KVM entry for the Galaxy Book4 Edge 16 (el2/README.md). Delete this file to remove it.
set book4e_autoboot=$AUTOBOOT
insmod part_gpt
insmod fat
${KFS_MOD:+insmod $KFS_MOD}
search --no-floppy --fs-uuid --set=book4e_esp $ESP_UUID
search --no-floppy --fs-uuid --set=book4e_k $KFS_UUID
# Started by the EL2 loader (a GRUB that reads this config from everywhere): its own menu.
if [ -z "\$book4e_second" ]; then
	if [ "\$cmdpath" = "(\$book4e_esp)/EFI/el2" -o "\$cmdpath" = "(\$book4e_esp)/EFI/EL2" ]; then
		configfile (\$book4e_esp)/EFI/el2/grub.cfg
	fi
fi
# Show the menu so another entry can be picked.
set timeout_style=menu
if [ "\${timeout}" = 0 -o "\${timeout}" = 1 ]; then set timeout=5; fi
# EL2 by default: not after the EL2 loader, not over a one-time "grub-reboot" choice, and
# only while its kernel and loader are there (a removed kernel falls back to a normal boot).
if [ "\$book4e_autoboot" = 1 -a -z "\$book4e_second" -a -z "\$boot_once" ]; then
	if [ -f (\$book4e_k)$KPATH/$KERNEL -a -f (\$book4e_k)$KPATH/$INITRD -a -f (\$book4e_k)$KPATH/$DTB ]; then
		if [ -f (\$book4e_esp)/EFI/el2/grubaa64.efi -a -f (\$book4e_esp)/EFI/el2/Shell.efi ]; then
			set default=book4e-el2
			if [ "\${timeout}" = -1 ]; then set timeout=5; fi
		fi
	fi
fi
menuentry '$NAME with EL2 / KVM ($KVER)' --id book4e-el2 {
	insmod part_gpt
	insmod fat
	insmod chain
	search --no-floppy --fs-uuid --set=root $ESP_UUID
	# the first word is the shell's own name (argv[0]); the shell runs el2boot.nsh,
	# found through its search path (\\ and \\EFI\\BOOT\\ of every drive)
	chainloader /EFI/el2/Shell.efi Shell.efi el2boot.nsh
}
EOF
for d in $CFGDIRS; do cp "$CFG" "$d/custom.cfg"; chmod 0644 "$d/custom.cfg" 2>/dev/null || true; done
rm -f "$CFG"
sync
echo "== installed:"
find "$ESP/EFI/el2" "$ESP/el2boot.nsh" "$ESP/tcblaunch.exe" "$BOOT/$DTB" -maxdepth 1 -type f -printf '   %p\n'
[ -d "$ESP/firmware" ] && find "$ESP/firmware" -type f -printf '   %p\n'
for d in $CFGDIRS; do echo "   $d/custom.cfg:"; grep menuentry "$d/custom.cfg" | sed 's/^/      /'; done
if [ "$AUTOBOOT" = 1 ]; then echo "== done. Reboot: EL2 starts by itself; pick another entry within the countdown for a normal boot."
else echo "== done. Reboot and pick '$NAME with EL2 / KVM'; the rest is automatic."; fi
