# Bluetooth on the ACPI boot: BCM2712 UART, GIO and hci_bcm (Pi 5)

Agreed 2026-12-07. Fourth of the Linux-compatibility projects (after the
macb/pinctrl-rp1/v3d series, the mailbox owner and Wi-Fi). Next: 3D
validation through the NanoKVM, then the header buses; Windows later.

## Intent

On an ACPI boot of the unified firmware the CYW43455's Bluetooth side is
dead: no `hci0`. Make it work to the same upstream-quality bar as the
earlier projects, and prove it, as for Wi-Fi: pi5 does not use Bluetooth
day to day. The proof is stronger than "it scans": a Bluetooth audio
stream to the user's receiver must hold for 30 minutes, because a stable
audio link is what shows the UART path is sound at speed.

## How it is wired today (recon, 2026-12-07)

- Bluetooth is on BCM2712's own UART ("uarta", `0x107d50c000`, 0x20
  bytes, GSI 308), a Broadcom 16550-compatible block (devicetree
  compatible `brcm,bcm7271-uart`, Linux driver `8250_bcm7271`). The SDIO
  path is dead by design: the chip's SDIO function 3 is Bluetooth class
  0x02, and `btsdio` deliberately ignores soldered-down Broadcom chips.
- The firmware describes the hardware already (damian's contract):
  - `BTU0` (`RPI1016`): the UART's MMIO and interrupt, `PinFunction`
    entries for GPIO24–27 (function 4 on D0; on C0/C1 pin 24 uses 3), and
    `UCKH`, the UART clock, patched at boot (96 MHz on pi5).
  - `BTH0` (`RPI1017`): `UartSerialBusV2` on `BTU0` at 115200, hardware
    flow control, plus `GpioIo` GPIO29 on `GIO0` (BT_ON); `BADR`, the BD
    address, patched at boot.
  - `GIO0`/`GIO1` (`RPI1020`): BCM2712's GPIO blocks; resource 0 of
    `GIO0` is the GPIO register block (`0x107d508500`, 0x40: two banks).
    `GIO0` already has a `_DSD` (`raspberrypi,contract-version`,
    `raspberrypi,platform-description`) and an `_AEI`: a falling edge on
    GPIO20 (the power button) runs `_EVT`, which notifies `PWRB`
    (`PNP0C0C`). `GIO1`'s scope holds AML (`UPDT`/`SDVL`, SD card
    voltage switching) that read-modify-writes the AON data register
    under an AML mutex.
  - Every `GpioIo`/`GpioInt` in the DSDT that names `GIO0`/`GIO1` uses a
    bank-0 pin (`GIO0` 20, 28, 29; `GIO1` 4, 9), so the tables do not
    show how Windows numbers bank-1 pins.
- Linux binds none of `RPI1016`, `RPI1017`, `RPI1020`. It also ignores
  ACPI `PinFunction` entirely (only ACPICA parses it), so nothing routes
  the UART pins: on pi5 GPIO24–27 read function 0 (GPIO), and BT_ON is an
  input reading low.
- `8250_bcm7271` and `gpio-brcmstb` are devicetree-only (`of_*` calls,
  named resources, clocks). `hci_bcm` has mature ACPI support (Broadcom
  `BCM2E**` on x86 tablets) but no `RPI1017`, and its default ACPI GPIO
  guess would take a lone `GpioIo` as device-wakeup, not shutdown. Its
  ACPI path defaults the operating speed to 4 Mbaud, which a 96 MHz clock
  cannot produce exactly.
- Raspberry Pi's patch file is already on pi5 under the generic name the
  driver falls back to without a devicetree (`brcm/BCM4345C0.hcd`, from
  raspberrypi-wireless-firmware). No alias is expected.
- pi5 has no Bluetooth or audio stack (BlueZ, PipeWire off) and no tools
  (`bluetoothctl`, `btattach`).

## Goals

- On an ACPI boot `hci0` appears without user action: the UART binds,
  BT_ON is driven by `hci_bcm`, Raspberry Pi's patch file loads, and the
  link runs at 3 Mbaud with hardware flow control.
- It scans, pairs with the user's Bluetooth receiver, and streams audio
  (A2DP) to it for 30 minutes with zero UART overruns (`oe:` in
  `/proc/tty/driver/serial`), no disconnects, and clean sound by ear.
- `hciconfig`/`bluetoothctl` power off and on power-cycles the chip
  through BT_ON; it still works after a reboot and after reloading the
  modules.
- A short press of the power button shuts pi5 down cleanly (`GIO0`'s
  `_AEI` → `PWRB` → logind), as on Raspberry Pi OS.
- Wi-Fi (same chip), the microSD card and everything `rpi-uefi-report`
  checks are unaffected; its `bluetooth` row passes.
- damian's Windows contract (`tests/acpi/damian-baseline.json`) still
  passes.

## Non-goals

- Bluetooth in daily use on pi5, LE Audio, HFP/headset profiles, wake from
  Bluetooth (host-wake/device-wake), suspend.
- The UART's DMA and its baud-rate clock mux: `BTU0` describes only the
  UART registers, and 3 Mbaud is exact from 96 MHz (divisor 2).
- Generic Linux support for ACPI `PinFunction`.
- Windows testing (later project).

## Anti-goals

- Any change to `_HID`, `_CID` or `_CRS` of `BTU0`, `BTH0`, `GIO0`,
  `GIO1` that damian's Windows drivers rely on. Added `_DSD` properties
  are allowed; the baseline check decides.
- Disturbing Wi-Fi: the GPIO driver on `GIO0` must not change WL_ON
  (GPIO28) or the SDIO pins (30–35) at probe, and nothing may touch the
  SDIO2 host.
- Breaking a devicetree boot: firmware pin routing must match what the
  devicetree sets for the same pins.
- Kernel changes that only work because of a pi5 quirk: each driver change
  must read as a general ACPI enablement upstream would accept.

## Constraints

- Same flow as projects 1–3. Kernel work on `~/Projects/linux` branch
  `rpi5-acpi`: `Assisted-by: Claude`, never Signed-off-by from agents;
  the user signs and pushes. The flake ships the changes the way it ships
  the existing series (out-of-tree modules under `kernel-modules/`, or
  `boot.kernelPatches` for what is built in), with checkpatch and KUnit
  where a pure function can be tested. Firmware on edk2-platforms
  `rpi5-unified`, LF, PatchCheck clean apart from sign-off and line
  endings; the user signs and pushes; pinned only after it is pushed.
- The UART pins are routed by firmware at boot, per stepping, with the
  same C1/D0 function-number care as the Wi-Fi pins: D0 = 4 for 24–27;
  C1 = 3 for 24, 4 for 25–27 (Linux `pinctrl-brcmstb-bcm2712` tables).
  Pulls as the devicetree sets them.
- BT_ON is left to Linux (driven by `hci_bcm` through the new GPIO
  driver); firmware does not hold it high.
- Board facts reach Linux through `_DSD` device properties with the names
  the Linux drivers already read where such names exist (`clock-frequency`,
  `reg-shift`, `reg-io-width`, `brcm,gpio-bank-widths`, `shutdown-gpios`,
  `max-speed`; `local-bd-address` if the controller reports the default
  address). Values the firmware patches at boot (`UCKH`, `BADR`) feed the
  matching properties.
- Access: the agent has root on pi5 as `claude`; it asks before reboots,
  firmware changes and anything hard to undo. The user pairs the receiver
  and listens.

## Approaches

- **A. Firmware adds `_DSD` properties and routes the pins; the kernel
  gains ACPI support in the three drivers (chosen).** `gpio-brcmstb`
  binds `RPI1020`, `8250_bcm7271` binds `RPI1016` (automatic hardware
  flow control and its FIFO, which a stable 3 Mbaud audio link needs),
  `hci_bcm` binds `RPI1017`. The standard ACPI shape (vendor `_HID` plus
  `_DSD`), the most upstreamable.
- **A′. As A, but the generic 8250 driver instead of `8250_bcm7271`.**
  Smaller, but it treats the port as a plain 16550A without automatic
  flow control, and it would still need `RPI1016` added to some driver
  (`PNP0501` as `_CID` is ruled out by the anti-goals). Rejected for the
  audio-stability goal; A is committed (*my call*): step 0's overrun
  count is recorded for the commit message, it does not reopen the
  choice.
- **B. Kernel only**, board facts hard-coded per ID. Rejected: the UART
  clock is a firmware decision.
- **C. Firmware only** (RISC-V's generic 16550 `_CID`, `PRP0001`).
  Rejected: wrong IDs for an Arm board, `PRP0001` is for prototypes.
- **GPIO: G1 (chosen)** `gpio-brcmstb` gains ACPI support so `hci_bcm`
  controls BT_ON (power-on, power-off, power-cycling a wedged chip),
  versus **G2** firmware holding BT_ON high and Linux ignoring the GPIO
  (smaller; no power control; upstream would question it).

## Design

0. **Prove the path from Linux first (no build).** As root on pi5: route
   GPIO24–27 to the UART and drive BT_ON high through `/dev/mem`; set up
   a spare `ttyS` port on the UART with `setserial` (MMIO 32-bit,
   register shift 2, 96 MHz); attach with `btattach -P bcm`; expect
   `hci0`, the patch file loading, and a scan. Measure overruns with the
   generic 16550 setup at 3 Mbaud while scanning/streaming if possible
   (approach A′'s number). If `hci0` never comes up, stop and report
   before any kernel or firmware work.
1. **Firmware.** Route GPIO24–27 to the UART per stepping. Add `_DSD` (extending `GIO0`'s existing one) to
   `GIO0`/`GIO1` (bank widths), `BTU0` (clock from `UCKH`, register shift
   and width), `BTH0` (`shutdown-gpios` naming its `GpioIo`, `max-speed`
   3000000, the BD address if needed). No `_HID`/`_CID`/`_CRS` changes.
2. **Kernel series** on `rpi5-acpi`, one patch per driver (plus any
   preparatory conversions from `of_*` to device properties the driver
   needs):
   - `gpio-brcmstb`: ACPI ID `RPI1020`, bank widths from device
     properties, OF-only parts (xlate, `interrupt-controller`,
     `wakeup-source`) kept for OF; probe must not change pin state.
     Under ACPI one gpiochip per device, ACPI pin = bank × 32 + bit (the
     register stride; *my call*: gpiolib-acpi finds one chip per ACPI
     handle, so the driver's one-chip-per-bank shape cannot serve a
     bank-1 pin; every pin the tables name today is in bank 0 either
     way, and the header-bus project confirms bank 1 against Windows).
     Interrupt support under ACPI too, so `GIO0`'s `_AEI` binds and a
     short press of the power button shuts pi5 down cleanly through
     `PWRB` (user's decision, 2026-12-07).
   - `8250_bcm7271`: ACPI ID `RPI1016`; unnamed register resource when
     the names are absent; clock from `clock-frequency` when no clock is
     given; DMA and the baud mux stay optional and absent.
   - `hci_bcm`: ACPI ID `RPI1017` with device data capping the speed at
     what `max-speed` says (3 Mbaud), GPIOs named by `_DSD`.
3. **Flake.** Ship the three changes; checkpatch; KUnit for any pure
   helper (e.g. property-to-bank-width parsing); pin the signed firmware;
   `rpi-uefi-report`'s Bluetooth row checks `hci0` and the bound drivers.
4. **nix-config.** pi5 keeps BlueZ enabled (the report's Bluetooth row
   and future flake updates need a live controller); PipeWire with its
   Bluetooth audio support runs only for the stream test, as the `claude`
   user's session with lingering, and is removed afterwards (*my call*:
   daily use is a non-goal, and a permanent audio stack widens what
   "everything else unaffected" has to cover). `btattach` stays disabled
   (serdev attaches `hci_bcm` itself).
5. **Hardware test.** Boot: `hci0` up, patch file and 3 Mbaud in the log,
   BT_ON high. Scan; pair the receiver (user); 30-minute A2DP stream
   (user listens) with `oe:` unchanged and no disconnects; power off/on;
   module reload; reboot (ask first); power-button press (ask first: it
   powers pi5 off); Wi-Fi still associates and scans;
   `rpi-uefi-report` 0 failed; microSD reads. STATUS row.

## Verification limits (recorded)

- No devicetree boot, no C1 board, no Windows boot: the C1 pin numbers
  and the DT anti-goal rest on the Linux pinctrl tables and review.
- Overrun counters measure the UART, not radio quality; the user's ears
  cover the rest.
- Binding `GIO1` puts the kernel's read-modify-writes of the AON data
  register next to `SDVL`'s, under different locks. Nothing in Linux
  drives a `GIO1` line in this project, so the race is recorded, not
  fixed; the header-bus project owns it.

## Left to the builder

- Exact split of the kernel series (preparatory conversions vs the
  ACPI-ID patches) and whether each piece ships as an out-of-tree module
  or a built-in patch, by how NixOS's kernel config builds it.
- How firmware feeds the patched `UCKH`/`BADR` values into `_DSD`
  (patched package entries vs a method-backed property; `_DSD` must stay
  static data).
- Whether `local-bd-address` is needed (only if the controller reports
  the default address after the patch loads).
- The spike's exact `setserial`/`btattach` invocation and the audio test
  commands (test tone or file, PipeWire sink selection).
