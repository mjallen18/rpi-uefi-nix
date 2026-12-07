# Wi-Fi on the ACPI boot: SDIO2 host setup in firmware (Pi 5)

Agreed 2026-12-07. Third of five Linux-compatibility projects (after the
macb/pinctrl-rp1/v3d series and the mailbox owner; then Bluetooth, the header
buses; Windows later).

## Intent

On an ACPI boot of the unified firmware the on-board CYW43455 Wi-Fi is dead.
Linux binds the Wi-Fi SDIO host (`SDC1`, `BRCM5D12:01`, driver `sdhci-acpi`
through the Bay Trail `_CID` `80860F16`) as `mmc1`, and every command times
out: "Timeout waiting for hardware cmd interrupt", with the register dump's
Present State at `0x00af0001` (CMD line and DAT0 low, command inhibit stuck).

The firmware already does half of the board setup. `RpiPlatformDxe`'s
`Peripherals.c` routes GPIO30–35 to SD2 (through `Bcm2712GpioLib`, which
handles both the C1 and the D0 register layouts) and drives WL_ON (GPIO28)
high. What it no longer does is program the SDIO2 host's configuration block
(`BCM2712_BRCMSTB_SDIO2_CFG_BASE`). mjallen18's earlier firmware
(`c581cc3e6c`, `InitWifiSdioHost`) did, and Wi-Fi worked on this same board
with it (STATUS, 2026-10-07). The unified firmware's ACPI contract instead
points the host at a configuration device (`SDX1`, `RPI1024`, through the
`raspberrypi,configuration` `_DSD` property), expecting the OS driver to
program the block; Windows' driver does, Linux's `sdhci-acpi` doesn't.

Decided with the user (approach A): the firmware programs the block at boot,
so that the host is usable as handed over, which is what ACPI OSes expect of
described hardware. Then make `brcmfmac` find its files on an ACPI boot, take
it off pi5's blacklist, and prove Wi-Fi by joining a network once. pi5 itself
keeps using Ethernet.

Same standard as projects 1 and 2: code worthy of upstream, enforced by
checks, not submitted.

## Goals

- On an ACPI Linux boot `mmc1` enumerates the CYW43455 as an SDIO card,
  `brcmfmac` loads the Raspberry Pi 5 firmware, NVRAM and CLM blob, and a
  `wlan0` interface appears.
- That interface scans (both bands) and associates with a WPA2/WPA3 network,
  gets an address and passes traffic, once, as a test.
- It still works after a reboot and after `rmmod brcmfmac` / `modprobe
  brcmfmac`.
- The microSD host (`SDC0`, `mmc0`) and everything `rpi-uefi-report` checks
  are unaffected.
- damian's Windows contract (`tests/acpi/damian-baseline.json`) still passes;
  no ACPI table change is needed.

## Non-goals

- Bluetooth (the CYW43455's UART side) — project 4.
- pi5 using Wi-Fi day to day, NetworkManager, or a stored network. The test
  credentials are typed on the Pi and never enter a repository.
- Power management of the radio from ACPI (a `PowerResource` for WL_ON, as
  the old firmware had), runtime PM of `mmc1`, the out-of-band host-wake
  interrupt, and SDR50/SDR104 or tuning. `brcmfmac` runs with in-band SDIO
  interrupts at the speeds the `_DSD` caps mask allows.
- A Linux driver for `SDX1`/`RPI1024` (approach B).
- Windows testing (later project). Windows' driver reprograms the same block,
  which should be harmless; that is unverified until then.

## Anti-goals

- Any change to the `SDC1`/`WLAN` ACPI objects or the contract's
  `_DSD` properties that damian's Windows drivers rely on.
- Touching the SDIO1 (microSD) configuration block.
- Breaking a devicetree boot: the setup must leave the host in the state the
  downstream `sdhci-brcmstb` driver expects (it programs the same block from
  devicetree and must not be confused by what firmware left).

## Constraints

- Firmware changes go on edk2-platforms branch `rpi5-unified` in
  `~/Projects/edk2-platforms-unified`, authored with that repo's identity,
  `Assisted-by: Claude`, unsigned; the user signs (`commit --amend -s` on a
  tip commit) and pushes. LF line endings as in the fork (Task 6 ruling of
  project 2). PatchCheck clean apart from the sign-off and LF.
- The register values come from `c581cc3e6c`'s `InitWifiSdioHost`, which is
  proven on this board (16 GB Pi 5, revision `E04171`, BCM2712 D0):
  - `SD_PIN_SEL` (offset `0x44`): bits 1:0 = `0b10` (SD).
  - Wait 150 ms after WL_ON for the chip to power up (the contract's
    Wi-Fi startup delay).
  - `MAX_50MHZ_MODE` (offset `0x1AC`): set `STRAP_OVERRIDE` (bit 31), clear
    `ENABLE` (bit 0).
  - `CQ_CAPABILITY` (offset `0x4C`): `(3 << 12) | 200` (base clock 200 MHz,
    FMUL 3).
  - `CTRL` (offset `0x0`): set `SDCD_N_TEST_EN` (bit 31), clear
    `SDCD_N_TEST_LEV` (bit 30) — card present.
  The old function's separate D0 pinctrl table is not ported:
  `Bcm2712GpioLib` already selects the D0 layout for the pin mux.
- Whether those offsets and values are right for a C1 board is not known
  from this board. The downstream Linux `sdhci-brcmstb` driver programs the
  same block on both steppings; the builder checks the values against it and
  records the result (see "Left to the builder").
- `brcmfmac` on an ACPI boot names its NVRAM, firmware and CLM files after
  DMI: `brcmfmac43455-sdio.<sys_vendor>-<product_name>.{txt,bin,clm_blob}`,
  here `Raspberry Pi Foundation-Raspberry Pi 5 Model B`. None exist.
  `linux-firmware` ships such DMI-named aliases for the Pi 4 (`Raspberry Pi
  Foundation-Raspberry Pi 4 Model B.txt` → `raspberrypi,4-model-b.txt`), so
  the fix is the same kind of alias for the Pi 5, pointing at the
  `raspberrypi,5-model-b` files. No kernel change. (`5-model-b` and
  `5-model-b-d0` NVRAM files carry the same settings, reordered.)
- The aliases are shipped by the flake's NixOS module when `acpi.enable` is
  set (they matter only on an ACPI boot), as a small firmware package of
  symlinks into whatever package provides the `raspberrypi,5-model-b` files
  on the system, so they follow that package's updates.
- nix-config: pi5 drops `brcmfmac` from `boot.blacklistedKernelModules` (keeps
  `btattach` disabled: that is the Bluetooth UART, project 4), and gets what
  the test needs: the wireless regulatory database and `iw`. NetworkManager
  stays off; pi5's static Ethernet setup is unchanged.

## Approaches

- **A. Firmware programs the SDIO2 configuration block at boot (chosen).**
  Port `InitWifiSdioHost` into the unified firmware. Stock `sdhci-acpi` then
  works; small, proven on this board, and matches what ACPI OSes expect of
  described hardware. Costs: firmware sets up something the contract
  assigns to the OS driver; Windows' driver programs it again (should be
  harmless, unverified until Windows is tested).
- **B. A Linux driver programs it.** `sdhci-acpi` learns to follow the
  `raspberrypi,configuration` reference to `SDX1` and program the block.
  Follows the contract to the letter, but it is a bigger kernel series on an
  unregistered vendor contract that upstream would likely say belongs in
  firmware, and on pi5 it means replacing an in-tree module. Rejected.
- **C. Both.** Two places to keep in step for no gain. Rejected.

## Design

0. **Prove the cause first (no firmware build).** As root on the Pi, read
   back GPIO30–35's mux/pull and the SDIO2 configuration block, write the
   five values above into the block from Linux (`/dev/mem`), then unbind and
   rebind `BRCM5D12:01` from `sdhci-acpi`. If `mmc1` then reports an SDIO
   card, the cause is proven and step 1 makes it permanent. If it doesn't,
   stop and report the readback to the user; do not build firmware on a
   guess. (This also settles STATUS's older claim that the D0 pin mux is
   missing: the readback shows the mux as firmware left it.)
1. **Firmware.** In `RpiPlatformDxe`, after the existing pin mux and WL_ON
   setup in `Peripherals.c`, program the SDIO2 configuration block with the
   values above, waiting 150 ms after WL_ON first. Read-modify-write the
   registers whose other bits must be preserved (`CTRL`, `SD_PIN_SEL`,
   `MAX_50MHZ_MODE`), as the old function did. Named register and bit
   definitions live next to `BCM2712_BRCMSTB_SDIO2_CFG_BASE` in the BCM2712
   header, not in the C file. Runs on every boot regardless of System Table
   Mode (a devicetree boot's `sdhci-brcmstb` reprograms the block anyway).
2. **Flake.** Pin the signed firmware. Add the DMI-named alias package to the
   module's ACPI branch (`hardware.firmware`). Add a check that the aliases
   resolve to existing files in the evaluated example configuration. STATUS
   Wi-Fi row updated after the hardware test.
3. **nix-config.** Bump the lock; pi5 drops the `brcmfmac` blacklist and adds
   the regulatory database and `iw`.
4. **Hardware test (user runs the root steps).** `mmc1` reports a new SDIO
   card; `brcmfmac` logs the firmware version and the NVRAM/CLM files it
   loaded with no fallback warnings; `iw dev wlan0 scan` lists networks on
   2.4 and 5 GHz; a one-off `wpa_supplicant` + DHCP on `wlan0` gets an
   address and pings the gateway; reload the module and repeat the scan;
   reboot and repeat the scan; `rpi-uefi-report` 0 failed; microSD still
   reads.

## Verification limits and recovery (builder's calls, recorded)

- A devicetree boot is not tested: it needs the board's System Table Mode
  changed, and `sdhci-brcmstb` reprograms the same registers from scratch.
  The "don't break DT" anti-goal is checked by code review (read-modify-write
  of the same registers, no ACPI change).
- Flow as in project 2: the firmware commit is the tip of `rpi5-unified`; the
  user amend-signs and pushes it; only then is it pinned in the flake, so no
  Nix work is done against a placeholder pin. Step 0 needs no pin at all.
- Recovery: the flake's installer keeps the previous image as
  `RPI_EFI.fd.prev`, and the previous NixOS generation keeps the previous
  firmware's boot entry.

## Left to the builder

- Exact function placement and naming in `Peripherals.c`, and whether the
  150 ms wait is a `gBS->Stall` or reuses an existing delay helper.
- Checking the five register values against downstream `sdhci-brcmstb` for
  both steppings, and recording the result in the commit message; if they
  differ for C1, gate on the stepping the GPIO library already detects.
- How the alias package locates the `raspberrypi,5-model-b` files (a package
  option with a sensible default, or the system's firmware search path), and
  the check's exact form.
- The exact one-off connection commands handed to the user for the test.
