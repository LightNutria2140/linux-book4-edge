## About

Linux & DTS to allow booting on the X1E80100 Samsung Galaxy Book4 Edge, derived from [vamanea/linux-magicbook](https://github.com/vamanea/linux-magicbook), as these devices seem to share some similarities. Essentials working, but some things remain untested.

Thread: https://bugs.launchpad.net/ubuntu-concept/+bug/2084591

(Note: Linux 7.3 for the 16" is in [book4e-16-7.3](https://github.com/LightNutria2140/linux-book4-edge/tree/book4e-16-7.3). This branch, book4e-16-7.2, was called book4e-16 before.)

(Note: This is the 16" tmp branch. 14" dts can be found [here](https://github.com/zensanp/linux-book4-edge/tree/x1e80100-book4e-7.2-14-tmp))

(Note: Most links point to zensanp's 14" repo. The features ticked below have been tested on the 16", except where listed under Known issues.)

## Status
Supported features:
- [x] Keyboard - needs udev [quirk](https://bugs.launchpad.net/ubuntu-concept/+bug/2084591/comments/87)
   - [x] Keyboard backlight - via OpenBSD's [samsabi](https://cvsweb.openbsd.org/log/src/sys/dev/i2c/samsabi.c,v?sort=File) or the samsung-galaxybook-ec module
- [x] Touchpad
- [x] USB type-c
  - [x] USB hotplug
  - [x] Charging - including after booting without a charger: the samsung-galaxybook-ec module passes the USB-C PD contract to the EC as the charger input limit (as the Windows driver does)
  - [x] Charging through a USB-C hub or dock (the hub is asked to supply power, as Windows does)
  - [x] Battery protection (charge limit) - on/off in the [book4e-settings](https://github.com/LightNutria2140/book4e-settings) app
  - [x] DP Altmode
  - [x] USB 3 (5 Gbit/s) through USB-C hubs, in both ports and with the plug either way round: the two Parade PS8830 retimers are in the device tree, and samsung-emuec reads the plug direction from its pin (GPIO 121/123, like the Windows driver) instead of a status register that is sometimes wrong. Video through a hub is untested.
- [x] UFS storage
- [x] HDMI port on the right side
- [x] Built-in display - initially fixed using the following [patch](https://bugs.launchpad.net/ubuntu-concept/+bug/2084591/comments/99)
- [x] GPU - needs firmware + updated Mesa (tested on 25.3.3). [Enable](https://github.com/zensanp/linux-book4-edge/blob/49323f22adcc3d54c47c985622bdab90f1663aab/arch/arm64/boot/dts/qcom/x1e80100-samsung-galaxy-book4-edge.dts#L839) only after updating, or black screen after boot.
- [x] Touchscreen - needs included [workaround](https://github.com/zensanp/linux-book4-edge/issues/7#issuecomment-5517366291)
- [x] Wifi - needs firmware. 14" version also needs a patched board-2.bin as discussed [here](https://github.com/zensanp/linux-book4-edge/issues/3)
- [x] BT - needs firmware + MAC address must be set [manually](https://github.com/zensanp/linux-book4-edge/issues/5) for device.
- [x] ADSP and CDSP - need firmware
  - [x] Battery indicator - needs separate [driver](https://github.com/zensanp/linux-book4-edge/issues/4) if not using or the samsung-galaxybook-ec module
- [ ] Audio - speakers are disabled in the 16" dtb on purpose (no HW protection. Proceed at own risk.)
  - [x] Headphone jack - see [headphone-jack](headphone-jack/)
  - [ ] Mic
- [x] Sleep - Does it work? [Yes]. Does it save power? [Not really].
- [x] Webcam - camera nodes adapted from the [15.6" X1P42100 Book4 Edge (X1 Plus)](https://github.com/ciscobugger/book4-edge-linux), now in the main 16" dtb
  - [x] Webcam shows a picture - needs the `ov02c10` driver from this tree loaded with `alt_pll=1` and a patched libcamera, see [Camera](#camera)
  - [x] Fn+F10 blocks the camera (and mutes the mic), so no app can use the camera by surprise, and the camera light works. The mic mute may also mute an external mic; the [book4e-settings](https://github.com/LightNutria2140/book4e-settings) app can block the camera or the mic on its own. See [fn-f10](fn-f10/)
- [x] Fan control - get the [book4e-settings](https://github.com/LightNutria2140/book4e-settings) app too, so you can see what it is set to
- [x] Fingerprint reader - needs libfprint with SDCP; prints enrolled in Windows Hello work on Linux too. See [fingerprint](fingerprint/)
- [x] KVM (EL2) - via slbounce and qebspil, can start EL2 by itself. See [el2](el2/)

## How to use
See [Installation](#installation) below. In short: build everything in WSL on the laptop, then install it from Linux with one script. Later updates run on the laptop itself: `bash install/update.sh` (see [Updating](#updating)).

## Camera
The 16" needs the sensor PLL settings that Windows uses: with the default settings about a quarter of the CSI-2 packets fail their CRC and no frame completes. The `ov02c10` driver in this tree has an opt-in `alt_pll` parameter for this (opt-in because the 14" is untested):

```
echo "options ov02c10 alt_pll=1" | sudo tee /etc/modprobe.d/ov02c10-book4e16.conf
```

libcamera also needs patches (upstream has no OV02C10 support, checked up to v0.8.0), a tuning file and two settings files. These are in the [libcamera](libcamera/) folder, for libcamera 0.7.2 and 0.8.0. Test with libcamera's `cam` tool, not `v4l2-ctl` (raw v4l2 streaming never powers the CSI PHY).

## Known issues
- Camera: grainy in dim light (libcamera's software ISP has no noise reduction) and darker corners (no lens shading correction).

## Installation
The firmware has to come from your own Windows installation (it can't be shared), so the setup uses WSL (Ubuntu) on the laptop itself. The full guide, including installing Ubuntu or Fedora, is in [INSTALL.md](INSTALL.md).
- Windows: back up, save your BitLocker recovery key and make free space for Linux (or use an external drive)
- WSL: open PowerShell as administrator, run `wsl --install -d Ubuntu`, then in Ubuntu:
```
sudo apt update && sudo apt install -y git
git clone --depth 1 -b book4e-16-7.2 https://github.com/LightNutria2140/linux-book4-edge.git ~/linux-book4-edge
cd ~/linux-book4-edge
./install/wsl-prepare.sh
```
- This copies the firmware out of the Windows driver store (read only), builds the kernel, modules and the 16" dtb with `install/config-book4e16`, and writes everything to `C:\book4e-linux\<kernel version>\`. Copy that folder to a USB stick, plus the dtb to the root of the stick.
- Installing Linux: turn off Secure Boot (F2), boot the ARM64 installer, add `clk_ignore_unused pd_ignore_unused arm64.nopauth efi=noruntime` to the `linux` line in GRUB and load the dtb from the stick.
- On the installed system: boot it the same way, then run `sudo ./install-on-laptop.sh --grub` from the copied folder. It installs the firmware, kernel, modules and dtb, sets `ov02c10 alt_pll=1`, builds the initramfs (Ubuntu or Fedora) and adds a **Linux (Galaxy Book4 Edge 16")** entry to GRUB. Without `--grub` it only prints the entry for you to add.
- Only the firmware (already running Linux): `./install/wsl-prepare.sh --firmware-only` in WSL, then `sudo ./install-on-laptop.sh --firmware`

### Extras
Each folder has its own instructions:

| Folder | What |
|---|---|
| [fingerprint](fingerprint/) | fingerprint reader (libfprint with SDCP), and sharing the fingerprints with Windows Hello |
| [el2](el2/) | KVM: start Linux at EL2, optionally by itself and straight from the firmware |
| [headphone-jack](headphone-jack/) | headphone jack |
| [fn-f10](fn-f10/) | Fn+F10 blocks the camera, Fn+F1 opens book4e-settings |
| [libcamera](libcamera/) | patched libcamera for the camera |

### Updating
On the laptop, from a clone of this repository:

```
git clone -b book4e-16-7.2 https://github.com/LightNutria2140/linux-book4-edge.git ~/linux-book4-edge   # only the first time
cd ~/linux-book4-edge && bash install/update.sh
```

A clone made before the branch was renamed (from book4e-16) needs this once if `update.sh` stops at `git pull`: `git fetch origin && git branch -u origin/book4e-16-7.2`

It gets the newest version, builds the kernel on the laptop, installs it as **Linux (Galaxy Book4 Edge 16")** and keeps the kernel you run now as **Linux, previous kernel** in case the new one doesn't start. It also refreshes the extras you installed (EL2, fingerprint import, Fn+F10, headphone jack). This works for installs made with the older instructions too: the first update finds your kernel and keeps it as the previous one. Details in [INSTALL.md](INSTALL.md#updating).

## Credits
- zensanp (the 14" tree this is based on)
- vamanea/linux-magicbook
- ciscobugger (camera nodes, libcamera patches and tuning)
- n1c0la84/book4-edge-linux and Rafael Meneses' SB4-Edge-Linux (fingerprint sharing with Windows, 14" notes)
- slbounce (TravMurav) and qebspil (Stephan Gerhold) for EL2
- Anatase (device tree base)
- OpenBSD's samsabi
- Claude (Anthropic) was used as an assistant for troubleshooting and documentation
