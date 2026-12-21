#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# Use fingerprints enrolled in Windows Hello for Linux login too (dual boot).
#
# The sensor keeps the prints on the chip, shared by Windows and Linux. Enrolling on Linux
# deletes the Windows prints, and Windows deletes prints it doesn't know. So: enroll only in
# Windows Hello; book4-fingerprint-import records the chip's prints for your Linux user
# (fprintd). Nothing is written to the sensor. Don't use fprintd-enroll afterwards.
#
# The import tool is book4-fingerprint-import.py, unchanged from n1c0la84/book4-edge-linux
# (userspace/fingerprint), which took it from Rafael Meneses' SB4-Edge-Linux (GPL-2.0-only).
#
# Needs the SDCP libfprint (install-libfprint-sdcp.sh in the folder above, or a distribution
# package with SDCP) and Python GObject with the FPrint typelib.
#
#   sudo bash install-fingerprint-import.sh install   tool + start-up service, then lists prints
#   sudo bash install-fingerprint-import.sh remove    imported fingers stay: fprintd-delete <user>
#   sudo book4-fingerprint-import --auto              import now instead of at the next start
#   sudo book4-fingerprint-import --list              what is on the sensor
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
L=/usr/local/libexec/book4e; B=/usr/local/sbin/book4-fingerprint-import
S=/etc/systemd/system/book4-fingerprint-import.service
SDCP=/opt/libfprint-sdcp/lib64	# where install-libfprint-sdcp.sh puts the library
stop() { echo "STOP: $*"; exit 1; }
[ "$(id -u)" = 0 ] || stop "run with sudo"
case "${1:-}" in
install)
	ENV=""; [ ! -e $SDCP/libfprint-2.so.2 ] || ENV="LD_LIBRARY_PATH=$SDCP "
	env ${ENV:+"${ENV% }"} /usr/bin/python3 -I -c 'import gi; gi.require_version("FPrint", "2.0"); from gi.repository import FPrint' ||
		stop "Python GObject or the FPrint typelib is missing (Fedora: python3-gobject libfprint)"
	install -d -m755 $L
	install -m644 "$HERE/book4-fingerprint-import.py" $L/book4-fingerprint-import.py
	printf '#!/bin/sh\nexec env %s/usr/bin/python3 -I %s "$@"\n' "$ENV" $L/book4-fingerprint-import.py > $B
	chmod 755 $B
	install -m644 "$HERE/book4-fingerprint-import.service" $S
	restorecon $L/book4-fingerprint-import.py $B $S 2>/dev/null || true
	systemctl daemon-reload; systemctl enable book4-fingerprint-import.service
	echo "== prints on the sensor now:"; $B --list || true
	;;
remove)
	systemctl disable book4-fingerprint-import.service 2>/dev/null || true
	rm -f $S $B $L/book4-fingerprint-import.py; systemctl daemon-reload
	;;
*) sed -n 3,20p "$0"; exit 1 ;;
esac
echo "== done: $1"
