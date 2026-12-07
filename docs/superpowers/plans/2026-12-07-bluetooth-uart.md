# Bluetooth on the ACPI boot (Pi 5) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** On an ACPI boot of the unified firmware, the CYW43455's Bluetooth comes up as `hci0` at 3 Mbaud with hardware flow control, streams A2DP audio for 30 minutes with no UART overruns, and the power button shuts pi5 down cleanly.

**Architecture:** Prove from Linux that the routed pins, BT_ON and the 96 MHz UART reach the chip (no build). Then three kernel changes on `rpi5-acpi` (`gpio-brcmstb`, `8250_bcm7271`, `hci_bcm`), firmware pin routing and `_DSD` properties on `rpi5-unified`, flake packaging, and a nix-config change for pi5. Finish with a hardware test the user listens to.

**Tech Stack:** Linux 7.3 (C, KUnit, checkpatch, sparse), EDK2 (`RpiPlatformDxe`, ASL), Nix flake + NixOS module, nix-config, BlueZ, PipeWire, Python (spike).

**Spec:** `docs/superpowers/specs/2026-12-07-bluetooth-uart-design.md`

## Global Constraints

- No change to `_HID`, `_CID` or `_CRS` of `BTU0`, `BTH0`, `GIO0`, `GIO1`. `tests/acpi/damian-baseline.json` must still pass (`dev/check-unified.sh`). `_DSD` properties are added; `GIO0`'s existing `_DSD` is extended, not duplicated.
- Firmware routes GPIO24–27 to the BT UART per stepping: D0 = function 4 on all four; C1 = 3 on 24, 4 on 25–27. Cross-check against Linux `pinctrl-brcmstb-bcm2712.c`. Pulls as in `bcm2712-rpi-5-b-base.dtsi`'s BT UART pin group. Firmware never drives BT_ON (GPIO29).
- `_DSD` property names: `BTU0` `clock-frequency` (same value as `UCKH`, 96000000 on pi5); `GIO0` `brcm,gpio-bank-widths` {32, 22}; `GIO1` `brcm,gpio-bank-widths` {17, 6}; `BTH0` `shutdown-gpios` (its `GpioIo` index 0), `max-speed` 3000000. `local-bd-address` only per Task 1's ruling.
- Under ACPI, `gpio-brcmstb` registers one gpiochip per device, with ACPI pin = bank × 32 + bit. Pins at or above a bank's width are invalid. Probe changes no pin's function, direction or level.
- Kernel commits on `~/Projects/linux` branch `rpi5-acpi` (head `e7f07caeb`): mainline subject style, `Assisted-by: Claude`, never `Signed-off-by`. The user signs (`git rebase --signoff e7f07caeb`) and pushes. Exported patches continue the series numbering from `0016`.
- Built-in drivers on pi5 (`CONFIG_GPIO_BRCMSTB=y`, `CONFIG_SERIAL_8250_BCM7271=y`) ship as `boot.kernelPatches`. `hci_uart` and `btbcm` (`=m`) ship as an out-of-tree module package, built like `kernel-modules/v3d-acpi.nix`.
- Firmware commits on `~/Projects/edk2-platforms-unified` branch `rpi5-unified`, with that repo's own identity, `Assisted-by: Claude`, unsigned, LF line endings. PatchCheck must be clean apart from the sign-off and CRLF findings. The user signs and pushes. Pin `pkgs/sources.nix` only to a sha `git ls-remote` shows on the remote.
- To commit in `~/Projects`, first `git switch -q -C scratch/agent-commits origin/main` in `/etc/nixos` (as its own Bash call), and switch back to `main` afterwards. Use `--no-gpg-sign`. Flake commits end with the Co-Authored-By line.
- pi5 access is `ssh -o IdentitiesOnly=yes -i ~/.ssh/id_ed25519 claude@10.0.1.2` (NOPASSWD sudo). Ask the user before a reboot, a firmware flash, or a power-button press. `/tmp` on pi5 is cleared on reboot.
- pi5 keeps `systemd.services.btattach.enable = false`. BlueZ stays enabled. PipeWire is present only for the stream test and is removed in the last task.

## Review Focus

1. Wi-Fi on the same GPIO block: binding `GIO0` must leave WL_ON (28) high and the SDIO pins (30–35) on SD2. Expected: `wlan0` still scans after boot with the new driver. Pinned in Task 8, step 3.
2. A bank-1 or out-of-width pin requested through ACPI. Expected: `gpiod_get` fails cleanly for a pin past the bank's width, and the line maps to the right register bit for `GIO0` 32–53. Pinned by the KUnit cases in Task 2.
3. `hci_bcm` with a `_DSD` naming only `shutdown-gpios`. Expected: no `device-wakeup` or `host-wakeup` GPIO is taken, and no "Unexpected number of ACPI GPIOs" warning. The `BCM2E**` devices (no `_DSD`) behave as before. Pinned in Task 4, steps 1 and 4.
4. Module reload and `bluetoothctl power off/on`. Expected: BT_ON drops and rises, and `hci0` comes back with the patch loaded. Pinned in Task 8, step 4.
5. A DT boot and the C1 stepping: firmware pin routing matches what the devicetree sets, and the C1 function numbers come from the Linux tables. Expected: the cross-check is written in the firmware commit message. Pinned in Task 5, step 1.

---

### Task 1: Prove the UART path from Linux (spike)

**Files:**
- Create: `dev/bt-uart-probe.py`

**Interfaces:**
- Produces: `dev/bt-uart-probe.py <ttySn>`, run as root on pi5. It routes GPIO24–27 to UART0 (D0 function 4; the script refuses to run unless `/sys/bus/acpi/devices/RPI1020:00/hrv` (`GIO0._HRV` = `SREV`) holds the D0 value, found from where `RpiPlatformDxe` sets `SREV`). It drives BT_ON (GIO0 pin 29: direction register `0x107d508508` bit 29 = 0, data register `0x107d508504` bit 29 = 1) and waits 100 ms. It then points the spare 8250 port at the UART through `TIOCSSERIAL` (`ctypes` `struct serial_struct`: `type` PORT_16550A, `io_type` UPIO_MEM32, `iomem_base` `0x107d50c000`, `iomem_reg_shift` 2, `baud_base` 6000000, `irq` 0 = polled, `flags` UPF_SKIP_TEST). At 115200 8N1 with RTS/CTS it sends HCI_Reset (`01 03 0c 00`), Read_Local_Version (`01 01 10 00`) and Read_BD_ADDR (`01 09 10 00`), and prints each event in hex. On exit it restores the port, the pin muxes and BT_ON.
- Register offsets and shifts for pins 24–29 come from `Bcm2712GpioLib.c`'s D0 table: mux at pinctrl `0x107d504100` + `0x08`, shifts 0/4/8/12 for pins 24–27; pulls at `+0x14`, shifts 12/14/16/18. Use busybox `devmem` as in `dev/sdio2-probe.sh`, with the same TERM-trap discipline on failed reads.

- [ ] **Step 1: Write `dev/bt-uart-probe.py`.** Python 3 stdlib only (`ctypes`, `fcntl`, `termios`, `os`). Refuse to run without root, on a missing tty, or on a port already in use (its type is not PORT_UNKNOWN). Pick the first `ttyS` whose `TIOCGSERIAL` shows `type == 0`. Every read waits at most 1 s.
- [ ] **Step 2: Lint.** Run: `nix run nixpkgs#ruff -- check dev/bt-uart-probe.py`. Expected: `All checks passed!`
- [ ] **Step 3: Run it on pi5.** Copy it over: `scp -o IdentitiesOnly=yes -i ~/.ssh/id_ed25519 dev/bt-uart-probe.py claude@10.0.1.2:/tmp/`. Then run: `ssh … 'py=$(nix --extra-experimental-features "nix-command flakes" build --no-link --print-out-paths nixpkgs#python3)/bin/python3; sudo $py -I /tmp/bt-uart-probe.py'`. Expected: HCI_Reset gives `04 0e 04 01 03 0c 00`, and Read_Local_Version gives a Command Complete with status `00`. Record the HCI/LMP versions and the BD_ADDR in the ledger.
- [ ] **Step 4: Gate.** If HCI_Reset gets no reply, stop the plan and report to the user. Include the pin readback, BT_ON state, and whether swapping RTS/CTS flow control off changes anything.
- [ ] **Step 5: Rule on the BD address.** Compare the reported BD_ADDR with `BADR` from `/tmp/pi5acpi/dsdt.dsl` (or a fresh `acpidump`). Ledger one of three rulings:
  - (a) It is a real per-board address: no `local-bd-address`.
  - (b) It is in `btbcm.c`'s default list: Task 5 adds `local-bd-address`.
  - (c) It is a fixed chip default not in that list (e.g. `43:45:c0:00:1f:ac`): Task 5 adds `local-bd-address`, and Task 4 adds `BDADDR_BCM4345C0` to `btbcm_check_bdaddr`'s list.
- [ ] **Step 6: Commit.** `git add dev/bt-uart-probe.py && git commit -m "dev: bt-uart-probe.py, talk HCI to the Pi 5 Bluetooth UART"`

Ruling carried from the plan: the spec's step 0 asks for `btattach`, `hci0` and a scan. `btattach`'s `bcm` protocol switches the port to 4 Mbaud, which a 96 MHz clock cannot produce. A polled port can't carry the firmware download at speed either. A raw HCI exchange proves the same four facts: pins, BT_ON, UART clock, flow control. The overrun count for approach A′ is dropped because a polled port can't measure it, which the spec allows ("if possible"). `hci0`, the patch and the scan are first proven in Task 8.

### Task 2: gpio-brcmstb under ACPI

**Files:**
- Modify: `drivers/gpio/gpio-brcmstb.c` (in `~/Projects/linux`)
- Create: `drivers/gpio/gpio-brcmstb-kunit.c`; Modify: `drivers/gpio/Kconfig`, `drivers/gpio/Makefile`
- Modify: `dev/kernel-check.sh` (flake): add `drivers/gpio/gpio-brcmstb.o` to `targets`, `-e GPIO_BRCMSTB` to `configure`, and `GPIO_BRCMSTB_KUNIT_TEST` to `kunit_symbols` plus its `kunit.py` filter `'gpio-brcmstb*'`.

**Interfaces:**
- Produces: ACPI match `{ "RPI1020" }`. Bank widths come from `device_property_count_u32` / `device_property_read_u32_array("brcm,gpio-bank-widths")` on both OF and ACPI.
- Under ACPI: one `struct gpio_chip` per device with `ngpio = nbanks * 32`, its own `get`/`set`/`direction_input`/`direction_output`/`get_direction` over the existing per-bank registers, and `init_valid_mask` clearing bits at or above each bank's width. `to_irq` maps through the existing irq domain. After the irq domain exists, the driver calls `acpi_gpiochip_request_interrupts(gc)`, because gpiolib requests `_AEI` only for `GPIOLIB_IRQCHIP` chips. Removal frees them.
- Under OF: unchanged one chip per bank, `of_xlate`, `wakeup-source`.
- Pure helper, testable by KUnit: `int brcmstb_gpio_acpi_hwirq(const u32 *widths, unsigned int nbanks, unsigned int pin)` returns the irq-domain hwirq (packed by width, as the OF path numbers it) or `-EINVAL`. Expose it to the test the way the series' `raspberrypi-acpi` KUnit suite reaches its helpers.
- Commits: (1) "gpio: brcmstb: read bank widths through device properties"; (2) "gpio: brcmstb: support ACPI systems" (with the KUnit suite).

- [ ] **Step 1: Write the KUnit suite** `gpio-brcmstb-acpi`, with widths `{32, 22}` and `{17, 6}`. Asserts:
  - `hwirq({32,22}, 2, 0) == 0`
  - `hwirq({32,22}, 2, 29) == 29`
  - `hwirq({32,22}, 2, 32) == 32`
  - `hwirq({32,22}, 2, 53) == 53`
  - `hwirq({32,22}, 2, 54) == -EINVAL`
  - `hwirq({17,6}, 2, 16) == 16`
  - `hwirq({17,6}, 2, 17) == -EINVAL`
  - `hwirq({17,6}, 2, 32) == 17`
  - `hwirq({17,6}, 2, 37) == 22`
  - `hwirq({17,6}, 2, 38) == -EINVAL`
  - `hwirq({32,22}, 2, 64) == -EINVAL`
- [ ] **Step 2: Run it.** Run: `dev/kernel-check.sh` (flake repo). Expected: `FAIL <sha> kunit` (the helper doesn't exist yet), or a build failure naming `brcmstb_gpio_acpi_hwirq`.
- [ ] **Step 3: Implement commit (1)**, a pure conversion with no behaviour change on OF. Then implement commit (2) to the Interfaces above. The ACPI path keeps the existing `GIO_MASK` writes (interrupt masks), and writes no `GIO_DATA`/`GIO_IODIR` at probe.
- [ ] **Step 4: Run the checks.** Run: `dev/kernel-check.sh`. Expected: every line `PASS`, including `kunit`, for both new commits (checkpatch, W=1 C=2 sparse, acpi and noacpi builds).
- [ ] **Step 5: Commit** both commits in `~/Projects/linux` as specified. Commit the `dev/kernel-check.sh` change in the flake: `dev: kernel-check covers gpio-brcmstb`.

### Task 3: 8250_bcm7271 under ACPI

**Files:**
- Modify: `drivers/tty/serial/8250/8250_bcm7271.c`
- Modify: `dev/kernel-check.sh`: add `drivers/tty/serial/8250/8250_bcm7271.o` to `targets` and `-e SERIAL_8250_BCM7271` to `configure`.

**Interfaces:**
- Produces: `device_get_match_data()` in place of `of_match_node()`. ACPI match `{ "RPI1016", (kernel_ulong_t)brcmstb_rate_table }`. The `"uart"` register resource falls back to memory resource index 0 when the resource has no name. DMA stays off when the DMA resources are absent (as today). The clock comes from `uart_read_port_properties` (`clock-frequency`) when there is no `sw_baud` clock. `regshift` stays the driver's fixed 2, so the firmware gives only `clock-frequency` (ruling: the spec listed `reg-shift`/`reg-io-width` "where such names exist", and this driver doesn't read them).
- Commits: (1) "serial: 8250_bcm7271: use device_get_match_data()"; (2) "serial: 8250_bcm7271: support ACPI systems".

- [ ] **Step 1: Baseline.** Add the targets to `dev/kernel-check.sh` and run it on the base. Expected: `PASS` (the targets build). This driver has no pure helper to unit-test; its red/green is Task 8, step 2 (`RPI1016:00` unbound before; after, `8250_bcm7271` bound with port type `BCM7271`). Ledger that.
- [ ] **Step 2: Implement** both commits.
- [ ] **Step 3: Run the checks.** Run: `dev/kernel-check.sh`. Expected: all `PASS`.
- [ ] **Step 4: Commit** (kernel commits as named; flake: `dev: kernel-check covers 8250_bcm7271`).

### Task 4: hci_bcm (and btbcm if ruled) for RPI1017

**Files:**
- Modify: `drivers/bluetooth/hci_bcm.c`; Modify `drivers/bluetooth/btbcm.c` only under Task 1 ruling (c).
- Modify: `dev/kernel-check.sh`: add `drivers/bluetooth/` to `targets`, `drivers/bluetooth/hci_uart.o` to `modules`, and `-m BT -m BT_HCIUART -e BT_HCIUART_SERDEV -e BT_HCIUART_BCM` to `configure`.

**Interfaces:**
- `bcm_acpi_match` gains `{ "RPI1017" }`.
- In `bcm_acpi_probe`: when the device's `_DSD` names any of `shutdown-gpios`, `device-wakeup-gpios` or `host-wakeup-gpios` (`device_property_present`), skip `devm_acpi_dev_add_driver_gpios` and the GPIO-count warning. After the resources are walked, `device_property_read_u32(dev->dev, "max-speed", &dev->oper_speed)` overrides the 4 Mbaud default. Both are general behaviour, not keyed to `RPI1017`.
- Commits:
  - "Bluetooth: hci_bcm: honour GPIO names and max-speed from ACPI _DSD"
  - "Bluetooth: hci_bcm: add the Raspberry Pi 5 ACPI ID"
  - under ruling (c) only: "Bluetooth: btbcm: treat the BCM4345C0 default address as invalid"

- [ ] **Step 1: Write the failing checks.** In the commit messages' test notes, list the hardware expectations Task 8 checks:
  - dmesg shows `hci_uart_bcm serial0-0: … 3000000` (the operating speed), with no "Unexpected number of ACPI GPIOs" and no "Unexpected ACPI gpio_int_idx".
  - `/sys/kernel/debug/gpio` shows GIO0 line 29 as `shutdown`, and no `device-wakeup` line.

  Add the targets to `dev/kernel-check.sh` and run it. Expected: `PASS` on the base commit (the targets build), recorded as the baseline.
- [ ] **Step 2: Implement** the commits.
- [ ] **Step 3: Run the checks.** Run: `dev/kernel-check.sh`. Expected: all `PASS`.
- [ ] **Step 4: Check the `BCM2E**` path by reading.** The `_DSD`-less path still takes the old mapping, the warnings and 4 Mbaud. Name the code lines in the ledger.
- [ ] **Step 5: Commit** (flake: `dev: kernel-check covers hci_bcm`).

### Task 5: Firmware routes the BT UART pins and adds `_DSD`

**Files (edk2-platforms-unified):**
- Modify: `Silicon/Broadcom/Bcm27xx/Include/IndustryStandard/Bcm2712Pinctrl.h` (D0 UART0 function defines for pins 24–27, next to the `GIO_D0_PIN30..35_ALT_SD2` ones)
- Modify: `Platform/RaspberryPi/RPi5/Drivers/RpiPlatformDxe/Peripherals.c` (`InitGpioPinctrls`, after the SDIO block)
- Modify: `Platform/RaspberryPi/RPi5/AcpiTables/Bcm2712Peripherals.asi` (`BTU0`, `BTH0`, `GIO1` `_DSD`), and wherever `GIO0`'s `_DSD` lives (it is in a `Scope (GIO0)`; extend that package)
- Modify: `Platform/RaspberryPi/RPi5/Drivers/RpiPlatformDxe/ConfigTable.c` (patch the `clock-frequency` value, and `local-bd-address` if ruled, from the values it already computes for `UCKH`/`BADR`)

**Files (flake):**
- Modify: `tests/acpi/unified.json` (expectations for the new properties)

**Interfaces:**
- Produces the Global Constraints `_DSD` properties. `shutdown-gpios` = `Package () { ^BTH0, 0, 0, 0 }`. Patched values sit in `_DSD` packages as integers or buffers the AML patcher locates: the mechanism is the builder's, per the spec, and `_DSD` stays static data. If Task 1 ruled (b) or (c), `local-bd-address` is a 6-byte buffer in Linux byte order (as `BADR`/`BMAC` produce it for Windows, reversed if needed; state which in the commit message).

- [ ] **Step 1: Cross-check the pins.** Compare the function numbers and pulls with Linux `pinctrl-brcmstb-bcm2712.c` (C1 and D0 tables) and the base dtsi. Write the result in the commit message.
- [ ] **Step 2: Write the failing expectations.** Add the new properties and values to `tests/acpi/unified.json`, in the form its existing `_DSD` expectations use. Run: `dev/check-unified.sh`. Expected: `FAIL` lines naming the missing properties. `damian-baseline` still `PASS`.
- [ ] **Step 3: Implement** the pin routing, `_DSD`s and patching. Commit on `rpi5-unified`.
- [ ] **Step 4: Run the checks.** Run: `dev/check-unified.sh`. Expected: exit 0, no `FAIL`. Then run `python3 ~/Projects/edk2/BaseTools/Scripts/PatchCheck.py -1` in the edk2 tree. Expected: only the sign-off and CRLF findings.
- [ ] **Step 5: Commit** `tests/acpi/unified.json` in the flake (`tests: Bluetooth _DSD expectations`).
- [ ] **Step 6: Stop for the user.** The user reviews, then runs `git -C ~/Projects/edk2-platforms-unified commit --amend -s --no-edit` and pushes `rpi5-unified`. Verify with `git ls-remote`. Note the signed sha.

### Task 6: Flake ships the series and pins the firmware

**Files:**
- Create: `kernel-modules/gpio-brcmstb/0016-….patch`, `0017-…` and onwards, `kernel-modules/8250-bcm7271/…`, `kernel-modules/bluetooth/…` (`git format-patch --start-number 16 e7f07caeb..`, sorted into directories by driver)
- Create: `kernel-modules/builtin.nix`: the list of built-in patch directories (`acpi-scan`, `gpio-brcmstb`, `8250-bcm7271`)
- Create: `kernel-modules/bluetooth-acpi.nix`: out-of-tree `M=drivers/bluetooth`, shaped like `v3d-acpi.nix`; unpacks `*/drivers/bluetooth/*`
- Modify: `kernel-modules/default.nix` (add `./bluetooth-acpi.nix`), `kernel-modules/README.md` (series table)
- Modify: `modules/default.nix:245-248`: `boot.kernelPatches` from every directory in `builtin.nix`; update the comment
- Modify: `flake.nix`: `acpi-kernel-patches-apply` iterates `builtin.nix`'s directories and extracts `*/drivers/acpi/`, `*/drivers/gpio/` and `*/drivers/tty/serial/`
- Modify: `pkgs/sources.nix` (the signed edk2-platforms sha, its hash, and `buildEpoch`)
- Modify: `pkgs/rpi-uefi-report.sh`: the bluetooth row passes only with `hci*` present *and* `RPI1017`'s serdev bound to `hci_uart_bcm`; otherwise INFO as today

**Interfaces:**
- Consumes: Tasks 2–4 commits, signed and pushed by the user; Task 5's signed sha.

- [ ] **Step 1: Stop for the user.** The user signs the kernel series (`git -C ~/Projects/linux rebase --signoff e7f07caeb`) and pushes `rpi5-acpi`. Verify with `git ls-remote`.
- [ ] **Step 2: Write the failing check.** Point `acpi-kernel-patches-apply` at `builtin.nix` before the patch files exist. Run: `nix build .#checks.x86_64-linux.acpi-kernel-patches-apply`. Expected: fail (empty `gpio-brcmstb` directory).
- [ ] **Step 3: Export the patches** and write the rest of the Files list.
- [ ] **Step 4: Run the checks.**
  - `nix build .#checks.x86_64-linux.{acpi-kernel-patches-apply,kernel-patches-checkpatch,report-smoke,example-pi5-eval,acpi-unified}`
  - `nix build .#checks.aarch64-linux.acpi-kernel-modules` (it builds on jallen-nas's aarch64 builder if one is configured; otherwise record it as not run)

  Expected: all succeed; checkpatch prints `PASS` for every patch.
- [ ] **Step 5: Commit** (`kernel-modules: Bluetooth, GPIO and BT UART for the ACPI boot`, `pkgs: firmware <sha7>: Bluetooth pins and _DSD`, `report: bluetooth row checks hci_uart_bcm`). Hand the branch to the user to push and merge, then confirm it with `git ls-remote`.

### Task 7: nix-config enables Bluetooth on pi5

**Files (`/etc/nixos`, a new branch off `origin/main`):**
- Modify: `modules/hosts/pi5.nix`:
  - `hardware.bluetooth.enable = true`
  - `services.pipewire = { enable = true; wireplumber.enable = true; }` with the comment "temporary: Bluetooth audio test, removed after (rpi-uefi-nix bluetooth spec)"
  - `users.users.claude.linger = true` (same comment)
  - add `pkgs.bluez` tools to `environment.systemPackages`
  - keep the `btattach` disable and its comment, reworded: serdev attaches `hci_bcm`
- Modify: `flake.lock` (rpi-uefi-nix input, `nix flake update rpi-uefi-nix`)

- [ ] **Step 1: Check the current state fails.** Run: `nix eval git+file:///etc/nixos#nixosConfigurations.pi5.config.hardware.bluetooth.enable`. Expected: `false`.
- [ ] **Step 2: Make the change.**
- [ ] **Step 3: Check it took.** Run the same eval. Expected: `true`. Then `nix eval git+file:///etc/nixos#nixosConfigurations.pi5.config.system.build.toplevel.drvPath`. Expected: a drv path, no error.
- [ ] **Step 4: Commit, push, PR.** Push to Gitea and open a PR ("pi5: Bluetooth on the ACPI boot"). Don't run `ready-check.sh`; say so in the PR. The user merges, deploys and reboots pi5 (the firmware is flashed by the installer on switch).

### Task 8: Hardware test

**Interfaces:**
- Consumes: pi5 running Task 7's generation on the new firmware.

- [ ] **Step 1: Boot checks.**
  - `journalctl -k -b | grep -Ei 'hci_uart|bluetooth|brcmstb|8250|RPI10'` shows `hci0` and `BCM4345C0` patch loaded, with no warnings from the new code paths. One `Failed to set debounce-timeout` from the power button's `_AEI` is expected (brcmstb has no debounce); ledger it.
  - `sudo cat /sys/kernel/debug/gpio` shows two GIO chips, line 29 `shutdown` high, and lines 28 and 30–35 unchanged from the Task 1 readback.
  - `sudo cat /proc/tty/driver/serial` shows the BT port `uart:BCM7271`.
  - `bluetoothctl show` gives a controller address equal to `BADR`.
- [ ] **Step 2: Bindings.** Run: `ls -l /sys/bus/acpi/devices/RPI10{16,17,20}:0*/physical_node/driver`. Expected: `8250_bcm7271`, `hci_uart_bcm`, `brcmstb-gpio` ×2.
- [ ] **Step 3: Neighbours.**
  - `iw dev wlan0 scan | grep -c BSS` is greater than 0.
  - `rpi-uefi-report` shows `0 failed`, with bluetooth `PASS`.
  - `dd if=/dev/mmcblk0 of=/dev/null bs=1M count=64 iflag=direct` succeeds if a card is inserted.
- [ ] **Step 4: Power cycling.**
  - `bluetoothctl power off`, then line 29 reads low; `power on`, then `hci0` is up again.
  - `sudo modprobe -r hci_uart && sudo modprobe hci_uart`, then `hci0` comes back.
- [ ] **Step 5: Audio (the user).** `bluetoothctl scan on` finds the receiver, and the user pairs it with `bluetoothctl pair/trust/connect <addr>`. Note `oe:` from `/proc/tty/driver/serial`. Then, as `claude` with lingering, run `pw-play` on a 30-minute file or a looped test tone (`pw-cat`), routed to the `bluez_output` sink. Expected:
  - `oe:` unchanged at the end;
  - no `disconnected` in `journalctl -u bluetooth` during the window;
  - the user reports clean sound.
- [ ] **Step 6: Reboot (ask the user first).** After the reboot, repeat steps 1–2 and reconnect the receiver.
- [ ] **Step 7: Power button (ask the user first: it powers pi5 off).** Press it once, briefly. Expected: `journalctl -b -1` shows `Power key pressed` from logind and a clean shutdown. The user powers pi5 back on.

### Task 9: Close out

**Files:**
- Modify: `docs/STATUS.md` (flake): Bluetooth row "Works", with the date, firmware sha and test summary; power-button row (add it if absent)
- Modify: `/etc/nixos/modules/hosts/pi5.nix`: remove the temporary PipeWire and lingering lines

- [ ] **Step 1: Update STATUS.md and commit** (`docs: STATUS: Bluetooth works`).
- [ ] **Step 2: Remove the test-only nix-config lines.** Eval the drv path as in Task 7, step 3. Commit on a new branch and open a PR ("pi5: drop the Bluetooth audio test stack"). The user merges and deploys.
