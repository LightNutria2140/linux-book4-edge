#!/bin/bash
# Block / unblock the built-in camera for apps, like Samsung's "block recording".
# Run as your normal user (no sudo). Needs PipeWire with WirePlumber 0.5+.
# Blocking turns off WirePlumber's libcamera monitor, so PipeWire stops offering
# the camera: browsers, video calls and the v4l2loopback bridge lose it.
# WirePlumber restarts on each switch (a short audio blip). The block is kept
# across reboots. It does NOT touch the kernel driver: detaching the sensor
# driver while PipeWire has it open crashes the camera stack.
#   bash camera-block.sh block|unblock|toggle|status
set -u
CONF=${XDG_CONFIG_HOME:-$HOME/.config}/wireplumber/wireplumber.conf.d/90-camera-block.conf

popup() {	# Galaxy Book settings app if running, else KDE's pop-up, else a notification
	gdbus call --session -d io.github.book4e.Settings -o /Settings \
		-m io.github.book4e.Settings.Popup "$1" "$2" >/dev/null 2>&1 ||
	gdbus call --session -d org.kde.plasmashell -o /org/kde/osdService \
		-m org.kde.osdService.showText "$1" "$2" >/dev/null 2>&1 ||
	notify-send -a "Camera" -i "$1" -t 2000 "$2" >/dev/null 2>&1 || true
}
restart_wp() {
	systemctl --user restart wireplumber
	for i in $(seq 20); do systemctl --user -q is-active wireplumber && return 0; sleep 0.5; done
	echo "wireplumber did not come back: systemctl --user status wireplumber"; return 1
}
# Match the microphone to the camera (after WirePlumber is back): blocked = muted.
# Fn+F10 also sends the mic-mute key; setting it here keeps both in step.
set_mic() { wpctl set-mute @DEFAULT_AUDIO_SOURCE@ "$1" >/dev/null 2>&1 || true; }
camera_offered() { pw-cli ls Node 2>/dev/null | grep -q 'node.name = "libcamera_input'; }

block() {
	mkdir -p "$(dirname "$CONF")"
	cat > "$CONF" <<'EOF'
# written by camera-block.sh: the camera is blocked (delete this file to unblock)
wireplumber.profiles = {
  main = {
    monitor.libcamera = disabled
  }
}
EOF
	restart_wp; sleep 1
	if camera_offered; then echo "STILL OFFERED - block did not take effect"; return 1; fi
	set_mic 1
	echo "== camera blocked"; popup camera-off "Camera and microphone blocked"
}
unblock() {
	rm -f "$CONF"
	restart_wp; sleep 2
	set_mic 0
	camera_offered && echo "== camera unblocked" || echo "== unblocked, but PipeWire does not show the camera yet"
	popup camera-on "Camera and microphone unblocked"
}

case "${1:-}" in
block) block ;;
unblock) unblock ;;
toggle) if [ -f "$CONF" ]; then unblock; else block; fi ;;
status) [ -f "$CONF" ] && echo blocked || echo unblocked ;;
*) echo "usage: bash $0 block|unblock|toggle|status"; exit 1 ;;
esac
