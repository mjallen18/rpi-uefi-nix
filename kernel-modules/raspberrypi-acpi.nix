{
  lib,
  stdenv,
  kernel,
  kernelModuleMakeFlags,
}:
# Out-of-tree build of two new drivers from the rpi5-acpi series: the VideoCore
# mailbox owner for the pi5's ACPI boot (raspberrypi-acpi: takes the mailbox
# over from UEFI, serves the RTC to acpi-tad) and its cpufreq client
# (raspberrypi-acpi-cpufreq). Both bind to the firmware's MBX0 (RPI1012).
stdenv.mkDerivation {
  pname = "raspberrypi-acpi";
  version = kernel.modDirVersion;

  inherit (kernel) src;

  # The mailbox part of the rpi5-acpi series (kernel-modules/README.md), in
  # order. The scan.c change is built in: modules/default.nix applies
  # kernel-modules/acpi-scan/ through boot.kernelPatches.
  patches = lib.filesystem.listFilesRecursive (
    import ./series.nix kernel.version + "/raspberrypi-acpi"
  );

  nativeBuildInputs = kernel.moduleBuildDependencies;

  # The files the patches touch; the drivers themselves are new files.
  unpackPhase = ''
    runHook preUnpack
    mkdir source
    tar -xf $src -C source --strip-components=1 --wildcards \
      '*/MAINTAINERS' \
      '*/drivers/firmware/Kconfig' \
      '*/drivers/firmware/Makefile' \
      '*/drivers/cpufreq/Kconfig.arm' \
      '*/drivers/cpufreq/Makefile' \
      '*/include/soc/bcm2835/raspberrypi-firmware.h'
    cd source
    runHook postUnpack
  '';

  # The patched raspberrypi-firmware.h has to win over the kernel's own copy:
  # NOSTDINC_FLAGS comes before the kernel's include paths.
  postPatch = ''
    cat > Kbuild <<'KBUILD'
    NOSTDINC_FLAGS += -I$(src)/include
    obj-m += drivers/firmware/raspberrypi-acpi.o
    obj-m += drivers/cpufreq/raspberrypi-acpi-cpufreq.o
    KBUILD
  '';

  makeFlags = kernelModuleMakeFlags ++ [
    "-C"
    "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
    "M=$(PWD)"
  ];

  buildFlags = [ "modules" ];
  installTargets = [ "modules_install" ];
  installFlags = [ "INSTALL_MOD_PATH=${placeholder "out"}" ];

  meta.description = "Raspberry Pi 5 firmware mailbox and cpufreq drivers for ACPI boots";
}
