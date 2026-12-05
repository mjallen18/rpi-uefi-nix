# Pi 5 unified firmware: one EDK2 image for Linux and Windows

Agreed 2026-12-05. Goal: dual-boot the pi5 with Windows 11 ARM without losing
any Linux feature listed in `docs/STATUS.md`.

## Decision

Rebase our Pi 5 firmware onto damian5466's edk2-platforms (`313a8915f8`,
branch `damian/master`) and port our Linux work onto it. Do not port damian's
Windows work into our tree.

Why:

- damian's Windows drivers (`damian5466/rpi5-windows-drivers`) bind to the
  `_HID`s, `_DSD` properties and services in his firmware's ACPI driver
  contract (`Platform/RaspberryPi/RPi5/ACPI-CONTRACT.md`), and were tested only
  against it.
- Our Linux layer is about 30 small commits we wrote and can check on the pi5
  with `rpi-uefi-report`.
- The two Pi 5 ports were done independently (54 files differ on both sides,
  mostly whole files), so neither direction is a mechanical merge.

## How one ACPI namespace serves both OSes

- **Merged devices** keep damian's `_HID`, `_UID`, `_CRS` and Windows `_DSD`
  properties unchanged. Linux support is added: `_CID "PRP0001"` plus a
  `compatible` string and the properties our patched modules read, in the same
  `_DSD` device-properties package. Linux matches `PRP0001` in `_CID`.
  Applies to: `ETH0`, `GPI0`, `I2C0`–`I2C3`, `RNG0`.
- **Linux-only devices** whose hardware a Windows driver owns stay separate
  `PRP0001` nodes. Their `_STA` returns 0 when the OS flag says Windows.
  Applies to: cpufreq mailbox (`CPUF`, our former `MBX0`; Windows' `pi5-mailbox`
  owns `MBX0`), `WDT0` (overlaps `PM00`), `V3D0` (overlaps `GPU0`), and the
  thermal zone with its fans (Windows' `rp1-fan` owns the fan PWM).
- **OS flag:** `Name (WOSF, 0)` in the DSDT. `AcpiExitBootServicesHook` in
  `RpiPlatformDxe/ConfigTable.c` already detects `winload`; it sets `WOSF` to 1
  for Windows with `AcpiAmlObjectUpdateInteger`.
- **RP1 setup for Linux** (RP1 interrupt enables for Ethernet, I2C1 and the
  GPIO banks, plus GPIO2/3 muxed to I2C1) runs at `ExitBootServices` only when
  the OS is not Windows. Windows' `rp1-service` does its own.

## Kept from our firmware

- 4 MiB flash layout: FD size `0x3e0000`, FV `0x20000`+`0x390000`, variable
  store at `0x3b0000`, DTB at `0x3e0000`. The flake installer and module
  depend on it, and it lets the installer carry the pi5's existing UEFI
  settings (ECAM mode, System Table Mode) into the new image.
- Default variable storage is in-image write-back (`FILE_NVRAM = FALSE`,
  damian's default too). damian's A/B file NVRAM stays available but off.
- TF-A pin and build flags from the flake.

## Out of scope (later plans)

- Hiding the thermal zone `TZ00` from Windows. An ACPI `ThermalZone` has no
  `_STA`, so it stays visible (its fan trips return empty lists under
  `WOSF`). The clean fix is to move every Linux-only object into its own
  SSDT and drop that table from the XSDT at ExitBootServices when Windows
  boots; it belongs in the Windows bring-up plan, where it can be tested.
- Installing Windows (needs this firmware first).
- Header UART/SPI/other-I2C selection in the setup menu; Bluetooth for Linux.
- Display/HDMI audio for Linux.
