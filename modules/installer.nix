# The firmware-partition installer: install-firmware.sh with its inputs
# substituted. Shared by the NixOS module and the install-firmware-nv check.
{
  pkgs,
  firmware,
  uefi,
  configTxt,
}:
pkgs.buildPackages.replaceVarsWith {
  src = ./install-firmware.sh;
  isExecutable = true;
  replacements = {
    inherit (pkgs.buildPackages) bash;
    path = pkgs.lib.makeBinPath [ pkgs.buildPackages.coreutils ];
    inherit firmware uefi configTxt;
  };
}
