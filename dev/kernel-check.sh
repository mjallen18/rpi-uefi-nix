#!/usr/bin/env bash
# Check every commit of the rpi5-acpi kernel series the way a maintainer
# would: checkpatch --strict on the commit, then W=1 C=2 (sparse) arm64
# builds of the three drivers it touches, once with ACPI and once without.
# A build may not add a compiler or sparse warning the base doesn't have, nor
# a reference to a symbol the kernel doesn't export to modules (what modpost
# would reject; these builds stop before modpost). That check approximates
# modpost from the EXPORT_SYMBOL* lines in the whole tree, so it misses exports
# compiled out in this config and missing MODULE_IMPORT_NS; the flake's
# acpi-kernel-modules check runs the real modpost on the last commit.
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
targets=(drivers/net/ethernet/cadence/ drivers/pinctrl/pinctrl-rp1.o drivers/gpu/drm/v3d/)
modules=(drivers/net/ethernet/cadence/macb.o drivers/pinctrl/pinctrl-rp1.o drivers/gpu/drm/v3d/v3d.o)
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

configure() { # config
  local o=$work/$1
  [ -f "$o/.config" ] && return
  mkdir -p "$o"
  kmake "$1" defconfig >/dev/null || return 1
  "$wt/scripts/config" --file "$o/.config" -m MISC_RP1 -m PINCTRL_RP1 -m MACB -m DRM_V3D || return 1
  if [ "$1" = noacpi ]; then
    "$wt/scripts/config" --file "$o/.config" -d ACPI || return 1
  fi
  kmake "$1" olddefconfig >/dev/null || return 1
}

# Warnings of one build, without line numbers so moved code still matches,
# one line per occurrence (sorted, so comm(1) compares them as multisets).
warnings() { # config sha -> stdout; returns non-zero if the build fails
  local cfg=$1 log=$work/$1-$2.log
  git -C "$wt" checkout -q --detach "$2" || return 1
  [ "$(git -C "$wt" rev-parse HEAD)" = "$(git -C "$wt" rev-parse "$2^{commit}")" ] || return 1
  configure "$cfg" || return 1
  kmake "$cfg" modules_prepare >/dev/null 2>&1 || return 1
  # Remove the objects so every file is compiled and checked again.
  for t in "${targets[@]}"; do
    find "$work/$cfg/${t%%.o}"* -name '*.o' -delete 2>/dev/null || true
  done
  if ! kmake "$cfg" W=1 C=2 "${targets[@]}" >"$log" 2>&1; then
    return 1
  fi
  {
    grep -E ':[0-9]+:([0-9]+:)? (warning|error):' "$log" |
      sed -E 's|^.*(drivers/\|include/\|arch/)|\1|; s/:[0-9]+:([0-9]+:)? /: /'
    git -C "$wt" grep -h -o -E \
      'EXPORT_SYMBOL(_GPL|_NS|_NS_GPL|_FOR_MODULES|_GPL_FOR_MODULES)?\(\s*\w+' |
      sed -E 's/.*\(\s*//' | sort -u >"$work/exports"
    for m in "${modules[@]}"; do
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

git -C "$wt" checkout -q --detach "$base"
exit $status
