# Build edk2-rpi5 from a local edk2-platforms checkout, for firmware work
# before anything is pushed:
#
#   nix build --impure -f dev/local-firmware.nix \
#     --argstr repo ~/Projects/edk2-platforms-unified --argstr ref rpi5-unified
#
# Uncommitted changes are not included (builtins.fetchGit reads commits).
# The other sources default to pkgs/sources.nix; override them with the
# *Owner/*Rev arguments. Cross-compiles on x86_64.
{
  repo,
  ref ? null,
  rev ? null,
  edk2Owner ? null,
  edk2Rev ? null,
  nonOsiOwner ? null,
  nonOsiRev ? null,
  systemTableMode ? null,
}:
let
  flake = builtins.getFlake ("git+file://" + toString ../.);
  inherit (flake.inputs) nixpkgs;
  pkgs = nixpkgs.legacyPackages.${builtins.currentSystem};
  target = if pkgs.stdenv.hostPlatform.isAarch64 then pkgs else pkgs.pkgsCross.aarch64-multiplatform;

  platforms = builtins.fetchGit (
    {
      url = "file://" + toString repo;
      allRefs = true;
    }
    // (if ref != null then { inherit ref; } else { })
    // (if rev != null then { inherit rev; } else { })
  );
  github =
    owner: repoName: rev:
    builtins.fetchGit {
      url = "https://github.com/${owner}/${repoName}.git";
      inherit rev;
      allRefs = true;
      submodules = true;
    };

  scope = (target.callPackage ../pkgs { }).overrideScope (
    _final: prev: {
      sources = prev.sources // {
        rpi5 =
          prev.sources.rpi5
          // {
            edk2-platforms = platforms;
            # RpiRtcLib's earliest valid time: the checked-out commit's time.
            buildEpoch = platforms.lastModified;
          }
          // (if edk2Rev != null then { edk2 = github edk2Owner "edk2" edk2Rev; } else { })
          // (
            if nonOsiRev != null then { edk2-non-osi = github nonOsiOwner "edk2-non-osi" nonOsiRev; } else { }
          );
      };
    }
  );
in
scope.edk2-rpi5.override { inherit systemTableMode; }
