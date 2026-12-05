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
          # Runs on the Pi, so it is aarch64 even in the x86_64 set.
          inherit (set) rpi-uefi-report;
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

            # config.txt rendering against a stored expectation. After an
            # intended change, regenerate tests/config-txt.golden with the
            # command in the failure message.
            config-txt =
              let
                rendered =
                  (nixpkgs.lib.nixosSystem {
                    modules = [
                      self.nixosModules.default
                      ./tests/config-txt.nix
                      {
                        nixpkgs.hostPlatform = "aarch64-linux";
                        fileSystems."/" = {
                          device = "x";
                          fsType = "ext4";
                        };
                        system.stateVersion = "26.05";
                      }
                    ];
                  }).config.system.build.rpiConfigTxt.text;
              in
              pkgs.runCommand "config-txt-golden"
                {
                  rendered = pkgs.writeText "config.txt" rendered;
                  golden = ./tests/config-txt.golden;
                }
                ''
                  if ! diff -u "$golden" "$rendered"; then
                    echo "config.txt rendering changed. If intended, copy $rendered to tests/config-txt.golden." >&2
                    exit 1
                  fi
                  touch $out
                '';

            # The installer must leave RPI_EFI.fd writable (EDK2's FAT driver
            # refuses to write back a read-only file, so settings never
            # persist) and carry the stored NV region over each install. Runs
            # the real script against fake images.
            # The report on a machine with none of the Pi hardware (the build
            # sandbox): every check must degrade to a row, not end the run or
            # print shell errors.
            report-smoke =
              let
                report = (pkgs.callPackage ./pkgs { }).rpi-uefi-report;
              in
              pkgs.runCommand "rpi-uefi-report-smoke" { } ''
                ${report}/bin/rpi-uefi-report /nonexistent >out 2>err || true
                cat out
                if [ -s err ]; then echo "stderr:"; cat err; exit 1; fi
                grep -q ' failed$' out
                touch $out
              '';

            install-firmware-nv =
              let
                test = ./tests/install-firmware-nv.sh;
                fakeNew = pkgs.runCommand "fake-rpi-efi" { } ''
                  mkdir $out
                  bash ${test} mkimg $out/RPI_EFI.fd A N
                '';
                fakeFirmware = pkgs.runCommand "fake-raspberrypi-firmware" { } ''
                  mkdir -p $out/share/raspberrypi/boot
                  touch $out/share/raspberrypi/boot/bootcode.bin
                '';
                installer = import ./modules/installer.nix {
                  inherit pkgs;
                  firmware = fakeFirmware;
                  uefi = fakeNew;
                  configTxt = pkgs.writeText "config.txt" "";
                };
              in
              pkgs.runCommand "install-firmware-nv-test"
                {
                  BUILDER = installer;
                  NEW = "${fakeNew}/RPI_EFI.fd";
                }
                ''
                  bash ${test}
                  touch $out
                '';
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
