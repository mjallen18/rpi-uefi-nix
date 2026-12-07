#!/usr/bin/env bash
# Read, or program from Linux, the Pi 5's SDIO2 (Wi-Fi) host configuration
# block on an ACPI boot, to prove that the block is what keeps mmc1 dead.
#
#   sudo bash sdio2-probe.sh read    # pin mux/pull, WL_ON, the four registers
#   sudo bash sdio2-probe.sh apply   # write them as the old firmware did,
#                                    # then rebind sdhci-acpi and show mmc1
#
# Values are those of InitWifiSdioHost in edk2-platforms c581cc3e6c, proven
# on a BCM2712 D0 board; the pin mux offsets and function numbers are D0's
# (SD2 is function 1 on GPIO30-35 there, 3 or 4 on C1), so this is for D0
# boards only. The configuration block shares a 4 KiB page with the host
# registers, which /dev/mem refuses while sdhci-acpi holds them, so the host
# is unbound around every access. Needs CONFIG_DEVMEM; the Pi has no devmem
# of its own, so busybox's is fetched through nix once.
set -euo pipefail

mode=${1:-}
case $mode in
  read | apply) ;;
  *)
    echo "usage: $0 read|apply" >&2
    exit 2
    ;;
esac
if [ "$(id -u)" -ne 0 ]; then
  echo "$0: must run as root (/dev/mem)" >&2
  exit 1
fi

bb=$(nix --extra-experimental-features 'nix-command flakes' build --no-link --print-out-paths nixpkgs#busybox)/bin/busybox
# A failed read must stop the script, never feed a read-modify-write; the
# TERM trap turns the kill into an exit, so the EXIT trap still rebinds.
trap 'exit 1' TERM
rd() {
  local v
  if ! v=$("$bb" devmem "$1" 32) || [ -z "$v" ]; then
    printf 'read of 0x%x failed\n' "$1" >&2
    kill -TERM $$
  fi
  printf '0x%08x' "$v"
}
wr() { "$bb" devmem "$1" 32 "$(printf '0x%08x' "$2")"; }

PINCTRL=$((0x107d504100))
GIO=$((0x107d508500))
WL_ON_BIT=28
CFG=$((0x1001100400))
SDCD_N_TEST_EN=$((1 << 31))
SDCD_N_TEST_LEV=$((1 << 30))
PIN_SEL_MASK=$((0x3))
PIN_SEL_SD=$((0x2))
MAX50_STRAP_OVERRIDE=$((1 << 31))
MAX50_ENABLE=$((1 << 0))
CQ_CAP=$(((3 << 12) | 200))

SD2_FUNC_D0=1
# GPIO30..35 on D0: mux register offset, mux shift, pull register offset, pull shift
pins=(
  "30 0x08 24 0x14 24"
  "31 0x08 28 0x14 26"
  "32 0x0C 0  0x14 28"
  "33 0x0C 4  0x18 0"
  "34 0x0C 8  0x18 2"
  "35 0x0C 12 0x18 4"
)
regs=("CTRL 0x0" "SD_PIN_SEL 0x44" "CQ_CAPABILITY 0x4C" "MAX_50MHZ_MODE 0x1AC")

drv=/sys/bus/platform/drivers/sdhci-acpi
host=BRCM5D12:01
unbind() { [ ! -e "$drv/$host" ] || echo "$host" >"$drv/unbind"; }
rebind() { echo "$host" >"$drv/bind"; }

show() {
  local p gpio moff mshift poff pshift mux pull dir data r name off
  echo "GIO28 mux=$((($(rd $((PINCTRL + 0x08))) >> 16) & 0xF)) (0 = GPIO, WL_ON)"
  for p in "${pins[@]}"; do
    read -r gpio moff mshift poff pshift <<<"$p"
    mux=$((($(rd $((PINCTRL + moff))) >> mshift) & 0xF))
    pull=$((($(rd $((PINCTRL + poff))) >> pshift) & 0x3))
    echo "GIO$gpio mux=$mux pull=$pull"
  done
  dir=$((($(rd $((GIO + 0x8))) >> WL_ON_BIT) & 1))
  data=$((($(rd $((GIO + 0x4))) >> WL_ON_BIT) & 1))
  echo "WL_ON dir=$([ "$dir" -eq 0 ] && echo out || echo in) level=$data"
  for r in "${regs[@]}"; do
    read -r name off <<<"$r"
    echo "CFG $name $off = $(rd $((CFG + off)))"
  done
}

since=$(date '+%F %T')
unbind
trap rebind EXIT
show
if [ "$mode" = read ]; then
  exit 0
fi

echo "== apply"
for p in "${pins[@]}"; do
  read -r _ moff mshift _ _ <<<"$p"
  v=$(rd $((PINCTRL + moff)))
  wr $((PINCTRL + moff)) $(((v & ~(0xF << mshift)) | (SD2_FUNC_D0 << mshift)))
done
v=$(rd $((CFG + 0x44)))
wr $((CFG + 0x44)) $(((v & ~PIN_SEL_MASK) | PIN_SEL_SD))
v=$(rd $((CFG + 0x1AC)))
wr $((CFG + 0x1AC)) $(((v & ~MAX50_ENABLE) | MAX50_STRAP_OVERRIDE))
wr $((CFG + 0x4C)) "$CQ_CAP"
v=$(rd $((CFG + 0x0)))
wr $((CFG + 0x0)) $(((v & ~SDCD_N_TEST_LEV) | SDCD_N_TEST_EN))
show

echo "== rebind $host"
trap - EXIT
rebind
sleep 5
journalctl -k --since "$since" --no-pager -o cat | grep -E 'mmc1|brcmfmac|sdhci' || echo "(no mmc1 kernel lines)"
