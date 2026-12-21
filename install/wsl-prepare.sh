#!/bin/bash
# Prepare everything needed to run Linux on the Samsung Galaxy Book4 Edge 16".
#
# Run it in WSL (Ubuntu) on the laptop itself, from the top of this repository:
#
#   ./install/wsl-prepare.sh
#
# It also runs on Linux on the laptop (install/update.sh uses it that way, without
# the firmware step).
#
# It:
#   1. installs the build tools (apt, asks for your WSL password),
#   2. copies the laptop's firmware out of the Windows driver store (read only),
#   3. builds the kernel, modules and device trees (normal and EL2),
#   4. puts everything in C:\book4e-linux\<kernel version>\ together with
#      install-on-laptop.sh, which installs it from Linux later.
#
# Nothing on Windows is changed except creating that output folder, and no
# disk, partition or boot setting is touched.
#
# Options:
#   --out DIR         output folder        (default: /mnt/c/book4e-linux)
#   --windows DIR     Windows system drive (default: /mnt/c); a read-only
#                     mounted Windows partition also works from native Linux
#   --build DIR       kernel build folder  (default: ~/book4e-build)
#   --firmware-only   only collect the firmware
#   --skip-firmware   do not collect firmware (e.g. preparing on another PC)
#   --skip-deps       do not install build tools
#   --same-version    don't add the git commit to the kernel version (by default
#                     each build gets its own version, e.g. 7.2.0-book4e16-g1a2b3c4d,
#                     so an update never replaces the kernel you are running)
#   -j N              parallel build jobs  (default: all CPUs)
set -euo pipefail

OUT=/mnt/c/book4e-linux
WIN=/mnt/c
BUILD=$HOME/book4e-build
JOBS=$(nproc)
DO_FW=1 DO_KERNEL=1 DO_DEPS=1 SAME_VERSION=0

while [ $# -gt 0 ]; do
	case "$1" in
	--out) OUT=$2; shift ;;
	--windows) WIN=$2; shift ;;
	--build) BUILD=$2; shift ;;
	--firmware-only) DO_KERNEL=0; DO_DEPS=0 ;;
	--skip-firmware) DO_FW=0 ;;
	--skip-deps) DO_DEPS=0 ;;
	--same-version) SAME_VERSION=1 ;;
	-j) JOBS=$2; shift ;;
	-h|--help) sed -n '2,37p' "$0"; exit 0 ;;
	*) echo "unknown option: $1 (see --help)"; exit 1 ;;
	esac
	shift
done

say() { printf '\n==> %s\n' "$*"; }
die() { printf '\nERROR: %s\n' "$*" >&2; exit 1; }

SRC=$(cd "$(dirname "$0")/.." && pwd)
DTS_DIR=$SRC/arch/arm64/boot/dts/qcom
DTB16=x1e80100-samsung-galaxy-book4-edge-16
DTB16_EL2=$DTB16-el2
[ -f "$SRC/Makefile" ] && [ -f "$DTS_DIR/$DTB16.dts" ] ||
	die "run this from a checkout of the linux-book4-edge repository"

case "$SRC" in
/mnt/[a-z]/*) die "the repository is on a Windows drive ($SRC); clone it inside WSL (e.g. ~/linux-book4-edge), building on /mnt/c is very slow and breaks on case-insensitive file names" ;;
esac

grep -qi microsoft /proc/version 2>/dev/null ||
	echo "note: this does not look like WSL; continuing anyway"

# ---------------------------------------------------------------- 1. tools
if [ "$DO_DEPS" = 1 ]; then
	say "Installing build tools"
	if ! command -v apt-get >/dev/null; then
		echo "   apt-get not found. Install the kernel build tools yourself, then rerun with --skip-deps:"
		echo "   Fedora: sudo dnf install gcc make bc bison flex openssl-devel elfutils-libelf-devel dwarves cpio kmod rsync python3 xz zstd perl"
		echo "   Arch:   sudo pacman -S --needed base-devel bc cpio kmod libelf pahole rsync python xz zstd"
		exit 1
	fi
	pkgs="build-essential bc bison flex libssl-dev libelf-dev dwarves cpio kmod rsync python3 xz-utils zstd"
	[ "$(uname -m)" = aarch64 ] || pkgs="$pkgs gcc-aarch64-linux-gnu"
	sudo apt-get update
	# shellcheck disable=SC2086
	sudo apt-get install -y $pkgs
fi

# ---------------------------------------------------------------- 2. firmware
FW_REL=qcom/x1e80100/SAMSUNG/galaxy-book4-edge
FW_REQUIRED="qcadsp8380.mbn adsp_dtbs.elf adspr.jsn adsps.jsn adspua.jsn
qccdsp8380.mbn cdsp_dtbs.elf cdspr.jsn qcdxkmsuc8380.mbn"
FW_STAGE=$BUILD/firmware-stage

collect_firmware() {
	local store=$WIN/Windows/System32/DriverStore/FileRepository
	[ -d "$store" ] || die "Windows driver store not found at $store (use --windows, or --skip-firmware)"

	say "Collecting firmware from $store"
	rm -rf "$FW_STAGE"
	mkdir -p "$FW_STAGE/$FW_REL"

	# Firmware files of the Qualcomm driver packages. When a file exists in
	# several driver versions, the newest copy wins.
	find "$store" -maxdepth 3 -type f -ipath "$store/qc*" \
		\( -iname '*.mbn' -o -iname '*.jsn' -o -iname '*_dtbs.elf' -o -iname '*.bin' \) \
		-printf '%T@ %p\n' 2>/dev/null | sort -n |
	while read -r _ f; do
		cp -f "$f" "$FW_STAGE/$FW_REL/$(basename "$f")"
	done

	local missing="" f
	for f in $FW_REQUIRED; do
		[ -f "$FW_STAGE/$FW_REL/$f" ] || missing="$missing $f"
	done
	[ -z "$missing" ] || die "required firmware not found in Windows:$missing"
	echo "   $(find "$FW_STAGE/$FW_REL" -type f | wc -l) files, all required ones present"
}

# ---------------------------------------------------------------- 3. kernel
build_kernel() {
	local make_args=(-C "$SRC" O="$BUILD/obj" ARCH=arm64 -j"$JOBS")
	[ "$(uname -m)" = aarch64 ] || make_args+=(CROSS_COMPILE=aarch64-linux-gnu-)
	if [ "$SAME_VERSION" = 0 ]; then
		local id
		id=$(git -C "$SRC" rev-parse --short=8 HEAD 2>/dev/null) && id=g$id || id=$(date +%Y%m%d%H%M)
		git -C "$SRC" diff --quiet HEAD 2>/dev/null || id=$id-dirty
		make_args+=(LOCALVERSION=-$id)
	fi

	say "Configuring the kernel"
	mkdir -p "$BUILD/obj"
	cp "$SRC/install/config-book4e16" "$BUILD/obj/.config"
	make "${make_args[@]}" olddefconfig >/dev/null

	KVER=$(make -s "${make_args[@]}" kernelrelease)
	say "Building kernel $KVER with $JOBS jobs (this takes a while)"
	make "${make_args[@]}" Image modules "qcom/$DTB16.dtb" "qcom/$DTB16_EL2.dtb"

	say "Collecting modules"
	rm -rf "$BUILD/modules-stage"
	make "${make_args[@]}" modules_install INSTALL_MOD_PATH="$BUILD/modules-stage" \
		INSTALL_MOD_STRIP=1 >/dev/null
}

# ---------------------------------------------------------------- 4. output
package() {
	local dest=$OUT/${KVER:-firmware}
	say "Writing $dest"
	mkdir -p "$dest"

	if [ "$DO_FW" = 1 ]; then
		tar -C "$FW_STAGE" -czf "$dest/firmware-book4e16.tar.gz" qcom
	fi

	if [ "$DO_KERNEL" = 1 ]; then
		mkdir -p "$dest/boot"
		cp "$BUILD/obj/arch/arm64/boot/Image" "$dest/boot/vmlinuz-$KVER"
		cp "$BUILD/obj/System.map" "$dest/boot/System.map-$KVER"
		cp "$BUILD/obj/.config" "$dest/boot/config-$KVER"
		cp "$BUILD/obj/arch/arm64/boot/dts/qcom/$DTB16.dtb" "$dest/boot/"
		cp "$BUILD/obj/arch/arm64/boot/dts/qcom/$DTB16_EL2.dtb" "$dest/boot/"
		tar -C "$BUILD/modules-stage/lib/modules" -czf "$dest/modules-$KVER.tar.gz" "$KVER"
		mkdir -p "$dest/camera"
		cp -r "$SRC/libcamera/." "$dest/camera/"
	fi

	cp "$SRC/install/install-on-laptop.sh" "$dest/"
	cp "$SRC/INSTALL.md" "$dest/INSTALL.md"
	(cd "$dest" && find . -type f ! -name SHA256SUMS -print0 | sort -z |
		xargs -0 sha256sum > SHA256SUMS)
}

KVER=""
[ "$DO_FW" = 1 ] && collect_firmware
[ "$DO_KERNEL" = 1 ] && build_kernel
package

win_path=$OUT/${KVER:-firmware}
case "$win_path" in
/mnt/[a-z]/*) win_path="$(echo "${win_path:5:1}" | tr a-z A-Z):$(echo "${win_path:6}" | tr / '\\')" ;;
esac
say "Done. Output: $win_path"
echo "   Next: follow INSTALL.md (copy that folder to a USB stick for the Linux side)."
