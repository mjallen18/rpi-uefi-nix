"""Tests for pkgs/rpi-uefi-vars.py against a synthetic RPI_EFI.fd.

  python3 -I tests/test_rpi_uefi_vars.py   (or nix flake check)
"""
import importlib.util
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import uuid

sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.join(HERE, "..", "pkgs", "rpi-uefi-vars.py")
spec = importlib.util.spec_from_file_location("rpi_uefi_vars", TOOL)
rv = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rv)

NV_BASE = 0x3B0000
NV_LEN = 0x20000
GLOBAL = uuid.UUID("8be4df61-93ca-11d2-aa0d-00e098032b8c")


def fv_header():
    h = bytearray(72)
    h[16:32] = uuid.UUID("fff12b8d-7696-4c8b-a985-2747075b4f50").bytes_le
    struct.pack_into("<Q", h, 32, NV_LEN)
    h[40:44] = b"_FVH"
    struct.pack_into("<IHHHBB", h, 44, 0x4FEFF, 72, 0, 0, 0, 2)
    struct.pack_into("<IIII", h, 56, NV_LEN // 0x1000, 0x1000, 0, 0)
    struct.pack_into("<H", h, 50, (-sum(struct.unpack("<36H", h))) & 0xFFFF)
    return bytes(h)


def record(name, data, state=0x3F, attrs=7, guid=GLOBAL):
    n = (name + "\0").encode("utf-16le")
    r = struct.pack("<HBBIQ16sIII16s", 0x55AA, state, 0, attrs, 0, b"\0" * 16, 0,
                    len(n), len(data), guid.bytes_le) + n + data
    return r + b"\xff" * (-len(r) % 4)


def image(records, store_size=0xDFB8):
    nv = bytearray(b"\xff" * NV_LEN)
    nv[0:72] = fv_header()
    store = uuid.UUID("aaf32c78-947b-439a-a180-2e144ec37792").bytes_le
    nv[72:100] = store + struct.pack("<IBBHI", store_size, 0x5A, 0xFE, 0, 0)
    body = b"".join(records)
    nv[100:100 + len(body)] = body
    return b"\xaa" * NV_BASE + bytes(nv)


class Tool(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.fd = os.path.join(self.dir, "RPI_EFI.fd")
        self.efi = os.path.join(self.dir, "efivars")
        os.mkdir(self.efi)

    def tearDown(self):
        shutil.rmtree(self.dir)

    def write(self, img):
        with open(self.fd, "wb") as f:
            f.write(img)

    def efivar(self, name, data, attrs=7):
        with open(os.path.join(self.efi, f"{name}-{GLOBAL}"), "wb") as f:
            f.write(struct.pack("<I", attrs) + data)

    def run_tool(self, *names):
        return subprocess.run([sys.executable, "-I", TOOL, "--image", self.fd,
                               "--efivars", self.efi, "persist", *names],
                              capture_output=True, text=True)

    def live(self):
        with open(self.fd, "rb") as f:
            return [(v.name, v.data, v.attrs) for v in rv.parse(f.read()) if v.live]

    def states(self, name):
        with open(self.fd, "rb") as f:
            return [v.state for v in rv.parse(f.read()) if v.name == name]

    def test_persist_new(self):
        self.write(image([record("Timeout", b"\x05\x00")]))
        self.efivar("BootNext", b"\x01\x00")
        self.assertEqual(self.run_tool("BootNext").returncode, 0)
        self.assertIn(("BootNext", b"\x01\x00", 7), self.live())
        self.assertIn(("Timeout", b"\x05\x00", 7), self.live())

    def test_persist_replaces(self):
        self.write(image([record("BootOrder", b"\x03\x00\x00\x00")]))
        self.efivar("BootOrder", b"\x05\x00\x03\x00\x00\x00")
        self.assertEqual(self.run_tool("BootOrder").returncode, 0)
        self.assertEqual(self.states("BootOrder"), [0x3C, 0x3F])
        self.assertEqual([x for x in self.live() if x[0] == "BootOrder"],
                         [("BootOrder", b"\x05\x00\x03\x00\x00\x00", 7)])

    def test_persist_absent_deletes(self):
        self.write(image([record("BootNext", b"\x01\x00")]))
        self.assertEqual(self.run_tool("BootNext").returncode, 0)
        self.assertEqual(self.states("BootNext"), [0x3C])

    def test_unchanged_is_noop(self):
        img = image([record("BootOrder", b"\x03\x00")])
        self.write(img)
        self.efivar("BootOrder", b"\x03\x00")
        self.assertEqual(self.run_tool("BootOrder").returncode, 0)
        with open(self.fd, "rb") as f:
            self.assertEqual(f.read(), img)

    def test_only_nv_region_changes(self):
        img = image([record("Timeout", b"\x05\x00")]) + b"\x55" * 4096
        self.write(img)
        self.efivar("BootNext", b"\x01\x00")
        self.assertEqual(self.run_tool("BootNext").returncode, 0)
        with open(self.fd, "rb") as f:
            new = f.read()
        self.assertEqual(len(new), len(img))
        self.assertEqual(new[:NV_BASE], img[:NV_BASE])
        self.assertEqual(new[NV_BASE + NV_LEN:], img[NV_BASE + NV_LEN:])

    def test_full_store_writes_nothing(self):
        filler = record("Big", b"\0" * 400)
        img = image([filler], store_size=28 + len(filler) + 8)
        self.write(img)
        self.efivar("BootNext", b"\x01\x00")
        r = self.run_tool("BootNext")
        self.assertEqual(r.returncode, 1)
        with open(self.fd, "rb") as f:
            self.assertEqual(f.read(), img)

    def test_bad_header_writes_nothing(self):
        img = bytearray(image([]))
        img[NV_BASE + 40:NV_BASE + 44] = b"XXXX"
        self.write(bytes(img))
        self.efivar("BootNext", b"\x01\x00")
        self.assertEqual(self.run_tool("BootNext").returncode, 1)
        with open(self.fd, "rb") as f:
            self.assertEqual(f.read(), bytes(img))

    def test_bad_checksum_writes_nothing(self):
        img = bytearray(image([]))
        img[NV_BASE + 50] ^= 1
        self.write(bytes(img))
        self.efivar("BootNext", b"\x01\x00")
        self.assertEqual(self.run_tool("BootNext").returncode, 1)

    def test_roundtrip_keeps_other_records(self):
        recs = [record("Timeout", b"\x05\x00"), record("Old", b"x", state=0x3C),
                record("Lang", b"eng"), record("Other", b"z", guid=uuid.uuid4())]
        self.write(image(recs))
        before = self.live()
        self.efivar("BootNext", b"\x01\x00")
        self.assertEqual(self.run_tool("BootNext").returncode, 0)
        after = self.live()
        self.assertEqual(after[:len(before)], before)
        self.assertEqual(after[len(before):], [("BootNext", b"\x01\x00", 7)])

    def test_other_guid_same_name_untouched(self):
        other = uuid.uuid4()
        self.write(image([record("BootOrder", b"\x09\x00", guid=other)]))
        self.efivar("BootOrder", b"\x03\x00")
        self.assertEqual(self.run_tool("BootOrder").returncode, 0)
        with open(self.fd, "rb") as f:
            recs = [(v.guid, v.state) for v in rv.parse(f.read()) if v.name == "BootOrder"]
        self.assertEqual(recs, [(other, 0x3F), (GLOBAL, 0x3F)])


if __name__ == "__main__":
    unittest.main()
