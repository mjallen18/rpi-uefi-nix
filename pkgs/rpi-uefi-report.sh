# rpi-uefi-report: print the evidence behind each row of docs/STATUS.md.
# Read-only. Runs as any user; some checks report SKIP without root.
#
#   rpi-uefi-report [firmware-dir]
#
# RPI_UEFI_FIRMWARE_DIR / RPI_UEFI_IMAGE (set by the NixOS module) give the
# firmware partition and the installed image's pristine store copy.

fwdir="${1:-${RPI_UEFI_FIRMWARE_DIR:-/boot/firmware}}"
image="${RPI_UEFI_IMAGE:-}"
fails=0

row() { # row STATUS NAME DETAIL
  printf '%-5s %-22s %s\n' "$1" "$2" "$3"
  if [ "$1" = FAIL ]; then fails=$((fails + 1)); fi
}
rd() { cat "$1" 2>/dev/null || true; }
driver_of() { basename "$(readlink -f "$1/driver" 2>/dev/null)" 2>/dev/null || true; }
modpath() { # where the module would load from: updates/ (patched) or kernel/
  local p
  p=$(modinfo -n "$1" 2>/dev/null) || { echo "not found"; return; }
  case "$p" in
    */updates/*) echo "updates/ (patched)" ;;
    */kernel/*) echo "kernel/ (in-tree)" ;;
    *) echo "$p" ;;
  esac
}

echo "rpi-uefi-report $(date -u +%Y-%m-%dT%H:%M:%SZ)"

# ── Firmware and boot mode ──────────────────────────────────────────────
model=$(tr -d '\0' 2>/dev/null </proc/device-tree/model || rd /sys/class/dmi/id/product_name)
row INFO model "${model:-unknown}"
fw=$(rd /sys/class/dmi/id/bios_version)
row INFO firmware "${fw:-unknown}${fw:+ ($(rd /sys/class/dmi/id/bios_date))}"
row INFO kernel "$(uname -r), $(awk '/^KernelPageSize/ {print $2 " kB"; exit}' /proc/self/smaps 2>/dev/null) pages"

cmdline=$(rd /proc/cmdline)
if [ -e /sys/firmware/acpi/tables/DSDT ]; then
  case " $cmdline " in
    *" acpi=force "*) row INFO boot-mode "ACPI (acpi=force)" ;;
    *) row INFO boot-mode "ACPI tables present, no acpi=force" ;;
  esac
elif [ -e /proc/device-tree/compatible ]; then
  row INFO boot-mode "devicetree ($(tr '\0' ' ' 2>/dev/null </proc/device-tree/compatible))"
else
  row INFO boot-mode "unknown"
fi

if [ -d /sys/firmware/efi ]; then
  row PASS uefi "$(find /sys/firmware/efi/efivars -mindepth 1 -maxdepth 1 2>/dev/null | wc -l) variables visible"
else
  row FAIL uefi "not booted through UEFI"
fi

# ── Variable store in RPI_EFI.fd ────────────────────────────────────────
fd="$fwdir/RPI_EFI.fd"
nv_off=3866624 # 0x3b0000, see install-firmware.sh
nv_len=131072
if stat "$fd" 2>&1 >/dev/null | grep -q 'Permission denied'; then
  # vfat mounts with dmask=0077 hide even the file's existence from users.
  row SKIP nvram "$fwdir not readable (run as root)"
elif [ ! -e "$fd" ]; then
  row SKIP nvram "$fd not found (pass the firmware dir as an argument)"
elif [ ! -r "$fd" ]; then
  row SKIP nvram "$fd not readable (run as root)"
else
  # On vfat the owner write bit mirrors the FAT read-only attribute.
  perm=$(stat -c %A "$fd")
  if [ "${perm:2:1}" = w ]; then
    row PASS nvram-writable "$fd is writable"
  else
    row FAIL nvram-writable "$fd is read-only on the FAT partition ($perm): EDK2 cannot save settings"
  fi
  if [ -n "$image" ] && [ -r "$image" ]; then
    differ=$(cmp -l <(tail -c +$((nv_off + 1)) "$fd" | head -c $nv_len) \
      <(tail -c +$((nv_off + 1)) "$image" | head -c $nv_len) 2>/dev/null | wc -l)
    if [ "$differ" -gt 0 ]; then
      row PASS nvram-stored "variable store differs from the stock image in $differ bytes"
    else
      row FAIL nvram-stored "variable store is still the stock image: nothing was saved"
    fi
  else
    row SKIP nvram-stored "no pristine image to compare with (RPI_UEFI_IMAGE)"
  fi
  if [ -e "$fd.prev" ]; then row INFO nvram-prev "previous firmware kept as RPI_EFI.fd.prev"; fi
fi

# ── Clock ───────────────────────────────────────────────────────────────
if [ -e /sys/class/rtc/rtc0 ]; then
  rtc=$(rd /sys/class/rtc/rtc0/since_epoch)
  now=$(date +%s)
  if [ -n "$rtc" ]; then
    row PASS rtc "$(rd /sys/class/rtc/rtc0/name), off by $((now - rtc))s from system time"
  else
    row FAIL rtc "$(rd /sys/class/rtc/rtc0/name) present but unreadable"
  fi
else
  row FAIL rtc "no /dev/rtc0"
fi

# ── Storage and buses ───────────────────────────────────────────────────
found=0
for c in /sys/class/nvme/nvme*; do
  [ -e "$c" ] || continue
  found=1
  pci=$(readlink -f "$c/device")
  row PASS nvme "$(basename "$c") $(rd "$c/model" | awk '{$1=$1};1') at $(rd "$pci/current_link_speed") x$(rd "$pci/current_link_width")"
done
[ "$found" = 1 ] || row INFO nvme "no NVMe controller"

msi=$(grep -c -i 'msi' /proc/interrupts 2>/dev/null || true)
row INFO pcie-msi "${msi:-0} MSI interrupt lines (none expected under ACPI: INTx only)"

hcs=""
for b in /sys/bus/usb/devices/usb*; do
  [ -e "$b" ] || continue
  hcs="$hcs $(basename "$b")[$(driver_of "$(readlink -f "$b/..")")]"
done
if [ -n "$hcs" ]; then row PASS usb "host controllers:$hcs"; else row FAIL usb "no USB host controller"; fi

# ── Network ─────────────────────────────────────────────────────────────
eth=""
wifi=""
for n in /sys/class/net/*; do
  d=$(driver_of "$n/device")
  case "$d" in
    macb) eth=$n ;;
    brcmfmac) wifi=$n ;;
  esac
done
if [ -n "$eth" ]; then
  st=$(rd "$eth/operstate")
  detail="$(basename "$eth") $st, $(rd "$eth/speed" || true) Mb/s, macb from $(modpath macb)"
  if [ "$st" = up ]; then row PASS ethernet "$detail"; else row FAIL ethernet "$detail"; fi
else
  row FAIL ethernet "no interface bound to macb (macb from $(modpath macb))"
fi
if [ -n "$wifi" ]; then
  row PASS wifi "$(basename "$wifi") $(rd "$wifi/operstate") (brcmfmac)"
else
  row INFO wifi "no brcmfmac interface (absent or blacklisted)"
fi
# The radio (BTH0, RPI1017) is a serdev device on the Bluetooth UART: its
# HCI device only counts when hci_uart's Broadcom driver bound it, not, say,
# a USB dongle.
bt_drv=$(driver_of /sys/bus/acpi/devices/RPI1017:00/physical_node)
if ls /sys/class/bluetooth/hci* >/dev/null 2>&1; then
  hcis=$(basename -a /sys/class/bluetooth/hci* | tr '\n' ' ')
  if [ "$bt_drv" = hci_uart_bcm ]; then
    row PASS bluetooth "${hcis}(RPI1017 on hci_uart_bcm from $(modpath hci_uart))"
  else
    row INFO bluetooth "${hcis}but RPI1017 is not bound to hci_uart_bcm (${bt_drv:-unbound})"
  fi
else
  row INFO bluetooth "no HCI device"
fi

# ── Header I/O ──────────────────────────────────────────────────────────
i2c=$(find /dev -maxdepth 1 -name 'i2c-*' 2>/dev/null | sort | tr '\n' ' ')
if [ -n "$i2c" ]; then row PASS i2c "$i2c"; else row INFO i2c "no /dev/i2c-* (load i2c-dev?)"; fi
chips=""
for g in /sys/bus/gpio/devices/gpiochip*; do
  [ -e "$g" ] || continue
  chips="$chips $(basename "$g")[$(driver_of "$(readlink -f "$g/..")")]"
done
if [ -n "$chips" ]; then
  row PASS gpio "${chips# }; pinctrl-rp1 from $(modpath pinctrl-rp1)"
else
  row INFO gpio "no GPIO chip (pinctrl-rp1 from $(modpath pinctrl-rp1))"
fi

# ── Power, thermal, watchdog ────────────────────────────────────────────
cf=/sys/devices/system/cpu/cpu0/cpufreq
if [ -d "$cf" ]; then
  row PASS cpufreq "$(rd $cf/scaling_driver) $(rd $cf/scaling_governor), $(($(rd $cf/cpuinfo_min_freq) / 1000))-$(($(rd $cf/cpuinfo_max_freq) / 1000)) MHz, now $(($(rd $cf/scaling_cur_freq) / 1000)) MHz"
else
  row FAIL cpufreq "no cpufreq driver bound"
fi
for z in /sys/class/thermal/thermal_zone*; do
  [ -e "$z" ] || continue
  t=$(rd "$z/temp")
  row PASS thermal "$(basename "$z") $(rd "$z/type") ${t:+$((t / 1000)) C}"
done
cool=$(cat /sys/class/thermal/cooling_device*/type 2>/dev/null | sort | uniq -c | awk '{printf "%s %sx, ", $2, $1}')
row INFO cooling "${cool%, }"
if [ -e /dev/watchdog0 ]; then
  row PASS watchdog "$(rd /sys/class/watchdog/watchdog0/identity), timeout $(rd /sys/class/watchdog/watchdog0/timeout)s"
else
  row FAIL watchdog "no /dev/watchdog0"
fi

# ── Graphics ────────────────────────────────────────────────────────────
for c in /sys/class/drm/card* /sys/class/drm/renderD*; do
  [ -e "$c/device" ] || continue
  case "$(basename "$c")" in *-*) continue ;; esac
  row INFO drm "$(basename "$c") $(driver_of "$c/device")"
done
row INFO v3d "v3d from $(modpath v3d)"

# ── Kernel log ──────────────────────────────────────────────────────────
if log=$(journalctl -k -b --no-pager -q 2>/dev/null) && [ -n "$log" ] || log=$(dmesg 2>/dev/null); then
  # The arch_timer "EL2 virtual timer" warning is the BCM2712's GIC/A76
  # combination, printed on devicetree boots too: not a firmware table bug.
  errs=$(printf '%s\n' "$log" | grep -E 'ACPI (BIOS )?Error|AE_[A-Z_]+|FW_BUG|\[Firmware Bug\]' |
    grep -v 'EL2 virtual timer' || true)
  n=$(printf '%s' "$errs" | grep -c . || true)
  if [ "$n" = 0 ]; then
    row PASS acpi-errors "no ACPI/firmware errors in this boot's kernel log"
  else
    row FAIL acpi-errors "$n ACPI/firmware error lines; see: journalctl -k -b | grep -E 'ACPI|AE_|Firmware Bug'"
  fi
else
  row SKIP acpi-errors "kernel log not readable (run as root)"
fi

echo "$fails failed"
[ "$fails" = 0 ]
