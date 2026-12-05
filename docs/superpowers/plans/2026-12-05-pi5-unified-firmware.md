# Pi 5 Unified Firmware Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One Pi 5 EDK2 image, built on damian5466's edk2-platforms, that boots Linux with every feature in `docs/STATUS.md` and exposes damian's ACPI contract to Windows.

**Architecture:** Branch `rpi5-unified` of `mjallen18/edk2-platforms` starts at `damian/master` (`313a8915f8`). Our Linux work is ported onto it as separate commits. Shared devices gain `_CID "PRP0001"` + `_DSD` `compatible`. Linux-only devices are hidden from Windows through a DSDT flag `WOSF`, set at `ExitBootServices` when `winload` is detected. A host-side ACPI harness in the flake asserts the tables of every built image before anything is flashed.

**Tech Stack:** EDK2 (C, ASL, DSC/FDF), Nix flake (`~/Projects/rpi-uefi-nixos`), Python 3 + `uefiextract` (nixpkgs `uefitool`) + `iasl` (nixpkgs `acpica-tools`) for the harness, `rpi-uefi-report` on the pi5.

**Spec:** `docs/superpowers/specs/2026-12-05-pi5-unified-firmware-design.md`

## Global Constraints

- Repos: firmware in `~/Projects/edk2-platforms` (remotes `origin` = mjallen18 over SSH, `damian` = https://github.com/damian5466/edk2-platforms.git); flake in `~/Projects/rpi-uefi-nixos`.
- Never change damian's `_HID`, `_UID`, `_CRS` resource order, or Windows `_DSD` keys on existing devices. Linux additions are appended.
- Keep the 4 MiB layout: `PcdFdSize 0x003e0000`, FV `0x00020000|0x00390000`, variable store `0x003b0000|0x0000e000`, `PcdFdtBaseAddress 0x003e0000`.
- Default variable storage stays in-image (`FILE_NVRAM = FALSE`).
- Code may come only from BSD-2-Clause-Patent sources: our fork, damian's firmware, `eggfly/rpi-windows-arm64-drivers/uefi/`. Never copy from `damian5466/rpi5-windows-drivers`, `erspicu/AprWindowsARMDriverPI5` or any other unlicensed repo.
- Ported commits name the commit they came from (`Ported from mjallen18/edk2-platforms <sha>.`). damian's commits keep his authorship.
- Commit with `--no-gpg-sign`, ending `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. No model names elsewhere.
- Agent commits are blocked by a hook while `/etc/nixos` is on `main`. Before Task 2, ask the user to switch `/etc/nixos` to a branch or to make the commits. Pushes to GitHub need the user's smartcard.
- Nothing is flashed before Task 10. Flash only when the user can reach the pi5; `RPI_EFI.fd.prev` is the rollback.
- Shell is zsh: brace variables before `:` (`"${r}:path"`), quote globs.

## Review Focus

1. **Settings carried from the old image are not recognised.** If a setup variable's name or GUID differs between our firmware and damian's, the pi5 boots with defaults (ECAM "Arm DEN0115"), and Linux loses NVMe. Expect every setting to read back as before. Test in Task 3.
2. **The OS flag defaults wrongly.** A Linux boot (kernel EFI stub, no `winload`) must see `WOSF = 0`, and every Linux-only device must be present. Test in Task 4 (static) and Task 10 (report rows).
3. **The mailbox gets contended.** `rpi5-cpufreq`, UEFI runtime `GetTime` (`rtc-efi`) and damian's `RTC0` (`ACPI000E`) all reach the VideoCore mailbox. Expect cpufreq and RTC rows both PASS after an hour of uptime. Test in Task 10.
4. **I2C0/2/3 gain Linux IDs but stay unmuxed.** The DesignWare driver probes them; expect a probe with no bus errors and I2C1 still the only working bus. Test in Task 10 (`dmesg | grep -i designware`).
5. **Windows sees `_CID PRP0001` on merged devices.** The 0xA5 bugcheck came from duplicate `PRP0001` IDs before. Expect no duplicate (`_HID`, `_UID`) pair among devices visible to Windows. Test in Task 7 (harness assertion).

---

### Task 1: ACPI harness and local-build entry point in the flake

**Files:**
- Create: `tests/acpi/acpi_check.py`, `tests/acpi/test_acpi_check.py`, `tests/acpi/fixture.asl`, `tests/acpi/current.json`
- Create: `dev/local-firmware.nix`
- Modify: `flake.nix` (checks `acpi-check-unit`, `acpi-current`; app `acpi-check`)

**Interfaces:**
- Produces: `acpi_check.py extract <RPI_EFI.fd> <outdir>` writes `<SIG>[-n].dsl` for every DSDT/SSDT found in raw sections, using `uefiextract <fd> all` and `iasl -d`.
- Produces: `acpi_check.py check <dsl-dir> <expectations.json>` prints `PASS|FAIL <assertion>` lines; exit 1 on any FAIL.
- Produces: `acpi_check.py dump <dsl-dir>` prints expectations JSON for every device with a `_HID` or `_CID` (used to write `current.json`).
- Expectations schema:
  ```json
  { "names": { "WOSF": 0 },
    "devices": { "RP1B.ETH0": { "hid": "PRP0001", "cid": ["PRP0001"],
                                "compatible": "raspberrypi,rp1-gem",
                                "properties": { "phy-mode": "rgmii-id" },
                                "sta_uses": "WOSF", "absent": false } },
    "unique_hid_uid": true }
  ```
  Keys are scope-path suffixes. Every field is optional except the key; `absent: true` asserts the device does not exist; `unique_hid_uid` asserts no two devices share (`_HID`, `_UID`).
- Produces: `nix build --impure -f dev/local-firmware.nix --argstr repo <path> --argstr ref <branch> [--argstr edk2Rev ..]` builds `edk2-rpi5` from a local edk2-platforms branch via `builtins.fetchGit`, other sources overridable through `overrideScope`.

- [ ] **Step 1: Write the failing unit test** `test_acpi_check.py`: compile `fixture.asl` (a DSDT with `\_SB.RP1B.ETH0`: `_HID "RPI0001"`, `_CID "PRP0001"`, `_DSD` with `compatible "raspberrypi,rp1-gem"` and `phy-mode "rgmii-id"`; `\_SB.CPUF` with `_STA` reading `WOSF`; `Name (WOSF, 0)`) with `iasl`, decompile it, and assert that `check` passes on a matching expectation and fails (exit 1) on `"hid": "PRP0001"` for `RP1B.ETH0`, on `"absent": true`, and on a duplicated (`_HID`, `_UID`).
- [ ] **Step 2: Run it, expect failure** — `nix build .#checks.x86_64-linux.acpi-check-unit` → FAIL (`acpi_check.py` missing).
- [ ] **Step 3: Implement `acpi_check.py`.** Parse the decompiled `.dsl` by tracking `Scope (...)`/`Device (...)`/`ThermalZone (...)` blocks and brace depth into full paths; read `Name (_HID|_CID|_UID, ...)` (string, `EisaId`, or `Package` of them), the `compatible` and other key/value pairs inside the `daffd814-6eba-4d8c-8a91-bc9bbf4aa301` package, and the text of `Method (_STA ...)`.
- [ ] **Step 4: Run the unit check, expect PASS.**
- [ ] **Step 5: Record the current firmware.** Build `.#edk2-rpi5`, run `extract` then `dump` into `tests/acpi/current.json`, and trim it to the Linux contract: `ETH0`, `GPI0`, `I2C1`, `MBX0`, `RNG0`, `WDT0`, `V3D0`, `TZ00` and its fans (all keys and values as dumped). Add flake check `acpi-current` running `check` on the pinned firmware. Run it: PASS.
- [ ] **Step 6: Implement `dev/local-firmware.nix`** and check it reproduces the pinned image: `--argstr repo ~/Projects/edk2-platforms --argstr ref <a branch at c581cc3e6c>` gives the same `RPI_EFI.fd` hash as `.#packages.x86_64-linux.edk2-rpi5`.
- [ ] **Step 7: Commit** on a new flake branch `unified-firmware`.

### Task 2: `rpi5-unified` branch builds from damian's base

**Files:**
- Modify (edk2-platforms): none. Modify (flake): `tests/acpi/damian-baseline.json` (create)

**Interfaces:**
- Consumes: `dev/local-firmware.nix`, `acpi_check.py`.
- Produces: branch `rpi5-unified` in `~/Projects/edk2-platforms` at `313a8915f8`; known-good sources `edk2 = damian5466/edk2 @ 27c25ae159` (with submodules), `edk2-non-osi = tianocore @ 7ac12d81e0`, TF-A unchanged.

- [ ] **Step 1:** `git worktree add ~/Projects/edk2-platforms-unified -b rpi5-unified damian/master`, so the user's `v3d-acpi` checkout in `~/Projects/edk2-platforms` is untouched. All firmware tasks work in this worktree.
- [ ] **Step 2: Build** with `dev/local-firmware.nix` and the edk2/non-osi revs above. Expected: build succeeds. If damian's edk2 fails to build with the flake's BaseTools flags, record the error and fix in `pkgs/edk2-rpi.nix` (flake), not in edk2.
- [ ] **Step 3:** `dump` the image's tables into `tests/acpi/damian-baseline.json` (devices with damian `_HID`s). This is the Windows contract every later task re-checks: add `check <unified dsl> damian-baseline.json` to the harness run of every later task.
- [ ] **Step 4: Commit** the baseline in the flake branch.

### Task 3: 4 MiB layout and settings compatibility

**Files:**
- Modify: `Platform/RaspberryPi/RPi5/RPi5.fdf` (FD, FV, NV regions), `Platform/RaspberryPi/RPi5/RPi5.dsc` (`PcdFdtBaseAddress`, layout comment)
- Create (flake): `tests/layout_check.py`

**Interfaces:**
- Produces: image with `_FVH` at offset `0x3b0000 + 40`, size equal to the current pinned image's (`3997696`).

- [ ] **Step 1: Write the failing check** `layout_check.py <fd>`: asserts file size `3997696` and `_FVH` at `0x3b0028`. Run on the Task 2 image: FAIL (2 MiB layout).
- [ ] **Step 2: Port the layout** from `c581cc3e6c`'s `RPi5.fdf`/`RPi5.dsc` (the values in Global Constraints). Run `layout_check.py`: PASS.
- [ ] **Step 3: Settings compatibility (Review Focus 1).** List the setup variables both trees read (`git grep -n 'L"[A-Za-z0-9]*"' -- Platform/RaspberryPi/RPi5/Drivers/RpiPlatformDxe` with formset GUIDs from `RpiPlatformDxe.inf`/`.vfr`) on both revisions. Every variable our firmware stores must exist in damian's with the same name, GUID and value encoding; ECAM mode and System Table Mode at minimum. Where they differ, map the old variable at boot rather than renaming damian's. Write the comparison into the commit message.
- [ ] **Step 4:** Harness: `damian-baseline.json` still PASS. Commit.

### Task 4: OS flag `WOSF`

**Files:**
- Modify: `Platform/RaspberryPi/RPi5/AcpiTables/Dsdt.asl` (`Name (WOSF, 0)` at root scope, commented), `Platform/RaspberryPi/RPi5/Drivers/RpiPlatformDxe/ConfigTable.c` (`AcpiOsBootHandler`)

**Interfaces:**
- Produces: `\WOSF` integer, 0 = not Windows, 1 = Windows; `_STA` of Linux-only devices returns `If (\WOSF) { Return (0) } Return (0xF)`.

- [ ] **Step 1:** Add `"names": { "WOSF": 0 }` to a new `tests/acpi/unified.json`. Run harness: FAIL.
- [ ] **Step 2:** Add the name, and in `AcpiOsBootHandler (OsType)` call `AcpiAmlObjectUpdateInteger (mAcpiSdtProtocol, <DSDT handle>, "\\WOSF", OsType == AcpiOsWindows ? 1 : 0)`, using the DSDT lookup the file already does for `DsdtFixupBluetooth`.
- [ ] **Step 3:** Harness PASS (both json files). Commit.

### Task 5: RP1 setup for Linux at ExitBootServices

**Files:**
- Modify: `Silicon/RaspberryPi/RpiSiliconPkg/Drivers/Rp1BusDxe/Rp1BusDxe.c`, `Silicon/RaspberryPi/RpiSiliconPkg/Include/Rp1.h`, `Silicon/RaspberryPi/RpiSiliconPkg/Include/Protocol/Rp1Bus.h` (if the call goes through the protocol), `Platform/RaspberryPi/RPi5/Drivers/RpiPlatformDxe/ConfigTable.c`

**Interfaces:**
- Consumes: `mPrepareRp1OnExitBootServices` path in `ConfigTable.c` (today DT-only).
- Produces: in ACPI mode with `OsType != AcpiOsWindows`, RP1 `MSIX_CFG` enables for `RP1_INT_ETH`, `RP1_INT_I2C1`, `RP1_INT_IO_BANK0..2` and GPIO2/3 funcsel = 3 (I2C1), ported from `Rp1BusEnableInterrupts` and the funcsel code of `1fa981f7db`.

- [ ] **Step 1:** Port the register writes as a function `Rp1PrepareForLinuxAcpi`, called from the EBS path when ACPI is enabled and the OS is not Windows. Keep damian's DT-mode behaviour unchanged.
- [ ] **Step 2:** Build; harness PASS (no table change expected). Commit. (Hardware check in Task 10: ethernet, i2c, gpio rows.)

### Task 6: Merged RP1 and RNG devices get Linux IDs

**Files:**
- Modify: `Platform/RaspberryPi/RPi5/AcpiTables/Rp1Peripherals.asi` (`ETH0`, `GPI0`, `RP1_HEADER_I2C` macro), `Platform/RaspberryPi/RPi5/AcpiTables/Bcm2712Peripherals.asi` (`RNG0`), `Platform/RaspberryPi/RPi5/AcpiTables/Rp1Peripherals.asi` `RP1_DEVICE_IRQ` (a variant that takes extra properties)

**Interfaces:**
- Consumes: `current.json` (Linux keys and values per device).
- Produces: `ETH0`, `GPI0`, `I2C0`–`I2C3`, `RNG0` with damian's `_HID`/`_UID`/`_CRS` unchanged, `_CID "PRP0001"`, and in the same `_DSD` package the `compatible` and properties from `current.json` (`I2C1`'s `SSCN`/`FMCN` methods are copied to all four I2C devices).

- [ ] **Step 1:** In `unified.json`, add these devices with damian's `hid` (from `damian-baseline.json`), `"cid": ["PRP0001", ...]` and the Linux `compatible`/`properties` from `current.json`. Harness: FAIL.
- [ ] **Step 2:** Implement. Our modules use only resource index 0 and interrupt index 0, which damian's `_CRS` provide (checked for `ETH0` and `GPI0`).
- [ ] **Step 3:** Harness PASS, `damian-baseline.json` PASS. Commit.

### Task 7: Linux-only devices, hidden from Windows

**Files:**
- Modify: `Platform/RaspberryPi/RPi5/AcpiTables/Dsdt.asl` (or a new `LinuxOnly.asi` included from it), `Silicon/Broadcom/Bcm27xx/Include/IndustryStandard/Bcm2712.h` (constants), `Platform/RaspberryPi/RPi5/Drivers/RpiPlatformDxe/ConfigTable.c` (V3D `_RST`/power bits from `20ce7650eb`, fan setup from `ce140e36f8`)

**Interfaces:**
- Produces: `CPUF` (our former `MBX0`; compatible `raspberrypi,bcm2712-cpufreq`), `WDT0`, `V3D0`, `PAG0`, `TZ00` with its fan devices and `_PSL`, all `_HID "PRP0001"` or their current IDs, unique `_UID`s, and `_STA` using `WOSF`.

- [ ] **Step 1:** In `unified.json` add these devices as in `current.json` (renaming `MBX0` → `CPUF`) with `"sta_uses": "WOSF"`, and `"unique_hid_uid": true` (Review Focus 5). Harness: FAIL.
- [ ] **Step 2:** Port from `485170a172`, `9738f3b526`, `20ce7650eb`, `ce140e36f8` (ACPI parts). `TZ00`'s `_PSL` and fan `_ACx` are unchanged.
- [ ] **Step 3:** Harness PASS (`unified.json`, `damian-baseline.json`). Commit.

### Task 8: Firmware behaviour and bug-fix ports

**Files:**
- Modify: `Platform/RaspberryPi/RPi5/Drivers/RpiPlatformDxe/RpiPlatformDxe.c` (`SetCpuClockToMax`, `SetV3dClockToMax`), `Platform/RaspberryPi/RPi5/Drivers/RpiPlatformDxe/Peripherals.h` (PCIe Gen 3 default), `Platform/RaspberryPi/RPi5/AcpiTables/PcieCommon.asi` (ECAM placeholder reservation), files touched by the fixes below

**Interfaces:**
- Produces: CPU and V3D clocks set to the firmware maximum at boot (from `14ffe7f935`, `6a908f8d1f`); PCIe default Gen 3 (`8a5d065818`); placeholder ECAM window reserved (`724976e457`).

- [ ] **Step 1:** Port the four behaviours above. Build; harness PASS. Commit (one commit each).
- [ ] **Step 2: Bug-fix audit.** For each of `f50f8e3e27`, `dca9381097`, `a8d0b5c157`, `e1c5a17fc3`, `6f3af0e61e`, `ea520504e6`, `9b24e6d15c`, `c06c347b30`, `2cfada6c6f`, `21663fdf99`, `7a19c24ef7`, `e6890c39d4`: read the diff, find the same code in damian's tree, and port the fix only where the defect is present. List each as ported / not present / not applicable in the last commit's message.

### Task 9: Flake builds the unified firmware

**Files (flake):**
- Modify: `pkgs/sources.nix` (`rpi5`: `edk2-platforms` = `mjallen18/edk2-platforms` `rpi5-unified` head, `edk2` = `damian5466/edk2` `27c25ae159` with submodules, `edk2-non-osi` = `tianocore` `7ac12d81e0`, `buildEpoch` = that head's commit time), `flake.nix` (check `acpi-unified` runs `unified.json` and `damian-baseline.json` on `.#edk2-rpi5`), `docs/STATUS.md` (firmware lineage note)

**Interfaces:**
- Consumes: pushed `rpi5-unified` (user pushes; push needs the smartcard).

- [ ] **Step 1:** User pushes `rpi5-unified` to `origin`. Update pins and hashes.
- [ ] **Step 2:** `nix flake check` PASS on x86_64; `nix build .#checks.aarch64-linux.acpi-kernel-modules` PASS; `nix build --rebuild .#edk2-rpi5` PASS (reproducible). Commit; user merges.

### Task 10: Linux on the pi5

**Files:**
- Modify (nix-config, branch off `origin/main`): `flake.lock` (`nix flake update rpi-uefi`)
- Modify (flake): `docs/STATUS.md` (rows re-verified)

- [ ] **Step 1:** Before flashing: `rpi-uefi-report` over SSH on the current firmware as the baseline (saved to `/tmp/report-before.txt`).
- [ ] **Step 2:** User deploys pi5 with the bumped lock while at the board. If it does not boot: rename `RPI_EFI.fd.prev` back on the firmware partition from another machine.
- [ ] **Step 3:** `rpi-uefi-report` again: same PASS rows as the baseline. Also check: `cat /sys/firmware/acpi/tables/DSDT` decompiles with `WOSF = 0` (Review Focus 2); after 60 minutes of uptime, cpufreq and RTC rows still PASS (Review Focus 3); `dmesg | grep -i designware` shows I2C0–3 probing without errors (Review Focus 4); setup-menu ECAM mode unchanged (Review Focus 1).
- [ ] **Step 3b (from the final review):**
  - Mailbox race (Review Focus 3): for 10 minutes, loop `sudo hwclock -r` while cycling `scaling_setspeed` between 1.5 and 2.4 GHz under the `userspace` governor. Expect no `hwclock` errors and no `rpi5-cpufreq` "cannot" lines in `dmesg`. rtc-efi and rpi5-cpufreq both drive the VideoCore mailbox without coordination (pre-existing).
  - Watchdog: `grep -i -A2 '107d200000' /proc/iomem` shows PM00 and WDT0 as one range, and `/dev/watchdog0` exists.
  - RTCs: `ls /sys/class/rtc` — rtc0 is rtc-efi; a second RTC from damian's `RTC0` (ACPI000E, `acpi_tad`) is expected and its reads fail under Linux.
  - I2C: `dmesg | grep -i i2c` — four DesignWare adapters, plus one expected "Invalid 7-bit I2C address 0xffff" from damian's `RHPX` header proxy; note the header bus's new `/dev/i2c-N` number.
- [ ] **Step 4:** Update `docs/STATUS.md` rows with the date and new `bios_version`; open the nix-config PR for the lock bump.
