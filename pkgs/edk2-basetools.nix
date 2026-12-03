{
  stdenv,
  lib,
  src,
  python3,
  git,
  libuuid,
}:
# EDK2 BaseTools (build, GenFv, ...), built from the same edk2 tree as the
# firmware so the tools and the platform code always match. Runs on the build
# machine.
stdenv.mkDerivation {
  pname = "edk2-basetools";
  version = "unstable";
  inherit src;

  env.NIX_CFLAGS_COMPILE =
    "-Wno-return-type"
    + lib.optionalString stdenv.cc.isGNU " -Wno-error=stringop-truncation"
    + lib.optionalString stdenv.hostPlatform.isDarwin " -Wno-error=macro-redefined";

  nativeBuildInputs = [
    python3
    git
  ];
  buildInputs = [ libuuid ];

  postPatch = ''
    patchShebangs .
    substituteInPlace BaseTools/Conf/tools_def.template \
      --replace-quiet "-Werror" "-Werror -Wno-error=format-security"
  '';

  buildPhase = ''
    runHook preBuild
    export PYTHON_COMMAND=${lib.getExe python3}
    make -C BaseTools -j$NIX_BUILD_CORES
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p $out
    mv BaseTools edksetup.sh $out/
    for i in $out/BaseTools/BinWrappers/PosixLike/*; do
      chmod +x "$i"
      patchShebangs --build "$i"
    done
    runHook postInstall
  '';

  meta = {
    description = "EDK2 BaseTools";
    license = lib.licenses.bsd2Patent;
  };
}
