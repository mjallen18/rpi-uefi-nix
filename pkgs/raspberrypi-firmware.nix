{
  stdenvNoCC,
  lib,
  sources,
}:
# VideoCore boot files: start*.elf, fixup*.dat, bootcode.bin, vendor DTBs and
# overlays. Installed to the firmware partition next to RPI_EFI.fd.
stdenvNoCC.mkDerivation {
  pname = "raspberrypi-firmware";
  inherit (sources.raspberrypi-firmware) version src;

  dontConfigure = true;
  dontBuild = true;
  dontFixup = true;

  installPhase = ''
    mkdir -p $out/share/raspberrypi
    mv boot $out/share/raspberrypi/
  '';

  meta = {
    description = "Raspberry Pi VideoCore boot firmware";
    homepage = "https://github.com/raspberrypi/firmware";
    license = lib.licenses.unfreeRedistributableFirmware;
  };
}
