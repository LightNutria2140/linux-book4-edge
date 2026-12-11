#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# Build and install libfprint with SDCP (merge request !547) for the Galaxy Book4 Edge
# fingerprint reader (EgisTec ETU905A80-E, 1c7a:05a1). See fingerprint/README.md.
#
# Fedora's libfprint package stays installed and untouched: the new library goes to
# /opt/libfprint-sdcp and only fprintd is pointed at it (systemd drop-in).
#
#   bash install-libfprint-sdcp.sh build          as your user: clone + build in ./build-libfprint
#   sudo bash install-libfprint-sdcp.sh install   install the built library, restart fprintd
#   sudo bash install-libfprint-sdcp.sh remove    back to Fedora's libfprint
#
# Works on any systemd distribution with fprintd (Fedora, Debian/Ubuntu, Arch, openSUSE...).
# "build" checks the build dependencies and prints the install command for your distro.
set -euo pipefail
COMMIT=2d7c5277de08c6b29b3fac7447f17a516fbc4d1c   # MR !547 "Implement SDCP v2 (including egismoc implementation)"
REPO=https://gitlab.freedesktop.org/libfprint/libfprint.git
HERE=$(cd "$(dirname "$0")" && pwd)
W=${W:-$HERE/build-libfprint}
PREFIX=/opt/libfprint-sdcp
DROP=/etc/systemd/system/fprintd.service.d/libfprint-sdcp.conf
LIB=$W/stage$PREFIX/lib64/libfprint-2.so.2.0.0

deps_hint() {
	. /etc/os-release 2>/dev/null || true
	case " ${ID:-} ${ID_LIKE:-} " in
	*" fedora "*|*" rhel "*) echo "sudo dnf install git meson ninja-build gcc pkgconf glib2-devel libgusb-devel libgudev-devel pixman-devel openssl-devel" ;;
	*" debian "*|*" ubuntu "*) echo "sudo apt install git meson ninja-build gcc pkg-config libglib2.0-dev libgusb-dev libgudev-1.0-dev libpixman-1-dev libssl-dev" ;;
	*" arch "*) echo "sudo pacman -S --needed git meson ninja gcc pkgconf glib2 libgusb libgudev pixman openssl" ;;
	*" suse "*|*" opensuse "*) echo "sudo zypper install git meson ninja gcc pkgconf glib2-devel libgusb-devel libgudev-1_0-devel libpixman-1-0-devel libopenssl-3-devel" ;;
	*) echo "install: git meson ninja gcc pkg-config and the development files of glib-2.0, gusb, gudev-1.0, pixman-1, openssl (>= 3.0)" ;;
	esac
}

case "${1:-}" in
build)
	[ "$(id -u)" != 0 ] || { echo "build as your normal user"; exit 1; }
	missing=""
	for t in git meson ninja cc pkg-config; do command -v $t >/dev/null || missing="$missing $t"; done
	if command -v pkg-config >/dev/null; then
		for m in glib-2.0 gio-unix-2.0 gusb gudev-1.0 pixman-1 "openssl >= 3.0"; do
			pkg-config --exists "$m" || missing="$missing ${m%% *}"
		done
	fi
	[ -z "$missing" ] || { echo "STOP: missing:$missing"; echo "      $(deps_hint)"; exit 1; }
	[ -d "$W/libfprint/.git" ] || git clone "$REPO" "$W/libfprint"
	git -C "$W/libfprint" checkout -q "$COMMIT"
	rm -rf "$W/libfprint/build" "$W/stage"
	meson setup "$W/libfprint/build" "$W/libfprint" --prefix=$PREFIX --libdir=lib64 \
		-Ddrivers=all -Dintrospection=false -Ddoc=false -Dgtk-examples=false \
		-Dinstalled-tests=false -Dudev_rules=disabled -Dudev_hwdb=disabled
	ninja -C "$W/libfprint/build"
	DESTDIR="$W/stage" meson install -C "$W/libfprint/build" --no-rebuild --quiet
	grep -aq FpSdcpDevice "$LIB" || { echo "STOP: built without SDCP"; exit 1; }
	echo "== built: $LIB"
	echo "   now: sudo bash $0 install" ;;
install)
	[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
	[ -f "$LIB" ] || { echo "STOP: $LIB missing; run '$0 build' first"; exit 1; }
	[ ! -e $DROP ] || grep -q libfprint-sdcp $DROP || { echo "STOP: foreign $DROP"; exit 1; }
	command -v systemctl >/dev/null || { echo "STOP: needs systemd (fprintd is started as fprintd.service)"; exit 1; }
	command -v fprintd-verify >/dev/null || { echo "STOP: fprintd is not installed (Fedora: fprintd-pam, Debian/Ubuntu: fprintd libpam-fprintd, Arch: fprintd)"; exit 1; }
	install -d $PREFIX/lib64
	install -m 0755 "$LIB" $PREFIX/lib64/
	ln -sf libfprint-2.so.2.0.0 $PREFIX/lib64/libfprint-2.so.2
	restorecon -R $PREFIX 2>/dev/null || true
	install -d "$(dirname $DROP)"
	printf '%s\n' "# libfprint with SDCP (MR !547) for the Galaxy Book4 Edge EgisTec 1c7a:05a1" \
		"# (fingerprint/install-libfprint-sdcp.sh). Delete to use Fedora's libfprint." \
		"[Service]" "Environment=LD_LIBRARY_PATH=$PREFIX/lib64" > $DROP
	systemctl daemon-reload
	systemctl stop fprintd || true      # D-Bus starts it again when needed
	echo "== installed. Enrol: fprintd-enroll -f right-index-finger, test: fprintd-verify" ;;
remove)
	[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
	rm -fv $DROP; rmdir "$(dirname $DROP)" 2>/dev/null || true
	rm -rfv $PREFIX
	systemctl daemon-reload; systemctl stop fprintd || true
	echo "== removed (prints enrolled with SDCP need to be enrolled again)" ;;
*) echo "usage: $0 build | install | remove"; exit 1 ;;
esac
