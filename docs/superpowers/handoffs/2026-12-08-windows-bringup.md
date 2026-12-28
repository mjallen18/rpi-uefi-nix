# Handoff: Windows 11 on the Pi 5 (unified firmware), then Windows drivers

Written 2026-12-08, at the end of project 4 (Bluetooth). Read all of this before you do anything.

## The ask

Install Windows 11 ARM64 on pi5 as a dual boot next to NixOS, on the unified EDK2 firmware. Then make the hardware work under Windows: install the existing driver releases where their licences allow it, and port or write drivers for the gaps. Linux on the ACPI boot must not regress. The same firmware image serves both operating systems.

This jumps ahead of the planned order. Project 5 (v3d performance and stability through the NanoKVM) and project 6 (header buses) are deferred. The user chose this.

## How to work

- Start with `superpowers:brainstorming`. This is a new project with real open decisions (below).
- Then follow spec → `superpowers:writing-plans` → `superpowers:executing-plans`, run **inline**: that is the execution method the user chose for this series.
- Keep a ledger with a `Ruling:` line for every call you make, as projects 1–4 did. Specs and plans go under `docs/superpowers/` in this flake. The project 4 spec and plan are good models.
- Firmware changes meet the same upstream-quality bar as projects 1–4.

## Access and hard rules

- **pi5:** `ssh -o IdentitiesOnly=yes -i ~/.ssh/id_ed25519 claude@10.0.1.2`, with NOPASSWD sudo.
  - pi5's `/` is tmpfs: claude's home and `/tmp` are wiped on every reboot.
  - Run Python on pi5 as `py=$(nix --extra-experimental-features "nix-command flakes" build --no-link --print-out-paths nixpkgs#python3)/bin/python3`.
- **Ask the user first, every time,** before any of these: a reboot, firmware flashing, a UEFI setting change, any disk write (partitioning, formatting, a Windows install), or a power-button press.
- **NanoKVM:** it is attached to pi5. The `nanokvm` MCP tools (`cube_screenshot`, `cube_press_keys`, `cube_type_text`, mouse) drive the console, UEFI setup and Windows Setup. Use screenshots as your evidence.
- **Disks on pi5** (checked 2026-12-08; device names move, so recheck with `lsblk` before you touch anything):
  - `sda`, 114.6 GB SanDisk, vfat labelled `WINARM`: the Windows installer USB.
  - `sdb`, 21.2 GB exFAT: the NanoKVM's virtual USB disk. Leave it alone unless the user says otherwise.
  - `nvme0n1`, 932 GiB GPT:
    - p1: 1 GiB FIRMWARE (`RPI_EFI.fd` and the variable store; never touch)
    - p2: 1 GiB ESP (systemd-boot)
    - p3: 700 GiB btrfs, the NixOS root
    - **230 GiB free at the end.** That's the natural Windows target, but where Windows goes is the user's decision.
  - `mmcblk0`, 476.9 GB microSD, one partition of unknown purpose. Don't touch it.
- **Commits:**
  - Use `--no-gpg-sign` and `-c commit.gpgsign=false`. For a rebase, put `-c commit.gpgsign=false` before the subcommand **and** pass `--no-gpg-sign`.
  - edk2 commits are authored as `mjallen18 <matt.l.jallen@gmail.com>`; kernel commits as `Matt Jallen` with the user's proton address.
  - Kernel and edk2 commits carry `Assisted-by: Claude` and **no** Signed-off-by. The user signs and pushes them; they push to GitHub with a smartcard.
  - Flake and nix-config commits end with a `Co-Authored-By: Claude …` line.
  - Never rebase pushed commits.
  - Check `git ls-remote` before pinning anything. Pushed is not the same as merged.
- **Branch guard:** a hook blocks commits while `/etc/nixos` is on `main`, even commits in `~/Projects`.
  - Before committing anywhere, run `cd /etc/nixos && git switch -q -C scratch/agent-commits origin/main` as its own Bash call, never in parallel with a commit.
  - At the end, run `git switch -q main` as its own call.
  - Never stage the user's WIP in `/etc/nixos`.
  - Gitea blocks force-pushes, so use new branch names.
- Don't run `scripts/ready-check.sh` in nix-config; say in PRs that it wasn't run.
- Subagents: no fable models. Code reviews run on Opus.
- Background jobs die between turns. Keep long work in the foreground (timeout ≤ 600000 ms).
- On the dev box (jallen-nas), point `TMPDIR` at `~/.cache/…` for big builds. `/tmp` sits on a 24 GB tmpfs that fills up and makes builds fail at random.
- Never write Wi-Fi credentials, product keys or account passwords to a repo or a transcript. The user types them.

## What's already known

- **Firmware:** pi5 runs `rpi5-unified` 78c2a0d281 from `~/Projects/edk2-platforms-unified`, built and pinned by this flake.
  - It is damian5466's port (base 313a8915f8) plus our Linux additions.
  - damian's `_HID`s are kept. See `Platform/RaspberryPi/RPi5/ACPI-CONTRACT.md` in that tree.
  - Windows drivers bind on those `_HID`s. Linux matches `PRP0001` through `_CID` plus `_DSD compatible`.
- **The ECAM setting decides which OS boots.** Setup → ACPI / Device Tree → PCI Express → ECAM Compatibility Mode must be **"Auto (NXPMX6 / AMAZON GRAVITON)"**.
  - Plain Graviton hangs Windows Setup; plain NXPMX6 breaks Linux PCIe.
  - System Table Mode must be ACPI or ACPI + Devicetree.
  - On 2026-11-11 a whole afternoon of bisecting was wasted because of a wrong saved setting. Before bisecting any boot failure, read the saved settings over the NanoKVM.
  - Settings persist across reflashes (`[[pi5-edk2-nvram-fat-readonly]]` in memory).
- **OS detection:** `ConfigTable.c` detects winload for ECAM Auto, so you can use it as the OS flag. Linux-only tables (the `TZ00` thermal SSDT, for example) were always meant to be dropped for Windows. Check what the current image does.
- **Windows hasn't been booted on the unified firmware yet.** An earlier fork booted the Windows ISO once the ECAM setting was right. A 0xA5 bugcheck from duplicate `PRP0001` `_UID 0` devices was fixed back then (907f871655 / c581cc3e6c on the old fork).
- **Our `_DSD` additions since then:**
  - BTU0: `clock-frequency`
  - BTH0: `shutdown-gpios`, `max-speed`, `local-bd-address`
  - GIO0/GIO1: `brcm,gpio-bank-widths`
  - Wi‑Fi: SD2 pin routing and SDIO2 configuration
  - The header I2C devices also carry `I2cSerialBus(0xFFFF, …)` placeholders.

  Windows should ignore unknown `_DSD` properties, but nobody has checked. Watch for a bugcheck in ACPI.sys.
- **Existing Windows drivers** (researched 2026-12-05; see `[[pi5-windows-ecosystem-2026-12-05]]` in memory):

  | Source | What it has | Licence | Notes |
  | --- | --- | --- | --- |
  | `github.com/damian5466/rpi5-windows-drivers` 0.1a | 23 KMDF drivers: rp1-ethernet, bcm2712-uart + cyw-bluetooth, rp1 i2c/spi/uart/gpio, pi5-graphics (D3D + HDMI), pi5-v3d, pi5-nvram, patched stornvme | **None** (the cyw-bluetooth directory is MS-PL) | D0 only. Test-signed: needs `bcdedit /set testsigning on` and Secure Boot off. **Don't vendor or redistribute.** The user may install the release themselves. |
  | `github.com/eggfly/rpi-windows-arm64-drivers` | wifi-cyw43455 (works on CM5, untested on Pi 5), usb-dwc2, UEFI patches | MIT repo; wifi-cyw43455 is GPL-3.0+; usb-dwc2 MIT; UEFI patches BSD-2-Clause-Patent | |
  | damian's firmware | Windows 11 26100.9539 tested: display, USB, SD, SDIO, PCIe, Ethernet, PWM | BSD-2-Clause-Patent | |

- **There is no Windows driver toolchain yet.** `~/Projects/msvc-wine` (514f8ea) is cloned but nothing has been downloaded: no MSVC, no WDK. Getting a working KMDF ARM64 build is part of this project.
- **The Linux side is documented in `docs/STATUS.md`.** It's the reference for what each device needs. Projects 1–4 found real firmware bugs: C1-versus-D0 function numbers, unprogrammed SDIO2 config, and a Buffer `_DSD` that Linux voids. Windows drivers may hit the same ones.
- **The Argon One V5 case:** under ACPI its controller (I2C 0x1a) doesn't answer, because the bus runs at 400 kHz. Fan control is inert on Linux too. That's project 6; don't fix it here unless the plan absorbs it.

## Decisions for the brainstorm (the user's)

1. **Disk layout:** use the 230 GiB free on the NVMe? Share the 1 GiB ESP (Windows Boot Manager next to systemd-boot), or give Windows its own? How should each OS get chosen at boot (the UEFI boot menu, or a systemd-boot entry chainloading `bootmgfw.efi`)?
2. **Installer:** the WINARM USB on `sda`, or an image on the NanoKVM's virtual disk? Which build, and does the user's Windows licence and account setup need them at the keyboard?
3. **Driver scope and order:** which hardware first (storage and USB are needed to install at all; then Ethernet, display, Wi‑Fi, Bluetooth, GPIO/I2C, thermal, cpufreq)? Use damian's releases as-is, or write our own clean-room drivers so they can be redistributed?
4. **Toolchain:** WDK through msvc-wine (the NuGet WDK packages), a Windows ARM64 VM (nix-config has `windows-arm-vm` and `libvirt-vms` aspects on macbook-pro-nixos and nuc-nixos), or building on the Pi itself once Windows runs? And the signing route: test-signing with Secure Boot off.
5. **Firmware changes for Windows:** dropping Linux-only tables under winload, fixing the I2C placeholders, and moving the `_DSD` patchers to per-device scope. The final review of project 4 made that last one a prerequisite before any new placeholder.

## Open items you inherit (don't redo them)

- **The user is merging:**
  - the flake's `main` (4624d87, local, unpushed);
  - kernel fixups e2719d450 and 89ce25687 on `rpi5-acpi` (they need signing);
  - nix-config #330 (the gpiochip4 udev rule) and #331 (removes the PipeWire test setup).
- **Deferred minors from project 4:**
  - `8250_bcm7271` RPI1016 `driver_data`;
  - an unused `acpi.h` include in gpio-brcmstb;
  - the report's Bluetooth row can never FAIL;
  - duplicated placeholder bytes in the firmware.
- **Before posting the btbcm BCM4345C0 patch upstream,** its commit message must name the DT boards that regress.

## Suggested first moves

1. Read the memory index entries for pi5. Read `docs/STATUS.md` and `ACPI-CONTRACT.md`. Skim the damian drivers' README and INF hardware IDs to see which `_HID`s they bind, and diff that list against the unified firmware's DSDT. Read-only.
2. Over the NanoKVM, without changing anything, read the saved UEFI settings: ECAM mode, System Table Mode, boot order. Reading them means rebooting into setup, so ask first.
3. Brainstorm the five decisions with the user, write the spec, then the plan.
