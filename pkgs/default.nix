# The package set. Call with any nixpkgs instance: natively on aarch64-linux,
# or a pkgsCross.aarch64-multiplatform set to build the firmware on x86_64.
{ lib, newScope }:
lib.makeScope newScope (self: {
  sources = self.callPackage ./sources.nix { };

  edk2-rpi4 = self.callPackage ./edk2-rpi.nix { model = "4"; };
  edk2-rpi5 = self.callPackage ./edk2-rpi.nix { model = "5"; };

  raspberrypi-firmware = self.callPackage ./raspberrypi-firmware.nix { };

  rpi-uefi-report = self.callPackage ./rpi-uefi-report.nix { };

  rpi-uefi-vars = self.callPackage ./rpi-uefi-vars.nix { };

  brcmfmac-dmi-aliases = self.callPackage ./brcmfmac-dmi-aliases.nix { };
})
