# KVM (EL2) on the Galaxy Book4 Edge 16"

By default Linux starts at EL1 on this laptop, because Qualcomm's hypervisor (Gunyah) owns EL2:

    CPU: All CPU(s) started at EL1
    kvm [1]: HYP mode not available

[slbounce](https://github.com/TravMurav/slbounce) uses Microsoft's signed `tcblaunch.exe` (Secure Launch) to hand EL2 to Linux. [qebspil](https://github.com/stephan-gh/qebspil) starts the audio and compute DSPs before that, because Linux can't start them itself at EL2. With both, KVM works:

    CPU: All CPU(s) started at EL2
    kvm [1]: VHE mode initialized successfully
    remoteproc remoteproc0: remote processor adsp is now attached
    remoteproc remoteproc1: remote processor cdsp is now attached

Tested on 2026-12-09 with this tree's kernel (7.2), slbounce c090a8c and qebspil 8e4d9e6, on Fedora 45. The installer also supports other distributions that boot with GRUB (Debian, Ubuntu, Arch, openSUSE); on those only its file layout was tested, not a real boot.

## What works at EL2
| | |
|---|---|
| KVM (`/dev/kvm`, VHE, nested virtualization trap handlers) | yes |
| ADSP / CDSP (via qebspil) | attached |
| Charging, battery, EC (samsung-galaxybook-ec) | yes |
| USB-C PD and DisplayPort alt mode (samsung-emuec) | yes |
| Wi-Fi | yes |
| Sound card | no, but it fails the same way at EL1 on the 16" |

Known from the 14" model (not yet seen on the 16"): hibernation is broken, and there was one unexplained reset after 48 h of uptime.

## Requirements
- **Secure Boot off.**
- **This tree's kernel**, which has remoteproc attach support (qcom_q6v5_pas `.attach`).
- **The EL2 device tree:** this file plus upstream's `x1-el2.dtso`:

      make qcom/x1e80100-samsung-galaxy-book4-edge-16-el2.dtb

  It enables the PCIe SMMU and the APSS watchdog, disables the GPU zap shader (slbounce only switches to EL2 when it is disabled) and the Gunyah watchdog, and marks the DSPs `qcom,broken-reset` (qebspil only starts those). For an already built dtb without labels, use `x1e80100-samsung-galaxy-book4-edge-16-el2-paths.dtsi` instead (instructions inside).
- **Kernel option `id_aa64mmfr0.ecv=1`.** The firmware resets on CNTPOFF_EL2 access otherwise. install-el2.sh adds it.
- **`tcblaunch.exe`:** Microsoft's file, not included here. Newer builds dropped the error handling slbounce relies on.
  - Works here: **10.0.26100.4351**. Get it from a 24H2 26100.4351 arm64 image, for example with UUP dump: download `professional_*.esd`, then run `wimextract <esd> 3 /Windows/System32/tcblaunch.exe`.
  - Untested: 10.0.26100.9974, the version Windows 11 IoT LTSC ships now.
  - Test any copy first: boot an EFI shell, run `sltest.efi tcblaunch.exe`, and look for a green line across the top.
- **A UEFI shell:** the installer finds it in your distribution's package (Fedora: `edk2-shell-aa64`, Debian/Ubuntu: `efi-shell-aa64`, Arch: `edk2-shell`), or put `Shell.efi` in `el2/files/`.
- **GRUB** as the boot loader. systemd-boot isn't supported.
- **DSP firmware as plain, uncompressed files:**
  - `qcom/x1e80100/SAMSUNG/galaxy-book4-edge/{qcadsp8380.mbn,adsp_dtbs.elf,qccdsp8380.mbn,cdsp_dtbs.elf}`
  - from your `/lib/firmware`, or from Windows.

## Build slbounce and qebspil (on the laptop)
    git clone --recursive https://github.com/TravMurav/slbounce && make -C slbounce CROSS_COMPILE=
    git clone --recursive https://github.com/stephan-gh/qebspil && make -C qebspil CROSS_COMPILE=
No patches are needed. Outputs: `slbounce/out/{slbounce,sltest}.efi` and `qebspil/out/qebspilaa64.efi`.

## Install (one boot drive, no extra USB stick)
Put everything into `el2/files/` (ignored by git):

    files/slbounce.efi  files/qebspilaa64.efi  files/tcblaunch.exe  [files/Shell.efi]
    files/firmware/qcom/x1e80100/SAMSUNG/galaxy-book4-edge/{qcadsp8380.mbn,adsp_dtbs.elf,qccdsp8380.mbn,cdsp_dtbs.elf}

Then, from the installed system:

    sudo EL2_DTB=arch/arm64/boot/dts/qcom/x1e80100-samsung-galaxy-book4-edge-16-el2.dtb bash el2/install-el2.sh

It finds the rest by itself and prints what it found before copying anything:
- the EFI partition (`/boot/efi` or `/efi`)
- your distribution's GRUB on it (`\EFI\<distro>\grubaa64.efi`)
- the GRUB config (on the EFI partition, `/boot/grub2` or `/boot/grub`)
- the kernel and initramfs: `vmlinuz-<version>` with `initramfs-<version>.img` (Fedora, Arch), `initrd.img-<version>` (Debian, Ubuntu) or `initrd-<version>` (openSUSE)
- how GRUB reaches them: a separate `/boot`, `/boot` on the root filesystem, or a btrfs subvolume

If it stops with "grubaa64.efi is not …", the GRUB on the EFI partition is older than the installed GRUB package (this happens when the EFI partition was not mounted during a GRUB update). Add `UPDATE_GRUB=1` to put the packaged one there; the old one is kept as `grubaa64.efi.before-el2`.

**Run it again after every new kernel** (the EL2 entry names the kernel version; set `KVER` if you are not running the new kernel yet) and after GRUB updates (it refreshes the GRUB modules so they match).

What it adds:
- **EFI partition:**
  - `\EFI\el2\`: the shell, slbounce, qebspil, `startup.nsh` and a marker file
  - `\el2boot.nsh`: the same script at the root. GRUB starts the shell with this name; a shell started by GRUB can't find `startup.nsh` next to itself, but finds `el2boot.nsh` on its search path
  - `\tcblaunch.exe` (slbounce looks for it at the root)
  - `\firmware\...` (qebspil looks there)
- **Next to the kernel:** the EL2 dtb.
- **GRUB modules, only if needed:** Fedora's signed GRUB has no `chainloader` built in, and no modules it can load, so `chainloader` fails. Then the script copies `/usr/lib/grub/arm64-efi` to `\EFI\fedora\arm64-efi\` (and `\EFI\BOOT\`), but only if the GRUB on the EFI partition is the same build as the installed package (see `UPDATE_GRUB=1` above). GRUB installed with `grub-install` (Debian, Ubuntu, Arch, openSUSE) already loads its modules from `/boot/grub/arm64-efi`, so nothing is copied there.
- **GRUB:** `custom.cfg` next to the grub.cfg that GRUB loads, with two entries. grub.cfg itself is not regenerated, and the default entry is not changed.

It refuses to overwrite files it did not write. `sudo bash el2/install-el2.sh remove` undoes it. Everything it detects can be overridden (ESP, BOOT, KVER, KERNEL, INITRD, CMDLINE, GRUB_DIR, NAME, SRC, DTB), so the script can also target another drive (see the script header).

## Boot
1. In GRUB, pick **EL2 / KVM: load qebspil + slbounce**.
2. The shell starts by itself after a 5-second countdown. It runs `el2boot.nsh`, which finds the EFI partition, loads qebspil, then slbounce, and starts GRUB again.
3. Pick **<your distribution> EL2 (KVM)**.
4. Check:

       journalctl -k -b | grep -E "started at EL|VHE|attached"; ls -l /dev/kvm

Don't pick the EL2 entry without step 1: without slbounce it boots at EL1 with the EL2 dtb, which may hang. A normal boot is unaffected.

If the shell stops at a `Shell>` prompt, type `el2boot`.

If qebspil causes trouble, delete `\EFI\el2\qebspilaa64.efi`. EL2 still works; only the DSPs stay off.

## Credits
- slbounce by Nikita Travkin (TravMurav)
- qebspil and the X1E EL2 work by Stephan Gerhold
- 14" EL2 setup notes: n1c0la84/book4-edge-linux
