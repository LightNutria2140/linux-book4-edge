#!/bin/bash
# Makes Fn+F10 block / unblock the camera (and the mic mute it already does).
#   sudo bash install-camera-key.sh install   copy the scripts, start the service
#   sudo bash install-camera-key.sh remove    stop the service and delete the files
# Files: /usr/local/libexec/book4e/{camera-block.sh,camera-block-key.py}
#        /etc/systemd/system/book4e-camera-block-key.service
set -eu
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
D=$(cd "$(dirname "$0")" && pwd)
L=/usr/local/libexec/book4e
U=/etc/systemd/system/book4e-camera-block-key.service

case "${1:-}" in
install)
	grep -q 'Samsung Galaxy Book EC hotkeys' /proc/bus/input/devices ||
		echo "NOTE: the EC hotkeys device is missing (new EC driver not loaded?); the service waits for it"
	install -d $L
	install -m755 $D/camera-block.sh $D/camera-block-key.py $L/
	cat > $U <<EOF
[Unit]
Description=Fn+F10 blocks/unblocks the camera (Galaxy Book4 Edge)

[Service]
ExecStart=/usr/bin/python3 $L/camera-block-key.py
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
	command -v restorecon >/dev/null && restorecon -R $L $U || true
	systemctl daemon-reload
	systemctl enable --now book4e-camera-block-key.service
	sleep 1; systemctl --no-pager --lines=0 status book4e-camera-block-key.service | head -3
	echo "== done: press Fn+F10 to block / unblock the camera" ;;
remove)
	systemctl disable --now book4e-camera-block-key.service 2>/dev/null || true
	rm -f $U $L/camera-block.sh $L/camera-block-key.py
	rmdir $L 2>/dev/null || true
	systemctl daemon-reload
	echo "== removed (if the camera is blocked: bash $D/camera-block.sh unblock)" ;;
*) echo "usage: sudo bash $0 install|remove"; exit 1 ;;
esac
