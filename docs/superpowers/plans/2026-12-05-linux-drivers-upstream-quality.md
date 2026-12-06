# Upstream-Quality Pi 5 ACPI Driver Patches Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the three loose ACPI patches for `macb`, `pinctrl-rp1` and `v3d` with a firmware-neutral, checkpatch-clean series developed on a real kernel branch, shipped by the flake and enforced by flake checks.

**Architecture:** `~/Projects/linux` (linux-stable `v7.3.7`, branch `rpi5-acpi`) is the source of truth. `dev/kernel-check.sh` in the flake checks every commit of the series (checkpatch, `W=1`/`C=1` builds for a devicetree-only and an ACPI config). The flake ships `git format-patch` exports under `kernel-modules/<driver>/`, builds them as out-of-tree modules as today, and a new flake check runs checkpatch on what it ships.

**Tech Stack:** Linux kernel C (arm64, cross-built on x86_64), Nix, `scripts/checkpatch.pl`, sparse, `dtschema` (`make dt_binding_check`).

**Spec:** `docs/superpowers/specs/2026-12-05-linux-drivers-upstream-quality-design.md`

## Global Constraints

- Base tag: `v7.3.7` (what the flake's `linuxPackages_latest` builds today); branch `rpi5-acpi`.
- Commit author: `Matt Jallen <jalle008@proton.me>` (set as the repo-local git identity in `~/Projects/linux`).
- Agent never adds `Signed-off-by`; every kernel commit ends with `Assisted-by: Claude` (append `sparse` when sparse findings shaped it), per `Documentation/process/coding-assistants.rst`. No `Co-Authored-By` and no model names in kernel commits.
- The user signs the series (`git rebase --signoff v7.3.7`) before the shipped export; the agent stops and asks for it.
- Firmware-neutral: behaviour selected by what firmware describes (clocks present, interrupt count, named resources), never by `has_acpi_companion()`, except v3d's `_PSC` power readback.
- No invented properties. Devicetree behaviour unchanged for binding-conformant devicetrees.
- Module names, `updates/` install and `hardware.rpi-uefi.acpi.enable` gating unchanged.
- Flake commits: `--no-gpg-sign`, ending `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Agent commits need `/etc/nixos` off `main` (hook); pushes need the user's smartcard.
- Shell is zsh: brace variables before `:`; quote globs; no command containing the word "merge".

## Review Focus

1. **A devicetree board with clocks (RP1 under DT, Cadence MACB SoCs).** Expect the MDC divider computed from `pclk` and PTP offered exactly as before. Test: Task 3 step 4 (DT-only config build plus the clocks-present branch left byte-identical, checked by `git diff` review in the commit).
2. **Today's firmware, which still carries the three clock properties, with the new `macb`.** Expect probing without clocks (properties ignored), ÷224, link at 1 Gb/s. Test: Task 7 step 2 (`ethtool end0`).
3. **A GPIO edge while RP1's shared interrupt line is busy with Ethernet and USB.** Expect every edge delivered and no "nobody cared" disable of the line. Test: Task 7 step 3 (`gpiomon` during an `iperf3`/large download).
4. **V3D runtime suspend and resume** (`_PS3` then `_PS0` after autosuspend). Expect rendering after idle to work, not `-EIO`. Test: Task 7 step 4 (render, wait past the autosuspend delay, render again).
5. **A rollback generation with the old `macb` module after the firmware drops the clock properties.** Expect Ethernet to keep working. Test: Task 8's precondition (no bootable generation predates the new modules).

---

### Task 1: Flake checkpatch check and per-driver patch layout

**Files:**
- Move: `kernel-modules/000{1,2,3}-*.patch` → `kernel-modules/macb/`, `kernel-modules/pinctrl-rp1/`, `kernel-modules/v3d/`
- Modify: `kernel-modules/{macb,pinctrl-rp1,v3d}-acpi.nix` (apply every patch in the driver's directory, sorted), `flake.nix` (check `kernel-patches-checkpatch`)
- Create: `kernel-modules/README.md`

**Interfaces:**
- Produces: `kernel-modules/<driver>/*.patch`, applied in name order by `kernel-modules/<driver>-acpi.nix`; flake check `checks.<system>.kernel-patches-checkpatch` running `checkpatch.pl --strict --no-tree` (from `scripts/` of the flake kernel's own source tarball) on every `kernel-modules/*/*.patch`, failing on any ERROR, WARNING or CHECK.

- [ ] **Step 1:** Move the patches and make each derivation apply its directory. Run `nix build .#checks.aarch64-linux.acpi-kernel-modules`. Expected: PASS (same modules).
- [ ] **Step 2: Write the failing check** `kernel-patches-checkpatch`. Run `nix build .#checks.x86_64-linux.kernel-patches-checkpatch`. Expected: FAIL, at least "Missing Signed-off-by" on all three patches. It stays red until Task 6 (ledger this).
- [ ] **Step 3:** `kernel-modules/README.md`: where the series comes from (`~/Projects/linux` `rpi5-acpi`, base `v7.3.7`), how to re-export, the sign-off rule.
- [ ] **Step 4: Commit.**

### Task 2: Kernel tree and per-commit checker

**Files:**
- Create (flake): `dev/kernel-check.sh`
- Create: `~/Projects/linux` (shallow clone of linux-stable at `v7.3.7`, branch `rpi5-acpi`, local `user.name`/`user.email` per Global Constraints)

**Interfaces:**
- Produces: `dev/kernel-check.sh [linux-tree] [base]` (defaults `~/Projects/linux`, `v7.3.7`). For every commit in `base..HEAD`: `scripts/checkpatch.pl --strict --ignore MISSING_SIGN_OFF` on the commit; then, with that commit checked out in a scratch worktree, `make ARCH=arm64 CROSS_COMPILE=aarch64-unknown-linux-gnu- W=1 C=1` on `drivers/net/ethernet/cadence/`, `drivers/pinctrl/pinctrl-rp1.o`, `drivers/gpu/drm/v3d/` for two configs: `defconfig` with `MACB`, `PINCTRL_RP1`, `MISC_RP1`, `DRM_V3D` enabled (ACPI on), and the same with `CONFIG_ACPI` off. Prints `PASS|FAIL <sha> <check>`; exit 1 on any FAIL, on any new compiler or sparse warning in the touched files.
- The toolchain comes from Nix (`pkgsCross.aarch64-multiplatform` gcc, `sparse`, `bc`, `flex`, `bison`, `openssl`, `elfutils`, `perl`); keep it in the script, not in the user's environment.

- [ ] **Step 1:** `git clone --depth 1 --branch v7.3.7 https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git ~/Projects/linux`, `git switch -c rpi5-acpi`, set the repo-local identity.
- [ ] **Step 2:** Write `dev/kernel-check.sh`. Prove it catches a fault: commit a throwaway change with a checkpatch error and an unused variable in `pinctrl-rp1.c`, run it, expect FAIL for both; drop that commit (`git reset --hard v7.3.7` is safe here: nothing else is on the branch). Run on the empty series: PASS (baseline warnings recorded as the "pre-existing" set the script compares against).
- [ ] **Step 3: Commit** the script (flake).

### Task 3: macb series

**Files:** `~/Projects/linux` `drivers/net/ethernet/cadence/macb_main.c`

**Interfaces:** consumes `dev/kernel-check.sh`.

- [ ] **Step 1: Commit "net: macb: use firmware-agnostic property helpers".** `of_device_get_match_data()` → `device_get_match_data()`, `of_get_ethdev_address()` → `device_get_ethdev_address()`, `of_get_phy_mode()` → `device_get_phy_mode()`. No behaviour change on devicetree (say why in the message).
- [ ] **Step 2: Commit "net: macb: probe without clocks when firmware describes none".** In `macb_clk_init_dflt()`: `pclk`/`hclk` via `devm_clk_get_optional()` when there is no platform data, so a device whose firmware describes no clocks gets `NULL` (the clock API treats `NULL` as a no-op), while a described-but-missing clock still errors. In `gem_mdc_clk_div()` (and `macb_mdc_clk_div()`): `!bp->pclk` selects `GEM_CLK_DIV224` (`MACB_CLK_DIV64` for MACB), because `clk_get_rate(NULL)` is 0 and would otherwise pick the fastest divider. In `macb_configure_caps()` (or wherever the TSU rate is first needed): without `pclk` and `tsu_clk`, clear `MACB_CAPS_GEM_HAS_PTP` so PTP isn't offered. The message explains the 0.9 MHz MDIO choice and the PTP trade-off.
- [ ] **Step 3:** `dev/kernel-check.sh`. Expected: PASS for both commits.
- [ ] **Step 4 (Review Focus 1):** In step 2's diff, the clocks-present paths are unchanged (no edits inside the `pclk_hz` ladder, PTP untouched when `tsu_clk` or `pclk` exist). Note it in the commit message.

### Task 4: pinctrl-rp1 series

**Files:** `~/Projects/linux` `Documentation/devicetree/bindings/pinctrl/raspberrypi,rp1-gpio.yaml`, `drivers/pinctrl/pinctrl-rp1.c`

- [ ] **Step 1: Commit "dt-bindings: pinctrl: rp1-gpio: allow a single shared interrupt".** `interrupts: minItems: 1, maxItems: 3`, with a description: one interrupt per bank, or a single interrupt shared by all three banks (and possibly other RP1 functions). Run `make dt_binding_check DT_SCHEMA_FILES=raspberrypi,rp1-gpio.yaml` (dtschema from nixpkgs). Expected: PASS.
- [ ] **Step 2: Commit "pinctrl: rp1: support a single shared bank interrupt".** In `rp1_pinctrl_probe()`: count the device's interrupts (`platform_irq_count()`, firmware-neutral). Exactly 1: request it `IRQF_SHARED` with a handler that demultiplexes the three banks (from today's patch). Otherwise: today's per-bank chained path, but get each bank's IRQ with `platform_get_irq_optional()` instead of `irq_of_parse_and_map()`, so the path no longer needs an `of_node`. The message explains the binding change and that 3-interrupt devicetrees behave as before.
- [ ] **Step 3:** `dev/kernel-check.sh`. Expected: PASS.

### Task 5: v3d series

**Files:** `~/Projects/linux` `drivers/gpu/drm/v3d/v3d_drv.c`, `drivers/gpu/drm/v3d/v3d_gem.c`, `drivers/gpu/drm/v3d/v3d_power.c`

- [ ] **Step 1: Commit "drm/v3d: use device_get_match_data()".**
- [ ] **Step 2: Commit "drm/v3d: map registers by index when firmware gives no names".** `map_regs(v3d, regs, name)` gains the resource index: by name first, then by index (hub 0, core0 1, sms 2, gca 3) when the device has no named resources. `bridge` optional. No firmware-type branch.
- [ ] **Step 3: Commit "drm/v3d: reset through the firmware when there is no reset controller or bridge".** In the reset path (`v3d_gem.c`): `v3d->reset` present → `reset_control_reset()`; else `bridge_regs` present → bridge reset; else `device_reset_optional()` (ACPI `_RST`).
- [ ] **Step 4: Commit "drm/v3d: check the ACPI power state before touching registers".** In `v3d_power_resume()`, ACPI only: `acpi_device_update_power()` and `-EIO` unless D0, as in today's patch; the message says why this one branch is ACPI-specific (`_PS0` can't report failure).
- [ ] **Step 5:** `dev/kernel-check.sh`. Expected: PASS for all four.

### Task 6: Export, sign-off, flake integration

**Files (flake):** `kernel-modules/{macb,pinctrl-rp1,v3d}/*.patch` (replaced), `kernel-modules/pinctrl-rp1-acpi.nix` (also unpacks the binding YAML so the whole series applies), `kernel-modules/README.md` (export commit)

- [ ] **Step 1:** Stop and ask the user to review the series and run `git -C ~/Projects/linux rebase --signoff v7.3.7`.
- [ ] **Step 2:** `git format-patch v7.3.7..rpi5-acpi`, sorted into the three directories (keep numbering), replacing the old patches. README records the exported commit.
- [ ] **Step 3:** `nix build .#checks.x86_64-linux.kernel-patches-checkpatch .#checks.aarch64-linux.acpi-kernel-modules` and `nix flake check`. Expected: PASS (Task 1's check goes green).
- [ ] **Step 4: Commit**; user pushes and merges (GitHub CI green first).

### Task 7: pi5 verification

- [ ] **Step 1:** nix-config branch bumping `rpi-uefi`; user deploys pi5 and reboots.
- [ ] **Step 2 (Review Focus 2):** `rpi-uefi-report`: 0 failed. `ethtool end0` shows 1000Mb/s full duplex and link partner modes (MDIO works at ÷224); `dmesg | grep -i macb` shows no clock errors and no PTP clock registration.
- [ ] **Step 3 (Review Focus 3):** `gpiomon` on a header line (or the Argon button's line 4) while `iperf3`/a large download runs; every edge from the user's button presses is printed, and `/proc/irq/*/spurious` shows no disabled line.
- [ ] **Step 4 (Review Focus 4):** offscreen GL workload renders; idle past `/sys/bus/platform/devices/*V3D*/power/autosuspend_delay_ms`; `runtime_status` reads `suspended`; render again succeeds.
- [ ] **Step 5:** `docs/STATUS.md`: Ethernet row notes "no PTP under ACPI"; dates updated. Commit.

### Task 8: Remove the clock properties from the firmware (later)

**Precondition (Review Focus 5):** pi5 has run the Task 7 modules for at least a week, and `ls /boot/loader/entries` shows no generation older than that deploy (older ones garbage-collected).

**Mechanical gate (final review I-6):** the old macb patch fails probe ("failed to get pclk") once the properties are gone, and the firmware is shared by every boot entry, so a single older generation boots without Ethernet. Before Step 2, on pi5: for every boot entry's system closure, its `updates/` `macb.ko` must not contain the old patch's `pclk-frequency` string (`strings <macb.ko> | grep -c pclk-frequency` → 0). Any entry that fails: stop and garbage-collect it first.

- [ ] **Step 1: Write the failing test.** `acpi_check.py` gains `"properties_absent": [names]` (each must not appear in the device's `_DSD`); unit test `test_properties_absent_checked` on the fixture (`RP1B.ETH0` with `["phy-mode"]` → exit 1, `"FAIL RP1B.ETH0 property phy-mode absent"`; with `["pclk-frequency"]` → exit 0). Then `tests/acpi/unified.json` ETH0: drop the three from `properties`, add them to `properties_absent`. Run `dev/check-unified.sh`. Expected: FAIL on the three (firmware still has them).
- [ ] **Step 2:** Firmware commit on `rpi5-unified` removing `pclk-frequency`, `hclk-frequency`, `tsu-clock-frequency` from ETH0's `_DSD`; edk2 `BaseTools/Scripts/PatchCheck.py` clean after the user's sign-off. `dev/check-unified.sh`: PASS.
- [ ] **Step 3:** Pin, deploy, report 0 failed (same flow as the unified-firmware plan's Tasks 9–10).
