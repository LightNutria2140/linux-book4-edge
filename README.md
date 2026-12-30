## About

Linux 7.3 & DTS for the X1E80100 Samsung Galaxy Book4 Edge 16". This branch is [n1c0la84's book4/7.3](https://github.com/n1c0la84/linux-book4-edge/tree/book4/7.3) kernel (the [Anatase](https://github.com/anatase-org/kernel-anatase) patch series by Antheas Kapenekakis, plus n1c0la84's 14" work) with the 16" fixes of the [book4e-16-7.2](https://github.com/LightNutria2140/linux-book4-edge/tree/book4e-16-7.2) branch (Linux 7.2) on top.

Thread: https://bugs.launchpad.net/ubuntu-concept/+bug/2084591

(Note: This is the 16" 7.3 branch. The 7.2 branch, with the install scripts and extras, is [book4e-16-7.2](https://github.com/LightNutria2140/linux-book4-edge/tree/book4e-16-7.2). The 14" dts is in this tree too, as n1c0la84 has it.)

(Note: The features ticked below work on the 16". Checked with this branch: charging (also through a dock), the dock at 5 Gbit/s with its Ethernet, charge limit, camera and Fn+F10 camera block, fingerprint login, Fn+F11 modes, headphones, Wi-Fi, Bluetooth, light sensor and EL2/KVM. The HDMI port and video through DP Alt Mode were tested on 7.2 only; the touchscreen is found on 7.3.)

## What is new compared to book4e-16-7.2
- Linux 7.3.4, with the Anatase/n1c0la84 changes: newer samsung-emuec and samsung-galaxybook-ec drivers, sleep fixes, a fix for random resets (Oryon DC ZVA erratum), CPU boost clock, fastrpc dspsignal and more.
- The 16" dts is now `x1e84100-samsung-galaxy-book4-edge-16.dts` on the shared Galaxy Book4 Edge dtsi, plus `x1e84100-samsung-galaxy-book4-edge-16-el2.dtb` for EL2.
- The camera fix (`alt_pll`) is on by itself on the 16"; no modprobe option needed any more.
- The fan/performance mode is a standard platform profile (and still `performance_mode` for the book4e-settings app).
- The headphone jack keeps working: the headphone codec's SoundWire buses stay awake (`qcom,keep-bus-awake`).

## Status
Supported features:
- [x] Keyboard - needs udev [quirk](https://bugs.launchpad.net/ubuntu-concept/+bug/2084591/comments/87)
   - [x] Keyboard backlight - samsung-galaxybook-ec module
- [x] Touchpad
- [x] USB type-c
  - [x] USB hotplug
  - [x] Charging - including after booting without a charger: the samsung-galaxybook-ec module passes the USB-C PD contract to the EC as the charger input limit (as the Windows driver does)
  - [x] Charging through a USB-C hub or dock (the hub is asked to supply power, as Windows does)
  - [x] Battery protection (charge limit) - on/off in the [book4e-settings](https://github.com/LightNutria2140/book4e-settings) app
  - [x] DP Altmode
  - [x] USB 3 (5 Gbit/s) through USB-C hubs, in both ports and with the plug either way round: the two Parade PS8830 retimers are in the device tree, and samsung-emuec reads the plug direction from its pin (GPIO 121/123, like the Windows driver)
  - [ ] USB4 / Thunderbolt - Linux has no USB4 host router driver for this chip yet; USB4 docks fall back to USB 3 + DisplayPort
- [x] UFS storage
- [x] HDMI port on the right side
- [x] Built-in display
- [x] GPU - needs firmware + updated Mesa
- [x] Touchscreen
- [x] Wifi - needs firmware
- [x] BT - needs firmware + MAC address must be set [manually](https://github.com/zensanp/linux-book4-edge/issues/5) for device. On 7.3 the controller is ready about a second later than on 7.2, so a script that sets the address at boot has to retry
- [x] ADSP and CDSP - need firmware
  - [x] Battery indicator - samsung-galaxybook-ec module
  - [x] Light sensor - through the ADSP sensor hub, see n1c0la84's [book4-edge-linux](https://github.com/n1c0la84/book4-edge-linux)
- [ ] Audio - speakers are disabled in the 16" dtb on purpose (no speaker protection; the 16" has four WSA883x amplifiers, not the 14" layout)
  - [x] Headphone jack and headset mic - also needs the UCM files in [headphone-jack](https://github.com/LightNutria2140/linux-book4-edge/tree/book4e-16-7.2/headphone-jack)
  - [ ] Built-in mic
- [ ] Sleep - n1c0la84's sleep fixes are in, but untested on the 16"
- [x] Webcam - needs a patched libcamera, see [Camera](#camera)
  - [x] Fn+F10 blocks the camera (and mutes the mic), so no app can use the camera by surprise, and the camera light works. See [fn-f10](https://github.com/LightNutria2140/linux-book4-edge/tree/book4e-16-7.2/fn-f10)
- [x] Fan control - Fn+F11 or the [book4e-settings](https://github.com/LightNutria2140/book4e-settings) app, which also remembers the mode across restarts
- [x] Fingerprint reader - needs libfprint with SDCP; prints enrolled in Windows Hello work on Linux too. See [fingerprint](https://github.com/LightNutria2140/linux-book4-edge/tree/book4e-16-7.2/fingerprint)
- [x] KVM (EL2) - via slbounce and qebspil, with the `-el2` dtb of this branch. See [el2](https://github.com/LightNutria2140/linux-book4-edge/tree/book4e-16-7.2/el2)

## Camera
The 16" needs the sensor PLL settings that Windows uses: with the default settings about a quarter of the CSI-2 packets fail their CRC and no frame completes. The `ov02c10` driver in this tree uses them by itself on the 16" (`alt_pll=0` turns them off, `alt_pll=1` forces them).

libcamera also needs patches (upstream has no OV02C10 support), a tuning file and two settings files. These are in the [libcamera](https://github.com/LightNutria2140/linux-book4-edge/tree/book4e-16-7.2/libcamera) folder of book4e-16-7.2. Test with libcamera's `cam` tool, not `v4l2-ctl`.

## Known issues
- Camera: grainy in dim light.
- The fan speed shows only after the EC first reports a change (Windows has the same limit: the EC has no fan register).
- The headphone codec's SoundWire buses never sleep, which costs a little idle power. Without that, the jack is not seen (no clock stop) or the codec gets stuck until restart (clock stop).
- The Qualcomm SPSS TPM of the Anatase series is off on the 16": its storage is part of the firmware flash that Windows uses too, and it is only tested on the 14".
- The install scripts of book4e-16-7.2 are for 7.2 and its dtb name; for 7.3 see [Building](#building).

## Building
On the laptop (or any arm64 machine), with the usual kernel build tools:

```
git clone -b book4e-16-7.3 https://github.com/LightNutria2140/linux-book4-edge.git ~/linux-book4e-7.3
cd ~/linux-book4e-7.3
git submodule update --init --depth 1 drivers/custom/xone drivers/custom/v4l2loopback   # Xbox dongle and v4l2loopback
mkdir -p drivers/custom/evdi/module && touch drivers/custom/evdi/module/Kconfig       # evdi is not needed
mkdir -p ../kbuild-7.3 && cp install/config-book4e16-7.3 ../kbuild-7.3/.config
make O=../kbuild-7.3 olddefconfig
make O=../kbuild-7.3 LOCALVERSION= -j$(nproc) Image modules dtbs
```

This gives kernel `7.3.4-book4e16`. Install it next to the kernel you run now, never over it:
- `sudo make O=../kbuild-7.3 LOCALVERSION= modules_install`
- copy `../kbuild-7.3/arch/arm64/boot/Image` to `/boot/vmlinuz-7.3.4-book4e16`
- copy `../kbuild-7.3/arch/arm64/boot/dts/qcom/x1e84100-samsung-galaxy-book4-edge-16.dtb` (and `-16-el2.dtb` for EL2) to `/boot`
- build the initramfs (`sudo dracut --kver 7.3.4-book4e16` on Fedora, `sudo update-initramfs -c -k 7.3.4-book4e16` on Ubuntu)
- add a GRUB entry like your current one, with this kernel, initramfs and `devicetree`, and keep the old entry to fall back to

## Credits
- n1c0la84 (book4/7.3, the 14" work, book4-edge-linux) and Antheas Kapenekakis (Anatase patch series, samsung-emuec and samsung-galaxybook-ec drivers)
- zensanp (the 14" tree the 7.2 branch is based on)
- vamanea/linux-magicbook
- ciscobugger (camera nodes, libcamera patches and tuning)
- Rafael Meneses' SB4-Edge-Linux (fingerprint sharing with Windows, light sensor notes)
- slbounce (TravMurav) and qebspil (Stephan Gerhold) for EL2
- OpenBSD's samsabi
- Claude (Anthropic) was used as an assistant for troubleshooting and documentation
