# KVM (EL2) on the Galaxy Book4 Edge 16"

By default Linux starts at EL1 on this laptop, because Qualcomm's hypervisor (Gunyah) owns EL2:

    CPU: All CPU(s) started at EL1
    kvm [1]: HYP mode not available

[slbounce](https://github.com/TravMurav/slbounce) uses Microsoft's signed `tcblaunch.exe` (Secure Launch) to hand EL2 to Linux. [qebspil](https://github.com/stephan-gh/qebspil) starts the audio and compute DSPs before that, because Linux can't start them itself at EL2. With both, KVM works:

    CPU: All CPU(s) started at EL2
    kvm [1]: VHE mode initialized successfully
    remoteproc remoteproc0: remote processor adsp is now attached
    remoteproc remoteproc1: remote processor cdsp is now attached

Tested on 2026-12-09 with this tree's kernel (7.2), slbounce c090a8c and qebspil 8e4d9e6.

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
- **A UEFI shell:** Fedora's `edk2-shell-aa64` package (`/usr/share/edk2/aarch64/Shell.efi`).
- **DSP firmware as plain, uncompressed files:**
  - `qcom/x1e80100/SAMSUNG/galaxy-book4-edge/{qcadsp8380.mbn,adsp_dtbs.elf,qccdsp8380.mbn,cdsp_dtbs.elf}`
  - from your `/lib/firmware`, or from Windows.

## Build slbounce and qebspil (on the laptop)
    git clone --recursive https://github.com/TravMurav/slbounce && make -C slbounce CROSS_COMPILE=
    git clone --recursive https://github.com/stephan-gh/qebspil && make -C qebspil CROSS_COMPILE=
No patches are needed. Outputs: `slbounce/out/{slbounce,sltest}.efi` and `qebspil/out/qebspilaa64.efi`.

## Install (one boot drive, no extra USB stick)
Put everything into `el2/files/` (ignored by git):

    files/Shell.efi  files/slbounce.efi  files/qebspilaa64.efi  files/tcblaunch.exe
    files/firmware/qcom/x1e80100/SAMSUNG/galaxy-book4-edge/{qcadsp8380.mbn,adsp_dtbs.elf,qccdsp8380.mbn,cdsp_dtbs.elf}

Then, from the installed system (it needs a separate /boot partition and GRUB):

    sudo EL2_DTB=arch/arm64/boot/dts/qcom/x1e80100-samsung-galaxy-book4-edge-16-el2.dtb bash el2/install-el2.sh

What it adds:
- **EFI partition:**
  - `\EFI\el2\`: the shell, slbounce, qebspil, `startup.nsh` and a marker file
  - `\tcblaunch.exe` (slbounce looks for it at the root)
  - `\firmware\...` (qebspil looks there)
- **/boot:** the EL2 dtb.
- **GRUB:** `custom.cfg` next to the grub.cfg that GRUB loads, with two entries. grub.cfg itself is not regenerated, and the default entry is not changed.

It refuses to overwrite files it did not write. `sudo bash el2/install-el2.sh remove` undoes it. ESP, BOOT, KVER, CMDLINE, SRC and DTB can be overridden, so the script can also target another drive (see the script header).

## Boot
1. In GRUB, pick **EL2 / KVM: load qebspil + slbounce**.
2. The shell runs `startup.nsh`. It finds the EFI partition, loads qebspil, then slbounce, and starts GRUB again.
3. Pick **Fedora EL2 (KVM)**.
4. Check:

       journalctl -k -b | grep -E "started at EL|VHE|attached"; ls -l /dev/kvm

Don't pick the EL2 entry without step 1: without slbounce it boots at EL1 with the EL2 dtb, which may hang. A normal boot is unaffected.

If the shell stops at a `Shell>` prompt, type `fs0:\EFI\el2\startup.nsh`, trying fs1:, fs2: and so on.

If qebspil causes trouble, delete `\EFI\el2\qebspilaa64.efi`. EL2 still works; only the DSPs stay off.

## Credits
- slbounce by Nikita Travkin (TravMurav)
- qebspil and the X1E EL2 work by Stephan Gerhold
- 14" EL2 setup notes: n1c0la84/book4-edge-linux
