# The built-in half of the rpi5-acpi series: changes to code the pi5 kernel
# builds in (=y), which ship as boot.kernelPatches rather than as modules.
# The flake's acpi-kernel-patches-apply check applies them to its kernel.
# Takes the kernel version the patches are for.
version:
map (dir: import ./series.nix version + "/${dir}") [
  "acpi-scan"
  "gpio-brcmstb"
  "8250-bcm7271"
]
