{
  lib,
  stdenv,
  kernel,
  kernelModuleMakeFlags,
}:
# Out-of-tree build of the in-tree hci_uart and btbcm drivers with the
# series' patches applied, so the pi5's ACPI boot can drive the CYW43455's
# Bluetooth side (firmware node BTH0, RPI1017) without rebuilding the
# kernel: hci_uart's hci_bcm binds it, and btbcm treats the radio's default
# address as invalid so the firmware's local-bd-address is used. Like
# v3d-acpi.nix they install under updates/, which depmod searches first.
# drivers/bluetooth builds as one directory; only those two are patched,
# so only they are installed. Delete this file and the patches once
# mainline has them.
stdenv.mkDerivation {
  pname = "bluetooth-acpi";
  version = kernel.modDirVersion;

  inherit (kernel) src;

  # The Bluetooth part of the rpi5-acpi series (kernel-modules/README.md).
  patches = lib.filesystem.listFilesRecursive (import ./series.nix kernel.version + "/bluetooth");

  nativeBuildInputs = kernel.moduleBuildDependencies;

  unpackPhase = ''
    runHook preUnpack
    mkdir source
    tar -xf $src -C source --strip-components=1 --wildcards '*/drivers/bluetooth/*'
    cd source
    runHook postUnpack
  '';

  makeFlags = kernelModuleMakeFlags ++ [
    "-C"
    "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
    "M=$(PWD)/drivers/bluetooth"
  ];

  buildFlags = [ "modules" ];
  installTargets = [ "modules_install" ];
  installFlags = [ "INSTALL_MOD_PATH=${placeholder "out"}" ];

  postInstall = ''
    find $out/lib/modules -name '*.ko*' ! -name 'hci_uart.ko*' ! -name 'btbcm.ko*' -delete
    find $out/lib/modules -name 'hci_uart.ko*' | grep -q .
    find $out/lib/modules -name 'btbcm.ko*' | grep -q .
  '';

  meta.description = "hci_uart and btbcm for the Pi 5, for the pi5 ACPI boot entry";
}
