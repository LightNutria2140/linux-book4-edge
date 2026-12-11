# Fn+F10 (block recording) and the camera light

On Windows, Fn+F10 (the key with a person in a frame and a lock) turns the
camera and microphone off together and Samsung Settings shows a pop-up. On
Linux this needs three pieces:

| Piece | What it does | Where |
|---|---|---|
| EC driver | Fn+F10 → microphone mute key | `drivers/platform/arm64/samsung-galaxybook-ec.c` |
| Device tree | the blue light next to the camera, on while it streams | `x1e80100-samsung-galaxy-book4-edge-16.dts` |
| This folder | Fn+F10 also blocks / unblocks the camera, with a pop-up | `camera-block.sh`, `camera-block-key.py` |

Tested on Fedora 45 with KDE Plasma 6 on the 16" model.

The same key service also handles **Fn+F1**, the Samsung Settings key: the EC
driver reports it as `KEY_PROG1`, and the service asks the book4e-settings app
(its own repo) to open its window over D-Bus. D-Bus starts the app first if it is
installed but not running. Without the app installed, Fn+F1 does nothing.

## Microphone mute (EC driver)

The EC sends `01 02 0a 00 01 …` on each Fn+F10 press. The key has no on/off
state (the 5th byte is always 1), so the `samsung-galaxybook-ec` module reports
it as `KEY_MICMUTE` on a "Samsung Galaxy Book EC hotkeys" input device and the
desktop keeps the state: KDE and GNOME mute the microphone and show their own
pop-up. Plain F10 (without Fn) is still F10.

The built-in microphones are not enabled in the device tree yet, so for now this
mutes external / Bluetooth microphones.

## Camera light (device tree)

The blue light is on SoC pin `gpio110`, as on the other Snapdragon X laptops in
the kernel tree. The dts makes it the camera's privacy LED
(`leds = <&privacy_led>; led-names = "privacy";`), so the kernel lights it
whenever the camera streams; no app can use the camera without it. It shows up
as `/sys/class/leds/blue:indicator`.

## Camera block (this folder)

Linux has no standard camera-block switch, so `camera-block.sh` turns off
WirePlumber's libcamera monitor. PipeWire then stops offering the camera, which
is how browsers, video-call apps and the v4l2loopback webcam bridge get it.
WirePlumber restarts on each switch, so audio drops for about a second.
With the settings app (book4e-settings repo) running there is one pop-up,
"Camera and microphone blocked / unblocked"; without it, KDE's pop-up or a
notification.

```
bash fn-f10/camera-block.sh block|unblock|toggle|status   # as your user, no sudo
```

To run it on Fn+F10:

```
sudo bash fn-f10/install-camera-key.sh install
```

This copies both scripts to `/usr/local/libexec/book4e/` and enables
`book4e-camera-block-key.service`. The service runs as root (reading the key
device needs it) and runs the toggle as the logged-in user. It only listens to
the EC hotkeys device, so mic-mute keys on other keyboards don't block the
camera. `sudo bash fn-f10/install-camera-key.sh remove` undoes it.

Needs: PipeWire with WirePlumber 0.5+, python3, systemd. Pop-up: KDE's on-screen
display, or a normal notification (`notify-send`) on other desktops.

### Limits

- Apps that use libcamera directly (`qcam`, `cam`) are not blocked. Ordinary
  V4L2 apps (Kamoso, Cheese) never see the built-in camera anyway, only through
  the v4l2loopback bridge, which the block also stops.
- After each switch `camera-block.sh` sets the microphone to match (blocked =
  muted), so the desktop's own mic-mute toggle and the camera can't drift apart.
  Unmuting from the volume panel only lasts until the next press.
- The block is kept across reboots; the microphone mute is not.

### Do not unbind the sensor

Blocking by detaching the `ov02c10` driver (`/sys/bus/i2c/drivers/ov02c10/unbind`)
looks like a real hardware block, but PipeWire keeps the sensor's
`/dev/v4l-subdev*` open; when it closes it after the unbind the kernel oopses
(use-after-free in `subdev_close`) and a reboot is needed.
