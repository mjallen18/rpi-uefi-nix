# The built-in half of the rpi5-acpi series: changes to code the pi5 kernel
# builds in (=y), which ship as boot.kernelPatches rather than as modules.
# The flake's acpi-kernel-patches-apply check applies them to its kernel.
[
  ./acpi-scan
  ./gpio-brcmstb
  ./8250-bcm7271
]
