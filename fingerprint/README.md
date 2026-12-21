# Fingerprint reader on the Galaxy Book4 Edge 16"

The sensor is an **EgisTec ETU905A80-E** (USB `1c7a:05a1`, shown by lsusb as "LighTuning Technology Inc."). It is a match-on-chip sensor: the fingerprints are stored and matched on the sensor itself.

Tested on 2026-12-11 with this tree's kernel (7.2), Fedora 45, fprintd 1.94.5. The steps also apply to other distributions with systemd and fprintd (not tested there).

## 1. Device tree
The sensor sits on `usb_2`, the USB 2.0-only controller, behind the eUSB2 repeater `eusb5_repeater` (NXP PTN3222 at I²C 0x43 on i2c5). Before this change, `usb_2` was disabled in the 16" device tree, so the sensor didn't show up at all. `x1e80100-samsung-galaxy-book4-edge-16.dts` now enables it:

```
&usb_2 {
	dr_mode = "host";
	status = "okay";
};

&usb_2_hsphy {
	vdd-supply = <&vreg_l2e_0p8>;
	vdda12-supply = <&vreg_l3e_1p2>;
	phys = <&eusb5_repeater>;
	status = "okay";
};
```

Both `make qcom/x1e80100-samsung-galaxy-book4-edge-16.dtb` and the `-el2.dtb` include it. To check after booting the new dtb:

    lsusb | grep 1c7a        # Bus 001 Device 002: ID 1c7a:05a1 LighTuning Technology Inc. ETU905A80-E

## 2. libfprint with SDCP
Fedora's libfprint (1.94.100, `egismoc` driver) detects the sensor and can enrol and verify. However, **the sensor forgets the prints when it loses power**:
1. After a reboot, the first `fprintd-verify` gives `verify-no-match`.
2. fprintd then deletes its record ("Print was not found on the devices storage").
3. After that, verify only reports `NoEnrolledPrints`.

The sensor keeps prints only when they are enrolled over SDCP (Secure Device Connection Protocol). That support is in libfprint merge request [!547](https://gitlab.freedesktop.org/libfprint/libfprint/-/merge_requests/547) ("Implement SDCP v2 (including egismoc implementation)"), which is not merged upstream yet. `install-libfprint-sdcp.sh` builds it at commit `2d7c5277` and installs it next to your distribution's libfprint package:

    bash fingerprint/install-libfprint-sdcp.sh build        # as your user
    sudo bash fingerprint/install-libfprint-sdcp.sh install

`build` checks the build dependencies first. If any are missing, it prints the install command for your distribution (Fedora, Debian/Ubuntu, Arch, openSUSE), for example:

    sudo dnf install git meson ninja-build gcc pkgconf glib2-devel libgusb-devel libgudev-devel pixman-devel openssl-devel
    sudo apt install git meson ninja-build gcc pkg-config libglib2.0-dev libgusb-dev libgudev-1.0-dev libpixman-1-dev libssl-dev

It works on any distribution with systemd and fprintd (Fedora: `fprintd-pam`; Debian/Ubuntu: `fprintd libpam-fprintd`; Arch: `fprintd`). On Arch you can also use a PKGBUILD, as n1c0la84/book4-edge-linux does (`packages/libfprint-sdcp`).

What the install does:
- It puts the library in `/opt/libfprint-sdcp/lib64/`.
- It adds a systemd drop-in, `/etc/systemd/system/fprintd.service.d/libfprint-sdcp.conf`, that sets `LD_LIBRARY_PATH` for fprintd only.
- Your distribution's libfprint package stays installed, so package updates don't conflict with it.
- PAM (login, lock screen, sudo) talks to fprintd over D-Bus, so it uses the new library automatically.

`sudo bash fingerprint/install-libfprint-sdcp.sh remove` undoes it.

## 3. Enrol and use
    fprintd-enroll -f right-index-finger
    fprintd-verify                       # verify-match

Fingerprint for login, the lock screen and sudo:
- Fedora: `sudo authselect enable-feature with-fingerprint`
- Debian/Ubuntu: `sudo pam-auth-update`, then tick "Fingerprint authentication"
- Arch and others: add `auth sufficient pam_fprintd.so` to the PAM files you want (see the distribution's fprint wiki page)

The KDE equivalent is System Settings → Users → Configure fingerprint authentication. The password keeps working everywhere.

Prints enrolled with the distribution's libfprint (without SDCP) won't survive a power-off. Enrol again after installing the SDCP library.

## 4. Dual boot with Windows: share the fingerprints
Windows and Linux use the same storage on the sensor, and each one deletes prints it doesn't know: enrolling on Linux removes the Windows prints, and starting Windows removes the Linux ones. To use the same finger in both:

1. Enrol your fingers **only in Windows Hello** (Settings → Accounts → Sign-in options → Fingerprint recognition). If Windows says a finger is set up but doesn't recognise it any more, remove it there and set it up again.
2. On Linux, after the SDCP library from step 2:

       sudo bash fingerprint/import/install-fingerprint-import.sh install
       sudo book4-fingerprint-import --auto      # now, instead of at the next start

A start-up service then records the prints on the sensor for your Linux user, before the login screen. Nothing is written to the sensor. Fingers added in Windows later are picked up at the next Linux start. **Don't use `fprintd-enroll` any more**, as it would delete the Windows prints again.

`sudo book4-fingerprint-import --list` shows what is on the sensor; `--auto` only works with one regular user (with more, use `sudo book4-fingerprint-import <user> <finger>`, one new print at a time). `install-fingerprint-import.sh remove` takes the tool and service away again.

The import tool is unchanged from [n1c0la84/book4-edge-linux](https://github.com/n1c0la84/book4-edge-linux), which took it from Rafael Meneses' [SB4-Edge-Linux](https://github.com/rafaelmnz/SB4-Edge-Linux) (GPL-2.0-only). Tested on the 16" with Fedora 45: a print enrolled in Windows Hello worked for the login screen and sudo.

## Known issues
- During enrolment, one scan step can be counted without a finger on the sensor (a "ghost read"). Enrolment still completes and verify works. Probably a stale "finger on sensor" event from the sensor's interrupt endpoint.
- The libfprint test suite skips the `egismoc` driver test (it needs umockdev), and its metainfo validation fails. Neither affects the library.

## Credits
- n1c0la84/book4-edge-linux (14" model): sensor ID, `usb_2`, and the need for MR !547
- libfprint MR !547: SDCP v2 and the egismoc SDCP implementation
- lanlanndn/galaxybook4-fingerprint: the same approach on the x86 Book4 Pro
- Rafael Meneses (SB4-Edge-Linux) and n1c0la84: the Windows Hello import tool
