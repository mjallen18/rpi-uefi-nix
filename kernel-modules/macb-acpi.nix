{
  lib,
  stdenv,
  kernel,
  kernelModuleMakeFlags,
}:
# Out-of-tree build of the in-tree macb driver with the ACPI patch applied, so
# the pi5's ACPI boot can drive the RP1 Ethernet without rebuilding the kernel.
# Same module name as the in-tree one: it installs under updates/, which depmod
# searches before kernel/, so only a system that loads this package gets the
# patched driver.
stdenv.mkDerivation {
  pname = "macb-acpi";
  version = kernel.modDirVersion;

  inherit (kernel) src;

  # The macb part of the rpi5-acpi series (kernel-modules/README.md), in order.
  patches = lib.filesystem.listFilesRecursive (import ./series.nix kernel.version + "/macb");

  nativeBuildInputs = kernel.moduleBuildDependencies;

  # Only the macb sources are needed; skip unpacking the whole tree.
  unpackPhase = ''
    runHook preUnpack
    mkdir source
    tar -xf $src -C source --strip-components=1 --wildcards \
      '*/drivers/net/ethernet/cadence/macb.h' \
      '*/drivers/net/ethernet/cadence/macb_main.c' \
      '*/drivers/net/ethernet/cadence/macb_ptp.c'
    cd source
    runHook postUnpack
  '';

  postPatch = ''
    cat > drivers/net/ethernet/cadence/Kbuild <<'EOF'
    obj-m += macb.o
    macb-y := macb_main.o
    ifeq ($(CONFIG_MACB_USE_HWSTAMP),y)
    macb-y += macb_ptp.o
    endif
    EOF
  '';

  makeFlags = kernelModuleMakeFlags ++ [
    "-C"
    "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
    "M=$(PWD)/drivers/net/ethernet/cadence"
  ];

  buildFlags = [ "modules" ];
  installTargets = [ "modules_install" ];
  installFlags = [ "INSTALL_MOD_PATH=${placeholder "out"}" ];

  meta.description = "macb with ACPI support, for the pi5 ACPI boot entry";
}
