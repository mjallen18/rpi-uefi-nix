{
  stdenv,
  lib,
  model,
  src,
  debug ? false,
  extraMakeFlags ? [ ],
}:
# TF-A BL31 for the Pi, linked into RPI_EFI.fd by the EDK2 build.
stdenv.mkDerivation {
  pname = "arm-trusted-firmware-rpi${model}";
  version = builtins.substring 0 10 src.rev;
  inherit src;

  makeFlags = [
    "CROSS_COMPILE=${stdenv.cc.targetPrefix}"
    "CC=${stdenv.cc.targetPrefix}cc"
    "AS=${stdenv.cc.targetPrefix}cc"
    "OC=${stdenv.cc.targetPrefix}objcopy"
    "OD=${stdenv.cc.targetPrefix}objdump"
    "PLAT=rpi${model}"
    "PRELOADED_BL33_BASE=0x20000"
    "RPI3_PRELOADED_DTB_BASE=0x3E0000"
    "SUPPORT_VFP=1"
    "SMC_PCI_SUPPORT=1"
    "ENABLE_FEAT_VHE=1"
    "DEBUG=${if debug then "1" else "0"}"
  ]
  ++ extraMakeFlags;

  buildFlags = [ "all" ];
  enableParallelBuilding = true;
  # Bare-metal EL3 code: no wrapper hardening flags, as nixpkgs' own TF-A
  # builder. (nix-config's pre-flake build kept them; its bl31 differs.)
  hardeningDisable = [ "all" ];

  installPhase = ''
    runHook preInstall
    mkdir -p $out
    cp -r build/* $out/
    runHook postInstall
  '';

  meta = {
    description = "ARM Trusted Firmware-A for Raspberry Pi ${model}";
    license = lib.licenses.bsd3;
    platforms = [ "aarch64-linux" ];
  };
}
