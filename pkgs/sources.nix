# Source pins. RPi5: mjallen18/edk2-platforms rpi5-edk2-master, which is
# rpi5-unified (damian5466's Pi 5 port, the ACPI contract his Windows
# drivers bind to, with our Linux support on top: docs/superpowers/specs/
# 2026-12-05-pi5-unified-firmware-design.md) ported to current edk2, built
# with mjallen18/edk2 master. RPi4 builds with the same edk2, upstream
# edk2-non-osi, and edk2-platforms from the fork's
# commit "Map ArmMonitorLib for all module types" (upstream RPi4.dsc lacks
# that mapping for DXE drivers). That pin is moved by hand.
#
# dev/update-pins.py moves the pins marked "update:"; see its docstring.
{ fetchFromGitHub }:
let
  gh =
    owner: repo: rev: hash:
    fetchFromGitHub {
      inherit
        owner
        repo
        rev
        hash
        ;
    };
  # One TF-A for both models (it has PLAT=rpi4 and PLAT=rpi5).
  # update: tag v2\.\d+\.\d+
  arm-trusted-firmware =
    gh "ARM-software" "arm-trusted-firmware" "38269bb73d34b4a31100adf208a27e4c28e7d611"
      "sha256-Bpiizzh+6P5ZHI7zI0S3aLAXIkHjYiSmrMrkQLv763A=";
  # One edk2 for both models: mjallen18/edk2 master, which is tianocore
  # master with damian5466's rpi5-dev (27c25ae159: Pi 5 UART, boot handoff,
  # SD voltage switching) merged in.
  # update: branch master
  edk2 = fetchFromGitHub {
    owner = "mjallen18";
    repo = "edk2";
    rev = "dd7d03354bafc0f1ed417a9b0c11490ec1f0fb06";
    hash = "sha256-Booh5bdDJFvaNIKDHW0BIG1K0ll7bfkpvS0hh0fB4Dg=";
    fetchSubmodules = true;
  };
in
{
  rpi5 = {
    inherit edk2;
    # update: branch master
    edk2-non-osi =
      gh "tianocore" "edk2-non-osi" "7ac12d81e02b323bffdf1ef3c188ea33c2185c91"
        "sha256-lX+2Ayul8o4fyM2THN0s6kNqSojRAqUtn8fxU/GeY+o=";
    # update: branch rpi5-edk2-master
    edk2-platforms =
      gh "mjallen18" "edk2-platforms" "cca20ddb393761c36dddff851a927586ba0e7629"
        "sha256-5/CGkDKP3UjC056Czcb2qPbPhh9bzHsFL+PVhOJiuOk=";
    # Commit time of the edk2-platforms pin above; bump them together.
    # RpiRtcLib treats it as the earliest valid clock time, and upstream
    # stamps the build time there instead (`date +%s`), which made every
    # build differ.
    buildEpoch = 1796956650;
    inherit arm-trusted-firmware;
  };

  rpi4 = {
    inherit edk2;
    # update: branch master
    edk2-non-osi =
      gh "tianocore" "edk2-non-osi" "7d983bc4cca34be4789565e3d3b4b8d45982a3d2"
        "sha256-BPZ66yhfADX9mxT1lySyBU7HTqrn0FQ5NuAqivCHrVA=";
    edk2-platforms =
      gh "mjallen18" "edk2-platforms" "67c42f3f8cb0b3720762622228dafbaffebfc08b"
        "sha256-lKwApAOEVhJ3OUrupbox5qTZcBtO8+TXX7ZDGeVocXY=";
    inherit arm-trusted-firmware;
  };

  # VideoCore boot firmware (start*.elf, fixup*.dat, vendor DTBs + overlays).
  raspberrypi-firmware = {
    version = "1.20250915";
    # update: tag 1\.\d{8}
    src =
      gh "raspberrypi" "firmware" "4a44943386efa917f012ec55aba8b51f750be0f7"
        "sha256-VySjjETM4oiVXxVURz4xw1SA9cq9QrDxqD7GTMWizwM=";
  };
}
