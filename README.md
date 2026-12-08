## About

Linux & DTS to allow booting on the X1E80100 Samsung Galaxy Book4 Edge, derived from [vamanea/linux-magicbook](https://github.com/vamanea/linux-magicbook), as these devices seem to share some similarities. Essentials working, but some things remain untested.

Thread: https://bugs.launchpad.net/ubuntu-concept/+bug/2084591

(Note: This is the 16" tmp branch. 14" dts can be found [here](https://github.com/zensanp/linux-book4-edge/tree/x1e80100-book4e-7.2-14-tmp))

(Note: The 16" dts was decompiled from the dtb I use and has been rewritten as readable source on top of the 14" board file; it builds to the same device tree.)

(Note: Most links point to zensanp's 14" repo. The features ticked below have been tested on the 16", except where listed under Known issues.)

## Status
Supported features:
- [x] Keyboard - needs udev [quirk](https://bugs.launchpad.net/ubuntu-concept/+bug/2084591/comments/87)
   - [x] Keyboard backlight - via OpenBSD's [samsabi](https://cvsweb.openbsd.org/log/src/sys/dev/i2c/samsabi.c,v?sort=File) or the samsung-galaxybook-ec module
- [x] Touchpad
- [x] USB type-c
  - [x] USB hotplug
  - [x] Charging - including after booting without a charger: the samsung-galaxybook-ec module passes the USB-C PD contract to the EC as the charger input limit (as the Windows driver does)
  - [x] DP Altmode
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
  - [ ] Mic
- [x] Sleep - Does it work? [Yes]. Does it save power? [Not really].
- [x] Webcam - camera nodes adapted from the [15.6" X1P42100 Book4 Edge (X1 Plus)](https://github.com/ciscobugger/book4-edge-linux), now in the main 16" dtb
  - [x] Webcam shows a picture - needs the `ov02c10` driver from this tree loaded with `alt_pll=1` and a patched libcamera, see [Camera](#camera)

## How to use
See [Installation](#installation) below. In short: build everything in WSL on the laptop, then install it from Linux with one script.

## Camera
The 16" needs the sensor PLL settings that Windows uses: with the default settings about a quarter of the CSI-2 packets fail their CRC and no frame completes. The `ov02c10` driver in this tree has an opt-in `alt_pll` parameter for this (opt-in because the 14" is untested):

```
echo "options ov02c10 alt_pll=1" | sudo tee /etc/modprobe.d/ov02c10-book4e16.conf
```

libcamera also needs patches (upstream has no OV02C10 support, checked up to v0.8.0), a tuning file and two settings files. These are in the [libcamera](libcamera/) folder, for libcamera 0.7.2 and 0.8.0. Test with libcamera's `cam` tool, not `v4l2-ctl` (raw v4l2 streaming never powers the CSI PHY).

## Known issues
- Non-official chargers: the first PD request can time out (-110) and leave the port at 5 V. The samsung-emuec driver in this tree retries the request (3 attempts, 5 s timeout); with it a 65 W Anker charger gets 20 V / 3.25 A.Charging current with non-official chargers is not measured yet.
- Camera: grainy in dim light (libcamera's software ISP has no noise reduction) and darker corners (no lens shading correction).

## Installation
The firmware has to come from your own Windows installation (it can't be shared), so the setup uses WSL (Ubuntu) on the laptop itself. The full guide, including installing Ubuntu or Fedora, is in [INSTALL.md](INSTALL.md).
- Windows: back up, save your BitLocker recovery key and make free space for Linux (or use an external drive)
- WSL: open PowerShell as administrator, run `wsl --install -d Ubuntu`, then in Ubuntu:
```
sudo apt update && sudo apt install -y git
git clone --depth 1 -b book4e-16 https://github.com/LightNutria2140/linux-book4-edge.git ~/linux-book4-edge
cd ~/linux-book4-edge
./install/wsl-prepare.sh
```
- This copies the firmware out of the Windows driver store (read only), builds the kernel, modules and the 16" dtb with `install/config-book4e16`, and writes everything to `C:\book4e-linux\<kernel version>\`. Copy that folder to a USB stick, plus the dtb to the root of the stick.
- Installing Linux: turn off Secure Boot (F2), boot the ARM64 installer, add `clk_ignore_unused pd_ignore_unused arm64.nopauth efi=noruntime` to the `linux` line in GRUB and load the dtb from the stick (exact lines in [INSTALL.md](INSTALL.md))
- On the installed system: boot it the same way, then run `sudo ./install-on-laptop.sh` from the copied folder. It installs the firmware, kernel, modules and dtb, sets `ov02c10 alt_pll=1` and builds the initramfs (Ubuntu or Fedora). It doesn't change the bootloader: it prints a GRUB entry to add to `/etc/grub.d/40_custom`, then run `sudo update-grub` (Ubuntu) or `sudo grub2-mkconfig -o /boot/grub2/grub.cfg` (Fedora).
- Only the firmware (already running Linux): `./install/wsl-prepare.sh --firmware-only` in WSL, then `sudo ./install-on-laptop.sh --firmware`

## Credits
- zensanp (the 14" tree this is based on)
- vamanea/linux-magicbook
- ciscobugger (camera nodes, libcamera patches and tuning)
- Anatase (device tree base)
- OpenBSD's samsabi
- Claude (Anthropic) was used as an assistant for troubleshooting and documentation
