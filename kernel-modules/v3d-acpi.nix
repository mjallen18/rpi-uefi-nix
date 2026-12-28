{
  lib,
  stdenv,
  kernel,
  kernelModuleMakeFlags,
}:
# Out-of-tree build of the in-tree v3d driver with the ACPI patch applied, so
# the pi5's ACPI boot can drive the GPU (firmware node V3D0) without
# rebuilding the kernel. Same
# module name as the in-tree one: it installs under updates/, which depmod
# searches before kernel/, so only the system that loads this package (the
# ACPI configuration) gets the patched driver. Delete this file and the
# patch once mainline v3d binds under ACPI.
stdenv.mkDerivation {
  pname = "v3d-acpi";
  version = kernel.modDirVersion;

  inherit (kernel) src;

  # The v3d part of the rpi5-acpi series (kernel-modules/README.md), in order.
  patches = lib.filesystem.listFilesRecursive (import ./series.nix kernel.version + "/v3d");

  nativeBuildInputs = kernel.moduleBuildDependencies;

  # Only the v3d sources are needed; skip unpacking the whole tree. The
  # in-tree Makefile builds as-is, since M= builds see the kernel's config.
  unpackPhase = ''
    runHook preUnpack
    mkdir source
    tar -xf $src -C source --strip-components=1 --wildcards '*/drivers/gpu/drm/v3d/*'
    cd source
    runHook postUnpack
  '';

  makeFlags = kernelModuleMakeFlags ++ [
    "-C"
    "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
    "M=$(PWD)/drivers/gpu/drm/v3d"
  ];

  buildFlags = [ "modules" ];
  installTargets = [ "modules_install" ];
  installFlags = [ "INSTALL_MOD_PATH=${placeholder "out"}" ];

  meta.description = "v3d with ACPI support, for the pi5 ACPI boot entry";
}
