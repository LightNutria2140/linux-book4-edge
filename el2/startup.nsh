@echo -off
# book4e-el2: EL2/KVM loader for the Galaxy Book4 Edge 16 (see el2/README.md)
# Runs from \EFI\el2\ on the EFI partition that also holds \tcblaunch.exe,
# \firmware\ (DSP firmware for qebspil) and \EFI\fedora\grubaa64.efi.
set EL2FS ""
for %i run (0 15)
  if exist fs%i:\EFI\el2\el2-target.txt then
    set EL2FS fs%i:
  endif
endfor
if "%EL2FS%" == "" then
  echo "EL2: no EFI partition with \EFI\el2\el2-target.txt found"
  exit
endif
%EL2FS%
if exist \EFI\el2\qebspilaa64.efi then
  echo "EL2: loading qebspil (starts ADSP/CDSP from \firmware)"
  load \EFI\el2\qebspilaa64.efi
endif
echo "EL2: loading slbounce (uses \tcblaunch.exe)"
load \EFI\el2\slbounce.efi
echo "EL2: starting GRUB - pick the Fedora EL2 (KVM) entry"
\EFI\fedora\grubaa64.efi
