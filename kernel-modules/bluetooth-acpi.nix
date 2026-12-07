{
  lib,
  stdenv,
  kernel,
  kernelModuleMakeFlags,
}:
# Out-of-tree build of the in-tree hci_uart driver with the ACPI patches
# applied, so the pi5's ACPI boot can drive the CYW43455's Bluetooth side
# (firmware node BTH0, RPI1017) without rebuilding the kernel. Like
# v3d-acpi.nix it installs under updates/, which depmod searches first.
# drivers/bluetooth builds as one directory; only hci_uart (which holds
# hci_bcm) is patched, so only it is installed. Delete this file and the
# patches once mainline hci_bcm binds RPI1017.
stdenv.mkDerivation {
  pname = "bluetooth-acpi";
  version = kernel.modDirVersion;

  inherit (kernel) src;

  # The Bluetooth part of the rpi5-acpi series (kernel-modules/README.md).
  patches = lib.filesystem.listFilesRecursive ./bluetooth;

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
    find $out/lib/modules -name '*.ko*' ! -name 'hci_uart.ko*' -delete
    find $out/lib/modules -name 'hci_uart.ko*' | grep -q .
  '';

  meta.description = "hci_uart with ACPI support for the Pi 5, for the pi5 ACPI boot entry";
}
