{
  lib,
  stdenv,
  kernel,
  kernelModuleMakeFlags,
}:
# Out-of-tree build of the in-tree pinctrl-rp1 driver with the ACPI patch applied,
# so the pi5's ACPI boot gets GPIO interrupts (e.g. a case power button)
# without rebuilding the kernel. Same module name as the in-tree one: it
# installs under updates/, which depmod searches before kernel/, so only the
# system that loads this package gets the patched driver.
stdenv.mkDerivation {
  pname = "pinctrl-rp1-acpi";
  version = kernel.modDirVersion;

  inherit (kernel) src;

  # The pinctrl-rp1 part of the rpi5-acpi series (kernel-modules/README.md), in order.
  patches = lib.filesystem.listFilesRecursive (import ./series.nix kernel.version + "/pinctrl-rp1");

  nativeBuildInputs = kernel.moduleBuildDependencies;

  # Only the driver and the private pinctrl headers it includes are needed,
  # plus the binding the series also changes, so that every patch applies.
  unpackPhase = ''
    runHook preUnpack
    mkdir source
    tar -xf $src -C source --strip-components=1 --wildcards \
      '*/Documentation/devicetree/bindings/pinctrl/raspberrypi,rp1-gpio.yaml' \
      '*/drivers/pinctrl/pinctrl-rp1.c' \
      '*/drivers/pinctrl/pinmux.h' \
      '*/drivers/pinctrl/pinconf.h' \
      '*/drivers/pinctrl/pinctrl-utils.h'
    cd source
    runHook postUnpack
  '';

  postPatch = ''
    echo 'obj-m += pinctrl-rp1.o' > drivers/pinctrl/Kbuild
  '';

  makeFlags = kernelModuleMakeFlags ++ [
    "-C"
    "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
    "M=$(PWD)/drivers/pinctrl"
  ];

  buildFlags = [ "modules" ];
  installTargets = [ "modules_install" ];
  installFlags = [ "INSTALL_MOD_PATH=${placeholder "out"}" ];

  meta.description = "pinctrl-rp1 with ACPI support, for the pi5 ACPI boot";
}
