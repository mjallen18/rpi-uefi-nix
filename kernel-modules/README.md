# Kernel modules for ACPI boot on the Pi 5

Out-of-tree builds of in-tree drivers, installed under `updates/` and loaded
only with `hardware.rpi-uefi.acpi.enable`:

| Directory      | Derivation              | Driver                          |
|----------------|-------------------------|---------------------------------|
| `macb/`        | `macb-acpi.nix`         | RP1 Ethernet (`macb`)           |
| `pinctrl-rp1/` | `pinctrl-rp1-acpi.nix`  | RP1 GPIO and its interrupts     |
| `v3d/`         | `v3d-acpi.nix`          | VideoCore VII GPU (`v3d`)       |
| `raspberrypi-acpi/` | `raspberrypi-acpi.nix` | VideoCore mailbox owner (`raspberrypi-acpi`: RTC region, handoff) and its cpufreq client (`raspberrypi-acpi-cpufreq`); both new drivers |
| `acpi-scan/`   | none: `boot.kernelPatches` | `drivers/acpi/scan.c`: honour `_DEP` on the mailbox (built in, so the module's kernel is rebuilt) |

## Where the patches come from

The patches are one series, developed as a kernel branch and exported with
`git format-patch`. Don't edit the `.patch` files by hand.

- Tree: `~/Projects/linux` (linux-stable), branch `rpi5-acpi`
- Exported from: `3c131ec95098` (15 patches; unsigned draft, re-exported once signed)
- Base: `v7.3.7`, the mainline tag the flake's `linuxPackages_latest` is
  built from. When nixpkgs moves to a new tag, rebase the branch onto it.

Each derivation applies every patch in its driver's directory, in file-name
order, so the series' numbering decides the order.

## Re-exporting

```sh
cd ~/Projects/linux
dev=~/Projects/rpi-uefi-nixos
$dev/dev/kernel-check.sh                  # every commit: checkpatch, W=1 C=2 builds; KUnit on HEAD
git rebase --signoff v7.3.7               # the author signs, after review
rm $dev/kernel-modules/{macb,pinctrl-rp1,v3d,raspberrypi-acpi,acpi-scan}/*.patch
git format-patch v7.3.7 -o /tmp/rpi5-acpi
# move each patch into the directory of the driver it touches
# (the scan.c one into acpi-scan/)
```

Then run `nix build .#checks.x86_64-linux.kernel-patches-checkpatch` and
`nix build .#checks.aarch64-linux.acpi-kernel-modules`.

## Sign-off

Every shipped patch carries the author's `Signed-off-by` (the
`kernel-patches-checkpatch` check enforces it). Following the kernel's
`Documentation/process/coding-assistants.rst`, AI-assisted commits are
marked `Assisted-by:` and never signed off by the assistant; the human
author adds the sign-off after reviewing the series.
