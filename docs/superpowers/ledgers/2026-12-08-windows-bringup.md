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
