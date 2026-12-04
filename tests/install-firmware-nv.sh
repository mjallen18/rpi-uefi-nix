#!/usr/bin/env bash
# Check for modules/install-firmware.sh (run by the `install-firmware-nv` flake check).
#
#   test-uefi-builder.sh mkimg FILE CODE_BYTE NV_BYTE [nosig]   make a fake image
#   test-uefi-builder.sh                                        run the scenarios
#
# $BUILDER is the real installer with stub VideoCore firmware; $NEW is the fake
# store image it installs (CODE=A, NV=N). Sizes/offsets match RPi{4,5}.fdf.
set -eu

CODE=3866624 # 0x3b0000: start of the NV region
NVLEN=131072 # 0x20000

img() {
    head -c "$CODE" /dev/zero | tr '\0' "$2" >"$1"
    head -c "$NVLEN" /dev/zero | tr '\0' "$3" >>"$1"
    [ "${4:-}" = nosig ] || printf '_FVH' | dd of="$1" bs=1 seek=$((CODE + 40)) conv=notrunc status=none
}

if [ "${1:-}" = mkimg ]; then
    shift
    img "$@"
    exit 0
fi

install_over() { # install_over <existing image|none> -> fw/RPI_EFI.fd
    rm -rf fw
    mkdir fw
    if [ "$1" != none ]; then
        cp "$1" fw/RPI_EFI.fd
        chmod 444 fw/RPI_EFI.fd # as left by the old `cp -a`
    fi
    "$BUILDER" fw >/dev/null
    # The FAT read-only attribute is what stopped EDK2 writing the file back.
    [ -w fw/RPI_EFI.fd ] || { echo "FAIL: installed RPI_EFI.fd is read-only"; exit 1; }
}

img old.fd B V
img old-nosig.fd B V nosig
head -c 1048576 old.fd >old-short.fd
img want-merged.fd A V # new code, old variables

install_over none
cmp fw/RPI_EFI.fd "$NEW" || { echo "FAIL: fresh install differs from new image"; exit 1; }
[ ! -e fw/RPI_EFI.fd.prev ] || { echo "FAIL: fresh install made a .prev backup"; exit 1; }

install_over old.fd
cmp fw/RPI_EFI.fd want-merged.fd || { echo "FAIL: NV region not carried over"; exit 1; }
cmp fw/RPI_EFI.fd.prev old.fd || { echo "FAIL: replaced firmware not kept as .prev"; exit 1; }

# Re-running the install with unchanged firmware must not overwrite the backup
# with the build that replaced it.
cp fw/RPI_EFI.fd.prev prev.keep
"$BUILDER" fw >/dev/null
cmp fw/RPI_EFI.fd.prev prev.keep || { echo "FAIL: .prev was overwritten by an unchanged re-install"; exit 1; }
cmp fw/RPI_EFI.fd want-merged.fd || { echo "FAIL: re-install changed the image"; exit 1; }

install_over old-short.fd
cmp fw/RPI_EFI.fd "$NEW" || { echo "FAIL: size-mismatched file was spliced"; exit 1; }

install_over old-nosig.fd
cmp fw/RPI_EFI.fd "$NEW" || { echo "FAIL: file without FV header was spliced"; exit 1; }

echo "install-firmware: all scenarios passed"
