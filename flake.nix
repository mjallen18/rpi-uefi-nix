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

      # Check a firmware image's ACPI tables against expectation files
      # (tests/acpi/acpi_check.py).
      acpiTools =
        pkgs: with pkgs; [
          python3
          acpica-tools
          uefitool
        ];
      acpiCheck =
        pkgs: firmware: expectations:
        pkgs.runCommand "acpi-check-${firmware.name}" { nativeBuildInputs = acpiTools pkgs; } ''
          python3 ${./tests/acpi/acpi_check.py} extract ${firmware}/RPI_EFI.fd dsl
          ${lib.concatMapStringsSep "\n" (
            e: "python3 ${./tests/acpi/acpi_check.py} check dsl ${e}"
          ) expectations}
          touch $out
        '';

      # The built-in kernel changes the module adds through boot.kernelPatches
      # must apply to the kernel; a flake update that breaks them fails here,
      # before a host rebuilds.
      patchesApply =
        pkgs: kernel:
        pkgs.runCommand "acpi-kernel-patches-apply"
          {
            nativeBuildInputs = [ pkgs.patch ];
            src = kernel.src;
          }
          ''
            mkdir src
            tar -xf $src -C src --strip-components=1 --wildcards \
              '*/MAINTAINERS' '*/drivers/acpi/' '*/drivers/gpio/' '*/drivers/tty/serial/'
            ${lib.concatMapStringsSep "\n" (dir: ''
              set -- ${dir}/*.patch
              [ -e "$1" ] || { echo "no patches in ${baseNameOf dir}" >&2; exit 1; }
              for p in "$@"; do
                patch -d src -p1 --forward < "$p"
              done
            '') (import ./kernel-modules/builtin.nix kernel.version)}
            touch $out
          '';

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
          inherit (set) rpi-uefi-report rpi-uefi-vars;
          default = set.edk2-rpi5;
        }
      );

      overlays.default = final: _prev: { rpi-uefi = final.callPackage ./pkgs { }; };

      nixosModules.default = ./modules;

      nixosConfigurations.example-pi5 = examplePi5;

      checks =
        lib.recursiveUpdate
          (forAllSystems (
            pkgs:
            {
              # Evaluation only: forces the whole module and the firmware/kernel
              # module derivations without building them.
              example-pi5-eval = pkgs.writeText "example-pi5-eval" (
                builtins.unsafeDiscardStringContext examplePi5.config.system.build.toplevel.drvPath
              );

              # The kernel patches the flake ships meet the kernel's own bar:
              # scripts/checkpatch.pl --strict from the flake kernel's source,
              # no errors, warnings or checks, Signed-off-by included. Commit
              # ids (Fixes:) need a kernel git tree; dev/kernel-check.sh checks
              # those.
              kernel-patches-checkpatch =
                let
                  kernelSrc = pkgs.linuxPackages_latest.kernel.src;
                in
                pkgs.runCommand "kernel-patches-checkpatch"
                  {
                    nativeBuildInputs = [
                      pkgs.perl
                      pkgs.gnutar
                      pkgs.xz
                    ];
                  }
                  ''
                    mkdir src
                    tar -xf ${kernelSrc} -C src --strip-components=1 --wildcards '*/scripts/'
                    status=0
                    for p in ${./kernel-modules}/patches/7.4/*/*.patch; do
                      res=$(perl src/scripts/checkpatch.pl --strict --no-tree --ignore UNKNOWN_COMMIT_ID --show-types "$p" 2>&1 || true)
                      if echo "$res" | grep -q '^total: 0 errors, 0 warnings, 0 checks'; then
                        echo "PASS $(basename "$p")"
                      else
                        echo "FAIL $(basename "$p")"
                        echo "$res" | grep -E '^(ERROR|WARNING|CHECK):|^total:'
                        status=1
                      fi
                    done
                    [ "$status" = 0 ] && touch $out
                  '';

              acpi-kernel-patches-apply = patchesApply pkgs pkgs.linuxPackages_latest.kernel;

              # rpi-uefi-vars against a synthetic variable store.
              rpi-uefi-vars-unit =
                pkgs.runCommand "rpi-uefi-vars-unit" { nativeBuildInputs = [ pkgs.python3 ]; }
                  ''
                    cp -r ${./pkgs} pkgs
                    cp -r ${./tests} tests
                    python3 -I tests/test_rpi_uefi_vars.py
                    touch $out
                  '';

              # The ACPI table checker itself, against an iasl-compiled fixture.
              acpi-check-unit =
                pkgs.runCommand "acpi-check-unit"
                  {
                    nativeBuildInputs = [
                      pkgs.python3
                      pkgs.acpica-tools
                    ];
                  }
                  ''
                    python3 ${./tests/acpi}/test_acpi_check.py
                    touch $out
                  '';

              # The pinned Pi 5 firmware's ACPI tables serve both OSes: the
              # unified Linux+Windows expectations, and damian's Windows contract
              # unchanged. (tests/acpi/current.json records the Linux contract of
              # the firmware before the move; unified.json was derived from it.)
              acpi-unified = acpiCheck pkgs self.packages.${pkgs.stdenv.hostPlatform.system}.edk2-rpi5 [
                ./tests/acpi/unified.json
                ./tests/acpi/damian-baseline.json
              ];

              # The 4 MiB layout the installer's variable-store carry-over needs.
              firmware-layout = pkgs.runCommand "firmware-layout" { nativeBuildInputs = [ pkgs.python3 ]; } ''
                python3 ${./tests/layout_check.py} ${
                  self.packages.${pkgs.stdenv.hostPlatform.system}.edk2-rpi5
                }/RPI_EFI.fd
                touch $out
              '';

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
            }
            # The same for the previous release, which hosts on an older
            # nixpkgs still run. Gone once nixpkgs drops that kernel.
            // lib.optionalAttrs (builtins.tryEval pkgs.linuxPackages_7_3.kernel.version).success {
              acpi-kernel-patches-apply-7_3 = patchesApply pkgs pkgs.linuxPackages_7_3.kernel;
            }
          ))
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

            aarch64-linux.acpi-kernel-modules-7_3 =
              let
                pkgs = nixpkgs.legacyPackages.aarch64-linux;
              in
              pkgs.linkFarmFromDrvs "acpi-kernel-modules-7_3" (import ./kernel-modules pkgs.linuxPackages_7_3);

            # On an ACPI boot brcmfmac names the Wi-Fi files after DMI; in the
            # system's firmware tree those names must give Raspberry Pi's own
            # Pi 5 firmware, NVRAM and CLM blob, not the generic fallbacks.
            aarch64-linux.brcmfmac-dmi-aliases =
              let
                pkgs = nixpkgs.legacyPackages.aarch64-linux;
                system = examplePi5.extendModules {
                  modules = [ { hardware.enableRedistributableFirmware = true; } ];
                };
              in
              pkgs.runCommand "brcmfmac-dmi-aliases-check" { } ''
                fw=${system.config.hardware.firmware}/lib/firmware/brcm
                want=${pkgs.raspberrypiWirelessFirmware}/lib/firmware/brcm
                for ext in txt bin clm_blob; do
                  alias="$fw/brcmfmac43455-sdio.Raspberry Pi Foundation-Raspberry Pi 5 Model B.$ext"
                  cmp "$alias" "$want/brcmfmac43455-sdio.raspberrypi,5-model-b.$ext"
                  echo "PASS $ext"
                done
                touch $out
              '';
          };

      # The environment dev/kernel-check.sh builds the rpi5-acpi kernel series
      # in: an arm64 toolchain (cross on x86_64), sparse, and the kernel's
      # build dependencies.
      devShells = forAllSystems (pkgs: {
        kernel = pkgs.mkShell {
          packages = with pkgs; [
            (targetPkgs pkgs).stdenv.cc
            sparse
            gnumake
            flex
            bison
            bc
            perl
            python3
            openssl
            elfutils
            pkg-config
            ncurses
            # KUnit runs the series' tests in an arm64 VM.
            qemu
          ];
          CROSS_COMPILE = (targetPkgs pkgs).stdenv.cc.targetPrefix;
        };
      });

      # nix run .#acpi-check -- {extract <fd> <dir> | check <dir> <json> | dump <dir>}
      apps = forAllSystems (pkgs: {
        acpi-check = {
          type = "app";
          program = toString (
            pkgs.writeShellScript "acpi-check" ''
              export PATH=${lib.makeBinPath (acpiTools pkgs)}:$PATH
              exec python3 ${./tests/acpi/acpi_check.py} "$@"
            ''
          );
        };
      });

      formatter = forAllSystems (pkgs: pkgs.nixfmt-tree);
    };
}
