# Windows 11 on the Pi 5, part one: install and daily use — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. This series runs **inline** (superpowers:executing-plans), the user's choice.

**Goal:** Windows 11 ARM64 dual-boots next to NixOS on pi5 from the same `rpi5-unified` firmware, on its own ESP, with NixOS as the default boot, and is daily-usable with damian's 0.1a driver release; Linux does not regress.

**Architecture:** Read-only preflight (stepping, driver hardware IDs against our DSDT, saved UEFI settings). Hide the firmware partition from Windows and give NixOS an explicit boot entry kept first by a small service. Install Windows by hand from Setup's command prompt into the free space with its own ESP. Fix firmware only where Windows actually fails. The user installs damian's drivers; failures are sorted into firmware bugs (fixed here) and driver gaps (part two).

**Tech Stack:** EDK2 (ASL, `RpiPlatformDxe`), NixOS (nix-config `modules/hosts/pi5.nix`), `sgdisk`/`efibootmgr`, Windows Setup (`diskpart`, `dism`, `bcdboot`, `bcdedit`, `pnputil`), NanoKVM MCP tools, the flake's `acpi-check`.

**Spec:** `docs/superpowers/specs/2026-12-08-windows-bringup-design.md`

## Global Constraints

- **Ask the user first, every time,** before: a reboot, a firmware flash, a UEFI setting change, any disk write (GPT attributes, partitioning, formatting, `dism`, `bcdboot`), a power-button press, a nix-config deploy to pi5.
- Recheck `lsblk`/`sfdisk -l` before every disk step: device names move. Never touch `sdb` (NanoKVM disk) or `mmcblk0`. Never write to `nvme0n1p1` (FIRMWARE), `p2` (NixOS ESP) or `p3` (btrfs) contents; only p1's GPT attribute bits change (Task 2).
- NixOS is the default boot. Windows' `BootNext` is never cleared by our code.
- Nothing of damian's (binaries, INFs, source) is committed to any repo or put in a published store path. Downloads live under the session scratchpad (`/tmp/claude-1000/-etc-nixos/a798e761-0095-51b1-b2df-cef63e5738c0/scratchpad/damian/`), each archive in its own new directory, read only with `python3 -I`.
- Product keys, account passwords and Wi-Fi credentials are typed by the user and never written to a file, ledger or transcript. If a NanoKVM screenshot would show one, don't take it.
- Firmware commits: `~/Projects/edk2-platforms-unified`, branch `rpi5-unified` (base 78c2a0d281), author `mjallen18 <matt.l.jallen@gmail.com>`, `Assisted-by: Claude`, no Signed-off-by, LF, PatchCheck clean apart from sign-off/CRLF; no `_HID`/`_CID`/`_CRS` change on any device in `tests/acpi/damian-baseline.json`; `dev/check-unified.sh` passes; the user signs and pushes; pin `pkgs/sources.nix` only to a sha `git ls-remote` shows.
- Flake and nix-config commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`; `--no-gpg-sign` and `-c commit.gpgsign=false`. nix-config: new branch off `origin/main`, draft Gitea PR, say `scripts/ready-check.sh` was not run; never stage the user's WIP in `/etc/nixos`.
- Before committing in `~/Projects`: `/etc/nixos` must not be on `main` (branch guard). If it is, `cd /etc/nixos && git switch -q -C scratch/agent-commits origin/main` as its own Bash call.
- Linux check after every firmware change and at the end: on NixOS, `sudo rpi-uefi-report` shows 0 failed.
- Evidence: NanoKVM screenshots for anything on the console; command output for Linux. Every decision gets a `Ruling:` line in the ledger `docs/superpowers/ledgers/2026-12-08-windows-bringup.md` (flake repo, committed with each task).

## Review Focus

1. **Setup writing into NixOS's ESP.** A wrong `diskpart` volume letter or `bcdboot /s` target puts Windows boot files on p2 or formats it. Expected: p2's file list and `sfdisk -d` lines for p1–p3 identical before and after. Pinned in Task 4, steps 2 and 6.
2. **The firmware losing its variable store after the p1 attribute change.** Expected: saved ECAM/System Table settings unchanged on the next boot. Pinned in Task 2, step 4.
3. **An unattended reboot after Windows landing in Windows.** Expected: after a Windows session, a plain NixOS boot puts the NixOS entry first again; a `BootNext` set by Windows survives. Pinned by the fixtures in Task 3 and the live check in Task 4, step 7.
4. **Duplicate or Linux-only devices visible to Windows** (0xA5 from duplicate `_HID`/`_UID`, a `TZ00` or `_DSD` Windows rejects). Expected: static check with `\WOSF`=1 in Task 1 before install; live bugcheck triage order in Task 5.
5. **A driver failure blamed on the wrong side.** Expected: every yellow bang is recorded with hardware ID and Device Manager error code and ruled firmware-bug vs driver-gap with the reason. Pinned in Task 6, step 3.

---

### Task 1: Preflight (read-only, then one setup read)

**Files:**
- Create: `docs/superpowers/ledgers/2026-12-08-windows-bringup.md`
- Create (scratch, not committed): `…/scratchpad/hwid-diff.py`

**Interfaces:**
- Produces: the ledger file every later task appends to; rulings `stepping`, `hwid-diff`, `saved-settings`.

- [ ] **Step 1: Stepping.** On pi5: `sudo dmesg | grep -iE 'bcm2712|stepping|revision'` and the firmware's SMBIOS (`sudo cat /sys/firmware/dmi/tables/DMI | strings | grep -iE 'd0|c1|rev'`), or `/proc/cpuinfo` `Revision`. Expected: D0. Ledger `Ruling: stepping = …`. If C1: stop and bring it to the user.
- [ ] **Step 2: Fetch the release.** Download damian5466/rpi5-windows-drivers release 0.1a assets (via the `web-fetch` agent or `curl` from GitHub) into a new directory under `…/scratchpad/damian/`; extract into another new directory. Nothing outside the scratchpad.
- [ ] **Step 3: Extract our DSDT.** Build the pinned image's tables: `nix run .#acpi-check -- extract <pinned RPI_EFI.fd> <scratch>/dsl` (image from `dev/check-unified.sh` at 78c2a0d281, or the deployed `RPI_EFI.fd` read from pi5 p1 with `sudo cat`).
- [ ] **Step 4: Write `hwid-diff.py <inf-dir> <dsl-dir>`.** Collects every `ACPI\XXXXnnnn` hardware ID from the INFs and every `_HID`/`_CID` from the `.dsl`, and every device whose `_STA` uses `WOSF`. Prints three lists: INF IDs with no device; INF IDs whose device is `LINUX_ONLY_STA`; table `_HID`/`_UID` pairs that occur twice. Run with `python3 -I`.
- [ ] **Step 5: Static Windows view.** From the `.dsl`, list what Windows sees with `\WOSF`=1: is `TZ00` gated? Are the `I2cSerialBus(0xFFFF, …)` placeholders in a device Windows enumerates? Ledger each finding.
- [ ] **Step 6: Rule.** Ledger `Ruling: hwid-diff = clean | <list>`. A mismatch that would stop an install (storage/USB/display path) is fixed before Task 4 via Task 5's procedure; anything else is noted for Task 6.
- [ ] **Step 7: Read saved settings (ask first: reboot).** Reboot pi5 into setup (Esc at the logo via `cube_press_keys`). Screenshot, without changing anything: Device Manager → ACPI / Device Tree → System Table Mode, PCI Express → ECAM Compatibility Mode; Boot Maintenance → boot order. Expected: ECAM "Auto (NXPMX6 / AMAZON GRAVITON)", System Table Mode ACPI or ACPI + Devicetree. Exit without saving; NixOS boots. Ledger `Ruling: saved-settings = …`. If ECAM differs, ask the user before changing it.
- [ ] **Step 8: Commit the ledger.** `git add docs/superpowers/ledgers/2026-12-08-windows-bringup.md && git commit -m "docs: Windows bring-up ledger, preflight"` on `windows-bringup`.

### Task 2: Hide the firmware partition from Windows

**Files:** ledger only.

- [ ] **Step 1: Record before.** On pi5: `sudo sfdisk -d /dev/nvme0n1 > ~/before.sfdisk` and copy it to the scratchpad (pi5 `/` is tmpfs); `sudo sgdisk -A 1:show /dev/nvme0n1`.
- [ ] **Step 2: Check how the firmware finds p1.** In `~/Projects/edk2-platforms-unified`, find where the file-backed NVRAM locates its partition (`grep -rn "RPI_EFI\|PartitionType\|gEfiPartTypeSystemPart\|BasicData" Platform/RaspberryPi/RPi5/Drivers/VarBlockServiceDxe`). Ledger `Ruling:` whether it keys on type GUID, label, or file name; GPT attribute bits 62/63 must not matter to it. If it filters on attributes, stop and bring it to the user.
- [ ] **Step 3: Set the bits (ask first: disk write).** `sudo sgdisk -A 1:set:62 -A 1:set:63 /dev/nvme0n1`, then `sudo sgdisk -A 1:show /dev/nvme0n1`. Expected: `62 (hidden)`, `63 (do not automount)` (sgdisk's names). `sfdisk -d` differs from before only in p1's `attrs=`.
- [ ] **Step 4: Prove the firmware still finds it (ask first: reboot).** Reboot into setup; screenshot ECAM and System Table Mode. Expected: same as Task 1 step 7. Boot NixOS; `rpi-uefi-report` 0 failed. Ledger and commit.

### Task 3: NixOS boot entry kept first (nix-config)

**Files:**
- Modify: `/etc/nixos/modules/hosts/pi5.nix` (new block after the Bluetooth settings)
- Create: `/etc/nixos/modules/hosts/pi5-nixos-first.sh`
- Create: `/etc/nixos/modules/hosts/pi5-nixos-first-test.sh` (fixtures inline)

**Interfaces:**
- Produces: `systemd.services.nixos-boot-first` on pi5; the script `pi5-nixos-first` with `--dry-run` that reads `efibootmgr` output on stdin and prints the `efibootmgr` arguments it would run (or nothing).

- [ ] **Step 1: Write the failing tests** in `pi5-nixos-first-test.sh` (plain bash, runs the script with `--dry-run` on fixture text):
  - `no_entry`: no `NixOS` entry in the output → prints `-c -d /dev/nvme0n1 -p 2 -L NixOS -l \EFI\systemd\systemd-bootaa64.efi` (creation, which `efibootmgr` puts first).
  - `windows_first`: `BootOrder: 0005,0003,0006`, `Boot0006* NixOS`, `Boot0005* Windows Boot Manager` → prints `-o 0006,0005,0003`.
  - `already_first`: `BootOrder: 0006,0005` with 0006 NixOS → prints nothing.
  - `bootnext_kept`: `BootNext: 0005` present and Windows first → prints `-o 0006,0005,0003` and never `-N`/`-n`.
  - `two_nixos`: two entries labelled `NixOS` → prints nothing and exits non-zero with a message (don't guess).
- [ ] **Step 2: Run, expect FAIL** (`bash modules/hosts/pi5-nixos-first-test.sh` → script missing).
- [ ] **Step 3: Implement `pi5-nixos-first.sh`.** `--dry-run` reads stdin; otherwise runs `efibootmgr` and applies. The disk is resolved from `/dev/disk/by-partlabel/disk-main-pi5-EFI` at run time (the fixtures use `/dev/nvme0n1`, `-p 2`). Matches the entry by label `NixOS` and path `systemd-bootaa64.efi`, case-insensitive.
- [ ] **Step 4: Run, expect PASS.**
- [ ] **Step 5: Wire it.** In `pi5.nix`: `writeShellApplication` with `runtimeInputs = [ pkgs.efibootmgr pkgs.coreutils pkgs.gnugrep ]`, a oneshot `systemd.services.nixos-boot-first` (`wantedBy = [ "multi-user.target" ]`, `after = [ "local-fs.target" ]`), and a comment that it keeps NixOS the default next to Windows and never touches `BootNext`. Keep the flake's `efi.canTouchEfiVariables = false` (systemd-boot still doesn't manage entries).
- [ ] **Step 6: Live dry-run.** On pi5 before deploying: `sudo efibootmgr | bash pi5-nixos-first.sh --dry-run`. Expected today: the `-c …` creation line (no NixOS entry yet).
- [ ] **Step 7: Eval and PR.** `nix eval git+file:///etc/nixos#nixosConfigurations.pi5.config.system.build.toplevel.drvPath`; `nix fmt` on touched files; branch off `origin/main`, commit, push, draft Gitea PR (ready-check not run).
- [ ] **Step 8: Deploy (ask first; user deploys or approves).** After switch: `systemctl status nixos-boot-first` succeeded; `efibootmgr` shows `NixOS` first. Reboot (ask first): NixOS boots through the new entry (`BootCurrent` = the NixOS number). Ledger and commit.

### Task 3b: Persist OS-written variables (`rpi-uefi-vars`)

Added 2026-12-08 (spec amendment). Task 3's live check is finished after this.

**Files:**
- Create: `pkgs/rpi-uefi-vars.py`, `pkgs/rpi-uefi-vars.nix`
- Create: `tests/test_rpi_uefi_vars.py` (synthetic FV fixture built in the test; never the user's store)
- Modify: `flake.nix` (package + check), `modules/default.nix` (install the tool with the module)
- Modify (nix-config, PR #332): `modules/hosts/pi5-nixos-first.sh` calls `rpi-uefi-vars persist` after any change

**Interfaces:**
- Produces: CLI `rpi-uefi-vars [--image PATH] [--efivars DIR] persist NAME...` (exit 0 when written or nothing to do, 1 on an invalid or full store, with nothing written); `--image` defaults to `<hardware.rpi-uefi firmware dir>/RPI_EFI.fd`; `--efivars` defaults to `/sys/firmware/efi/efivars`.

- [ ] **Step 1: Failing tests** (`python3 -I -m unittest tests/test_rpi_uefi_vars.py`): `test_persist_new` (BootNext absent from the store → after persisting, the store has one live BootNext record equal to the efivar's data, attributes 0x7); `test_persist_replaces` (an existing BootOrder → the old record is 0x3D, the new one 0x3F, exactly one live record); `test_persist_absent_deletes` (no efivar → the record is marked 0x3D); `test_only_nv_region_changes` (bytes outside [0x3b0000, 0x3d0000) are identical); `test_full_store_writes_nothing` (a store with no room → exit 1, file unchanged); `test_bad_header_writes_nothing` (corrupted `_FVH` → exit 1, file unchanged); `test_roundtrip_parse` (parse(persist(x)) lists every pre-existing live record unchanged).
- [ ] **Step 2: Run → FAIL** (module missing).
- [ ] **Step 3: Implement** `pkgs/rpi-uefi-vars.py` (stdlib only): parse the FV at the NV base, the auth store header, and 60-byte auth `VARIABLE_HEADER`s (4-byte aligned); append at the first free byte (0xFF); temp file + fsync + `os.replace`.
- [ ] **Step 4: Run → PASS.** Package it with `writers.writePython3Bin` (or the flake's style) and add it to `checks`.
- [ ] **Step 5: Live check on pi5 (ask first: reboot).** Copy the tool over and run `persist BootOrder Boot0005` against the live file. Expected: `rpi-uefi-report` nvram rows still PASS. Reboot (ask). Expected: `BootCurrent` 0005, and the service log says nothing changed.
- [ ] **Step 6: nix-config.** The service persists after any change; update #332; redeploy (ask); one more reboot (ask) → BootCurrent 0005 again.
- [ ] **Step 7: Commit** the flake and nix-config work and ledger it. The flake commit stays local until the user pushes; nix-config pins the flake input only after the push.

### Task 4: Install Windows on its own ESP

**Files:** ledger only.

- [ ] **Step 1: Record before (pi5, NixOS).** `sfdisk -d`, `ls -laR /boot` (p2) and the free-space start sector, copied to the scratchpad.
- [ ] **Step 2: Boot the installer (ask first: reboot).** `efibootmgr -n 0001 && rpi-uefi-vars persist BootNext` (the USB entry; recheck its number), then reboot. Screenshot Setup's first screen. If it bugchecks or hangs: go to Task 5 with the stop code.
- [ ] **Step 3: Command prompt.** Shift+F10. `diskpart` → `list disk`, `select disk <NVMe>`, `list partition`, `list volume`. Screenshot. Identify the NVMe by size (931 GB) and its three existing partitions; nothing gets a letter changed.
- [ ] **Step 4: Partition (ask first: disk write).** In the free space only: `create partition efi size=300`, `format quick fs=fat32 label=WINESP`, `assign letter=S`; `create partition msr size=16`; `create partition primary`, `format quick fs=ntfs label=Windows`, `assign letter=W`. Then `list volume` and screenshot: S and W are the new ones, nothing else changed.
- [ ] **Step 5: Apply and make bootable (ask first: disk write).** Find the image on the USB (`dir <usb>:\sources\install.*`), `dism /Get-WimInfo /WimFile:<file>` to pick the edition (user chooses), `dism /Apply-Image /ImageFile:<file> /Index:<n> /ApplyDir:W:\`, then `bcdboot W:\Windows /s S: /f UEFI`. Screenshot each result.
- [ ] **Step 6: Check NixOS's side first (ask first: reboot).** Boot NixOS from the firmware boot menu. Compare with step 1: p1–p3 lines in `sfdisk -d` identical (new p4–p6 added), p2 file list identical. `rpi-uefi-report` 0 failed. Then confirm `nixos-boot-first` moved NixOS back in front of "Windows Boot Manager".
- [ ] **Step 7: First Windows boot and OOBE (ask first: reboot; user at the keyboard).** `efibootmgr -n <Windows Boot Manager>` + `rpi-uefi-vars persist BootNext <entry>`-style one-shot (Task 3b), then reboot. If it bugchecks: Task 5. OOBE without network (Shift+F10 → `oobe\bypassnro` or the build's equivalent); the user enters account details. Reach the desktop; screenshot. Then reboot from Windows without choosing: expected NixOS (live check of Review Focus 3). Ledger and commit.

### Task 5: Firmware fixes for Windows (only if Windows fails)

Runs whenever Task 1, 4 or 6 finds a failure the tables cause. Skipped if none.

**Files:** only those the failure points at, under `Platform/RaspberryPi/RPi5/AcpiTables/` or `Drivers/RpiPlatformDxe/ConfigTable.c`.

- [ ] **Step 1: Rule out settings.** Re-read the saved ECAM mode over the NanoKVM (memory: `pi5-ecam-mode-per-os`). A wrong setting is a ruling, not a firmware bug.
- [ ] **Step 2: Capture.** Stop code and parameters from the bugcheck screen (screenshot); with test-signing/debug later, `minidump` if available.
- [ ] **Step 3: Bisect suspects in order:** `TZ00` gated by `\WOSF`; the header `I2cSerialBus(0xFFFF, …)` devices gated by `\WOSF`; then the `_DSD` blocks added since 313a8915f8 (BTU0, BTH0, GIO0/GIO1, SDIO2). One test image per suspect, built with `dev/check-unified.sh` from a local branch; flashing each is asked for.
- [ ] **Step 4: Fix and commit** the smallest change that cures it, as a separate commit with the stop code and cause in the message. Add an expectation to `tests/acpi/unified.json` that pins it (e.g. `"TZ00": { "sta_uses": "WOSF" }`).
- [ ] **Step 5: Both OSes.** `dev/check-unified.sh` passes; Windows reaches the point that failed; NixOS `rpi-uefi-report` 0 failed. User signs and pushes; pin after `git ls-remote`. Ledger and commit.

### Task 6: damian's drivers (user installs)

**Files:** ledger; `docs/STATUS.md` notes collected for Task 7.

- [ ] **Step 1: Test-signing (user, ask first: reboot).** Admin prompt: `bcdedit /set testsigning on`; reboot (from the boot menu into Windows). Screenshot the "Test Mode" watermark.
- [ ] **Step 2: Install by group, in order:** storage/USB (patched `stornvme` only if NVMe shows a problem), Ethernet, display (`pi5-graphics`), audio, Bluetooth (`bcm2712-uart` + `cyw-bluetooth`), `pi5-v3d`, then the rest. The user runs `pnputil /add-driver <inf> /install` (or Device Manager) from the release copied to the Pi by the route they prefer. Reboot when asked (ask first).
- [ ] **Step 3: After each group:** Device Manager screenshot. Each yellow bang: device name, hardware ID, error code. `Ruling:` firmware-bug (→ Task 5) or driver-gap (→ part two), with the reason.
- [ ] **Step 4: Functional checks:** Ethernet gets an address and browses; HDMI at native resolution; HDMI audio plays; a Bluetooth input device pairs (user); after a reboot the clock is right. Ledger each.

### Task 7: Daily-use soak, Linux regression, docs

**Files:**
- Modify: `docs/STATUS.md` (new `## Windows` section)
- Modify: ledger (gap list for part two)

- [ ] **Step 1: Soak (user).** One hour: browsing, video, Bluetooth device, HDMI audio, a reboot into Windows via the boot menu. Note CPU temperature under load if readable. Pass: no bugcheck, no hang, no thermal shutdown, user calls it usable.
- [ ] **Step 2: Linux (ask first: reboot).** Default boot lands in NixOS. `rpi-uefi-report` 0 failed; `dev/check-unified.sh` on the pinned firmware passes both contracts.
- [ ] **Step 3: STATUS.** `## Windows` section: a row per device (works / no / untested), the driver serving it (damian 0.1a, inbox, none), date and firmware sha; the boot procedure (firmware boot menu; NixOS default; test-signing).
- [ ] **Step 4: Gap list.** Ledger section "Part two seeds": each driver-gap with hardware ID and symptom, Wi-Fi first.
- [ ] **Step 5: Commit, and update memory** (`pi5` Windows entry: what's installed, how to boot it, open gaps).
