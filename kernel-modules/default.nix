# Out-of-tree modules for the Pi 5 ACPI boot, built for one kernel package set.
# They bind to ACPI nodes defined by the edk2-platforms fork (ETH0, GPI0, V3D0,
# MBX0, BTH0), so they are versioned with the firmware.
kernelPackages:
map (f: kernelPackages.callPackage f { }) [
  ./macb-acpi.nix
  ./pinctrl-rp1-acpi.nix
  ./v3d-acpi.nix
  ./raspberrypi-acpi.nix
  ./bluetooth-acpi.nix
]
