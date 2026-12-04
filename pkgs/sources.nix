# Source pins. RPi5 support lives only in the mjallen18 forks; RPi4 builds from
# upstream tianocore except edk2-platforms, which comes from the fork's
# rpi4-armmonitorlib branch (upstream RPi4.dsc lacks an ArmMonitorLib mapping
# for DXE drivers).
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
  arm-trusted-firmware =
    gh "ARM-software" "arm-trusted-firmware" "38269bb73d34b4a31100adf208a27e4c28e7d611"
      "sha256-Bpiizzh+6P5ZHI7zI0S3aLAXIkHjYiSmrMrkQLv763A=";
in
{
  rpi5 = {
    edk2 = fetchFromGitHub {
      owner = "mjallen18";
      repo = "edk2";
      rev = "cfd2b921799e4fee1895cd1d433bfbe189538b72";
      hash = "sha256-/EL/IlRdNCmkrlBvb+Q29fBmcKCf8F0Td2nuUc8gTu8=";
      fetchSubmodules = true;
    };
    edk2-non-osi =
      gh "mjallen18" "edk2-non-osi" "129c509cda1836b7ae8e65627376b41a092c50fc"
        "sha256-BmVYeZeJX8/ZHBljFv56anQegeMXo5R2VK6hU9avoBQ=";
    edk2-platforms =
      gh "mjallen18" "edk2-platforms" "c581cc3e6c8153a2eac673322d5ddac5114cfb40"
        "sha256-qZQKZxfBCHutBd0z4u7Dg57Bks9pXgLYqKvmFp1sINs=";
    # Commit time of the edk2-platforms pin above; bump them together.
    # RpiRtcLib treats it as the earliest valid clock time, and upstream
    # stamps the build time there instead (`date +%s`), which made every
    # build differ.
    buildEpoch = 1794429495;
    inherit arm-trusted-firmware;
  };

  rpi4 = {
    edk2 = fetchFromGitHub {
      owner = "tianocore";
      repo = "edk2";
      rev = "556dcfb466e9f05affeaff881d738807f8156d3c";
      hash = "sha256-hPjDKOz02DYNYTAxA4qkTVQDK1wztn67e0fkj0tjE+g=";
      fetchSubmodules = true;
    };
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
    src =
      gh "raspberrypi" "firmware" "4a44943386efa917f012ec55aba8b51f750be0f7"
        "sha256-VySjjETM4oiVXxVURz4xw1SA9cq9QrDxqD7GTMWizwM=";
  };
}
