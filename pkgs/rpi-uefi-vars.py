#!/usr/bin/env python3
"""Persist UEFI variables written by the running OS into RPI_EFI.fd.

The Raspberry Pi UEFI firmware saves its variable store to RPI_EFI.fd only
while boot services run. A variable an OS writes at runtime (efibootmgr,
bootctl) lives in RAM until the next reboot and is then lost. This copies
named live variables (EFI global GUID) from efivarfs into the store in the
image, so the firmware sees them at the next boot:

  rpi-uefi-vars [--image RPI_EFI.fd] [--efivars DIR] persist NAME...

  efibootmgr -n 0001 && rpi-uefi-vars persist BootNext

A changed variable gets a new record (VAR_ADDED) and its old record is marked
VAR_DELETED, as the firmware's own variable driver does; a name with no live
variable is marked deleted. Only the NV region changes, and the file is
replaced atomically (temp file, fsync, rename). Nothing is written when the
FV or store header is invalid or the store has no room; exit status 1.
"""
import argparse
import os
import struct
import sys
import uuid

NV_BASE = 0x3B0000  # PcdNvStorageVariableBase offset in RPI_EFI.fd (RPi4/5 .fdf)
GLOBAL = uuid.UUID("8be4df61-93ca-11d2-aa0d-00e098032b8c")
AUTH_STORE = uuid.UUID("aaf32c78-947b-439a-a180-2e144ec37792")
HDR = struct.Struct("<HBBIQ16sIII16s")  # AUTHENTICATED_VARIABLE_HEADER, 60 bytes
START_ID = 0x55AA
VAR_ADDED = 0x3F
VAR_IN_DELETED_TRANSITION = 0xFE
VAR_DELETED = 0xFD
STORE_HDR = 28


class StoreError(Exception):
    pass


class Var:
    def __init__(self, offset, state, attrs, name, data, guid):
        self.offset, self.state, self.attrs = offset, state, attrs
        self.name, self.data, self.guid = name, data, guid

    @property
    def live(self):
        # VAR_ADDED, possibly also in deleted transition.
        return self.state in (VAR_ADDED, VAR_ADDED & VAR_IN_DELETED_TRANSITION)


def _store(img):
    """(store start, store end, first free offset) in image coordinates."""
    fv = img[NV_BASE:]
    if len(fv) < 72 or fv[40:44] != b"_FVH":
        raise StoreError("no firmware volume at the NV base")
    fv_len, = struct.unpack_from("<Q", fv, 32)
    hlen, = struct.unpack_from("<H", fv, 48)
    if hlen < 56 or hlen % 2 or hlen > len(fv) or fv_len > len(fv):
        raise StoreError("bad firmware volume header")
    if sum(struct.unpack_from(f"<{hlen // 2}H", fv)) & 0xFFFF:
        raise StoreError("firmware volume header checksum mismatch")
    if uuid.UUID(bytes_le=bytes(fv[hlen:hlen + 16])) != AUTH_STORE:
        raise StoreError("not an authenticated variable store")
    size, fmt, health = struct.unpack_from("<IBB", fv, hlen + 16)
    if fmt != 0x5A or health != 0xFE or hlen + size > fv_len:
        raise StoreError("variable store not formatted or not healthy")
    return NV_BASE + hlen, NV_BASE + hlen + size


def parse(img):
    start, end = _store(img)
    out, p = [], start + STORE_HDR
    while p + HDR.size <= end:
        sid, state, _, attrs, _, _, _, nsize, dsize, guid = HDR.unpack_from(img, p)
        if sid != START_ID:
            break
        q = p + HDR.size
        if q + nsize + dsize > end:
            raise StoreError(f"record at {p:#x} runs past the store")
        name = bytes(img[q:q + nsize]).decode("utf-16le").rstrip("\0")
        data = bytes(img[q + nsize:q + nsize + dsize])
        out.append(Var(p, state, attrs, name, data, uuid.UUID(bytes_le=bytes(guid))))
        p = (q + nsize + dsize + 3) & ~3
    return out


def _free(img, vars_):
    start, _ = _store(img)
    if not vars_:
        return start + STORE_HDR
    v = vars_[-1]
    return (v.offset + HDR.size + len((v.name + "\0").encode("utf-16le")) + len(v.data) + 3) & ~3


def _record(name, data, attrs):
    n = (name + "\0").encode("utf-16le")
    r = HDR.pack(START_ID, VAR_ADDED, 0, attrs, 0, b"\0" * 16, 0, len(n), len(data),
                 GLOBAL.bytes_le) + n + data
    return r + b"\xff" * (-len(r) % 4)


def persist(img, wanted):
    """Return the new image (bytearray), or None when nothing changes."""
    img = bytearray(img)
    vars_ = parse(img)
    _, end = _store(img)
    free = _free(img, vars_)
    changed = False
    for name, live in wanted.items():
        old = [v for v in vars_ if v.live and v.guid == GLOBAL and v.name == name]
        if live is not None and len(old) == 1 and (old[0].attrs, old[0].data) == live:
            continue
        for v in old:
            # As the firmware deletes: in transition, then deleted (0x3C).
            img[v.offset + 2] &= VAR_IN_DELETED_TRANSITION & VAR_DELETED
        if live is not None:
            rec = _record(name, live[1], live[0])
            if free + len(rec) > end or any(b != 0xFF for b in img[free:free + len(rec)]):
                raise StoreError("no room in the variable store")
            img[free:free + len(rec)] = rec
            free += len(rec)
        changed = True
    if changed:
        parse(img)  # re-validate before anything is written
    return img if changed else None


def read_efivar(efivars, name):
    path = os.path.join(efivars, f"{name}-{GLOBAL}")
    try:
        with open(path, "rb") as f:
            raw = f.read()
    except FileNotFoundError:
        return None
    if len(raw) < 4:
        raise StoreError(f"{path} is too short")
    return struct.unpack_from("<I", raw)[0], raw[4:]


def write_atomic(path, data):
    tmp = path + ".rpi-uefi-vars.tmp"
    with open(tmp, "wb") as f:
        f.write(data)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, path)
    fd = os.open(os.path.dirname(os.path.abspath(path)), os.O_RDONLY)
    try:
        os.fsync(fd)
    except OSError:
        pass  # FAT directories may not support fsync
    finally:
        os.close(fd)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--image", default=os.environ.get(
        "RPI_UEFI_IMAGE_FILE", os.path.join(os.environ.get("RPI_UEFI_FIRMWARE_DIR", "/boot/firmware"), "RPI_EFI.fd")))
    ap.add_argument("--efivars", default="/sys/firmware/efi/efivars")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("persist").add_argument("names", nargs="+")
    a = ap.parse_args(argv)
    try:
        with open(a.image, "rb") as f:
            img = f.read()
        wanted = {n: read_efivar(a.efivars, n) for n in a.names}
        new = persist(img, wanted)
    except (StoreError, OSError, UnicodeDecodeError, struct.error) as e:
        print(f"rpi-uefi-vars: {e}; nothing written", file=sys.stderr)
        return 1
    if new is None:
        print("rpi-uefi-vars: already stored")
        return 0
    if len(new) != len(img) or new[:NV_BASE] != img[:NV_BASE]:
        print("rpi-uefi-vars: internal error: bytes outside the store changed", file=sys.stderr)
        return 1
    write_atomic(a.image, bytes(new))
    print(f"rpi-uefi-vars: stored {' '.join(a.names)} in {a.image}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
