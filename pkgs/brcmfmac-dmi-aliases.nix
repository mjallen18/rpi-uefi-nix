# The Pi 5's Wi-Fi files under the names brcmfmac asks for on an ACPI boot.
# Without a devicetree it names them after DMI (sys_vendor-product_name)
# instead of the board compatible, finds none, and falls back to the generic
# brcmfmac43455-sdio files: the NVRAM matches, but the firmware and the
# regulatory CLM blob are not Raspberry Pi's.
#
# The links are absolute and the package opts out of firmware compression:
# relative links would resolve inside this package once NixOS merges the
# firmware packages, and compression rejects links that leave the package.
{
  lib,
  runCommand,
  raspberrypiWirelessFirmware,
  firmware ? raspberrypiWirelessFirmware,
}:
runCommand "brcmfmac-dmi-aliases"
  {
    passthru.compressFirmware = false;
    meta = {
      description = "DMI-named aliases of the Raspberry Pi 5 brcmfmac files for ACPI boots";
      platforms = lib.platforms.linux;
    };
  }
  ''
    mkdir -p $out/lib/firmware/brcm
    for ext in txt bin clm_blob; do
      ln -s ${firmware}/lib/firmware/brcm/brcmfmac43455-sdio.raspberrypi,5-model-b.$ext \
        "$out/lib/firmware/brcm/brcmfmac43455-sdio.Raspberry Pi Foundation-Raspberry Pi 5 Model B.$ext"
    done
    # A firmware package without the Pi 5 files must fail here, not at boot.
    dangling=$(find -L $out -type l)
    if [ -n "$dangling" ]; then
      echo "dangling: $dangling" >&2
      exit 1
    fi
  ''
