#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# Update an existing install on the Galaxy Book4 Edge 16", on the laptop itself (no Windows
# or WSL needed). Run it as your user from a clone of this repository:
#
#   git clone -b book4e-16-7.2 https://github.com/LightNutria2140/linux-book4-edge.git ~/linux-book4-edge
#   cd ~/linux-book4-edge && bash install/update.sh
#
# It:
#   1. gets the newest version of this repository (git pull),
#   2. builds the kernel, modules and device trees (wsl-prepare.sh --skip-firmware),
#   3. installs them with install-on-laptop.sh --update: the new kernel becomes the first
#      GRUB entry, the one you run now stays as "previous kernel" (asks for sudo),
#   4. refreshes the extras you installed from this repository: EL2/KVM, the fingerprint
#      import, the Fn+F10 camera block and the headphone jack.
# The firmware is not touched (it comes from Windows; see INSTALL.md).
#
# Options:
#   --no-pull       build what is checked out now
#   --no-extras     only the kernel
#   --out DIR       where the build is put   (default: ~/book4e-linux)
#   --build DIR     kernel build folder      (default: ~/book4e-build)
#   -j N            parallel build jobs      (default: all CPUs)
set -euo pipefail

PULL=1 EXTRAS=1 OUT=$HOME/book4e-linux BUILD_ARGS=()
while [ $# -gt 0 ]; do
	case "$1" in
	--no-pull) PULL=0 ;;
	--no-extras) EXTRAS=0 ;;
	--out) OUT=$2; shift ;;
	--build) BUILD_ARGS+=(--build "$2"); shift ;;
	-j) BUILD_ARGS+=(-j "$2"); shift ;;
	-h|--help) sed -n '2,24p' "$0"; exit 0 ;;
	*) echo "unknown option: $1 (see --help)"; exit 1 ;;
	esac
	shift
done

say() { printf '\n==> %s\n' "$*"; }
die() { printf '\nERROR: %s\n' "$*" >&2; exit 1; }
SRC=$(cd "$(dirname "$0")/.." && pwd)
[ "$(id -u)" != 0 ] || die "run it as your user, not with sudo (it asks for sudo when needed)"
[ "$(uname -m)" = aarch64 ] || die "run this on the laptop (ARM64 Linux)"
case "$(tr -d '\0' < /sys/firmware/devicetree/base/model 2>/dev/null)" in
*"Galaxy Book4 Edge"*) ;;
*) die "this doesn't look like a Galaxy Book4 Edge" ;;
esac

# ---------------------------------------------------------------- 1. repository
if [ "$PULL" = 1 ]; then
	say "Getting the newest version"
	[ -z "$(git -C "$SRC" status --porcelain --untracked-files=no)" ] ||
		die "the repository has local changes; commit or stash them, or use --no-pull"
	# This branch was called book4e-16 until 2026-12-30: follow it under its new name.
	if [ "$(git -C "$SRC" rev-parse --abbrev-ref '@{upstream}' 2>/dev/null)" = origin/book4e-16 ] &&
	   ! git -C "$SRC" ls-remote --exit-code --heads origin book4e-16 >/dev/null 2>&1; then
		echo "   the branch book4e-16 is now book4e-16-7.2; following it"
		git -C "$SRC" fetch origin book4e-16-7.2:refs/remotes/origin/book4e-16-7.2
		git -C "$SRC" branch --set-upstream-to=origin/book4e-16-7.2
	fi
	git -C "$SRC" pull --ff-only
fi
echo "   $(git -C "$SRC" log -1 --format='%h %s' 2>/dev/null || echo 'not a git checkout')"

# ---------------------------------------------------------------- 2. build
missing=""
for t in gcc make bc bison flex perl cpio xz zstd; do command -v $t >/dev/null || missing="$missing $t"; done
if [ -n "$missing" ]; then
	echo "Missing build tools:$missing"
	echo "   Fedora: sudo dnf install gcc make bc bison flex openssl-devel elfutils-libelf-devel dwarves cpio kmod rsync python3 xz zstd perl"
	echo "   Ubuntu: sudo apt install build-essential bc bison flex libssl-dev libelf-dev dwarves cpio kmod rsync python3 xz-utils zstd"
	echo "   Arch:   sudo pacman -S --needed base-devel bc cpio kmod libelf pahole rsync python xz zstd"
	exit 1
fi
mkdir -p "$OUT"
before=$(date +%s)
"$SRC/install/wsl-prepare.sh" --skip-firmware --skip-deps --out "$OUT" "${BUILD_ARGS[@]}"
DEST=$(ls -td "$OUT"/*/ | head -1); DEST=${DEST%/}
[ "$(stat -c %Y "$DEST")" -ge "$before" ] || die "the build didn't produce a new folder in $OUT"
KVER=$(basename "$DEST")

# ---------------------------------------------------------------- 3. install
say "Installing kernel $KVER (asks for your password)"
sudo bash "$DEST/install-on-laptop.sh" --update

# ---------------------------------------------------------------- 4. extras
if [ "$EXTRAS" = 1 ]; then
	say "Refreshing installed extras"
	n=0
	esp=""
	for d in /boot/efi /efi /boot; do [ -f "$d/EFI/el2/el2-target.txt" ] && { esp=$d; break; }; done
	if [ -n "$esp" ]; then
		n=$((n+1))
		if [ -f "$SRC/el2/files/slbounce.efi" ] && [ -f "$SRC/el2/files/tcblaunch.exe" ]; then
			echo "-- EL2 / KVM"
			sudo env EL2_DTB="$DEST/boot/x1e80100-samsung-galaxy-book4-edge-16-el2.dtb" KVER="$KVER" \
				bash "$SRC/el2/install-el2.sh"
		else
			echo "-- EL2 / KVM is installed, but el2/files/ (slbounce.efi, tcblaunch.exe, ...) isn't in"
			echo "   this clone. Copy them there and run:"
			echo "   sudo EL2_DTB=$DEST/boot/x1e80100-samsung-galaxy-book4-edge-16-el2.dtb KVER=$KVER bash el2/install-el2.sh"
		fi
	fi
	if [ -x /usr/local/sbin/book4-fingerprint-import ]; then
		n=$((n+1)); echo "-- fingerprint import"
		sudo bash "$SRC/fingerprint/import/install-fingerprint-import.sh" install
	fi
	if [ -f /etc/systemd/system/book4e-camera-block-key.service ]; then
		n=$((n+1)); echo "-- Fn+F10 camera block"
		sudo bash "$SRC/fn-f10/install-camera-key.sh" install
	fi
	if [ -f /usr/share/alsa/ucm2/Qualcomm/x1e80100/Samsung-Galaxy-Book4-Edge.conf ]; then
		n=$((n+1)); echo "-- headphone jack"
		sudo bash "$SRC/headphone-jack/install-headphone-jack.sh" install
	fi
	[ "$n" -gt 0 ] || echo "   none installed"
	[ ! -d /opt/libfprint-sdcp ] || echo "   note: the SDCP libfprint isn't rebuilt; see fingerprint/README.md if it changed"
fi

say "Done. Restart and pick \"Linux (Galaxy Book4 Edge 16\")\" (or EL2) in GRUB."
echo "   If the new kernel doesn't start, pick \"Linux, previous kernel (Galaxy Book4 Edge 16\")\"."
