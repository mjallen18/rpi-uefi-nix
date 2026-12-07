#!/usr/bin/env bash
# Check every commit of the rpi5-acpi kernel series the way a maintainer
# would: checkpatch --strict on the commit, then W=1 C=2 (sparse) arm64
# builds of the drivers it touches, once with ACPI and once without.
# A build may not add a compiler or sparse warning the base doesn't have, nor
# a reference to a symbol the kernel doesn't export to modules (what modpost
# would reject; these builds stop before modpost). That check approximates
# modpost from the EXPORT_SYMBOL* lines in the whole tree, so it misses exports
# compiled out in this config and missing MODULE_IMPORT_NS; the flake's
# acpi-kernel-modules check runs the real modpost on the last commit.
# Files a commit doesn't have yet are left out of its builds. Last, the
# series' KUnit suites run once, on HEAD, in QEMU (SKIP before they exist;
# without GCC plugins, which need gmp headers the cross gcc lacks, and with
# CMA for the contiguous allocator the mailbox driver uses).
#
# warnings() runs in an `if` condition, where set -e is off: every step in it
# has to return its failure explicitly.
#
#   dev/kernel-check.sh [linux-tree] [base]   (defaults ~/Projects/linux v7.3.7)
#
# Prints PASS|FAIL <sha> <check>; exits 1 on any FAIL. The sign-off rule is
# left out here: the author signs the series after review, and the flake's
# kernel-patches-checkpatch check enforces it on the exported patches.
set -euo pipefail

here=$(cd "$(dirname "$0")/.." && pwd)
tree=$(cd "${1:-$HOME/Projects/linux}" && pwd)
base=${2:-v7.3.7}

if [ -z "${KERNEL_CHECK_ENV:-}" ]; then
  exec env KERNEL_CHECK_ENV=1 nix develop "$here#kernel" -c "$0" "$tree" "$base"
fi

work=${XDG_CACHE_HOME:-$HOME/.cache}/rpi5-acpi-check
wt=$work/src
targets=(drivers/net/ethernet/cadence/ drivers/pinctrl/pinctrl-rp1.o drivers/gpu/drm/v3d/
  drivers/gpio/gpio-brcmstb.o drivers/tty/serial/8250/8250_bcm7271.o drivers/bluetooth/)
modules=(drivers/net/ethernet/cadence/macb.o drivers/pinctrl/pinctrl-rp1.o drivers/gpu/drm/v3d/v3d.o
  drivers/bluetooth/hci_uart.o)
# ACPI-only code, checked only in the acpi config.
acpi_targets=(drivers/firmware/raspberrypi-acpi.o drivers/cpufreq/raspberrypi-acpi-cpufreq.o drivers/acpi/scan.o)
acpi_modules=(drivers/firmware/raspberrypi-acpi.o drivers/cpufreq/raspberrypi-acpi-cpufreq.o)
kunit_symbols=(RASPBERRYPI_FIRMWARE_ACPI_KUNIT_TEST ARM_RASPBERRYPI_ACPI_CPUFREQ_KUNIT_TEST
  GPIO_BRCMSTB_KUNIT_TEST)
# One kunit.py run per suite glob (it takes a single filter).
kunit_globs=('raspberrypi-acpi*' 'gpio-brcmstb*')
configs=(acpi noacpi)
jobs=$(nproc)
status=0

report() { # result sha check
  echo "$1 $2 $3"
  [ "$1" = PASS ] || status=1
}

mkdir -p "$work"
if [ ! -d "$wt" ]; then
  git -C "$tree" worktree add -q --detach "$wt" "$base"
fi

kmake() { # config make-args...
  make -C "$wt" O="$work/$1" ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" -j"$jobs" "${@:2}"
}

# Applied at every commit: olddefconfig drops symbols a commit doesn't have
# yet, so they have to be set again once it does.
configure() { # config
  local o=$work/$1
  if [ ! -f "$o/.config" ]; then
    mkdir -p "$o"
    kmake "$1" defconfig >/dev/null || return 1
  fi
  "$wt/scripts/config" --file "$o/.config" -m MISC_RP1 -m PINCTRL_RP1 -m MACB -m DRM_V3D \
    -e GPIO_BRCMSTB -e SERIAL_8250_BCM7271 \
    -m BT -m BT_HCIUART -e BT_HCIUART_SERDEV -e BT_HCIUART_BCM || return 1
  if [ "$1" = noacpi ]; then
    "$wt/scripts/config" --file "$o/.config" -d ACPI || return 1
  else
    "$wt/scripts/config" --file "$o/.config" \
      -m RASPBERRYPI_FIRMWARE_ACPI -m ARM_RASPBERRYPI_ACPI_CPUFREQ || return 1
  fi
  kmake "$1" olddefconfig >/dev/null || return 1
}

# The objects of a list whose source the checked-out commit has.
present() { # objects...
  local t
  for t in "$@"; do
    if [ "${t%/}" != "$t" ] || [ -f "$wt/${t%.o}.c" ]; then
      echo "$t"
    fi
  done
}

# Warnings of one build, without line numbers so moved code still matches,
# one line per occurrence (sorted, so comm(1) compares them as multisets).
warnings() { # config sha -> stdout; returns non-zero if the build fails
  local cfg=$1 log=$work/$1-$2.log t m
  local -a tgts mods
  git -C "$wt" checkout -q --detach "$2" || return 1
  [ "$(git -C "$wt" rev-parse HEAD)" = "$(git -C "$wt" rev-parse "$2^{commit}")" ] || return 1
  if [ "$cfg" = acpi ]; then
    mapfile -t tgts < <(present "${targets[@]}" "${acpi_targets[@]}")
    mapfile -t mods < <(present "${modules[@]}" "${acpi_modules[@]}")
  else
    tgts=("${targets[@]}")
    mods=("${modules[@]}")
  fi
  configure "$cfg" || return 1
  kmake "$cfg" modules_prepare >/dev/null 2>&1 || return 1
  # Remove the objects so every file is compiled and checked again.
  for t in "${tgts[@]}"; do
    find "$work/$cfg/${t%%.o}"* -name '*.o' -delete 2>/dev/null || true
  done
  if ! kmake "$cfg" W=1 C=2 "${tgts[@]}" >"$log" 2>&1; then
    return 1
  fi
  {
    grep -E ':[0-9]+:([0-9]+:)? (warning|error):' "$log" |
      sed -E 's|^.*(drivers/\|include/\|arch/)|\1|; s/:[0-9]+:([0-9]+:)? /: /'
    # Plus the exports macros generate (dev_err() and friends) and the
    # symbol modpost provides itself.
    {
      git -C "$wt" grep -h -o -E \
        '(EXPORT_(PER_CPU_)?SYMBOL(_GPL|_NS|_NS_GPL|_FOR_MODULES|_GPL_FOR_MODULES)?|define_dev_printk_level)\(\s*\w+'
      echo '(__this_module'
    } | sed -E 's/.*\(\s*//' | sort -u >"$work/exports"
    for m in "${mods[@]}"; do
      "${CROSS_COMPILE}nm" -u "$work/$cfg/$m" | awk '{ print $2 }' | sort -u |
        comm -23 - "$work/exports" | sed "s|^|$m: undefined symbol |"
    done
  } | sort
}

for cfg in "${configs[@]}"; do
  if ! warnings "$cfg" "$base" >"$work/$cfg-base.warn"; then
    report FAIL "$(git -C "$tree" rev-parse --short "$base")" "build-$cfg (base; see $work/$cfg-$base.log)"
    exit 1
  fi
done

for sha in $(git -C "$tree" rev-list --reverse "$base..HEAD"); do
  short=$(git -C "$tree" rev-parse --short "$sha")
  cp=$(cd "$tree" && scripts/checkpatch.pl --strict --ignore MISSING_SIGN_OFF --show-types -g "$sha" 2>&1 || true)
  if grep -q '^total: 0 errors, 0 warnings, 0 checks' <<<"$cp"; then
    report PASS "$short" checkpatch
  else
    report FAIL "$short" checkpatch
    grep -E '^(ERROR|WARNING|CHECK):' <<<"$cp" | sed 's/^/    /'
  fi
  for cfg in "${configs[@]}"; do
    if ! warnings "$cfg" "$sha" >"$work/$cfg-head.warn"; then
      report FAIL "$short" "build-$cfg (see $work/$cfg-$sha.log)"
      continue
    fi
    new=$(comm -13 "$work/$cfg-base.warn" "$work/$cfg-head.warn")
    if [ -z "$new" ]; then
      report PASS "$short" "build-$cfg"
    else
      report FAIL "$short" "build-$cfg"
      sed 's/^/    /' <<<"$new"
    fi
  done
done

# KUnit, once, on HEAD: arm64 in QEMU, only the series' suites.
head=$(git -C "$tree" rev-parse HEAD)
short=$(git -C "$tree" rev-parse --short HEAD)
git -C "$wt" checkout -q --detach "$head"
defined() { git -C "$wt" grep -q "^config $1\$" -- '*Kconfig*'; }
kadd=()
for s in "${kunit_symbols[@]}"; do
  defined "$s" && kadd+=(--kconfig_add "CONFIG_$s=y")
done
ksuites=${#kadd[@]}
for s in RASPBERRYPI_FIRMWARE_ACPI ARM_RASPBERRYPI_ACPI_CPUFREQ GPIO_BRCMSTB; do
  defined "$s" && kadd+=(--kconfig_add "CONFIG_$s=y")
done
if [ "$ksuites" = 0 ]; then
  echo "SKIP $short kunit (no suites yet)"
elif (cd "$wt" && for g in "${kunit_globs[@]}"; do
  python3 tools/testing/kunit/kunit.py run --arch=arm64 \
    --cross_compile="$CROSS_COMPILE" --build_dir="$work/kunit" --jobs="$jobs" \
    --kconfig_add CONFIG_EFI=y --kconfig_add CONFIG_ACPI=y \
    --kconfig_add CONFIG_COMPILE_TEST=y --kconfig_add CONFIG_GCC_PLUGINS=n \
    --kconfig_add CONFIG_CMA=y --kconfig_add CONFIG_CPU_FREQ=y --kconfig_add CONFIG_GPIOLIB=y \
    "${kadd[@]}" "$g" || exit 1
done) >"$work/kunit.log" 2>&1; then
  report PASS "$short" kunit
else
  report FAIL "$short" "kunit (see $work/kunit.log)"
  grep -E '\[FAILED\]|not ok|ERROR|Expected' "$work/kunit.log" | head -20 | sed 's/^/    /'
fi

git -C "$wt" checkout -q --detach "$base"
exit $status
