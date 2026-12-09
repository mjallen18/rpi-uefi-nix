# Ledger: Windows 11 on the Pi 5, part one

Plan: `docs/superpowers/plans/2026-12-08-windows-bringup.md`. Spec:
`docs/superpowers/specs/2026-12-08-windows-bringup-design.md`.

## Task 1: Preflight

- Ruling: stepping = D0. Board revision E04171 (16 GB Pi 5 rev 1.1, SMBIOS
  board_version), recorded as BCM2712 D0 in the Wi-Fi spec, where the D0
  pin-mux numbers were proven on this board. — damian's D0-only release
  applies. — Cost if wrong: his drivers misbehave; nothing is written.
- Release fetched: damian5466/rpi5-windows-drivers 0.1a,
  `RPi5-Windows-ARM64.zip` sha256 6ceb2086…7cf0 (matches the published
  .sha256), 23 INFs. Kept in the session scratchpad only.
- Tables: live DSDT/SSDT from pi5 (firmware 78c2a0d281), decompiled with
  iasl; compared with a scratch script (not committed).
- Ruling: hwid-diff = clean. Every INF ID has a device Windows can see
  (21 direct matches). `RPI0050` is the `_CID` of header I2C0–3 (a
  package my first parse missed; Rp1Peripherals.asi:172). `RPI00F1` (fan)
  is a conditional `_CID` on PWM1, present only when the official fan is
  detected (`FNRD`); pi5 is in an Argon case, so its absence is expected.
  No INF ID points at a `LINUX_ONLY_STA` device. No duplicate `_HID`/`_UID`
  (PCI0–2 and their AMZN0001 RES0 children have method `_UID`s / distinct
  `_SEG`). — Nothing blocks the install. — Cost if wrong: a device without
  a driver in Task 6, found there.
- Ruling: TZ00 stays visible to Windows. It is a real thermal zone (`_TMP`,
  `_PSV`/`_PSL` passive on the CPUs, `_CRT`); its `_ALx` lists already
  return empty under `\WOSF`, and its `_TZD` names PAG0, which is hidden.
  Not gated pre-emptively (spec: change only what Windows trips on); it
  stays first in Task 5's suspect order. — Cost if wrong: one bisect image.
- Ruling: the `I2cSerialBusV2 (0xFFFF, …)` placeholders are inside RHPX
  (MSFT8000, DSDT line ~7339), the Windows resource hub, where 0xFFFF is
  Microsoft's documented "no target, bus only" convention. Not a hazard
  for Windows; the speed-0 cleanup stays in project 6. — Cost if wrong:
  RHPX fails to start; header buses are a non-goal anyway.
- Ruling: saved-settings = correct, read from the UEFI variables on NixOS
  instead of the setup screen (efivars, 2026-12-08):
  `AcpiPcieEcamCompatMode` = 6 (`ACPI_PCIE_ECAM_COMPAT_MODE_NXPMX6_GRAVITON`,
  "Auto (NXPMX6 / AMAZON GRAVITON)"), `SystemTableMode` = 0 (ACPI),
  `BootOrder` 0000,0003,0004,0002,0001, `Timeout` 5. — These are the
  values setup would show, without depending on the console. — Cost if
  wrong: none; setup reads the same variables.
- Finding: setup could not be reached over the NanoKVM. Esc at the logo
  and keys in systemd-boot had no visible effect; several key writes failed
  with `write /dev/hidg0: i/o timeout` while the firmware ran (the NanoKVM
  enumerates fine under Linux: `3346:1009 sipeed NanoKVM`). NanoKVM
  screenshots also lagged the real state by tens of seconds, so "no
  effect" is not proven. `systemctl reboot --firmware-setup` set
  OsIndications (supported = 0x41) and the firmware cleared it but booted
  normally instead of entering setup. — Task 4 needs a keyboard in Windows
  Setup: resolve with the user before it (physical keyboard, or debug the
  NanoKVM pre-OS HID). The OsIndications behaviour is a firmware item to
  check later, not part of this plan.

## Task 2: Hide the firmware partition from Windows

- Before: `sfdisk -d` saved to the session scratchpad. p1 type
  EBD0A0A2-… (basic data), no attribute bits set.
- Ruling: GPT bits 62/63 can't affect the firmware's variable store. The
  file-backed NVRAM (`VarBlockServiceDxe/FileNvram.c`, ~line 159) opens
  every SimpleFileSystem volume and looks for its two store files by name;
  it saves only when exactly one volume holds a matching store
  (`Match != 1` → no save). It never looks at the partition type or the
  attributes, and EDK2's partition driver doesn't hide basic-data
  partitions for bits 62/63 (Microsoft-defined, type-specific). — Go ahead
  with the attribute change. — Cost if wrong: settings stop saving;
  clearing the two bits undoes it.
- Note for Task 4: no copy of the store files may ever land on another
  volume (the Windows ESP, the installer USB). A second match makes the
  firmware stop saving settings.
- Done (user approved): `sfdisk --part-attrs /dev/nvme0n1 1 62,63`. The
  only `sfdisk -d` difference is p1's `attrs="GUID:62,63"`. (A first try
  with `sgdisk` failed before writing anything, because `nix build` printed
  two outputs.)
- Verified after a reboot: `AcpiPcieEcamCompatMode` 6, `SystemTableMode` 0
  and BootOrder are unchanged, so the firmware still found its store. A
  missing store would have brought back the compiled default (ECAM 3).
  `rpi-uefi-report`: 0 failed.
- Ruling (user, 2026-12-08): no keyboard input before the OS is needed.
  Booting the installer, and Windows itself, is done by setting a one-shot
  `BootNext` from NixOS (`efibootmgr -n <entry>`) and then rebooting; the
  user OK'd `BootNext` changes as needed. The default boot order is never
  touched for this. Each reboot is still asked for. — Windows Setup and
  Windows have their own USB HID drivers, as Linux does. — Cost if wrong:
  if the firmware ignores `BootNext`, the reboot lands in NixOS and we
  look at the firmware's boot manager instead.
- Plan deviation, carried into Tasks 4, 6 and 7: "firmware boot menu" in
  the plan now means "`BootNext` from NixOS". STATUS documents it that way
  until the NanoKVM's keyboard before the OS is fixed (a later item).

## Task 3: NixOS boot entry kept first

- RED: the 5 planned fixture cases plus a sixth, `nixos_not_in_order`,
  all failed with status 127 (the script didn't exist yet). GREEN: 6/6
  PASS.
- Ruling: added `nixos_not_in_order`, for an entry that exists but is
  missing from `BootOrder`; the script puts it at the front. — Firmware
  that rebuilds the order can drop an entry. — Cost if wrong: none; the
  entry is still put first.
- Live dry run on pi5: the real `efibootmgr` listing (no NixOS entry yet)
  gives `-c -d /dev/nvme0n1 -p 2 -L NixOS -l \EFI\systemd\systemd-bootaa64.efi`.
  The ESP was resolved from the partition label, and the file exists on
  p2.
- nix-config branch `pi5-nixos-boot-first` f7d86bb0, draft PR #332.
  `nix eval` of pi5's toplevel works, the unit builds (shellcheck runs via
  writeShellApplication), and `nix fmt` made no changes. ready-check was
  not run.
- Pending: step 8 (deploy and a reboot check). Both are asked for first.
- Deployed #332 to pi5 (user approved). The unit was not started by the
  switch; started by hand, it created Boot0005 `NixOS` and put it first.
- **Finding (blocks the plan as written): UEFI variables written from the
  running OS do not persist across a reboot.** After the reboot,
  `BootCurrent` was 0003, not 0005. The service log for that boot shows it
  had to create the entry *again* (`efibootmgr -c …` at 17:45:03), so the
  firmware never saw Boot0005. `RPI_EFI.fd`'s mtime (17:44:02) is the
  deploy's reinstall, from before the first entry was created. The
  file-backed store is written only at ReadyToBoot, image load and
  firmware-side resets (`VarBlockServiceDxe.c` ~216–272), all during boot
  services. A write after ExitBootServices changes only the RAM copy, and
  the next boot reloads the file. (The memory note
  `pi5-edk2-nvram-fat-readonly` had flagged this as "probably, unverified";
  it is now verified.)
  - Effects: `efibootmgr -n` (the BootNext plan from Task 2's ruling) won't
    work; Windows' `bcdboot` entry and its BootOrder/BootNext changes will
    be dropped too; the boot-order service is harmless but re-creates its
    entry every boot. NixOS stays the default no matter what Windows does.
  - Stopped to ask the user: every way forward from here is a design
    choice (firmware fix, a Linux-side store writer, or a keyboard at boot).

## Task 3b: rpi-uefi-vars

- The user chose option A (a Linux-side tool). The spec was amended and the
  plan has a new Task 3b (7f5f74a).
- RED: the test module failed to import (no tool yet). GREEN: 10/10. The
  tests cover new, replace, absent→delete, an unchanged value as a no-op,
  only the NV region changing, a full store, a bad `_FVH`, a bad
  checksum, keeping other records, and the same name under another GUID.
- Ruling: deleted records get state 0x3C, the firmware's own
  convention (in-transition AND deleted), seen on old BootOrder records
  in pi5's real store. My first version wrote 0x3D; the tests were
  changed to 0x3C (RED: 2 failures) and then fixed (GREEN 10/10). — The
  firmware treats both as deleted, but matching it avoids surprises. —
  Cost if wrong: none either way.
- Ruling: the live store is stock EDK2: auth variable store
  (aaf32c78-…), FV at 0x3b0000 with header length 72, 119 records, about
  56 KB free. Records are found by walking the store, not by hard-coded
  offsets. — Cost if wrong: the tool refuses (exit 1) and writes nothing.
- Dry run on a scratch copy of pi5's real `RPI_EFI.fd`: persisting
  BootOrder + BootNext (BootNext absent → nothing to do) took the store
  from 119 to 120 records and changed 87 bytes; the size is unchanged.
- Flake: check `rpi-uefi-vars-unit` passes; the aarch64 package builds;
  the module installs it. Commit is local (unpushed).
- Live (user approved): backup `/boot/firmware/RPI_EFI.fd.vars-bak`;
  `rpi-uefi-vars persist BootOrder Boot0005` → 306 bytes changed,
  `rpi-uefi-report` 0 failed. After a reboot: `BootCurrent` 0005,
  `BootOrder` 0005,0000,0003,…, ECAM still 6 (store accepted), the service
  had nothing to do. **The tool works on hardware.**
- nix-config #332 updated (18245830): after any change the service runs
  `rpi-uefi-vars persist BootOrder Boot<n>`. Fixture tests RED (4
  failures on the new persist line) → GREEN 6/6. The unit builds against
  the local flake. Against the pinned flake pi5 fails to evaluate until
  the flake bump.
- Ruling: Task 3 step 8 and Task 3b steps 5–6 are done for the behaviour
  that matters (BootCurrent = the NixOS entry after a reboot). pi5
  currently runs #332's first version, which doesn't persist; that is
  harmless, because the stored order already has NixOS first and the
  service does nothing. The redeploy of the persisting version waits for
  the user to push the flake (`windows-bringup`, b4aebf2/e45132e) and the
  input bump. — Nothing in Task 4 depends on the service. — Cost if
  wrong: none until something changes BootOrder in the file.
- Ruling: `RPI_EFI.fd.vars-bak` stays on p1 as a rollback copy. The
  armstub loader reads only `RPI_EFI.fd`, and the file-NVRAM slot scan
  looks only at `RPI_NV0/1.bin` (inactive), so the extra file is inert.
  Delete it at the end of the project.

## Task 4 step 2: BootNext to the installer didn't boot it (2026-12-08)

- Observed: `efibootmgr -n 0001` + `rpi-uefi-vars persist BootNext`, then a
  reboot, booted NixOS (BootCurrent 0005). After boot, BootNext was gone
  from efivars but still live (0x3F) in RPI_EFI.fd. Only BDS deletes
  BootNext, so the firmware read it, tried Boot0001 (auto-created
  `VenHw(…)/USB(2,0)`, the SanDisk WINARM stick; `\efi\boot\bootaa64.efi`
  is present) and fell back. Why 0001 failed is still open.
- Finding (root cause of the unsaved deletion, and a regression since the
  unified firmware): the firmware has not written its variable store back
  at all. MTC is 0x19 in RAM and 0x18 in the file; `LoaderSystemToken`
  (written by systemd-boot every boot) has never reached the file; `.prev`
  (2026-12-07 21:59) has the same 119 records. `ValidateStoreFile`
  (damian's 116bb3deef) requires the file to be exactly `PcdFdSize`;
  487850a28e set the FD to 0x3e0000 while the last region ends at 0x3d0000,
  and the built image is 0x3d0000. So `CheckStore` fails on every volume,
  `mFvInstance->Device` stays NULL and no dump ever happens. The October
  NVRAM fix (FAT read-only attribute) is intact (`mattrib`: `A` only).
- Ruling: fix the check, not the layout: edk2-platforms rpi5-unified
  e226bb0cde accepts `Offset + FvLength <= Length <= PcdFdSize`. Shrinking
  the FD in the .fdf would move the memory map (RaspberryPiMem.c places RAM
  after `PcdFdSize`) and the DTB placement. — Keeps the image size, so the
  installer's NV carry-over and `rpi-uefi-vars` keep working unchanged. —
  Cost if wrong: still no saves; nothing worse than today, the store and
  the file layout are untouched.
- Ruling: cleared the stale BootNext in the file (`rpi-uefi-vars persist
  BootNext` with none in efivars → record marked deleted). — With no
  firmware saves it would fire on every boot, and boot the installer every
  time once 0001 starts working. — Cost if wrong: none; BootNext is
  one-shot by definition.
- Deferred: `NvramFileLoad.c:38` compares a slot's FirmwareSize with
  `PcdFdSize` the same way; FILE_NVRAM is off, so it doesn't bite yet.
- Built locally (dev/check-unified.sh, cross): layout + damian baseline +
  unified ACPI checks pass. Not flashed: needs the user's go.

## Store fix on hardware; USB dead in the firmware (2026-12-08)

- e226bb0cde installed on pi5 (NV carried over, old image kept as
  `RPI_EFI.fd.pre-fix`), rebooted with the user's OK. Saves work: file
  written during firmware boot, MTC 0x19 then 0x1a, and a BootNext=0001
  retest left BootNext deleted (0x3D) in the file. The BootNext path is
  correct end to end.
- Boot0001 still fails. `ConInDev` (the input devices the firmware actually
  connected) holds only the four UART terminal types, no USB keyboard: the
  firmware enumerates nothing on USB. That explains both the dead NanoKVM
  keyboard before the OS and the USB boot. The user says both worked
  before. XhciDxe/UsbBusDxe/UsbKbDxe/UsbMassStorageDxe are in the build.
- Suspect: 87468fdddd made `PcieInitRc` return `PcieWaitForLinkUp`'s
  status (100 ms), and a failing segment is skipped before PciBusDxe. If
  RP1's link on segment 2 needs longer, RP1 (and its two XHCIs) vanish in
  UEFI while Linux, which re-inits PCIe, is unaffected. The inbound-window
  rounding in the same commit is a no-op (64 GB is a power of two).
- Experiment branch exp/pcie-link-status (3980b7ffce): that hunk undone,
  built, checks pass. Not flashed: needs the user's go.

## Firmware USB: cause found (2026-12-08)

- 3980b7ffce (link-status skip undone) on hardware: ConInDev still only
  the UART terminals. Not the cause.
- User: the NanoKVM keyboard worked at the logo on the pre-unified
  firmware (c581cc3e6c). That tree's Rp1BusDxe has
  `Rp1BusUsbHostBringUp` (6ba40951dd): enable the USBH0/1 microframe and
  suspend clocks, DWC3 host mode, PHY suspend off, GFLADJ 30 MHz. The
  unified tree has none of it (no such register anywhere).
- Ruling: port it as-is into the unified Rp1BusDxe (rpi5-unified
  a074566647), called before the XHCIs are registered; dropped the
  bisect. — The only USB code the old tree had and the unified one lacks.
  — Cost if wrong: one flash and reboot; fall back to the bisect.
- Built (cross), layout + ACPI checks pass. Not flashed: needs the go.
- a074566647 on hardware (user's go): ConInDev still UART only, and
  BootNext=0001 still falls back to NixOS. The USB bring-up port alone
  doesn't fix firmware USB. The dsc/fdf USB/PCIe/RP1 entries match the old
  tree; Rp1BusDxe Start has no early exit before registration; Rp1Handoff
  runs only at ExitBootServices.
- Next (needs the user's go, a disk write): `startup.nsh` + `pi5diag.tag`
  on p1's root, BootNext=0004 (UEFI Shell): the shell's path covers every
  FS root, so it runs unattended, dumps map/devices/drivers/devtree/pci/
  NonDiscoverable/UsbIo before and after `connect -r` to p1, then resets.

## 2026-12-09 — NVMe under Windows

- Finding: WinPE saw the NVMe as blank (no GPT, Disk ID 0) with the inbox stornvme. Cause: Pi 5 PCIe is non-coherent (_CCA 0) and inbox stornvme does no cache maintenance; damian's `nvme/` patch fixes DMA allocations + PRP-list cache maintenance. Our PCIe code differs from damian 313a8915f8 only trivially, so no firmware change.
- Ruling: build the patched driver from the user's fork (mjallen18/rpi5-windows-drivers, nvme/build.py) against the stornvme.sys in our own boot.wim (10.0.26100.9278, dd01b8ac…), hardware ID PCI\VEN_1E4B&DEV_1202; sign it with a local self-signed test cert (~/.cache/winbringup/sign, never in a repo) via osslsigncode, and swap it for the inbox stornvme.sys in boot.wim index 2, with testsigning (16000049) on the Setup loader — no catalog/Inf2Cat needed on Linux — cost if wrong: one more boot cycle; SFC/Windows Update could restore the inbox binary later on the installed system, so the release's proper package install stays the long-term path.
- Result: Disk 0 shows the real GPT, 4 partitions, 217 GB free between p3 and p4; the ~6-minute post-ExitBootServices stall did not occur (Setup up in ~2 min), so it was most likely the inbox driver timing out.
- Note: the probe log goes to the first volume with \sources\install.swm, which is now p4 (C:), not the stick (D:).
- Side finding (deferred): AdjustPciReservedMemory "Mem32 discovery failed (Device Error)" keeps the full Mem32 RAM reservation; safe, costs reclaimable RAM.
- Incident: the scripted install (diskpart into the p3–p4 gap, DISM, bcdboot; patched driver) zeroed LBA 0–33 (protective MBR + primary GPT, all but LBA 3). The Pi bootloader and Linux saw no partitions. The backup GPT was intact.
- Ruling: repair offline, with the NVMe in a USB enclosure on jallen-nas. Rebuild LBA 0–33 from the backup GPT, guard on byte-equality with a read-only dump (not on an assumed state), write 34 sectors and read them back; the user ran it with sudo. — Smallest write that restores the table; p1–p3 were untouched. — Cost if wrong: a bad table, recoverable again from the unchanged backup and the dump.
- Result: the repair was verified. The Windows partitions are now p4 ESP / p5 MSR / p6 NTFS and WINSETUP is p7 (Boot0007 recreated). Normal writes then checked out in WinPE (a 64 MiB pattern file via copy and xcopy /j, 400 small files via robocopy): all matched from Linux.
- Root cause (public PDB 1C4CEA08EA1370ABD12231F4310BD5201): `ScsiUnmapRequest` builds the NVMe Dataset Management (TRIM) range list in the cached SRB extension, then passes it to StorPortGetPhysicalAddress at RVA 0xB1D8 without cleaning the cache, so the drive read stale ranges and deallocated LBA 0–33.
- Ruling: add 0xB1D8 to the patch's PRP_SITES (fork branch nvme-dsm-flush, 8e6d83e, local only; 9278 profile only, the 9539 site is not located). Output c87f9998…; the only diffs from the old build are the checksum, one bl to the flush helper, and one dynamic relocation fewer. — One more use of damian's existing helper, no new code. — Cost if wrong: TRIMs still go stale; caught by the test below before any real install.
- Side finding: btrfs read_io_errs 944 on p3 were 4 NVMe media errors (sct 2/sc 0x81) in an archived journald file from Sep 2025 (372 unsafe shutdowns on the drive). Not TRIM damage: there were no checksum errors. The file was deleted with the user's OK; a re-scrub found no errors.
- Test (user's go): boot.wim with the fixed driver (signed 5fd504c5…); dsmtest.cmd guarded on disk, GPT ID, 7 partitions and p6's offset/type, then quick-formatted p6 (a full-volume TRIM) and made and deleted 64 files (no defrag.exe in WinPE, so no retrim). Result: the GPT head and tail, p4, p5 and the p1/p2 files are byte-identical; 40/40 samples of p6's old data read zero (so TRIM ran and hit p6); the new NTFS is valid; p4/p7 FAT is clean; the btrfs scrub found no errors. The DSM fix is proven for this path.
- Reinstall (user's go): pi5install.cmd v2 reformats p4/p6 in place (guards: driver size 265616, disk, GPT ID, 7 partitions, p4/p6 offsets and types) and applies Windows 11 Pro (index 3) with the DSM-fixed driver over the drivers and DriverStore copies (both 5fd504c5… checked from Linux). PI5INSTALL OK. The GPT head and tail, MSR and p1/p2 files are byte-identical afterwards.
- Ruling: create "Windows Boot Manager" from Linux (Boot0008, HD(4)/\EFI\Microsoft\Boot\bootmgfw.efi), BootOrder 0005,0008,…, persisted into RPI_EFI.fd with BootNext=0008. — bcdboot ignores /addlast with /s, and its runtime entry doesn't survive on this firmware (same as the first install). — Cost if wrong: Windows unreachable except via BootNext; NixOS stays the default either way.
- Result: Windows boots from the NVMe to "Getting ready" (first-boot setup). OOBE is the user's.
