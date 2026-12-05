#!/usr/bin/env bash
# Build the rpi5-unified firmware from a local checkout and run every check
# that applies to it: the layout check (once tests/layout_check.py exists),
# damian's Windows contract (tests/acpi/damian-baseline.json), and the
# unified expectations (tests/acpi/unified.json, once it exists).
#
#   dev/check-unified.sh [path-to-edk2-platforms-checkout] [ref]
#
# Prints the image path last; exit 1 if any check fails.
set -euo pipefail
cd "$(dirname "$0")/.."

repo=${1:-$HOME/Projects/edk2-platforms-unified}
ref=${2:-rpi5-unified}
out=$(nix build --no-link --print-out-paths --impure -f dev/local-firmware.nix \
  --argstr repo "$repo" --argstr ref "$ref" \
  --argstr edk2Owner damian5466 --argstr edk2Rev 27c25ae159ddd131ae435315e6d59ba9c6e8e049 \
  --argstr nonOsiOwner tianocore --argstr nonOsiRev 7ac12d81e02b323bffdf1ef3c188ea33c2185c91)
fd=$out/RPI_EFI.fd

dsl=$(mktemp -d)
trap 'rm -rf "$dsl"' EXIT
nix run .#acpi-check -- extract "$fd" "$dsl"

status=0
if [ -f tests/layout_check.py ]; then
  python3 tests/layout_check.py "$fd" || status=1
fi
for e in tests/acpi/damian-baseline.json tests/acpi/unified.json; do
  [ -f "$e" ] || continue
  echo "== $e"
  nix run .#acpi-check -- check "$dsl" "$e" | grep -v '^PASS' || true
  nix run .#acpi-check -- check "$dsl" "$e" >/dev/null || status=1
done
echo "$fd"
exit $status
