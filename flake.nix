{
  description = "EDK2 UEFI firmware for Raspberry Pi 4/5, and a NixOS module to boot through it";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      inherit (nixpkgs) lib;
      systems = [
        "aarch64-linux"
        "x86_64-linux"
      ];
      forAllSystems = f: lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

      # The firmware runs on aarch64: build natively there, cross-compile
      # everywhere else.
      targetPkgs =
        pkgs: if pkgs.stdenv.hostPlatform.isAarch64 then pkgs else pkgs.pkgsCross.aarch64-multiplatform;

      # A minimal Pi 5 configuration, used to check that the module evaluates.
      examplePi5 = nixpkgs.lib.nixosSystem {
        modules = [
          self.nixosModules.default
          {
            nixpkgs.hostPlatform = "aarch64-linux";
            hardware.rpi-uefi = {
              enable = true;
              model = "5";
              acpi.enable = true;
            };
            boot.kernelPackages = nixpkgs.legacyPackages.aarch64-linux.linuxPackages_latest;
            fileSystems."/" = {
              device = "/dev/disk/by-label/nixos";
              fsType = "ext4";
            };
            fileSystems."/boot" = {
              device = "/dev/disk/by-label/ESP";
              fsType = "vfat";
            };
            system.stateVersion = "26.05";
          }
        ];
      };
    in
    {
      packages = forAllSystems (
        pkgs:
        let
          set = (targetPkgs pkgs).callPackage ./pkgs { };
        in
        {
          inherit (set) edk2-rpi4 edk2-rpi5 raspberrypi-firmware;
          default = set.edk2-rpi5;
        }
      );

      overlays.default = final: _prev: { rpi-uefi = final.callPackage ./pkgs { }; };

      nixosModules.default = ./modules;

      nixosConfigurations.example-pi5 = examplePi5;

      checks =
        lib.recursiveUpdate
          (forAllSystems (pkgs: {
            # Evaluation only: forces the whole module and the firmware/kernel
            # module derivations without building them.
            example-pi5-eval = pkgs.writeText "example-pi5-eval" (
              builtins.unsafeDiscardStringContext examplePi5.config.system.build.toplevel.drvPath
            );
          }))
          {
            # The ACPI module patches break when mainline changes those drivers;
            # build them against the newest kernel so a flake update catches it.
            # aarch64 only: on x86_64 run
            #   nix build .#checks.aarch64-linux.acpi-kernel-modules
            # with an aarch64 builder.
            aarch64-linux.acpi-kernel-modules =
              let
                pkgs = nixpkgs.legacyPackages.aarch64-linux;
              in
              pkgs.linkFarmFromDrvs "acpi-kernel-modules" (import ./kernel-modules pkgs.linuxPackages_latest);
          };

      formatter = forAllSystems (pkgs: pkgs.nixfmt-tree);
    };
}
