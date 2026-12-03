{
  stdenv,
  kernel,
  kernelModuleMakeFlags,
}:
# Out-of-tree cpufreq driver for the pi5's ACPI boot (new code, not a patch to an
# in-tree driver). It sets the ARM clock over the VideoCore firmware mailbox,
# which the devicetree boots do through raspberrypi-clk + cpufreq-dt; those need
# OF nodes and don't bind under ACPI. Loaded by its `of:` alias when the firmware's
# MBX0 ACPI node (compatible raspberrypi,bcm2712-cpufreq) is enumerated.
stdenv.mkDerivation {
  pname = "rpi5-cpufreq";
  version = kernel.modDirVersion;

  src = ./rpi5-cpufreq;

  nativeBuildInputs = kernel.moduleBuildDependencies;

  makeFlags = kernelModuleMakeFlags ++ [
    "-C"
    "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
    "M=$(PWD)"
  ];

  buildFlags = [ "modules" ];
  installTargets = [ "modules_install" ];
  installFlags = [ "INSTALL_MOD_PATH=${placeholder "out"}" ];

  meta.description = "Raspberry Pi 5 cpufreq driver for ACPI boots";
}
