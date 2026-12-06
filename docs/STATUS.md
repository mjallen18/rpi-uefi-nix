# What works

Status of each feature on real hardware, with Linux (NixOS, mainline kernel
from nixpkgs `linuxPackages_latest`) unless noted.

- **Works**: seen working on hardware.
- **Works (`acpi.enable`)**: works only with the module's ACPI kernel modules.
- **Untested**: should work, or might, but nobody has checked.
- **No**: known not to work.

"Verified" is when it was last seen working and on which firmware. The
current pin is edk2-platforms `d11f413aaa` (branch `rpi5-unified`):
damian5466's Pi 5 port, whose ACPI contract his Windows drivers bind to,
with this project's Linux support added on top. Rows whose date carries
`d11f413aaa` were verified on it; the others come from earlier firmware,
built from mjallen18's own port. See `docs/superpowers/specs/2026-12-05-pi5-unified-firmware-design.md`.

## Checking a board

The NixOS module installs `rpi-uefi-report`. It prints one line per feature
below with the evidence (driver, module path, link speed, ...). Run it as root
so it can read the firmware partition and the kernel log:

```sh
sudo rpi-uefi-report
```

Outside NixOS: `nix run github:mjallen18/rpi-uefi-nix#rpi-uefi-report -- /boot/firmware`.

To update this page, run the report after a deploy and change the rows it
contradicts, with the date and `bios_version` it printed.

## First boot: firmware settings

These live in the UEFI variable store, not in the build. A fresh store
(first install, or after deleting `RPI_EFI.fd`) starts from the compiled
defaults. Change them in the setup menu (Esc at boot):

| Setting | Needed value | Compiled default |
| --- | --- | --- |
| System Table Mode | ACPI + Devicetree, or ACPI | ACPI + Devicetree on the Pi 5 (the module's `systemTableMode`) |
| ACPI / Device Tree → PCI Express → ECAM Compatibility Mode | Auto (NXPMX6 / AMAZON GRAVITON) | Auto (NXPMX6 / Arm DEN0115) |

Linux has only been verified with Graviton; the DEN0115 default is untested.
Plain "AMAZON GRAVITON" works for Linux but hangs the Windows installer; the
Auto mode picks per OS.

## Raspberry Pi 5, ACPI boot (`acpi.enable = true`)

| Feature | Status | How | Verified |
| --- | --- | --- | --- |
| Boot via systemd-boot | Works | | 2026-12-05, `d11f413aaa` |
| Boot via Limine | No | Limine 12.5.2 can't match its boot volume under this firmware and waits for a keypress | 2026-08-05 |
| UEFI settings persist | Works | Installer keeps `RPI_EFI.fd` writable and carries the variable store over each install | 2026-10-07 |
| Variables set from Linux (`efibootmgr`, `bootctl`) persist | Untested, probably no | The store seems to be written back only from boot-time events, not runtime calls (unconfirmed) | |
| RTC | Works, with occasional read failures | `rtc-efi` through UEFI runtime services; in step with system time. About 1% of reads fail while `rpi5-cpufreq` changes frequency: both use the VideoCore mailbox without coordinating (33 of 2,458 reads under 9 minutes of load). `hwclock -r`, which polls the clock, and a single read early in boot are likely to hit one | 2026-12-06, `d11f413aaa` |
| NVMe (PCIe x1 slot) | Works | Gen3 x1 (8.0 GT/s with `pciex1_gen=3`), needs the ECAM setting above | 2026-12-05, `d11f413aaa` |
| PCIe MSI | No | The MSI controller is devicetree-only; devices use one shared INTx | 2026-12-05, `d11f413aaa` |
| USB (both RP1 controllers) | Works | Platform xHCI (`xhci-plat-hcd`, in the module's initrd list) | 2026-12-05, `d11f413aaa` |
| Gigabit Ethernet | Works (`acpi.enable`) | `macb` from the rpi5-acpi series (`kernel-modules/`), 1000 Mb/s, 74 MiB/s download; named `end0` by the module. The firmware describes no clocks to it, so MDIO runs at the slowest divider and hardware timestamping (PTP) isn't offered | 2026-12-06, `d11f413aaa` |
| Wi-Fi | Probably broken | `brcmfmac` over SDIO. Worked on mjallen18's firmware (2026-10-07). On `d11f413aaa` the SDIO controller times out on commands at boot: the BCM2712 D0 needs an SDIO pin-mux change damian's firmware lacks (one exists in eggfly/rpi-windows-arm64-drivers `uefi/`, BSD-2-Clause-Patent). Not tried with `brcmfmac` loaded: the test board blacklists it | 2026-12-05, `d11f413aaa` |
| Bluetooth | No | damian's firmware describes Bluetooth as a UART device (`BTU0`/`BTH0`) that Linux has no driver for, so no `hci0` appears. On mjallen18's firmware `hci0` registered through `btsdio`, but nothing used it | 2026-12-05, `d11f413aaa` |
| Watchdog | Works | Firmware node `WDT0`, in-kernel `bcm2835_wdt`, armed by systemd. A forced panic reset the board (2026-10-07) | 2026-12-05, `d11f413aaa` |
| 40-pin header: I2C1 (GPIO2/3) | Works | Firmware node `I2C1`, in-kernel DesignWare driver; an OLED on it worked (2026-10-07). I2C0, I2C2 and I2C3 now probe too, so the header bus is `/dev/i2c-1` (was `i2c-0`); the Argon case daemon still starts cleanly | 2026-12-05, `d11f413aaa` |
| 40-pin header: GPIO + interrupts | Works (`acpi.enable`) | `pinctrl-rp1` from the rpi5-acpi series; all three banks on RP1's one shared interrupt. 1,000 of 1,000 edges on GPIO17 delivered while 74 MiB/s of Ethernet traffic used the same line | 2026-12-06, `d11f413aaa` |
| 40-pin header: SPI, UART, PWM, other I2C | No | Not described in the ACPI tables | |
| CPU frequency scaling | Works (`acpi.enable`) | `rpi5-cpufreq`, 1.5–2.4 GHz in 100 MHz steps, `schedutil`. The firmware doesn't always honour a step: asked for 2.1 GHz once, it set 2.4 | 2026-12-05, `d11f413aaa` |
| Thermal zone + fan | Works | ACPI thermal zone, four `acpi-fan` levels (50–75 °C active trips) | 2026-12-05, `d11f413aaa` |
| Passive throttling (80 °C trip) | Untested | The four Processor cooling devices are bound to the trip; never seen it fire | 2026-12-05 |
| Driver modules load at boot | Works (`acpi.enable`) | `macb`, `pinctrl-rp1`, `v3d` and `rpi5-cpufreq` all load from `updates/` during boot | 2026-12-05, `d11f413aaa` |
| GPU (V3D, render node) | Works (`acpi.enable`) | `v3d` from the rpi5-acpi series, Mesa on V3D 7.1.10.2 (up to OpenGL 3.1). An offscreen GL render read back the expected pixels twice, each time waking the GPU from runtime suspend | 2026-12-06, `d11f413aaa` |
| Display | Firmware framebuffer only | `simpledrm` console; no KMS | 2026-12-05 |
| HDMI audio | No | | |
| Debug UART (`ttyAMA0`) | Works | The only PL011 under ACPI | 2026-10-07 |
| Secure Boot | Untested | | |
| ACPI table errors | None | Kernel log is clean apart from the `arch_timer` EL2 virtual-timer warning, which devicetree boots print too | 2026-12-05, `d11f413aaa` |

Rows dated 2026-12-05 were checked with `rpi-uefi-report` on a board running
edk2-platforms `c581cc3e6c` (mjallen18's own port, the pin before
`rpi5-unified`), as built by nix-config before the move to this flake. That build has the same code as this flake's except for TF-A, which
this flake builds without compiler hardening flags, and the RTC's
earliest-valid-time stamp. The flake's own build of that firmware (TF-A
without hardening) then ran the same report with every row passing, on
2026-12-05. Rows dated 2026-10-07 were checked on an
earlier `integrate-eotics` build.

## Raspberry Pi 5, devicetree boot

Untested with this firmware. Leave `acpi.enable` off, set `systemTableMode =
2` (or pick Devicetree in the menu), and point `hardware.deviceTree.name` at
the kernel's `broadcom/bcm2712-rpi-5-b.dtb`. The devicetree the VideoCore
firmware passes on uses downstream RP1 bindings that mainline drivers don't
bind to.

## Other operating systems (Pi 5)

| OS | Status | Notes |
| --- | --- | --- |
| Windows 11 | Untested on the current pin | Needs ECAM "Auto (NXPMX6 / AMAZON GRAVITON)". The current pin carries damian5466's ACPI contract, so his Windows drivers (`damian5466/rpi5-windows-drivers`, test-signed: test signing on, Secure Boot off) should bind; the thermal zone is still visible to Windows |

## Raspberry Pi 4

Untested with this flake. It builds from upstream edk2 with the fork's
`rpi4-armmonitorlib` edk2-platforms branch and uses the same TF-A as the
Pi 5.
