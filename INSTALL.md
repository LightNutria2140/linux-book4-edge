# Installing Linux on the Galaxy Book4 Edge 16"

This guide uses Windows and WSL (Ubuntu) on the laptop itself to prepare
everything: the firmware is copied from your own Windows installation (it
cannot be shared publicly), and the kernel, modules and device tree are built
from this repository. Then you install Ubuntu or Fedora and run one script.

> **Status:** the scripts are new. Kernel, firmware and device trees are the
> same as on the developer's working setup, but this guide has not yet been
> tested end-to-end on a fresh install. Please report problems in the issues.

## What you need

- The laptop with Windows still installed (for the firmware).
- About 30 GB free on C: for WSL and the build, and space for Linux: either
  shrink the Windows partition or use an external USB drive.
- One USB stick for the installer, and a second small one (or any FAT32 stick)
  for the device tree and the prepared files.
- The ARM64 (aarch64) installer image of Ubuntu or Fedora.

## 1. Prepare Windows

1. **Back up** anything important.
2. **Save your BitLocker recovery key** (https://aka.ms/myrecoverykey or
   Settings > Privacy & security > Device encryption). Turning off Secure Boot
   makes Windows ask for it on the next start.
3. If Linux goes on the internal drive: Disk Management > right-click C: >
   *Shrink Volume*, and leave the space unallocated.

## 2. Build everything in WSL

Open PowerShell **as administrator**:

```powershell
wsl --install -d Ubuntu
```

Restart if asked, open *Ubuntu* from the Start menu and create a user. Then, in
Ubuntu:

```bash
sudo apt update && sudo apt install -y git
git clone --depth 1 -b book4e-16 https://github.com/LightNutria2140/linux-book4-edge.git ~/linux-book4-edge
cd ~/linux-book4-edge
./install/wsl-prepare.sh
```

The script installs the build tools, copies the firmware out of
`C:\Windows\System32\DriverStore` (read only), builds the kernel (this takes
a while) and writes everything to `C:\book4e-linux\<kernel version>\`:

| File | What it is |
|---|---|
| `boot/vmlinuz-*`, `boot/config-*`, `boot/System.map-*` | the kernel |
| `boot/x1e80100-samsung-galaxy-book4-edge-16.dtb` | device tree (camera included) |
| `modules-*.tar.gz` | kernel modules (charging, EC, camera fixes included) |
| `firmware-book4e16.tar.gz` | firmware from your Windows (DSPs, GPU, ...) |
| `install-on-laptop.sh` | installs all of the above from Linux |
| `camera/` | libcamera patches and settings (optional) |

Copy that whole folder to the second USB stick, and also copy
`boot/x1e80100-samsung-galaxy-book4-edge-16.dtb` to the **root** of that stick.

Only the firmware is needed? `./install/wsl-prepare.sh --firmware-only`.

## 3. Write the installer USB

Write the Ubuntu or Fedora ARM64 image to the first stick, for example with
Rufus (ARM64 build) or Fedora Media Writer.

## 4. Firmware settings

Restart and press **F2** at the Samsung logo to open the BIOS (keys can differ
between models). Turn off **Secure Boot** (the kernel built here is not signed).
Save and exit. **F10** at the logo usually opens the boot menu.

## 5. Boot and install Linux

1. Plug in both sticks and boot the installer stick from the boot menu.
2. In the GRUB menu, select the entry to start the installer and press **e**.
3. At the end of the line starting with `linux`, add:
   ```
   clk_ignore_unused pd_ignore_unused arm64.nopauth efi=noruntime
   ```
4. Add these two lines below it (they find the device tree on the second stick):
   ```
   search --no-floppy --file --set=dtb /x1e80100-samsung-galaxy-book4-edge-16.dtb
   devicetree ($dtb)/x1e80100-samsung-galaxy-book4-edge-16.dtb
   ```
5. Press **Ctrl+X** (or F10) to boot.
6. Install as usual (alongside Windows, into the free space or onto the USB
   drive). If the internal keyboard or touchpad do not work in the installer,
   use a USB keyboard and mouse; the distro's own kernel lacks some fixes.

## 6. First boot and installing the prepared files

1. Keep the second stick plugged in. In the GRUB menu of the installed system,
   press **e** on its entry and make the same changes as in step 5.
2. Log in, open a terminal, go to the copied folder on the stick and run:
   ```bash
   sudo ./install-on-laptop.sh
   ```
   It installs the firmware, kernel, modules and device tree, builds an
   initramfs and prints a GRUB entry. It does not change the bootloader.
3. Add the printed entry and update GRUB:
   ```bash
   sudo sh -c "cat /root/book4e16-grub-entry.cfg >> /etc/grub.d/40_custom"
   sudo update-grub                                  # Ubuntu
   sudo grub2-mkconfig -o /boot/grub2/grub.cfg       # Fedora
   ```
4. Reboot and choose **Linux ... (Galaxy Book4 Edge 16")**. The sticks are no
   longer needed. To make it the default, set `GRUB_DEFAULT` in
   `/etc/default/grub` to that entry's name and update GRUB again.

## 7. Camera (optional)

The device tree and kernel already support the camera, and the install script
sets the `ov02c10 alt_pll=1` option. For a picture you also need a patched
libcamera: follow `camera/README.md`.

## Updating

In WSL: `cd ~/linux-book4-edge && git pull && ./install/wsl-prepare.sh`, then
run `install-on-laptop.sh` from the new folder. If the kernel version is the
same, the GRUB entry stays valid.

## Removing it

```bash
KVER=7.2.0-book4e16      # the version you installed
sudo rm -rf /boot/vmlinuz-$KVER /boot/System.map-$KVER /boot/config-$KVER \
    /boot/dtb-$KVER /boot/initramfs-$KVER.img /boot/initrd.img-$KVER \
    /usr/lib/modules/$KVER /etc/modprobe.d/ov02c10-book4e16.conf
```

Then remove the entry from `/etc/grub.d/40_custom` and update GRUB.
