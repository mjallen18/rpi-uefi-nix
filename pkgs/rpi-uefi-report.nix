{
  lib,
  writeShellApplication,
  coreutils,
  diffutils,
  findutils,
  gawk,
  gnugrep,
  kmod,
  util-linux,
  # Baked in by the NixOS module. The firmware dir can still be passed as
  # the first argument.
  firmwarePath ? "/boot/firmware",
  image ? null,
}:
writeShellApplication {
  name = "rpi-uefi-report";
  runtimeInputs = [
    coreutils
    diffutils
    findutils
    gawk
    gnugrep
    kmod
    util-linux
  ];
  # Each check stands alone: a missing file must not end the report.
  bashOptions = [ "nounset" ];
  runtimeEnv = {
    RPI_UEFI_FIRMWARE_DIR = firmwarePath;
  }
  // lib.optionalAttrs (image != null) { RPI_UEFI_IMAGE = "${image}/RPI_EFI.fd"; };
  text = builtins.readFile ./rpi-uefi-report.sh;
  meta.description = "Print the evidence behind docs/STATUS.md on a Raspberry Pi booted through rpi-uefi";
}
