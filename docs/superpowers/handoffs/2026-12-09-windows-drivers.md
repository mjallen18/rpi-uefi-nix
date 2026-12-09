# Handoff: Pi 5 Windows drivers, improve and expand (2026-12-09)

You are picking up after the Windows 11 ARM64 bring-up on **pi5**, a Raspberry Pi 5 that dual-boots NixOS and Windows 11 Pro. Windows is installed and reaches the desktop. Your job now is to make the existing drivers reliable and to add hardware support that's missing.

Read this whole document before touching the hardware. Two of its rules exist because a mistake wiped the disk's partition table once already today.

## 1. Hard rules (from the user; not negotiable)

- **Ask first, every time,** before:
  - a reboot or a power-plug cycle;
  - flashing firmware or changing a UEFI setting;
  - any disk write on pi5: partitioning, formatting, installing drivers into Windows, or editing Windows' registry/BCD.

  Announce risky steps even when you have a general go.
- **NixOS is the default OS** and must stay bootable. Don't change BootOrder (it's `0005` NixOS, then `0008` Windows Boot Manager). To boot Windows once, set BootNext (procedure in §4).
- **Never write Wi-Fi credentials, product keys or account passwords** into a repo or a transcript. The user types them.
- **damian5466's drivers have no licence** (only `cyw-bluetooth/` carries one). **Don't vendor or redistribute them.** Work happens in the user's own fork. Building locally is fine; pushing and opening upstream PRs/issues are the user's call.
- **Commits** use `git -c commit.gpgsign=false commit --no-gpg-sign` (signing hangs here). The user signs and pushes; never rebase a pushed commit.
  - In edk2 repos: author `mjallen18 <matt.l.jallen@gmail.com>`, trailer `Assisted-by: Claude`, no Signed-off-by.
  - Everywhere else: trailer `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- **Subagents** need an explicit model: haiku, sonnet or opus. Never fable. Reviews run on opus.
- **Stay in the foreground.** Background jobs and subagents die between turns. Foreground `sleep` is blocked: use `timeout N tail -f /dev/null`.
- **Don't sit in long fixed waits** while the user is watching the screen. Poll in ≤60 s slices (a NanoKVM screenshot or an ssh probe), or end the turn and let them say when it's ready.
- **Don't touch sdb or mmcblk0 on pi5.** Never blanket-decrypt secrets and grep them.

## 2. The NVMe danger (read before any Windows disk activity)

The Pi 5's PCIe is **non-coherent** (`_CCA 0`). Windows' inbox `stornvme.sys` assumes coherent DMA, so it reads the disk as blank and writes blind. damian's `nvme/build.py` patches the inbox binary: uncached allocations, plus a cache-clean helper (RVA 0x3A0F0) on the PRP-list `StorPortGetPhysicalAddress` call sites.

**Today's incident.** The patch missed one site. `ScsiUnmapRequest` builds the NVMe Dataset Management (TRIM) range list in the cached SRB extension and passes it at RVA **0xB1D8** without cleaning the cache. The drive then trimmed stale ranges, including LBA 0–33 (the protective MBR and primary GPT). It was repaired from the backup GPT.

- **The fix** is in the fork, branch `nvme-dsm-flush`, commit `8e6d83e`. It's local and not pushed, and covers the **10.0.26100.9278 profile only**. The 9539 profile's equivalent site has not been located.
- **Proven on hardware:** a quick format of p6 trimmed only p6. Every protected region stayed byte-identical.

**Current Windows state:**
- `C:\Windows\System32\drivers\stornvme.sys` is our test-signed fixed build, sha256 `5fd504c5c14e0518…`. It sits in the **inbox path**, as does the DriverStore copy, and the controller binds Microsoft's `stornvme.inf`.
- **Any cumulative update can silently replace it with the unpatched inbox driver.** Mitigations in place:
  - Windows Update is paused until 2027-01-13.
  - TRIM is off (`fsutil behavior query DisableDeleteNotify` → NTFS = 1).
  - **Leave both in place** until the work item in §6.1 is done.
- **Still unverified:**
  - Whether `ProcessPendingIoCommands`' PRP-list pool (sites 0x2c90c, 0x2cd24, 0x2d4f4) is uncached.
  - The crash-dump path (`dump_stornvme`): Windows writes a dump through it on a bugcheck. A bugcheck happened today with no visible damage, but the path is untested.

**Verify after any Windows session that wrote to the disk.** From NixOS, run `~/.cache/winbringup/dsmtest/regions.sh` on pi5. Copy it to `/tmp` first: pi5's `/` is tmpfs. Compare the result against the last `~/.cache/winbringup/install/after-*.txt`.
- These must be identical: `lba0-33`, `tail2048`, `p5-msr`, `p1-files`, `p2-files`.
- These change legitimately: raw `p1` and `p2` (firmware NVRAM in `RPI_EFI.fd`, systemd-boot's `random-seed`) and `p4-esp` (Windows writes its BCD).

Then run a read-only `btrfs scrub start -B -r /nix`. The btrfs "rd 1220" error count at mount is historical (old media errors in a deleted file); only a **change** in it matters.

**Recovery, if LBA 0–33 is ever wrong again.** The backup GPT is at the disk's end. `~/.cache/winbringup/repair/repair.sh` rebuilds the head; it needs the NVMe in a USB enclosure on jallen-nas, and the user runs it with sudo. Regenerate `head34.bin` from the *current* backup GPT first, because the partition table has changed since that file was made.

## 3. Hardware and disk layout

- **Board:** Pi 5. Firmware is the unified EDK2 (`rpi-uefi` flake, ~/Projects/rpi-uefi-nixos). ACPI boot, Secure Boot off (no SecureBoot variable), testsigning on in Windows' BCD.
- **Disk:** Lexar 1TB NVMe, PCI `VEN_1E4B&DEV_1202`, GPT disk GUID `FCAD2F7B-B091-4F42-A29C-7C0B813ECCC3`. Partitions (sectors):

  | Partition | Contents | Start | Length |
  |---|---|---|---|
  | p1 | FIRMWARE (holds `RPI_EFI.fd`) | 2048 | 2095105 |
  | p2 | NixOS ESP | 2099200 | 2097152 |
  | p3 | NixOS btrfs | 4196352 | 1468004352 |
  | p4 | Windows ESP | 1472200704 | 614400 |
  | p5 | MSR | 1472815104 | 32768 |
  | p6 | Windows NTFS | 1472847872 | 455510016 |
  | p7 | WINSETUP-TEMP (WinPE + install media; deletion pending) | 1928357888 | 25165824 |

- **Windows:** 11 Pro 24H2, build **26100** (inbox stornvme 26100.9278). damian tests on **25H2 26200.9539**, so the build mismatch is a suspect for any driver misbehaviour.
- **Installed drivers:** the user installed damian's release (all packages except `nvme`) from a USB stick.
- **Known failure:** `VIDEO_TDR_FAILURE (0x116)` in **Pi5Graphics.sys**, a bugcheck shortly after the desktop came up. Not yet investigated. No dump file was found on p6, so dumps may be off or the dump write may have failed.

## 4. Access and tooling

- **pi5 (NixOS):** `ssh -o IdentitiesOnly=yes -i ~/.ssh/id_ed25519 claude@10.0.1.2`, NOPASSWD sudo.
  - Tools aren't installed; use `nix build --no-link --print-out-paths nixpkgs#<pkg>.out` (or `.bin`). Examples: btrfs-progs, nvme-cli, ntfs3g, dosfstools, python3.
  - efibootmgr: `/nix/store/0p72p7612kykv402h0nkpwam1pg98yvx-efibootmgr-18/bin/efibootmgr`.
- **Boot Windows once.** Do it from NixOS, and ask the user first:
  1. `efibootmgr -n 0008`
  2. `python3 /tmp/rpi-uefi-vars.py --image /boot/firmware/RPI_EFI.fd persist BootNext`. The script is ~/Projects/rpi-uefi-nixos/pkgs/rpi-uefi-vars.py; copy it to `/tmp` after every boot. Runtime NVRAM writes don't survive without this step.
  3. Reboot.
- **Windows has no SSH or network access from here.** Drive it through the **NanoKVM MCP** (`cube_screenshot`, `cube_type_text`, `cube_press_keys`):
  - Win+X then A opens Terminal (Admin); Alt+Y accepts UAC.
  - Keep each typed line under about 150 characters: a long one timed out (`hidg0 i/o timeout`).
  - Screenshots can be stale for a while. Re-shoot before concluding anything.
  - UART console is also attached. Serial logs from earlier sessions are in `~/.cache/winbringup/serial*.log`.
- **Power:** the Home Assistant entity `switch.pi5_plug`, via hass-mcp `entity_action`. Ask first.

**Build toolchain (the main blocker).** damian's `build.ps1` needs x64 Windows with VS ARM64 tools, WDK 10.0.26100.0, KMDF 1.33 and Inf2Cat. This dev box (jallen-nas, Linux) has none of these. Options to settle with the user first:
- (a) The user builds on a Windows machine.
- (b) A Windows VM. `windows-vm` / `windows-arm-vm` aspects exist in /etc/nixos, unwired on jallen-nas.
- (c) Cross-build with clang-cl + xwin + WDK headers. Unproven for KMDF.
- (d) VS Build Tools on pi5's own Windows (ARM64-native; heavy).

What has been done on Linux so far:
- **Binary patching** works: the `nvme/build.py` path, Python only.
- **Signing** works with `osslsigncode`: cert/key in `~/.cache/winbringup/sign/`, CN "pi5 local test signing". **Never commit the key.**
- **Catalog (.cat) creation has not been done on Linux.** It's needed for any PnP package install.
- **WIM editing** works with wimlib.

## 5. Where things are

- **Driver fork:** `~/Projects/rpi5-windows-drivers` (origin github.com/mjallen18/rpi5-windows-drivers). Branch `nvme-dsm-flush` is local only; master tracks damian. It has 23 packages: the rp1-*, bcm2712-*, pi5-*, cyw-bluetooth and nvme drivers. See its README for the table and the build/sign/release flow.
- **Bring-up repo:** `~/Projects/rpi-uefi-nixos`, branch `windows-bringup`.
  - Decision log, with a `Ruling:` line for every call: `docs/superpowers/ledgers/2026-12-08-windows-bringup.md`. Read the 2026-12-09 section.
  - Specs and plans are under `docs/superpowers/`.
- **Scratch and evidence:** `~/.cache/winbringup/`
  - `nvme-src/`: originals, the public PDB (`sym/stornvme.pdb`), disassembly (`stornvme.orig.asm`, `unmap.asm`), the patched builds (`pkg2/` = the DSM fix) and the signed binaries.
  - `wim/boot.dsm.wim`: the WinPE image with the fixed driver.
  - `install/`: `pi5install.cmd` v2 plus before/after hashes.
  - `dsmtest/`: `regions.sh`, the TRIM test and its results.
  - `repair/`: GPT recovery.
- **Memory:** `pi5-windows-nvme-reads-blank.md` and `pi5-windows-ecosystem-2026-12-05.md`, in /home/admin/.claude/projects/-etc-nixos/memory/.
- **Firmware:** unified edk2 commits `e226bb0cde` and `a074566647` (DEBUG build, flashed) are not pushed yet; the user pushes them, then the flake pins get bumped. The edk2 fork layout is in memory `edk2-forks-layout.md`.

## 6. Work, in suggested priority order

1. **Make the NVMe fix update-proof (top priority; blocks re-enabling TRIM and updates).**
   - Install the patched driver as its own package. `pkg2/pi5-stornvme.inf` already exists and binds `PCI\VEN_1E4B&DEV_1202`. A hardware-ID match outranks Microsoft's class match, so inbox updates no longer replace the bound binary.
   - Needs: a test-signed catalog (Inf2Cat, or `makecat`/an osslsigncode-signed .cat built on Linux), and the test cert trusted in Root + TrustedPublisher on pi5.
   - Then restore the inbox `stornvme.sys` path to Microsoft's copy, verify the binding (`pnputil /enum-devices /class SCSIAdapter /drivers`), and re-run the §2 verification. Only after that, with the user, turn TRIM and updates back on.
   - Also locate the DSM site in the 9539 profile, and settle the `ProcessPendingIoCommands` PRP pool question (the PDB and disassembly are in `nvme-src/`).
   - Write up the DSM bug for damian (the user decides whether to send it).
2. **Pi5Graphics TDR crash.**
   - Get a dump: enable a small memory dump only *after* item 1 settles the dump path, or capture over the UART/kernel debugger.
   - Check whether it reproduces on damian's tested build (26200.9539). The cheapest experiment may be in-place upgrading Windows to 25H2, but then the NVMe patch needs the 9539 profile with the DSM fix.
   - Meanwhile the user may disable the device, falling back to Microsoft Basic Display.
3. **Device inventory.** Run `pnputil /enum-devices /problem` and `/enum-devices /connected` and list every device without a working driver. Expected gaps to confirm:
   - **Wi-Fi:** CYW43455 on SDIO. No Windows driver exists in the set; OOBE found no adapter. This is the biggest functional gap.
   - USB (RP1 xHCI) behaviour, audio, the camera/DSI pipeline, PWM/fan, PCIe hotplug.
   - Whether `rp1-ethernet` actually brought up a link: OOBE had no network before the drivers were installed.
4. **Expand support,** each as a new package in the fork, following damian's KMDF layout and the `common/` service interfaces (rp1-service, rp1-clock, rp1-dma, pi5-mailbox, ...). Firmware-side ACPI (`_HID`s, `_DSD`, `_CRS`) is ours to change in the unified edk2 tree if a driver needs it. Windows already binds damian's `_HID`s, so keep them stable.
5. **Cleanup** (each step needs the user's OK):
   - Delete p7 (WINSETUP-TEMP) and boot entries Boot0006/0007.
   - Restore the USB stick's BCD from `BCD.orig` and remove `pi5probe.txt` from it.
   - Move from the DEBUG firmware to a release build.
   - Reset btrfs device stats (`btrfs device stats -z /nix`).

## 7. Working method

The superpowers workflow (brainstorm → spec → plan → execute) is in use, with the ledger carrying a `Ruling:` line for every call. Continue the existing ledger, or start a new one for driver work next to it.

**Evidence before claims.** A Windows-side "it works" is not proof of disk safety: verify from Linux every time.

## 8. Loose ends at handoff

- After the Pi5Graphics bugcheck, from NixOS: the GPT, p1/p2 files and MSR are identical, there are no new btrfs or NVMe errors, and a read-only btrfs scrub (5 min 16 s) found no errors. The disk is clean at handoff.
- The user hasn't yet decided whether to disable Pi5Graphics or turn off crash dumps in Windows.
