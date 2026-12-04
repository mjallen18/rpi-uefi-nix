{
  stdenv,
  lib,
  buildPackages,
  callPackage,
  nasm,
  perl,
  python3,
  git,
  libuuid,
  acpica-tools,
  openssl,
  sources,
  model,
  buildType ? "RELEASE",
  # Default System Table Mode (0 = ACPI, 1 = both, 2 = devicetree) baked into
  # the platform DSC. Only used until the HII setup menu has stored a value,
  # i.e. on a fresh variable store. null keeps the platform's own default.
  systemTableMode ? null,
  extraBuildFlags ? [ ],
}:
assert lib.elem model [
  "4"
  "5"
];
assert lib.elem systemTableMode [
  null
  0
  1
  2
];
let
  src = sources."rpi${model}";

  # Shows up as the SMBIOS BIOS version, so the running firmware can be
  # matched to a pin (`cat /sys/class/dmi/id/bios_version`).
  version = "unstable-${builtins.substring 0 10 src.edk2-platforms.rev}";

  baseTools = buildPackages.callPackage ./edk2-basetools.nix { src = src.edk2; };
  atf = callPackage ./arm-trusted-firmware.nix {
    inherit model;
    src = src.arm-trusted-firmware;
  };

  # HII formset owning PcdSystemTableMode: ConfigDxe on RPi4, RpiPlatformDxe
  # on RPi5.
  formSetGuid = if model == "5" then "gRpiPlatformFormSetGuid" else "gConfigDxeFormSetGuid";

  pythonEnv = buildPackages.python3.withPackages (ps: [ ps.libfdt ]);
in
stdenv.mkDerivation {
  pname = "edk2-rpi${model}";
  inherit version;

  nativeBuildInputs = [
    nasm
    perl
    pythonEnv
    git
    libuuid
    acpica-tools
    openssl
  ];

  env = {
    NIX_CFLAGS_COMPILE =
      "-Wno-return-type -Wno-error"
      + lib.optionalString stdenv.cc.isGNU " -Wno-error=stringop-truncation";
    PYTHON_COMMAND = lib.getExe pythonEnv;
    # Empty when building natively; the cross prefix otherwise. The toolchain
    # tag is GCC on current edk2, GCC5 on older trees: set both.
    GCC_AARCH64_PREFIX = stdenv.cc.targetPrefix;
    GCC5_AARCH64_PREFIX = stdenv.cc.targetPrefix;
  };

  dontUnpack = true;

  # The three trees sit side by side under one WORKSPACE.
  configurePhase = ''
    runHook preConfigure
    cp -r ${src.edk2} edk2
    cp -r ${src.edk2-non-osi} edk2-non-osi
    cp -r ${src.edk2-platforms} edk2-platforms
    chmod -R u+w .
    patchShebangs edk2
    rm -rf edk2/BaseTools
    ln -s ${baseTools}/BaseTools edk2/BaseTools
  ''
  + lib.optionalString (src ? buildEpoch) ''
    substituteInPlace edk2-platforms/Platform/RaspberryPi/Library/RpiRtcLib/RpiRtcLib.inf \
      --replace-fail '-DBUILD_EPOCH=`date +%s`' '-DBUILD_EPOCH=${toString src.buildEpoch}'
  ''
  + lib.optionalString (systemTableMode != null) ''
    substituteInPlace edk2-platforms/Platform/RaspberryPi/RPi${model}/RPi${model}.dsc \
      --replace-fail \
        'PcdSystemTableMode|L"SystemTableMode"|${formSetGuid}|0x0|0' \
        'PcdSystemTableMode|L"SystemTableMode"|${formSetGuid}|0x0|${toString systemTableMode}'
  ''
  + ''
    export WORKSPACE=$PWD
    export PACKAGES_PATH=$WORKSPACE/edk2:$WORKSPACE/edk2-non-osi:$WORKSPACE/edk2-platforms
    export EDK_TOOLS_PATH=${baseTools}/BaseTools
    . ${baseTools}/edksetup.sh BaseTools
    runHook postConfigure
  '';

  buildPhase = ''
    runHook preBuild
    build \
      -n $NIX_BUILD_CORES \
      -a AARCH64 \
      -t GCC \
      -b ${buildType} \
      -p edk2-platforms/Platform/RaspberryPi/RPi${model}/RPi${model}.dsc \
      -D TFA_BUILD_ARTIFACTS=${atf}/rpi${model}/release \
      --pcd gEfiMdeModulePkgTokenSpaceGuid.PcdFirmwareVersionString=L${version} \
      ${lib.escapeShellArgs extraBuildFlags}
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm444 Build/RPi${model}/${buildType}_GCC/FV/RPI_EFI.fd $out/RPI_EFI.fd
    runHook postInstall
  '';

  dontFixup = true;

  passthru = {
    inherit baseTools atf;
  };

  meta = {
    description = "EDK2 UEFI firmware (RPI_EFI.fd) for Raspberry Pi ${model}";
    license = lib.licenses.bsd2Patent;
    platforms = [ "aarch64-linux" ];
  };
}
