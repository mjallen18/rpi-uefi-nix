{
  runCommand,
  python3,
  makeWrapper,
  # Baked in by the NixOS module; --image overrides it.
  firmwarePath ? "/boot/firmware",
}:
runCommand "rpi-uefi-vars"
  {
    nativeBuildInputs = [ makeWrapper ];
    meta = {
      description = "Persist UEFI variables written by the running OS into RPI_EFI.fd";
      mainProgram = "rpi-uefi-vars";
    };
  }
  ''
    install -Dm755 ${./rpi-uefi-vars.py} $out/libexec/rpi-uefi-vars.py
    makeWrapper ${python3.interpreter} $out/bin/rpi-uefi-vars \
      --add-flags "-I $out/libexec/rpi-uefi-vars.py" \
      --set-default RPI_UEFI_FIRMWARE_DIR ${firmwarePath}
  ''
