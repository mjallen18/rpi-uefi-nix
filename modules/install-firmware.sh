#! @bash@/bin/sh -e
# Populate a Raspberry Pi firmware (FAT) partition for an EDK2 UEFI boot:
# VideoCore boot files, vendor DTBs/overlays, config.txt and RPI_EFI.fd.
#
# usage: install-firmware <firmware-dir>

shopt -s nullglob
export PATH=/empty:@path@

target="$1"
if [ -z "$target" ]; then
    echo "usage: $0 <firmware-dir>" >&2
    exit 1
fi
mkdir -p "$target/overlays"

src=@firmware@/share/raspberrypi/boot

copyForced() {
    cp "$1" "$2.tmp"
    mv "$2.tmp" "$2"
}

declare -A copied

echo "rpi-uefi: copying Raspberry Pi firmware to $target"
# The VideoCore firmware loads these DTBs and hands the result to EDK2, which
# passes it on when the System Table Mode exposes a devicetree.
for f in "$src"/*.dtb "$src"/broadcom/*.dtb; do
    copyForced "$f" "$target/$(basename "$f")"
    copied["$target/$(basename "$f")"]=1
done
for f in "$src"/overlays/*; do
    copyForced "$f" "$target/overlays/$(basename "$f")"
    copied["$target/overlays/$(basename "$f")"]=1
done
for f in "$target"/*.dtb "$target"/overlays/*; do
    [ "${copied[$f]}" = 1 ] || rm -vf -- "$f"
done

for f in "$src"/start*.elf "$src"/fixup*.dat "$src"/bootcode.bin; do
    copyForced "$f" "$target/$(basename "$f")"
done

copyForced @configTxt@ "$target/config.txt"

# EDK2 keeps its UEFI variable store inside RPI_EFI.fd and writes it back to
# that file itself (VarBlockServiceDxe), so two things matter here:
#
#  * The file must not carry the FAT read-only attribute. Copying the store's
#    0444 mode sets it, and EDK2's FAT driver then refuses the read-write open
#    with EFI_ACCESS_DENIED -- silently, as ASSERTs are compiled out of RELEASE
#    builds -- so settings never persist.
#  * Re-copying the stock image on every switch would wipe whatever EDK2 wrote
#    back, so the existing NV region is carried over into the new image.
#
# NV region = variable store + event log + FTW working + FTW spare, offsets as
# in the "Variables" block of RPi{4,5}.fdf (identical on both). A file of a
# different size (layout change) or without a valid FV header is not carried
# over; to reset stored settings, delete RPI_EFI.fd and re-run the install.
nvOffset=3866624  # 0x3b0000
nvLength=131072   # 0x20000

dst="$target/RPI_EFI.fd"
tmp="$dst.tmp"
cp @uefi@/RPI_EFI.fd "$tmp"
chmod u+w "$tmp"

# Keep the firmware being replaced next to it, so a bad build can be undone
# from another machine by renaming RPI_EFI.fd.prev back. Only when the code
# region changes: re-running the install must not overwrite the last
# known-good copy with the build that replaced it.
if [ -f "$dst" ] \
    && [ "$(head -c $nvOffset "$dst" | sha256sum)" != "$(head -c $nvOffset "$tmp" | sha256sum)" ]; then
    echo "rpi-uefi: keeping previous firmware as $dst.prev"
    cp "$dst" "$dst.prev"
fi

# EFI_FIRMWARE_VOLUME_HEADER.Signature ("_FVH") sits 40 bytes in.
if [ -f "$dst" ] \
    && [ "$(stat -c %s "$dst")" = "$(stat -c %s "$tmp")" ] \
    && [ "$(dd if="$dst" bs=1 skip=$((nvOffset + 40)) count=4 status=none)" = "_FVH" ]; then
    echo "rpi-uefi: keeping stored UEFI variables from $dst"
    dd if="$dst" of="$tmp" bs=4096 skip=$((nvOffset / 4096)) \
        seek=$((nvOffset / 4096)) count=$((nvLength / 4096)) \
        conv=notrunc status=none
fi
mv "$tmp" "$dst"

echo "rpi-uefi: installed @uefi@/RPI_EFI.fd"
