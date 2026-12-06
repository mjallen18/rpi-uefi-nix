# VideoCore Mailbox Owner (RTC and cpufreq) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make one Linux driver the sole owner of the Pi 5's VideoCore mailbox on an ACPI boot, serving the RTC to mainline `acpi-tad` and cpufreq to a client driver, so the RTC/cpufreq race disappears.

**Architecture:** Four kernel commits appended to `~/Projects/linux` `rpi5-acpi`: RTC tags in the firmware header, the `RPI1012` owner driver (handoff via `_DSM`, region `0x80` handler, property API, auxiliary device), an `acpi_honor_dep_ids` entry, and a cpufreq client on the auxiliary bus. One edk2 commit on `rpi5-unified` publishes an `EFI_RT_PROPERTIES_TABLE` without the time services for ACPI Linux. The flake ships the drivers as out-of-tree modules and the `scan.c` commit through `boot.kernelPatches`; `rpi5-cpufreq` goes.

**Tech Stack:** Linux kernel C (arm64, cross-built), KUnit (`tools/testing/kunit/kunit.py`, arm64 under QEMU), edk2 C, Nix.

**Spec:** `docs/superpowers/specs/2026-12-06-mailbox-owner-cpufreq-design.md`

## Global Constraints

- Kernel: base `v7.3.7`, branch `rpi5-acpi`, new commits after `84234a0e0bbd` (or its signed successor). Author `Matt Jallen <jalle008@proton.me>` (repo-local identity).
- The agent never adds `Signed-off-by`; kernel commits end with `Assisted-by: Claude` (plus `sparse` when sparse findings shaped it). No `Co-Authored-By` or model names in kernel or edk2 commits. The user signs (`git rebase --signoff v7.3.7`; edk2 commits likewise) before export; the agent stops and asks.
- Exact names (decided here): `drivers/firmware/raspberrypi-acpi.c`, `CONFIG_RASPBERRYPI_FIRMWARE_ACPI` (`depends on ACPI && (ARCH_BCM2835 || COMPILE_TEST)`, `select AUXILIARY_BUS`, module `raspberrypi-acpi`); `include/soc/bcm2835/raspberrypi-acpi.h`; `drivers/cpufreq/raspberrypi-acpi-cpufreq.c`, `CONFIG_ARM_RASPBERRYPI_ACPI_CPUFREQ` (`depends on RASPBERRYPI_FIRMWARE_ACPI`); symbol namespace `"RASPBERRYPI_ACPI"`; KUnit symbols `CONFIG_RASPBERRYPI_FIRMWARE_ACPI_KUNIT_TEST`, `CONFIG_ARM_RASPBERRYPI_ACPI_CPUFREQ_KUNIT_TEST`; suites `raspberrypi-acpi`, `raspberrypi-acpi-cpufreq`.
- Contract values (damian's `ACPI-CONTRACT.md`): `_DSM` UUID `a95b0d30-818e-4a96-a47b-726d07230502` rev 1; function 3 = `{1, 0x80, 24, 0, 0xC0000000, 0x40000000}`; function 2 returns 0 ok, 1 busy, 2 fault, 3 unavailable; region layout command, status (0 / `0xFFFFFFFF`), 16-byte ACPI real-time buffer.
- Firmware tags: `GET_RTC_REG` `0x00030087`, `SET_RTC_REG` `0x00038087`, body `{register, value}`, register `RpiRtcTime` = 0, value u32 UTC seconds. Clock tags as `rpi5-cpufreq` (ARM clock id 3; get/min/max/set rate).
- No mailbox register access before `_DSM` function 2 returned 0. No direct access to the handoff page. No fallback to direct access after a failed handoff.
- No change on a devicetree boot or for Windows; `tests/acpi/damian-baseline.json` keeps passing.
- Flake/nix-config commits: `--no-gpg-sign`, ending `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Agent commits need `/etc/nixos` off `main` (hook): `git -C /etc/nixos switch -C scratch/agent-commits origin/main` when its tree is clean. The user pushes. Run `nix flake check` as `/etc/nixos/scripts/heavy-nix.sh nix flake check`.
- pi5 access: `ssh matt@10.0.1.2` for read-only checks; anything needing sudo or a reboot is handed to the user as exact commands.
- Shell is zsh: quote globs and URLs; never name a variable `path`.

## Review Focus

1. **RTC reads concurrent with frequency changes** (the bug). Expect 0 failed reads where the baseline fails about 1%. Test: Task 1 (baseline) and Task 9 step 2 (same script after).
2. **Unloading and reloading the drivers** (`rmmod`, `modprobe`). Expect the handoff to succeed again (function 2 returns 0 a second time), RTC reads to work, cpufreq to come back; while unloaded, RTC reads fail fast (no hang). Test: Task 9 step 4.
3. **Setting the RTC and rebooting.** Expect the time kept, in UTC, whatever the local time zone. Test: Task 9 step 5.
4. **A set with a time outside u32 seconds** (`hwclock --set --date 2107-01-01`, or before 1970). Expect an error, never a wrapped time. Test: KUnit `rt_rejects` (Task 3) plus Task 9 step 5.
5. **A boot entry older than this work, on the new firmware.** Expect it to boot with cpufreq working (`CPUF` kept until Task 10) and no RTC. Test: Task 9 step 6 (the user boots the previous generation once).

---

### Task 1: Race test and baseline

**Files:** Create (flake): `dev/rtc-race.sh`

**Interfaces:** Produces `dev/rtc-race.sh [reads]` (default 2000). Run on the Pi as an unprivileged user: `ssh matt@10.0.1.2 bash -s -- 2000 < dev/rtc-race.sh`. It reads `/sys/class/rtc/rtc0/time` `reads` times while CPU-burn bursts (about 50 ms on, 50 ms off, on all cores) make `schedutil` change frequency. It prints one line: `reads=<n> failures=<n> transitions=<n> rtc0=<name>`, where transitions is the change in `/sys/devices/system/cpu/cpufreq/policy0/stats/total_trans` (or the count of distinct `scaling_cur_freq` changes it sampled, if stats are absent). Exit 1 if failures > 0.

- [ ] **Step 1:** Write the script. Run it on pi5 (currently deployed `rpi5-cpufreq` + `rtc-efi`). Expected: `rtc0=rtc-efi`, transitions > 100, failures > 0 (exit 1). If failures = 0, rerun with 10000 reads; ledger the numbers either way as the baseline.
- [ ] **Step 2: Commit** (flake), with the baseline numbers in the message.

### Task 2: Checker coverage for the new code

**Files:** Modify (flake): `dev/kernel-check.sh`, `flake.nix` (`devShells.*.kernel` gains `qemu`)

**Interfaces:**
- Consumes: Task 3–5 names from Global Constraints.
- Produces: `kernel-check.sh` with per-config targets and modules. Config `acpi` adds `-m RASPBERRYPI_FIRMWARE_ACPI -m ARM_RASPBERRYPI_ACPI_CPUFREQ`; its targets add `drivers/firmware/raspberrypi-acpi.o drivers/cpufreq/raspberrypi-acpi-cpufreq.o drivers/acpi/scan.o`; its modules add the two driver objects. Config `noacpi` keeps project 1's targets and modules. Objects that don't exist yet at a commit (before Task 3) are skipped only if their source file doesn't exist at that commit. A final check `PASS|FAIL <head> kunit` runs `tools/testing/kunit/kunit.py run --arch=arm64 --cross_compile="$CROSS_COMPILE"` with the two KUnit symbols (and `ACPI`, `COMPILE_TEST`) via `--kconfig_add`, filtered to `raspberrypi-acpi*`, once on HEAD, in its own build dir under the cache. Skipped with `SKIP` while neither KUnit symbol exists in the tree.

- [ ] **Step 1: Prove the KUnit step catches a failure.** On a throwaway commit, add a one-case suite `raspberrypi-acpi` asserting `KUNIT_EXPECT_EQ(test, 1, 2)` (under a temporary symbol `RASPBERRYPI_FIRMWARE_ACPI_KUNIT_TEST`). Run `dev/kernel-check.sh`. Expected: `FAIL <sha> kunit`. Change to `1, 1`: `PASS <sha> kunit`. Drop the commit (`git reset --hard` to the series head you started from).
- [ ] **Step 2:** On the unchanged series: `dev/kernel-check.sh`. Expected: project 1's 33 PASS lines, `SKIP … kunit`, exit 0.
- [ ] **Step 3: Commit** (flake).

### Task 3: Owner driver, header tags, KUnit

**Files** (`~/Projects/linux`): `include/soc/bcm2835/raspberrypi-firmware.h`, `include/soc/bcm2835/raspberrypi-acpi.h`, `drivers/firmware/{Kconfig,Makefile,raspberrypi-acpi.c,raspberrypi-acpi-test.c}`. No `MAINTAINERS` entry (a submission would add one; ledger it)

**Interfaces:**
- Produces (header, exported `EXPORT_SYMBOL_NS_GPL(…, "RASPBERRYPI_ACPI")`):
  - `struct rpi_acpi_fw;` (opaque)
  - `struct rpi_acpi_fw *rpi_acpi_fw_get(struct auxiliary_device *adev);` — the owner of the parent device; valid while the client is bound.
  - `int rpi_acpi_fw_property(struct rpi_acpi_fw *fw, u32 tag, void *data, size_t len);` — one property tag, `data` in/out of `len` bytes, same semantics as mainline `rpi_firmware_property()`. 0, `-EIO` (firmware status not success, or tag not answered), `-ETIMEDOUT`, `-ENODEV` (no ownership). Sleeps.
  - Auxiliary device name `cpufreq` (match id `"raspberrypi_acpi.cpufreq"`).
- Header tags: `RPI_FIRMWARE_GET_RTC_REG = 0x00030087`, `RPI_FIRMWARE_SET_RTC_REG = 0x00038087` in `enum rpi_firmware_property_tag`.
- Static helpers in `raspberrypi-acpi.c`, tested by `raspberrypi-acpi-test.c` (`#include`d at the end under `CONFIG_RASPBERRYPI_FIRMWARE_ACPI_KUNIT_TEST`, the pattern several drivers use for static functions):
  - `struct rpi_acpi_rt` — the 16-byte ACPI real-time buffer: `u16 year; u8 month, day, hour, minute, second, valid; u16 msec; s16 tz; u8 daylight; u8 pad[3];` `__packed`, `static_assert(sizeof == 16)`.
  - `static int rpi_acpi_rt_to_secs(const struct rpi_acpi_rt *rt, u32 *secs)` — `-EINVAL` for an invalid date/time field, `-ERANGE` outside 1970-01-01T00:00:00..2106-02-07T06:28:15; ignores `tz`, `daylight`, `msec`.
  - `static void rpi_acpi_secs_to_rt(u32 secs, struct rpi_acpi_rt *rt)` — valid 1, `tz` `0x07FF`, daylight 0, msec 0.
  - `struct rpi_acpi_window { u64 cpu_base, vc_base, size; };`
  - `static int rpi_acpi_parse_contract(const union acpi_object *obj, struct rpi_acpi_window *w)` — package of ≥ 6 integers, `[0] == 1`, `[1] == 0x80`, `[2] >= 24`, `size != 0`, `vc_base + size <= SZ_4G`; else `-EINVAL`.
  - `static int rpi_acpi_bus_addr(const struct rpi_acpi_window *w, phys_addr_t phys, size_t len, u32 *bus)` — `phys - cpu_base + vc_base` when `[phys, phys+len)` lies within `[cpu_base, cpu_base+size)`; else `-ERANGE`.

- [ ] **Step 1: Commit "soc: bcm2835: raspberrypi-firmware: add the RTC register tags".** Enum entries only.
- [ ] **Step 2: Write the failing tests** in `raspberrypi-acpi-test.c`, with a stub `raspberrypi-acpi.c` that has the helpers returning `-ENOSYS`/zeroing (and the Kconfig/Makefile entries). Cases:
  - `rt_roundtrip`: secs 0 ↔ 1970-01-01 00:00:00; `0xFFFFFFFF` ↔ 2106-02-07 06:28:15; 1733500800 ↔ 2024-12-06 16:00:00; each `secs_to_rt` has valid 1, tz `0x07FF`, daylight 0.
  - `rt_rejects`: month 13 → `-EINVAL`; 2025-02-29 → `-EINVAL`; hour 24 → `-EINVAL`; 1969-12-31 23:59:59 → `-ERANGE`; 2106-02-07 06:28:16 → `-ERANGE`.
  - `rt_ignores_zone`: 2024-12-06 16:00:00 with tz 60, daylight 1 → 1733500800.
  - `contract_ok`: `{1, 0x80, 24, 0, 0xC0000000, 0x40000000}` → `{0, 0xC0000000, 0x40000000}`.
  - `contract_rejects` (each `-EINVAL`): version 2; space `0x81`; bytes 16; five elements; a string element; vc_base `0xF0000000` with size `0x40000000`; size 0.
  - `bus_addr`: phys `0x1000` len 4096 → `0xC0001000`; `0x3FFFF000` len 4096 → `0xFFFFF000`; `0x40000000` len 1 → `-ERANGE`; `0x3FFFF800` len 4096 → `-ERANGE`.
  Run `dev/kernel-check.sh`. Expected: `FAIL … kunit` naming these cases.
- [ ] **Step 3: Implement the helpers** (`rtc_valid_tm`, `rtc_tm_to_time64`, `rtc_time64_to_tm`). Run `dev/kernel-check.sh`. Expected: `PASS … kunit`.
- [ ] **Step 4: Implement the driver** (probe order exactly as the spec's "Owner driver" 1–5):
  - Buffer: one page whose physical address lies in the function-3 window (e.g. the lowest free `GFP_DMA` page via `alloc_contig_pages`, as `rpi5-cpufreq` does), mapped `DMA_BIDIRECTIONAL` with explicit syncs (`_CCA` 0). Bus address: if the mapping already lies in `[vc_base, vc_base+size)` use it, else `rpi_acpi_bus_addr()` of the physical address. Neither: `dev_err` and fail probe before the handler is installed.
  - Transport under one mutex: drain stale replies (≤ 16), wait for room, write `(bus & ~0xf) | 8`, wait for the reply (polled, 10 µs step, 100 ms timeout), check channel 8 and status `0x80000000`, and check the tag's response bit. No retry loop and no alias toggling: one owner means no collisions to retry.
  - Region handler (`acpi_install_address_space_handler(handle, 0x80, …)`): 24-byte shadow; reads return the shadow; a write to offset 0 runs the command: 1 → `GET_RTC_REG`, `secs_to_rt` into the shadow, status 0; 2 → `rt_to_secs` from the shadow, `SET_RTC_REG`, status 0; anything else or any error → status `0xFFFFFFFF` (and a get leaves valid 0). Accesses outside 0..23 or not 32-bit → `AE_BAD_PARAMETER`.
  - Handoff: `_DSM` function 2; 1 → retry up to 5 times, 10 ms apart; final non-zero → log once with the value, keep the handler (answering failure, `fw->owned = false`), add no auxiliary device, return 0 from probe. 0 → `fw->owned = true`, `acpi_dev_clear_dependencies(adev)`, add the `cpufreq` auxiliary device.
  - Remove: delete the auxiliary device, remove the handler (runs `_REG` 0), free the buffer. No `suppress_bind_attrs`.
  - `rpi_acpi_fw_property()` returns `-ENODEV` when not owned.
  Run `dev/kernel-check.sh`. Expected: all PASS (checkpatch, both builds, symbols, kunit).
- [ ] **Step 5: Commit "firmware: raspberrypi: add a mailbox driver for ACPI systems"**, explaining the contract, why a separate driver (OF-bound stack), and the RTC region. Ledger the `MAINTAINERS` omission.

### Task 4: ACPI `_DEP` on the mailbox

**Files** (`~/Projects/linux`): `drivers/acpi/scan.c`

- [ ] **Step 1: Commit "ACPI: scan: honour _DEP on the Raspberry Pi firmware mailbox".** Add `"RPI1012", /* Raspberry Pi firmware mailbox: RTC operation region */` to `acpi_honor_dep_ids` in sorted position. Message: `RTC0` (`ACPI000E`) reads through an operation region the mailbox driver serves; without this the TAD probes first and the RTC core's boot-time clock read fails. Run `dev/kernel-check.sh`. Expected: all PASS.

### Task 5: cpufreq client

**Files** (`~/Projects/linux`): `drivers/cpufreq/{Kconfig.arm,Makefile,raspberrypi-acpi-cpufreq.c,raspberrypi-acpi-cpufreq-test.c}`

**Interfaces:**
- Consumes: Task 3's `rpi_acpi_fw_get()`, `rpi_acpi_fw_property()`, `MODULE_IMPORT_NS("RASPBERRYPI_ACPI")`, match id `"raspberrypi_acpi.cpufreq"`.
- Static helper, tested: `static struct cpufreq_frequency_table *rpi_acpi_cpufreq_table(struct device *dev, u32 min_khz, u32 max_khz)` — devm-allocated, steps of 100000 kHz from `min_khz`, last entry exactly `max_khz`, `CPUFREQ_TABLE_END` terminated; `ERR_PTR(-EINVAL)` if `min_khz == 0` or `max_khz < min_khz`.

- [ ] **Step 1: Write the failing tests** (`kunit_device_register` for devm), stub returning `ERR_PTR(-ENOSYS)`: 1500000..2400000 → 10 entries, `[0]` 1500000, `[9]` 2400000; 1500000..2450000 → 11 entries, `[9]` 2400000, `[10]` 2450000; 1500000..1500000 → 1 entry; 2400000..1500000 → `-EINVAL`; 0..2400000 → `-EINVAL`. Run `dev/kernel-check.sh`. Expected: `FAIL … kunit`.
- [ ] **Step 2: Implement the helper.** Expected: `PASS … kunit`.
- [ ] **Step 3: Implement the driver**, behaviour as `rpi5-cpufreq` minus `floor_khz` (unused anywhere; ledger it) and minus its transport: one policy over `cpu_possible_mask`, `cpufreq_generic_init(policy, table, NSEC_PER_MSEC)`, `CPUFREQ_CONST_LOOPS`, `target_index` sets the rate and `dev_warn_once`s when the firmware set another, `get` reads back; sets `capacity_freq_ref` to `max_khz` for every CPU (keeps frequency invariance working under ACPI; comment why). Name `"raspberrypi-acpi-cpufreq"`. Run `dev/kernel-check.sh`. Expected: all PASS.
- [ ] **Step 4: Commit "cpufreq: add a Raspberry Pi driver for ACPI systems".**

### Task 6: Firmware: runtime properties table

**Files** (`~/Projects/edk2-platforms-unified`, branch `rpi5-unified`): `Platform/RaspberryPi/RPi5/Drivers/RpiPlatformDxe/{ConfigTable.c,RpiPlatformDxe.inf}`

**Interfaces:** Produces an `EFI_RT_PROPERTIES_TABLE` (version 1, length 8) installed with `gBS->InstallConfigurationTable` from `EfiRuntimeServicesData` when ACPI is exposed, `RuntimeServicesSupported = 0x3FFF` (what Linux assumes without the table). In `AcpiExitBootServicesHook`, inside `if (mIsAcpiEnabled)` and `OsType != AcpiOsWindows` (beside `Rp1PrepareForAcpiLinuxBoot`), clear `EFI_RT_SUPPORTED_GET_TIME | SET_TIME | GET_WAKEUP_TIME | SET_WAKEUP_TIME` (result `0x3FF0`). Comment: the native mailbox owner serves the RTC through `RTC0`; after its handoff these services fail.

- [ ] **Step 1:** Implement; `BaseTools/Scripts/PatchCheck.py` on the commit. Expected: "The commit message format passed all checks" and "The code passed all checks" (sign-off left to the user: ledger the expected sign-off failure if PatchCheck reports only that).
- [ ] **Step 2:** `dev/check-unified.sh`. Expected: layout PASS, `damian-baseline.json` PASS, `unified.json` PASS (no ACPI change).
- [ ] **Step 3: Commit** "Platform/RaspberryPi/RPi5: Withdraw the time services from ACPI Linux".

### Task 7: Sign-off, export, flake integration

**Files** (flake): `kernel-modules/raspberrypi-acpi/*.patch` (Task 3 and 5 commits plus the header commit), `kernel-modules/acpi-scan/*.patch` (Task 4), `kernel-modules/raspberrypi-acpi.nix`, `kernel-modules/default.nix`, `kernel-modules/README.md`, delete `kernel-modules/rpi5-cpufreq{,.nix}`, `modules/default.nix`, `flake.nix`, `pkgs/sources.nix` (firmware rev)

**Interfaces:**
- `raspberrypi-acpi.nix`: unpacks `drivers/firmware/raspberrypi-acpi*`, `drivers/cpufreq/raspberrypi-acpi-cpufreq*`, `include/soc/bcm2835/raspberrypi-*.h` and the Kconfig/Makefile files the patches touch; applies every patch in `raspberrypi-acpi/`; builds both modules with one Kbuild (`obj-m`). The patched `raspberrypi-firmware.h` must take precedence over `kernel.dev`'s (put its include dir in `NOSTDINC_FLAGS`, which precedes `LINUXINCLUDE`). The KUnit test files are not built.
- `modules/default.nix` under `acpi.enable`: `boot.kernelPatches` gains each `kernel-modules/acpi-scan/*.patch` as `{ name = <file name without .patch>; patch = <file>; }`; `boot.initrd.availableKernelModules` gains `"raspberrypi-acpi"` and `"acpi_tad"`; the option description names the new drivers.
- New flake check `acpi-kernel-patches-apply` (every system): `patch -p1 --dry-run` of `kernel-modules/acpi-scan/*.patch` against `linuxPackages_latest.kernel.src`.

- [ ] **Step 1:** Stop and ask the user to review the kernel commits and the edk2 commit, sign both (`git -C ~/Projects/linux rebase --signoff v7.3.7`; the edk2 commit with `git commit --amend -s`) and push `rpi5-unified` and `rpi5-acpi`.
- [ ] **Step 2: Write the failing check** `acpi-kernel-patches-apply` before `acpi-scan/` exists in its new form (point it at the directory). Run `nix build .#checks.x86_64-linux.acpi-kernel-patches-apply`. Expected: FAIL (no patches / directory missing).
- [ ] **Step 3:** Export: the four new commits into the two directories (numbering continues from 0012), project 1's patches unchanged except for re-export with the signed shas (same content). README: new rows, export commit, the `acpi-scan` row noting it is a built-in change applied through `boot.kernelPatches`. Delete `rpi5-cpufreq`. Bump the firmware rev in `pkgs/sources.nix` to the signed edk2 commit.
- [ ] **Step 4:** `nix build .#checks.x86_64-linux.kernel-patches-checkpatch .#checks.x86_64-linux.acpi-kernel-patches-apply .#checks.aarch64-linux.acpi-kernel-modules .#checks.x86_64-linux.acpi-unified .#checks.x86_64-linux.example-pi5-eval`, then `/etc/nixos/scripts/heavy-nix.sh nix flake check`. Expected: all PASS; `acpi-kernel-modules` output contains `raspberrypi-acpi.ko` and `raspberrypi-acpi-cpufreq.ko` and no `rpi5-cpufreq.ko`.
- [ ] **Step 5: Commit**; the user pushes, merges after GitHub CI.

### Task 8: nix-config

**Files** (`/etc/nixos`, branch off `origin/main`): `flake.lock` (`rpi-uefi`), `modules/hosts/pi5.nix` (`raspberrypi-acpi`, `acpi_tad` in the `mkOverride 40` initrd list; the comment that names `rpi5-cpufreq`)

- [ ] **Step 1:** `nix eval git+file:///etc/nixos#nixosConfigurations.pi5.config.system.build.toplevel.drvPath`; and `nix eval … .config.boot.kernelPatches` lists the `acpi-scan` patch; `….config.boot.initrd.availableKernelModules` contains both names. Expected: all three as stated.
- [ ] **Step 2: Commit, Gitea PR.** The user merges and deploys pi5 (`nixos-rebuild switch`, kernel rebuild expected) and reboots.

### Task 9: pi5 verification

- [ ] **Step 1:** `rpi-uefi-report` (user, sudo): 0 failed. `ls /sys/class/rtc` → only `rtc0`, name `acpi-tad`; `ls /sys/bus/platform/devices | grep -c rtc-efi` → 0; `dmesg` shows the owner's handoff line and `rtc0: setting system clock to …`; no warnings from the new drivers.
- [ ] **Step 2 (Review Focus 1):** `dev/rtc-race.sh 2000` (and 10000 if the baseline needed it). Expected: `rtc0=acpi-tad`, transitions > 100, failures=0.
- [ ] **Step 3:** cpufreq: `cpupower frequency-info` lists 1.5–2.4 GHz in 100 MHz steps; under load `scaling_cur_freq` reaches 2400000, idle returns to 1500000; with the userspace governor (user, sudo) every table frequency set reads back in `cpuinfo_cur_freq` (note any the firmware rounds).
- [ ] **Step 4 (Review Focus 2):** user: `rmmod raspberrypi_acpi_cpufreq raspberrypi_acpi`; `cat /sys/class/rtc/rtc0/time` fails promptly (< 1 s); `modprobe raspberrypi_acpi`; RTC reads and cpufreq work again; `dmesg` shows a second successful handoff.
- [ ] **Step 5 (Review Focus 3, 4):** user: `hwclock -w`; `hwclock --set --date '2107-01-01'` fails with an error and `hwclock -r` is unchanged; reboot; time correct before NTP syncs (`journalctl -b -k | grep "setting system clock"` against `timedatectl`).
- [ ] **Step 6 (Review Focus 5):** user boots the previous generation once from the boot menu: it boots, `rpi5-cpufreq` sets frequencies, no RTC device works; reboot into the new one.
- [ ] **Step 7:** `docs/STATUS.md`: RTC row (`acpi-tad` through `raspberrypi-acpi`), cpufreq row, modules row, race result; dates. Commit.

### Task 10: Remove `CPUF` from the firmware (later)

**Precondition:** no boot entry carries `rpi5-cpufreq.ko`: for every `/boot/loader/entries/*.conf`, its system's `lib/modules/*/updates/` has no `rpi5-cpufreq.ko*`. Any entry that fails: stop and garbage-collect it first.

- [ ] **Step 1: Write the failing expectation.** `tests/acpi/unified.json`: remove `CPUF`, and list it in the file's absent-devices mechanism (if `acpi_check.py` has none, add `"devices_absent": [paths]` with unit test `test_devices_absent_checked`: fixture device present → exit 1 with `FAIL <path> absent`; absent → exit 0). Run `dev/check-unified.sh`. Expected: FAIL on `CPUF`.
- [ ] **Step 2:** Delete `CPUF` from `LinuxOnly.asi` (and its header comment's mention). `dev/check-unified.sh`. Expected: PASS, `damian-baseline.json` PASS. PatchCheck as Task 6.
- [ ] **Step 3:** Commit; user signs and pushes; flake rev bump; STATUS. Commit.
