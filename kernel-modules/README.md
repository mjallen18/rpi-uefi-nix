# Kernel modules for ACPI boot on the Pi 5

Out-of-tree builds of in-tree drivers, installed under `updates/` and loaded
only with `hardware.rpi-uefi.acpi.enable`:

| Directory      | Derivation              | Driver                          |
|----------------|-------------------------|---------------------------------|
| `macb/`        | `macb-acpi.nix`         | RP1 Ethernet (`macb`)           |
| `pinctrl-rp1/` | `pinctrl-rp1-acpi.nix`  | RP1 GPIO and its interrupts     |
| `v3d/`         | `v3d-acpi.nix`          | VideoCore VII GPU (`v3d`)       |
| `raspberrypi-acpi/` | `raspberrypi-acpi.nix` | VideoCore mailbox owner (`raspberrypi-acpi`: RTC region, handoff) and its cpufreq client (`raspberrypi-acpi-cpufreq`); both new drivers |
| `bluetooth/`   | `bluetooth-acpi.nix`    | CYW43455 Bluetooth (`hci_uart`'s `hci_bcm`): `_DSD` GPIO names and `max-speed`, the `RPI1017` ID; `btbcm`: the radio's default address |
| `acpi-scan/`   | none: `boot.kernelPatches` | `drivers/acpi/scan.c`: honour `_DEP` on the mailbox (built in, so the module's kernel is rebuilt) |
| `gpio-brcmstb/` | none: `boot.kernelPatches` | BCM2712 GPIO (`GIO0`/`GIO1`) under ACPI, built in |
| `8250-bcm7271/` | none: `boot.kernelPatches` | BCM2712 Bluetooth UART (`BTU0`) under ACPI, built in |

The `boot.kernelPatches` directories are listed in `builtin.nix`.

## Where the patches come from

The patches are one series, developed as a kernel branch and exported with
`git format-patch`. Don't edit the `.patch` files by hand.

- Tree: `~/Projects/linux` (linux-stable), branch `rpi5-acpi`
- Exported from: `40a2a6935` (24 commits; the two `fixup!`s folded into 22 patches)
- Base: `v7.4`, the mainline tag the flake's `linuxPackages_latest` is
  built from. When nixpkgs moves to a new tag, rebase the branch onto it.

Each derivation applies every patch in its driver's directory, in file-name
order, so the series' numbering decides the order.

## Kernel versions

`patches/<version>/` holds one export per supported kernel release, and
`series.nix` picks one by the kernel's version, so a host does not have to
move kernels when the flake does. `patches/7.3/` is the export from
`v7.3.7`; `patches/7.4/` is the current branch. Drop a set, with its flake
checks, once no host runs that kernel.

## Re-exporting

```sh
cd ~/Projects/linux
dev=~/Projects/rpi-uefi-nixos
$dev/dev/kernel-check.sh                  # every commit: checkpatch, W=1 C=2 builds; KUnit on HEAD
git rebase --signoff v7.4                 # the author signs, after review
rm $dev/kernel-modules/patches/7.4/{macb,pinctrl-rp1,v3d,raspberrypi-acpi,acpi-scan,gpio-brcmstb,8250-bcm7271,bluetooth}/*.patch
git format-patch v7.4 -o /tmp/rpi5-acpi   # fixup! commits: autosquash a copy first
# move each patch into the directory of the driver it touches
# (the scan.c one into acpi-scan/; the built-in drivers' directories are
# the ones in builtin.nix)
```

Then run `nix build .#checks.x86_64-linux.{kernel-patches-checkpatch,acpi-kernel-patches-apply}` and
`nix build .#checks.aarch64-linux.acpi-kernel-modules`.

## Sign-off

Every shipped patch carries the author's `Signed-off-by` (the
`kernel-patches-checkpatch` check enforces it). Following the kernel's
`Documentation/process/coding-assistants.rst`, the assistant never signs
off; the human author adds the sign-off after reviewing the series. Since
7.4 the kernel has no `Assisted-by:` tag: say how AI tools were used in the
cover letter when sending the series upstream.
