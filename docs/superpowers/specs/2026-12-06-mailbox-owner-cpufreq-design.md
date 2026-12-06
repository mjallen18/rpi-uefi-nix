# One owner for the VideoCore mailbox: RTC and cpufreq (Pi 5, ACPI boot)

Agreed 2026-12-06. Second of five Linux-compatibility projects (after the
macb/pinctrl-rp1/v3d series; then Wi-Fi, Bluetooth, the header buses).

## Intent

On an ACPI boot two agents drive the VideoCore property mailbox with no
coordination: UEFI runtime services (`rtc-efi` calls GetTime/SetTime, which
reach the PMIC RTC through the mailbox) and our out-of-tree `rpi5-cpufreq`
(direct MMIO on the same mailbox registers). They interleave, so roughly 1%
of RTC reads fail under cpufreq churn (`rtc-efi rtc-efi.0: can't read time`,
`hwclock` failures; seen again 2026-12-06 during project 1's verification).

The firmware's own ACPI contract (damian5466's `ACPI-CONTRACT.md`, "VideoCore
mailbox ownership") already defines the fix: one native driver binds `MBX0`
(`RPI1012`), takes ownership through `_DSM`, and from then on is the only
agent on the mailbox. It serves the RTC to ACPI through a vendor operation
region, which the stock `ACPI000E` Time and Alarm Device (`RTC0`) uses.
Decided with the user: follow that contract, and make the cpufreq driver a
client of the owner.

Same standard as project 1: code worthy of upstream, enforced by checks,
not submitted.

## Goals

- Exactly one agent touches the mailbox after early boot on an ACPI Linux
  boot. The RTC race is gone by construction, not by retries.
- The RTC is served by mainline `acpi-tad` unchanged. Today it already binds
  `RTC0` and registers `rtc1`, but every read fails with EIO because nothing
  serves region space `0x80`.
- cpufreq keeps today's behaviour (1.5–2.4 GHz, 100 MHz steps, all four
  cores in one policy, `schedutil`), driven through the owner.
- `rtc-efi` no longer registers on an ACPI Linux boot (after the handoff
  GetTime returns `EFI_UNSUPPORTED` forever, so a registered `rtc-efi` would
  only produce errors).
- The system clock is set from the RTC at boot as it is today.
- The kernel side joins the `rpi5-acpi` series and passes the same gates as
  project 1 (`dev/kernel-check.sh`, `kernel-patches-checkpatch`,
  `acpi-kernel-modules`).

## Non-goals

- Making mainline's devicetree Pi stack (`bcm2835-mailbox`,
  `raspberrypi-firmware`, `clk-raspberrypi`, `raspberrypi-cpufreq`) work
  under ACPI (approach A, rejected below).
- Other mailbox clients: hwmon (temperature, under-voltage/throttle
  reporting), clocks, power domains. The owner's API is designed so they can
  become further clients later; none are written now.
- RTC wake alarms (`_GCP` advertises none) and RTC battery charging.
- The devicetree boot. It has the same two-agent race (mainline's firmware
  driver plus `rtc-efi`) but is untested with this firmware and out of scope;
  this project must not change it.
- Windows. Its `Pi5Mailbox` driver already follows the contract.
- Submitting anything, registering ACPI IDs.

## Anti-goals (a failure even if it works)

- Touching mailbox registers before `_DSM` function 2 has returned 0, or
  using the mailbox at all if the handoff failed or is unavailable.
- Any change visible to a devicetree boot or to Windows.
- A Linux driver that maps or writes the handoff page directly; the contract
  says it is reached only through AML.
- A second path to the mailbox surviving (the old `rpi5-cpufreq` direct
  MMIO, or `rtc-efi` reaching GetTime) on a system running the new modules.
- Invented `_DSD` properties or compatibles. The `CPUF` node and its
  `raspberrypi,bcm2712-cpufreq` compatible go away.

## Constraints

- Firmware: `rpi5-unified` (deployed `d11f413aaa`). damian's `MBX0`,
  `RTC0`, `_DSM` and region layout are fixed: the Windows contract
  (`tests/acpi/damian-baseline.json`) must keep passing. Our changes are to
  our own additions and to Linux-only code paths.
- Kernel: series on `~/Projects/linux` branch `rpi5-acpi`, base `v7.3.7`,
  appended after the 11 project-1 commits. Same authorship and sign-off rules
  (author Matt Jallen, `Assisted-by: Claude`, the user signs with
  `git rebase --signoff`).
- pi5 keeps out-of-tree modules under `updates/`; no full kernel rebuild.
- The user pushes to GitHub.

## Approaches

- **A. ACPI-enable mainline's Pi stack.** Rejected. Every layer is built on
  OF: `mbox_request_channel()` converts the fwnode reference with
  `to_of_node()` (`drivers/mailbox/mailbox.c`), `rpi_firmware_get()` takes a
  `struct device_node *` and has about 15 callers, `clk-raspberrypi`
  registers an OF clock provider and finds its firmware with
  `of_get_parent()`, and `cpufreq-dt` reads the CPUs' OF nodes. Four
  subsystems and core APIs with many devicetree users would change for one
  ACPI contract, against project 1's "devicetree unchanged" rule, and the
  handoff and region handler would still be new code.
- **B. One new owner driver plus a cpufreq client (chosen).** A small
  firmware driver binds `RPI1012`, performs the contract's handoff, serves
  region `0x80`, and offers a property-transaction API. The cpufreq driver
  is an auxiliary-bus client of it. This keeps mainline's split between the
  firmware transport and its clients, touches no devicetree code, and has
  the shape of existing ACPI vendor-region drivers
  (`surface_acpi_notify`, `lg-laptop`).

The user chose B.

## Decided design

### Owner driver (kernel)

- A platform driver bound by ACPI ID `RPI1012`, in `drivers/firmware/` next
  to `raspberrypi.c` (our call: that is where the Pi firmware transport
  lives). Name left to the builder; one reasonable choice is
  `raspberrypi-acpi.c` / `CONFIG_RASPBERRYPI_FIRMWARE_ACPI`, depending on
  `ACPI && (ARCH_BCM2835 || COMPILE_TEST)`.
- Probe follows the contract's order exactly:
  1. `_DSM` function 0 must report functions 1–3; function 3 must return
     `{1, 0x80, 24, 0, 0xC0000000, 0x40000000}` in shape (version 1, space
     0x80, at least 24 bytes); otherwise fail the probe without touching
     anything.
  2. Map the MMIO from `_CRS` and prepare the property buffer inside the
     window function 3 describes (CPU base 0, VideoCore base `0xC0000000`,
     1 GiB). `rpi5-cpufreq` found that this kernel does not translate
     through `SOCB`'s `_DMA` for this device (its DMA zone spans 4 GiB, so it
     takes the lowest free page and ORs in the alias by hand, with a
     streaming mapping and explicit syncs since `_CCA` is 0). The owner does
     the same, with the numbers from function 3 instead of a hard-coded
     alias: obtain a buffer whose CPU physical address lies within
     [CPU base, CPU base + window), and give the firmware
     `phys - CPU base + VideoCore base`. If the kernel does translate (the
     mapping returns an address already inside the VideoCore window), use
     it as is. Our call: if no buffer can be placed inside the window,
     refuse before the handoff (UEFI keeps the mailbox, `acpi-tad` reads
     fail, nothing races); that is a log line, not a silent fallback.
  3. Install the space-`0x80` address-space handler on the device's own
     ACPI handle (`acpi_install_address_space_handler`), which runs `_REG`
     and sets `RAVL`.
  4. `_DSM` function 2. 0: continue. 1 (busy): retry a bounded number of
     times. 2 or 3, or retries exhausted: the mailbox is off-limits for this
     boot. The driver stays bound with the region handler answering every
     command with failure (so `_GRT` returns Valid=0 and `_SRT` returns
     `0xFFFFFFFF` rather than hanging), registers no clients, and logs once.
     The contract makes any failed attempt irreversible, so there is no
     retry later and no fallback to direct access.
  5. Create the auxiliary device for cpufreq.
- Nothing else may use the mailbox before the handoff: firmware latches a
  fault (`FLT0`) on any failed runtime transaction, which makes function 2
  fail for the rest of the boot. With `rtc-efi` gone and `rpi5-cpufreq`
  removed, UEFI's own GetTime is the only earlier user.
- Unbind and rebind (module reload) are allowed. Removing the handler runs
  `_REG` with 0, so `RTIM` returns invalid time instead of touching an
  unserved region. A repeated function 2 returns 0 (the firmware never
  clears `RQST`, `ACTV` stays 0; `RpiFirmwareDxe.c` `MailboxTransaction`
  and the `_DSM` ASL), so a rebind takes ownership again cleanly.
- Transport: one mutex serialises every transaction (region handler and
  clients). Writes the buffer's bus address with channel 8 to the
  ARM→VC mailbox, waits for the reply on the VC→ARM side. Tag numbers and
  `struct rpi_firmware_property_tag_header` come from mainline's
  `include/soc/bcm2835/raspberrypi-firmware.h`; tags the header lacks
  (`RPI_FIRMWARE_GET_RTC_REG` `0x00030087`, `..._SET_RTC_REG` `0x00038087`)
  are added there. Interrupt (`_CRS` interrupt 65) or polling is the
  builder's call; a timeout must leave the next transaction able to
  succeed (drain stale replies, as `rpi5-cpufreq` does today).
- Region handler: implements the 24-byte layout: command DWORD (1 get,
  2 set), status DWORD (0 ok, `0xFFFFFFFF` failure), then the 16-byte ACPI
  real-time buffer. It translates between that buffer (year, month, day,
  hour, minute, second, valid, time zone, daylight) and the PMIC's UTC
  epoch seconds: tag `GET_RTC_REG`/`SET_RTC_REG` with a two-DWORD body
  {register, value}, register `RpiRtcTime` (0), value a u32 of seconds
  (`RpiFirmwareGetRtc`/`SetRtc`). Get returns valid=1, time zone
  `0x07FF` (unspecified), daylight 0. Set ignores time zone and daylight
  and stores the fields as UTC: `acpi-tad` always sends an unspecified time
  zone and the kernel keeps the RTC in UTC. ASL writes the four time DWORDs
  before the command DWORD and reads status then time after it, so the
  handler acts on the command write and serves reads from its copy.
- Client API, exported in a namespace: one call that runs a single
  property tag (tag, buffer, length) under the mutex, mirroring
  `rpi_firmware_property()`. Our call: auxiliary bus rather than a lookup
  function, so client drivers bind and unbind through the driver core.
  This is the model for later clients too (hwmon, or Linux drivers for the
  firmware-service nodes whose `_DSD` already names `MBX0`): one auxiliary
  device per client, no new ACPI references.
- After a successful handoff the driver calls
  `acpi_dev_clear_dependencies()` so `_DEP` consumers (`RTC0`) can proceed
  (see the boot clock section).

### cpufreq client (kernel)

- A new `drivers/cpufreq/` driver bound to the owner's auxiliary device,
  replacing `rpi5-cpufreq` (whose direct MMIO goes away).
- Behaviour as today: one policy for all four CPUs; frequency table from
  the firmware's min/max ARM clock rate (clock id 3) in 100 MHz steps;
  `target_index` sets the rate; `get` reads the rate back (the firmware
  doesn't always honour a step, so the reported frequency is what it set).
  `cpufreq_register_driver` with the generic attributes. No OPP/devicetree
  use.
- Name left to the builder (e.g. `raspberrypi-acpi-cpufreq`).

### Firmware (rpi5-unified)

- Install an `EFI_RT_PROPERTIES_TABLE` (RpiPlatformDxe). It advertises
  exactly what the firmware supports today. In the existing
  `AcpiExitBootServicesHook`, when ACPI is exposed and the loader is not
  Windows (the same condition as `Rp1PrepareForAcpiLinuxBoot`), clear
  GetTime, SetTime, GetWakeupTime and SetWakeupTime. The Linux EFI stub
  reads the table before ExitBootServices (only for SetVirtualAddressMap,
  which stays set); the kernel reads it after, in `efi_init`, and then
  skips `rtc-efi` (`drivers/firmware/efi/efi.c:438`). The table lives in
  runtime-services memory. Windows sees the same capabilities as today.
- Remove `CPUF` from `LinuxOnly.asi` and `tests/acpi/unified.json`, in a
  later firmware commit, as with project 1's ETH0 clock properties: older
  generations in the boot menu still carry `rpi5-cpufreq`, which binds only
  through `CPUF`. Gate (mechanical, like Task 8's): no boot entry's
  `updates/` contains `rpi5-cpufreq.ko`. `damian-baseline.json` is
  untouched.
- Commits pass edk2's `PatchCheck.py`, signed by the user as before.

### Boot clock

- pi5's kernel (nixpkgs `linuxPackages_latest`): `RTC_DRV_EFI=y`,
  `ACPI_TAD=m`, `RTC_HCTOSYS=y` with `RTC_HCTOSYS_DEVICE="rtc0"`. Today
  `rtc-efi` is `rtc0` and `acpi-tad` `rtc1`.
- With `rtc-efi` gone, `acpi-tad` is `rtc0`, and the RTC core sets the
  system clock when a device named `rtc0` registers
  (`drivers/rtc/class.c:437`, `CONFIG_RTC_HCTOSYS_DEVICE="rtc0"` on pi5).
  For that read to succeed, `RTC0` must probe after the owner has served
  the region. Linux records `_DEP` but honours it only for supplier IDs in
  `acpi_honor_dep_ids` (`drivers/acpi/scan.c:924`).
- Kernel series: one commit adding `RPI1012` to `acpi_honor_dep_ids`. This
  is what `_DEP` exists for and what upstream would expect.
- pi5 runs modules only, so it won't have that commit. The NixOS module adds
  a stand-in: a one-shot unit that sets the system clock from `/dev/rtc0`
  once the owner driver has bound (skipped if the kernel already did it),
  plus the owner driver and `acpi_tad` in `boot.initrd.availableKernelModules`
  so the clock is set early. (See the open question below.)

### Flake

- `kernel-modules/`: a new directory for the owner and cpufreq patches
  with one derivation building both modules (out-of-tree, `updates/`);
  `rpi5-cpufreq/` and `rpi5-cpufreq.nix` are removed; `README.md` records
  the new export commit and patch count.
- `dev/kernel-check.sh` gains the new objects in its targets and modules
  lists (and `CONFIG_*` for them in both configs); the noacpi config must
  still build (the drivers are ACPI-only, so they compile out or depend on
  `ACPI`).
- `modules/default.nix`: description no longer mentions the old cpufreq
  driver; boot clock stand-in as above.
- The flake update ships firmware and modules together (the installer
  writes the firmware on every switch). Older generations in the boot menu
  then boot the new firmware with their old modules: they lose the RTC
  (no `rtc-efi`, no owner) but boot normally; `CPUF` is still there (see
  Firmware), so their `rpi5-cpufreq` keeps working and is the only mailbox
  agent, so no race. Our call: acceptable, documented in STATUS.
- `docs/STATUS.md`: RTC row (now `acpi-tad` through the mailbox owner),
  cpufreq row (new driver), modules row.

### Verification

- Static, per commit: checkpatch `--strict`, `W=1 C=2` builds in both
  configs, no new undefined symbols; `acpi-unified` and `damian-baseline`
  ACPI checks; `PatchCheck.py` on firmware commits.
- On pi5:
  - `rpi-uefi-report` with 0 failed.
  - `/sys/class/rtc/` has only `acpi-tad`; no `rtc-efi` platform device.
  - `dmesg` shows the handoff succeeding and the clock set at boot (stand-in
    or kernel).
  - Race test: `hwclock -r` in a loop (≥ 2000 reads) while a load generator
    forces frequency changes (e.g. alternating `stress-ng` bursts under
    `schedutil`, or toggling `scaling_max_freq`); 0 failures. Before the
    change, the same test on the currently deployed system reproduces the
    roughly 1% failure, recorded as the baseline. The handoff is one-way,
    so any comparison between stacks needs a reboot.
  - `hwclock -w` then a reboot keeps the time (SetTime path).
  - cpufreq: every table frequency reachable via `scaling_setspeed`
    (userspace governor) with `cpuinfo_cur_freq` reporting the firmware's
    rate; `schedutil` scaling under load.
  - Clean `dmesg` from the new drivers.

## Open questions for the user

- **No RTC for kernels without the owner.** The firmware clears the time
  services for every non-Windows ACPI boot at ExitBootServices, before it
  can know whether the kernel will take ownership. A kernel without the
  owner driver (a generic distro ISO, an older generation, a failed module
  load, a BSD) then has no RTC and relies on NTP; it still boots. The
  alternative is to leave the table alone: `rtc-efi` stays `rtc0` and sets
  the clock at boot (before the handoff), but after the handoff every read
  or write through it fails, `hwclock` fails by default (`/dev/rtc` →
  `rtc0`), and `acpi-tad` is a second RTC that works. Recommendation: clear
  them; one working RTC, and the cost falls on configurations without
  NTP and without our module.
- **The `_DEP` commit and pi5.** The series carries the `scan.c` change, but
  pi5 runs modules only, so that commit would be build-checked but never run
  on hardware; pi5 relies on the userspace stand-in instead. The
  alternative is applying that one commit through `boot.kernelPatches`, a
  full kernel rebuild on every kernel bump. Recommendation: stand-in, and
  note in STATUS that the `_DEP` commit is untested on hardware.

## Left to the builder

- Driver, Kconfig and file names; commit boundaries and wording.
- IRQ versus polled replies; the busy-retry count for function 2; timeouts.
- How the RTC buffer conversion is structured (mainline `rtc_time64_to_tm`
  and friends are the expected tools).
- The exact form of the boot clock stand-in (a systemd unit with a udev
  trigger, or a path unit on `/dev/rtc0`), as long as it doesn't step a
  clock the kernel already set.
- The load generator for the race test.
