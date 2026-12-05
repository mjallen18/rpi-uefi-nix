#!/usr/bin/env python3
"""Check an RPI_EFI.fd against the 4 MiB flash layout the installer relies on.

  layout_check.py <RPI_EFI.fd>

The flake installer (modules/install-firmware.sh) carries the variable store
over at 0x3b0000 and identifies it by the "_FVH" signature 40 bytes in; the
module points config.txt's device tree at 0x3e0000, just past the image.
"""
import sys

EXPECTED_SIZE = 3997696  # 0x3d0000: through the end of the NV region
NV_OFFSET = 0x3B0000

fd = sys.argv[1]
with open(fd, "rb") as f:
    data = f.read()
ok = True
if len(data) != EXPECTED_SIZE:
    print(f"FAIL layout size: expected {EXPECTED_SIZE}, got {len(data)}")
    ok = False
else:
    print("PASS layout size")
if data[NV_OFFSET + 40:NV_OFFSET + 44] != b"_FVH":
    print(f"FAIL layout variable store: no _FVH at {NV_OFFSET + 40:#x}")
    ok = False
else:
    print("PASS layout variable store")
sys.exit(0 if ok else 1)
