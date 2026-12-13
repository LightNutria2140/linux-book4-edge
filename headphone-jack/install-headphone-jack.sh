#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# Headphone jack (and headset microphone) of the Galaxy Book4 Edge 16". Boot this tree's 16"
# dtb first, then:
#   sudo bash install-headphone-jack.sh install
#   sudo bash install-headphone-jack.sh remove
# Adds an ALSA (UCM) profile with the jack only, and on Fedora a modprobe rule that keeps a
# kernel without snd-seq from losing the headphone driver. No packaged file is replaced.
# The speakers stay off: they have no protection on Linux.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
U=/usr/share/alsa/ucm2
M=/etc/modprobe.d/dist-alsa.conf
MARK="# book4e: headphone jack"
NAME=Samsung-Galaxy-Book4-Edge
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
case "${1:-}" in
install)
	[ -f $U/codecs/wcd938x/HeadphoneABEnableSeq.conf ] && [ -d $U/conf.d/x1e80100 ] ||
		{ echo "STOP: ALSA's UCM profiles are missing or too old (alsa-ucm / alsa-ucm-conf)"; exit 1; }
	[ -e /proc/device-tree/sound/model ] ||
		{ echo "STOP: the running dtb has no sound card name; boot this tree's 16\" dtb first"; exit 1; }
	if [ -e /usr/lib/modprobe.d/dist-alsa.conf ]; then
		if [ -e $M ] && ! grep -qF "$MARK" $M; then echo "NOTE: $M is your own file, left alone"
		else install -m644 "$HERE/dist-alsa.conf" $M; restorecon $M 2>/dev/null || true; fi
	fi
	modprobe snd-soc-wcd938x || true
	# the profile is found by the card's long name, which has the model number in it
	LONG=$(awk '/ x1e80100 - X1E80100-CRD/ {getline; sub(/^ +/, ""); print; exit}' /proc/asound/cards)
	case $LONG in
	SAMSUNG*GalaxyBook4Edge*) ;;
	"") echo "No sound card yet: restart, then run this again."; exit 0 ;;
	*) echo "STOP: not a Galaxy Book4 Edge ($LONG)"; exit 1 ;;
	esac
	install -m644 "$HERE/$NAME.conf" "$HERE/$NAME-HiFi.conf" $U/Qualcomm/x1e80100/
	ln -sfn ../../Qualcomm/x1e80100/$NAME.conf "$U/conf.d/x1e80100/$LONG.conf"
	restorecon -R $U 2>/dev/null || true
	echo "Installed. Now, as your user: systemctl --user restart wireplumber" ;;
remove)
	find $U/conf.d/x1e80100 -type l -lname "*/$NAME.conf" -delete
	rm -f $U/Qualcomm/x1e80100/$NAME.conf $U/Qualcomm/x1e80100/$NAME-HiFi.conf
	if grep -qsF "$MARK" $M; then rm -f $M; fi
	echo "Removed" ;;
*) echo "usage: $0 install | remove"; exit 1 ;;
esac
