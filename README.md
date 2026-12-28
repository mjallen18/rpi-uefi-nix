# rpi-uefi-nix

EDK2 UEFI firmware (`RPI_EFI.fd`) for the Raspberry Pi 4 and 5, built from
source, plus a NixOS module that boots a Pi through it with systemd-boot.

- **Pi 5**: built from the `mjallen18/{edk2,edk2-platforms,edk2-non-osi}`
  forks: persistent NVRAM, ACPI with RP1 Ethernet/USB/SDIO, I2C/GPIO,
  watchdog, thermal, a mailbox CPU-clock node.
- **Pi 4**: the same `mjallen18/edk2`, with `edk2-platforms` from the fork
  (upstream plus an `ArmMonitorLib` mapping) and upstream `edk2-non-osi`.

What works and what doesn't, per board and boot mode: [docs/STATUS.md](docs/STATUS.md).

## Packages

| Output | What |
| --- | --- |
| `edk2-rpi5` (`default`) | `RPI_EFI.fd` for the Pi 5 |
| `edk2-rpi4` | `RPI_EFI.fd` for the Pi 4 |
| `raspberrypi-firmware` | VideoCore boot files, DTBs and overlays |
| `rpi-uefi-report` | Checks a running board against docs/STATUS.md (installed by the module) |

They're available for `aarch64-linux` (native) and `x86_64-linux`
(cross-compiled, about 2 minutes each):

```sh
nix build github:mjallen18/rpi-uefi-nix#edk2-rpi5
```

Builds are reproducible: rebuilding a pin gives a bit-identical
`RPI_EFI.fd`, so an image can be compared with the one a board runs. (The
Pi 5 RTC library's "earliest valid time" is pinned to the edk2-platforms
commit time instead of the build time; see `buildEpoch` in
`pkgs/sources.nix`.)

The package set takes overrides, e.g.
`edk2-rpi5.override { systemTableMode = 1; buildType = "DEBUG"; }`.
Pins live in `pkgs/sources.nix`. `overlays.default` adds the set as
`pkgs.rpi-uefi`.

## NixOS module

```nix
{
  inputs.rpi-uefi.url = "github:mjallen18/rpi-uefi-nix";

  outputs = { nixpkgs, rpi-uefi, ... }: {
    nixosConfigurations.pi5 = nixpkgs.lib.nixosSystem {
      modules = [
        rpi-uefi.nixosModules.default
        ({ pkgs, ... }: {
          nixpkgs.hostPlatform = "aarch64-linux";
          hardware.rpi-uefi = {
            enable = true;
            model = "5";
            acpi.enable = true;       # Pi 5 only, see below
            dtParams.pciex1_gen = 3;  # dtparam=pciex1_gen=3
            configTxt.all.enable_uart = true;
          };
          boot.kernelPackages = pkgs.linuxPackages_latest;
          # ...
        })
      ];
    };
  };
}
```

On every bootloader install, systemd-boot's `extraInstallCommands` fills
`hardware.rpi-uefi.firmwarePath` (default `/boot/firmware`, the FAT partition
the Pi's boot ROM reads; it may also be the ESP) with the VideoCore files, the
generated `config.txt` and `RPI_EFI.fd`. The install:

- installs `RPI_EFI.fd` writable. A read-only copy, as `cp -a` from the store
  would make it, gets the FAT read-only attribute, and EDK2 silently stops
  saving UEFI settings.
- copies the stored UEFI variables (the NV region at `0x3b0000`) from the old
  image into the new one, so a rebuild keeps your firmware settings. To reset
  them, delete `RPI_EFI.fd` and run `nixos-rebuild boot` again.
- keeps the previous image as `RPI_EFI.fd.prev` whenever the firmware code
  changes. To recover from a bad build, rename it back from another machine.

`config.system.build.rpiFirmware` contains the firmware partition's contents,
e.g. for building an SD image. `config.system.build.rpiFirmwareInstaller` is
the install script, for other bootloaders.

### Options (`hardware.rpi-uefi.*`)

| Option | Default | |
| --- | --- | --- |
| `enable` | `false` | |
| `model` | — | `"4"` or `"5"` |
| `systemTableMode` | `1` on Pi 5, else `null` | 0 = ACPI, 1 = ACPI + DT, 2 = DT. Only applies to a fresh variable store. |
| `package` | `edk2-rpi${model}` | Provides `RPI_EFI.fd` |
| `firmwarePackage` | `raspberrypi-firmware` | |
| `firmwarePath` | `/boot/firmware` | |
| `configTxt.<section>.<key>` | UEFI essentials in `all` | bool → 1/0 |
| `dtParams`, `dtOverlays` | `{ }`, `[ ]` | Rendered into `[all]` |
| `extraConfig` | `""` | Appended to `config.txt` |
| `acpi.enable` | `false` | Pi 5 ACPI boot, see below |
| `acpi.renameEthernet` | `true` | Name the RP1 NIC `end0` as on DT boots |

### Pi 5 ACPI boot (`acpi.enable`)

Boots with `acpi=force` using the firmware's ACPI tables. The devicetree the
VideoCore firmware hands over describes RP1 with downstream bindings, which
mainline drivers don't bind to. Mainline lacks ACPI support in a few drivers,
so the module adds out-of-tree builds of them. They install under `updates/`
and need no kernel rebuild, apart from one small patch to the ACPI core (see
below):

| Module | Gives you |
| --- | --- |
| `macb` (patched) | RP1 Gigabit Ethernet |
| `pinctrl-rp1` (patched) | Header GPIO + GPIO interrupts |
| `v3d` (patched) | GPU render node |
| `raspberrypi-acpi` (new) | Takes the firmware mailbox over from UEFI; serves the RTC (`acpi-tad`) |
| `raspberrypi-acpi-cpufreq` (new) | CPU frequency scaling through `raspberrypi-acpi` |

So that the RTC probes after the mailbox driver, the kernel needs to honour
`_DEP` on the mailbox device. That is a one-line change to `drivers/acpi/scan.c`
(`kernel-modules/acpi-scan/`), which the module adds through
`boot.kernelPatches`, so the kernel is rebuilt.

The patches (`kernel-modules/`) target the current mainline kernel. They are
tested against nixpkgs `linuxPackages_latest` (7.3) and may need a refresh
when the kernel moves.

Known gaps under ACPI: no MSI (PCIe uses INTx), no Bluetooth, no HDMI audio /
display engine beyond the firmware framebuffer.

For a **devicetree** boot instead, leave `acpi.enable` off, set
`systemTableMode = 2` (or pick it in the firmware menu), and point
`hardware.deviceTree.name` at the kernel's own
`broadcom/bcm2712-rpi-5-b.dtb` so systemd-boot loads it.

## Checks

- `example-pi5-eval` (every system) evaluates `nixosConfigurations.example-pi5`,
  a minimal Pi 5 ACPI configuration.
- `report-smoke` (every system) runs `rpi-uefi-report` in the build sandbox,
  where none of the hardware exists: every check must still print a row
  without shell errors.
- `install-firmware-nv` (every system) runs the real installer against fake
  images: fresh install, NV-region carry-over, `.prev` handling, and refusal
  to splice a size-mismatched or header-less file.
- `acpi-kernel-modules` (aarch64-linux) builds the four ACPI modules against
  nixpkgs `linuxPackages_latest`, so a `nix flake update` that breaks a patch
  fails here. On x86_64, `nix flake check` skips it; run
  `nix build .#checks.aarch64-linux.acpi-kernel-modules` with an aarch64
  builder or binfmt.

`nix fmt` formats the code.
