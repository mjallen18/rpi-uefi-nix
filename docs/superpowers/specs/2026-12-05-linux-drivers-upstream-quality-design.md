# Linux drivers to an upstream standard (Pi 5, ACPI boot)

Agreed 2026-12-05. First of five Linux-compatibility projects (this one, then
cpufreq and the mailbox race, Wi-Fi, Bluetooth, the selectable header
buses).

## Intent

pi5 boots Linux through the unified EDK2 firmware with ACPI. Three mainline
drivers only work there through our out-of-tree patches: `macb` (RP1
Ethernet), `pinctrl-rp1` (RP1 GPIO and its interrupts) and `v3d` (the GPU).
The user wants the code in this flake held to the standard of a series that
could be sent upstream, without actually submitting it for now. Later
submission to the kernel and TianoCore must be possible without rework.

## Goals

- The three driver changes become a reviewable patch series against
  mainline: one logical change per commit, `scripts/checkpatch.pl --strict`
  clean, building with `W=1` (and `C=1`, sparse) for both devicetree-only and
  ACPI-enabled arm64 configs, with commit messages that explain why.
- The drivers become firmware-neutral rather than gaining ACPI-only code:
  generic `device_property_*`/fwnode APIs, binding through the existing
  devicetree `compatible` (`PRP0001` in `_CID`), behaviour selected by what
  the firmware describes rather than by `has_acpi_companion()`.
- No invented properties. Only bindings that already exist in the
  devicetree schema (`phy-mode`, `compatible`, ...) or ACPI-standard objects
  (`_RST`, `_PSx`, `_CRS`).
- pi5 keeps every `docs/STATUS.md` row it has today, except PTP hardware
  timestamping on Ethernet under ACPI (decided: dropped, see below).
- The standard is enforced by checks, not by memory: the flake runs
  checkpatch on the shipped patches and still proves they build against the
  flake's kernel.

## Non-goals

- Submitting anything upstream, or registering ACPI IDs.
- `rpi5-cpufreq` and the mailbox race (project 2). It stays as it is here.
- New hardware support (Wi-Fi, Bluetooth, header buses: later projects).
- Rewriting already-pushed `rpi5-unified` firmware history to edk2 style.
  Only new firmware commits must pass it.
- Building a full patched kernel. pi5 keeps out-of-tree modules.

## Anti-goals (a failure even if it works)

- Any change in behaviour on a devicetree boot. (Our call: "devicetree"
  means one that conforms to the existing bindings; a devicetree that fails
  to probe today because it violates its binding may start probing.)
- ACPI-only forks of driver logic where a firmware-neutral form exists.
- Firmware properties that exist only to satisfy our driver patches.
- A patch that only applies to, or only builds against, our specific kernel
  build.

## Constraints

- Base: the mainline (linux-stable) tag the flake's `linuxPackages_latest`
  is built from, today `v7.3.7`. The series moves with nixpkgs; the existing
  `acpi-kernel-modules` check catches it when it stops applying.
- The modules stay out-of-tree builds of in-tree drivers, installed under
  `updates/` and loaded only by `hardware.rpi-uefi.acpi.enable`
  (`kernel-modules/*.nix`). Same module names.
- Firmware: `rpi5-unified` (damian5466's ACPI contract plus our Linux
  additions). The Windows contract (`tests/acpi/damian-baseline.json`)
  must keep passing; changes are to our additions only.
- Pushing to GitHub needs the user's smartcard; the user pushes.
- The devicetree path can't be runtime-tested here (pi5 boots ACPI and the
  modules are only loaded there), so devicetree safety rests on review,
  builds, and keeping DT code paths byte-for-byte equivalent in behaviour.

## Approaches

- **A. Polish the patch files in place**, checkpatch in CI. Cheapest, but no
  git history to review or rebase against.
- **B. A real kernel branch as the source of truth (chosen).** A
  `rpi5-acpi` branch of a Linux fork based on the flake kernel's mainline
  tag carries the series; the flake ships patches exported from it with
  `git format-patch` and keeps building out-of-tree modules from them. This
  is how an upstream series is developed, and rebasing is `git rebase`.
- **C. B, but build the whole kernel with the series.** Closest to real
  use, but a kernel rebuild per change (hours natively on pi5) for changes
  that are all driver-local.

The user chose B.

## Decided design

### Workflow

- Kernel tree: `~/Projects/linux`, a clone of linux-stable at the base tag,
  branch `rpi5-acpi`. Remote on the user's GitHub fork (they push).
- Authorship (decided with the user): commits are authored as
  `Matt Jallen <jalle008@proton.me>`. Following
  `Documentation/process/coding-assistants.rst`, the agent never adds
  `Signed-off-by`; each commit carries `Assisted-by: Claude` (plus any
  specialised analysis tool used, e.g. `sparse`) instead of a
  `Co-Authored-By` trailer. After reviewing the series, the user signs it
  in one step before each export (`git rebase --signoff <base-tag>`), so
  every shipped patch carries his sign-off. The same holds for new
  firmware commits (edk2's PatchCheck.py also requires `Signed-off-by`).
- Each driver's change splits into preparatory commits (OF-only helpers
  replaced by their generic equivalents, no behaviour change) and the
  functional commit that makes the driver work without an `of_node`. Every
  commit builds on its own.
- The flake's `kernel-modules/` holds the exported series (one directory or
  numbered set per driver); the `*-acpi.nix` derivations apply all of a
  driver's patches. A cover note (`kernel-modules/README.md`) says which
  base tag and branch commit they were exported from.
- New flake check: `checkpatch.pl --strict` (from the flake kernel's own
  source tarball) over every shipped patch. It includes the sign-off rule, so an
  unsigned export fails the check. The existing
  `acpi-kernel-modules` check keeps proving they build.

### macb

- Match data through `device_get_match_data()`, MAC address and PHY mode
  through the generic `device_get_*` helpers (as the current patch).
- Clocks: `pclk`/`hclk` become optional when the firmware provides none
  (the condition is "no clock found", not "is ACPI"). Without `pclk` the
  driver programs the slowest MDC divider (GEM: ÷224, about 0.9 MHz on
  RP1's 200 MHz bus, within MDIO's 2.5 MHz limit for any `pclk` up to
  560 MHz) instead of computing one; MDIO only polls the PHY, so the speed
  doesn't matter. No firmware change is needed for it, so Windows is
  unaffected and old and new firmware both work. Hardware timestamping
  (PTP) is not offered without clocks, because the TSU rate is unknown.
  Decided with the user: PTP under ACPI is dropped rather than described
  with an invented property. (Our call: slowest divider rather than keeping
  a firmware-programmed one, which no firmware programs today.)
- Firmware: ETH0's `_DSD` loses `pclk-frequency`, `hclk-frequency` and
  `tsu-clock-frequency` (keeps `compatible` and `phy-mode`) in a separate,
  later step: older NixOS generations still in the boot menu boot the new
  firmware with their old modules, and the old `macb` patch can't probe
  without them. Our call: ship the new modules first, remove the
  properties in a later firmware commit once pi5 has been running them.

### pinctrl-rp1

- The per-bank chained interrupts (devicetree, one interrupt per bank via
  RP1's interrupt domain) versus one shared interrupt demultiplexed in the
  handler (the ACPI case today, three banks on RP1's single shared INTx) is
  selected by how many interrupts the device has, not by firmware type:
  exactly one means shared mode; any other count keeps today's behaviour.
- Our call: the series includes a dt-bindings commit relaxing
  `raspberrypi,rp1-gpio.yaml` to `interrupts: minItems: 1` with a
  description of the single shared-line mode, so that mode is a documented
  binding feature rather than an ACPI fork in disguise.

### v3d

- Match data through `device_get_match_data()`.
- Registers looked up by name, falling back to index order (hub, core0,
  sms, gca) when the firmware gives unnamed resources; `bridge` is
  optional. No firmware-type branch.
- Reset through `device_reset_optional()`, which already covers both a DT
  reset controller and ACPI `_RST`.
- The power-state readback before touching registers (`_PSC` through
  `acpi_device_update_power()`) is inherently ACPI and stays as an ACPI
  branch, with its reason in the commit message.

### Firmware commits (rpi5-unified)

- The later ETH0 property removal above, passing edk2's
  `BaseTools/Scripts/PatchCheck.py`.
- `tests/acpi/unified.json` drops the three clock properties from ETH0's
  expectations in the same step.

### Verification

- Static: checkpatch strict, `W=1` and `C=1` builds of the touched drivers
  for an arm64 devicetree-only config (`CONFIG_ACPI=n`) and the flake
  kernel's config, each commit of the series on its own.
- On pi5: `rpi-uefi-report` with 0 failed; Ethernet up at 1 Gb/s with MDIO
  working (`ethtool end0`, link negotiation after unplug/replug); a GPIO
  edge interrupt delivered (`gpiomon` on a header pin, or the Argon power
  button's line); V3D rendering (`eglinfo` plus a small offscreen GL
  workload); `dmesg` free of new warnings from the three drivers.

## Left to the builder

- Exact commit boundaries within each driver's series, and commit wording.
- How the out-of-tree build selects a driver's patches (one patch list per
  derivation is enough).
- The specific offscreen GL workload and the GPIO line used for the
  interrupt test.
- Whether `C=1` needs sparse from nixpkgs or the kernel's own build deps.
