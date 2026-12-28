# Windows 11 on the Pi 5: install and daily use on the unified firmware

Agreed 2026-12-08. Fifth project of the series, taken ahead of project 5
(v3d through the NanoKVM) and project 6 (header buses) at the user's
request. This is part one of two: install Windows and make it daily-usable
with damian's driver release. Part two (a driver toolchain and our own
drivers for the gaps, Wi-Fi first) is brainstormed after this one ends,
once the real gaps are known.

## Intent

pi5 should dual-boot Windows 11 ARM64 next to NixOS, from the same
`rpi5-unified` firmware image, and Windows should be good for **general
daily use** (user, 2026-12-08). "Done" means the user can sit at it through
the NanoKVM or a monitor and browse, use applications and watch video
without the Pi falling over, not merely that Setup finished.

## Recon (2026-12-08)

- Firmware: `rpi5-unified` 78c2a0d281 (`~/Projects/edk2-platforms-unified`),
  damian5466's port plus our Linux additions; damian's `_HID`s kept
  (`ACPI-CONTRACT.md`).
- OS detection exists: `ConfigTable.c` hooks ExitBootServices, looks for
  "winload" in the caller's PDB path, and for Windows (a) sets ECAM to
  NXPMX6 when the saved mode is one of the "Auto" values, (b) sets `\WOSF`
  = 1, (c) skips `Rp1PrepareForAcpiLinuxBoot` and keeps the RT time
  services. `LINUX_ONLY_STA` (`AcpiTables.h`) hides WDT0, V3D0, PAG0 and the
  Linux fan devices when `\WOSF` is set. Not yet checked against a Windows
  boot: `TZ00` (in `LinuxOnly.asi`), and the `_DSD` additions on BTU0,
  BTH0, GIO0/GIO1 and the Wi-Fi SDIO2 node, and the
  `I2cSerialBus(0xFFFF, …)` placeholders in `Rp1Header.asi`.
- Windows has never booted on the unified image. An earlier fork booted the
  installer once ECAM was right; its 0xA5 (duplicate `PRP0001` `_UID 0`)
  was fixed there.
- Disks on pi5 (`sfdisk -l`, 2026-12-08), NVMe GPT `FCAD2F7B-…`:
  - p1 1023 MiB, **type Microsoft basic data**, `disk-main-pi5-FIRMWARE`
    (`RPI_EFI.fd` + the variable store). Windows mounts basic-data
    partitions with a drive letter.
  - p2 1 GiB ESP (systemd-boot), p3 700 GiB btrfs (NixOS root).
  - ~230 GiB unallocated after p3.
  - `sda` 114.6 GB WINARM installer USB (vfat), `sdb` NanoKVM virtual
    disk, `mmcblk0` microSD (unknown partition): neither touched.
- Boot order (`efibootmgr`): `0000` UiApp, `0003` NVMe (auto-created,
  removable path on p2), `0004` Shell, `0002` SD, `0001` USB. BootCurrent
  0003.
- Driver release: damian5466/rpi5-windows-drivers 0.1a, 23 KMDF drivers,
  test-signed, **D0 stepping only**, no licence (cyw-bluetooth MS-PL).
  eggfly wifi-cyw43455 (GPL-3.0+) works on CM5, untested on Pi 5.

## Goals

1. Windows 11 ARM64 installed on the free NVMe space with **its own ESP**;
   NixOS, its ESP and the firmware partition unchanged.
2. The OS is chosen from the **firmware boot menu**. The default (no key
   pressed) is always NixOS, restored at every NixOS boot; Windows'
   one-shot `BootNext` is honoured so update restarts finish in Windows.
3. Under Windows, with damian's release installed by the user:
   NVMe, USB (keyboard, mouse, storage), HDMI display at native
   resolution, Ethernet, HDMI audio, Bluetooth (input device and audio),
   correct clock after reboot, and no thermal runaway under sustained load.
   GPU acceleration (v3d) if the release's driver works; Wi-Fi is part two.
4. A daily-use soak: an hour of browsing plus video playback (user at the
   keyboard) with no bugcheck, hang or throttle-to-crawl.
5. Linux on the ACPI boot does not regress: `rpi-uefi-report` 0 failed
   after every firmware change, and damian's contract baseline
   (`tests/acpi/damian-baseline.json`) still passes.
6. A `Windows` section in `docs/STATUS.md`: a row per device, with the
   driver that serves it and the date/firmware it was seen working.

## Non-goals

- Our own Windows drivers, the WDK/msvc-wine toolchain, Wi-Fi under
  Windows (part two).
- Header GPIO/I2C/SPI/PWM under Windows; the Argon case fan (project 6).
- The per-device `_DSD` patcher rework (project 6), unless a Windows
  failure points at it.
- Secure Boot. Windows runs test-signed with Secure Boot off permanently
  (accepted by the user with driver option C).
- Redistributing damian's binaries: nothing of his goes into a repo, the
  flake or a Nix store path we publish.

## Anti-goals

- Any filesystem write to the firmware partition, NixOS's ESP or the btrfs
  root by Windows Setup or by Windows afterwards. UEFI variable writes
  through `SetVariable` (boot entries, `BootOrder`, `BootNext`) are
  allowed: they land in the variable store on p1 through the firmware,
  exactly as Linux's do (*my call*; builder check, 2026-12-08).
- A firmware change that fixes Windows by breaking Linux, or by changing a
  `_HID`/`_CID`/`_CRS` damian's drivers bind to.
- A default boot that lands in Windows (an unattended reboot of pi5 must
  come back as NixOS).
- Product keys, account passwords or Wi-Fi credentials in a repo, a ledger
  or a transcript.

## Constraints

- Every reboot, firmware flash, UEFI setting change, disk write and
  power-button press is asked for first, every time.
- Evidence is NanoKVM screenshots (console, setup, Setup, Windows desktop)
  and, on the Linux side, command output.
- The user types the product key, the account and any passwords, and
  installs damian's release (downloads, `bcdedit /set testsigning on`,
  `pnputil`), with the agent driving or guiding through the NanoKVM only
  where the user says so.
- Firmware changes meet the upstream-quality bar of projects 1–4 (LF,
  PatchCheck clean apart from sign-off/line endings, author
  `mjallen18 <matt.l.jallen@gmail.com>`, `Assisted-by: Claude`, no
  Signed-off-by), go on `rpi5-unified`, and are pinned in the flake only
  after the user has signed and pushed them (`git ls-remote` first).
- Ledger with a `Ruling:` line per decision, as projects 1–4.

## Approaches

**Drivers.**
- A. damian's release for everything, ours only for gaps.
- B. Clean-room drivers for everything (redistributable; months).
- **C. A now, replace his drivers one at a time later (chosen by the user).**
  This project is A; replacements are part two or later.

**Disk.**
- A. Share NixOS's ESP; systemd-boot lists Windows.
- **B. Windows gets its own ESP; the OS is picked in the firmware boot menu
  (chosen by the user).** A Windows update can never touch systemd-boot's
  files.
- C. Install to the microSD. Ruled out: too slow for daily use, card
  contents unknown.

**Toolchain** (for part two, recorded here): msvc-wine plus WDK NuGet
packages on jallen-nas, spiked before relying on it (user agreed); Windows
ARM64 VM and on-Pi builds rejected.

**Firmware:** boot the current image unchanged first; change only what
Windows actually trips on (*my call*, user agreed).

## Design

0. **Preflight (read-only, then one setup read).**
   - Confirm pi5's SoC stepping is D0 (damian's release is D0-only); if it
     is C1, stop and bring it to the user.
   - Diff the `_HID`s in damian's 0.1a INF files against the unified DSDT
     (`acpidump` on pi5 as root): every INF hardware ID should name a device
     the tables have, with `_STA` 0xF under `\WOSF` = 1. Any mismatch is a
     finding before install, not after.
   - Reboot into setup (ask first) and read, without changing: ECAM
     Compatibility Mode (must be "Auto (NXPMX6 / AMAZON GRAVITON)"), System
     Table Mode (ACPI or ACPI + Devicetree), boot order. Screenshots.

1. **Hide the firmware partition from Windows (disk write; ask first).**
   Set GPT attributes on p1: bit 62 (hidden) and bit 63 (no drive letter),
   which Windows honours for basic-data partitions; Linux and the firmware
   ignore them. Check that the firmware still finds `RPI_EFI.fd` and the
   variable store on the next boot (settings intact). *My call*: changing
   p1's type GUID instead would also hide it, but the firmware may look
   the partition up by type; the attributes are the smaller change.
   Ruling recorded on what the firmware actually uses.

2. **Install (disk writes; ask first; user at the keyboard).**
   - Boot the WINARM USB from the firmware boot menu.
   - Windows Setup reuses the first ESP on the target disk, so a plain
     "install to unallocated space" would land in NixOS's ESP. Instead,
     from Setup's command prompt (Shift+F10): `diskpart` creates, in the
     free space, a 300 MiB FAT32 ESP, a 16 MiB MSR, and an NTFS partition
     for the rest; then `dism /Apply-Image` from `install.wim`/`.esd` to
     the NTFS partition and `bcdboot C:\Windows /s <new ESP> /f UEFI`.
     *My call*: this is the one route that controls which ESP gets the
     boot files; the alternative (temporarily retyping p2 so Setup can't
     see it) writes to NixOS's partition table entry and is easier to get
     wrong. Exact volume letters are checked with `list volume` before any
     `format`/`apply`.
   - No recovery partition (*my call*: saves space, nothing in this project
     needs WinRE; can be added later).
   - Before the first Windows boot, re-check from NixOS that p1–p3 are
     byte-for-byte as before where it matters: `sfdisk -d` matches apart
     from the new entries, p2's file list is unchanged, NixOS boots.

3. **Boot order (UEFI setting; ask first).** The user chose: NixOS is the
   default, always (2026-12-08). `bcdboot`, and later some Windows updates,
   put "Windows Boot Manager" at the front of `BootOrder`.
   - Give NixOS an explicit boot entry for systemd-boot on p2
     (`\EFI\systemd\systemd-bootaa64.efi`) instead of relying on the
     auto-created removable-media entry `0003`, whose target becomes
     ambiguous once a second ESP with its own `\EFI\BOOT\BOOTAA64.EFI`
     exists. Check first whether pi5's NixOS config already manages an entry
     (`boot.loader.efi.canTouchEfiVariables`).
   - A small systemd service in nix-config's pi5 host runs at every NixOS
     boot and moves that entry to the front of `BootOrder` if it isn't
     already. It never touches `BootNext`, so a Windows update's restarts
     still finish in Windows, while an ordinary reboot or power cut comes
     back as NixOS. It changes nothing when the order is already right.
     (*My call* to put it in nix-config, not the flake's module: it is
     host policy for a dual-boot pi5, not something every user of the flake
     wants.)
   - Windows is picked from the firmware boot menu.

4. **First boot and OOBE.** Ethernet has no driver yet, so OOBE needs the
   offline-account path (`oobe\bypassnro` or equivalent for the build on
   the USB). The user does OOBE.
   - If Windows bugchecks or hangs before the desktop: read the saved ECAM
     setting first (memory `pi5-ecam-mode-per-os`), then capture the stop
     code over the NanoKVM, then bisect firmware tables by `\WOSF`-gating
     the suspects in this order: `TZ00`, the I2C placeholders, the new
     `_DSD` blocks. Each fix is a firmware commit with a Linux
     `rpi-uefi-report` check before it is called done.

5. **Drivers (user installs damian's release).** `bcdedit /set testsigning
   on` (Secure Boot already off), reboot, then install the release's INFs.
   Order: storage/USB fixes if any, Ethernet, display, audio, Bluetooth,
   v3d, the rest. After each group, Device Manager screenshot; anything
   with a yellow bang is logged with its hardware ID and error code.
   - A device that fails because of our firmware (a `_DSD`, a pin route, a
     changed resource) is fixed in firmware, Linux-checked, signed by the
     user, re-flashed (ask first).
   - A device that fails inside damian's driver with correct tables is a
     **gap** for part two, recorded, not fixed here.

6. **Daily-use soak.** User at the keyboard: an hour of browsing and video,
   a Bluetooth input device, HDMI audio, a reboot; Windows clock correct
   after the reboot; CPU temperature under sustained load (Task Manager or
   a sensor read) stays out of runaway. Pass = no thermal shutdown, no
   bugcheck, and the user judges it usable; SoC throttling at its own limit
   is acceptable (*my call*: the Argon case's fan controller is inert on the
   ACPI Linux boot too, so Windows gets the same cooling Linux has today;
   fan control is project 6).

7. **Linux regression and docs.** Boot NixOS (default boot), run
   `rpi-uefi-report` (0 failed), run the contract baseline. Write the
   STATUS `Windows` section and the gap list that seeds part two.

## Left to the builder

- Exact `diskpart` sizes beyond those above, and drive letters.
- How damian's release is fetched onto the Pi (USB stick, NanoKVM virtual
  disk, or the network once Ethernet works) — whatever the user prefers on
  the day.
- Ordering inside step 5 when a driver depends on another.

## Verification limits (recorded)

- One board, one stepping (D0), one Windows build (whatever is on WINARM).
- Wi-Fi under Windows is not tested here.
- "Daily use" is judged by the user in a one-hour soak, not a long-term
  stability run.

## Amendment (2026-12-08): persisting variables written by an OS

Found in Task 3: the firmware writes its variable store to `RPI_EFI.fd`
only during boot services (ReadyToBoot, image load, firmware resets). A
variable that an OS writes at runtime (`efibootmgr`, `bcdboot`) is lost at
the next reboot. That breaks the boot-order service and the plan to boot
the installer, and Windows, with `BootNext`. The NanoKVM keyboard doesn't
work before the OS either.

The user chose a Linux-side tool (2026-12-08). A firmware fix stays a later
item.

- **`rpi-uefi-vars persist NAME...`** (flake, `pkgs/`). For each name it
  reads the live variable from `/sys/firmware/efi/efivars` (EFI global
  GUID). It writes the variable into the authenticated variable store in
  `RPI_EFI.fd`: append a new record with state VAR_ADDED and mark the old
  record VAR_DELETED. A name that has no live variable is marked deleted.
  Before and after writing, it checks the FV header (`_FVH`, checksum) and
  the store header (auth GUID, formatted/healthy). It writes a temporary
  file in the same directory, fsyncs it and renames it over the original;
  if the store is full or invalid it writes nothing. It never touches
  anything outside the NV region. The offset and length come from the FV
  header found at the image's known NV base (0x3b0000 on RPi5, 0x20000
  long), not from hard-coded record positions.
- **Uses:**
  - the nix-config boot-order service runs `persist BootOrder Boot<NixOS>`
    after it changes anything;
  - booting the installer or Windows once is
    `efibootmgr -n <n> && rpi-uefi-vars persist BootNext`.
  
  Windows' own runtime writes stay volatile, which suits "NixOS is the
  default". The cost is that a Windows update's restarts land in NixOS, and
  the user sends them back to Windows with the same one-shot command
  (*my call*; part two may add damian's file-backed NVRAM mode with his
  `pi5-nvram` driver if that turns out to matter).
- **Rejected:**
  - Enabling the firmware's unused file-backed mode (`FILE_NVRAM`, the
    `RPI_NV0/1.bin` slots, the `RpiNvramFileSnapshot` export) needs a
    firmware build flag, a config.txt initramfs entry, seeding the slot
    files and an agent on each OS. It is bigger, and nobody uses it today:
    damian's own config.txt doesn't enable it.
  - A firmware-side fix that keeps the runtime changes in memory across a
    reset depends on the Pi 5 keeping DRAM through a reboot, which is
    unverified.
