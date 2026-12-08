#!/usr/bin/env python3
"""Check the ACPI tables of a Raspberry Pi UEFI image against expectations.

  acpi_check.py extract <RPI_EFI.fd> <outdir>   DSDT/SSDTs -> <outdir>/*.dsl
  acpi_check.py check <dsl-dir> <expect.json>   PASS/FAIL lines, exit 1 on FAIL
  acpi_check.py dump <dsl-dir>                  expectations for every device

Expectations (every field optional; device keys are scope-path suffixes):

  { "names": { "WOSF": 0 },
    "devices": { "RP1B.ETH0": { "hid": "RPI0001", "cid": ["PRP0001"],
                                "compatible": "raspberrypi,rp1-gem",
                                "properties": { "phy-mode": "rgmii-id" },
                                "methods": ["SSCN"], "crs_has": ["0x0308"],
                                "sta_uses": "WOSF",
                                "absent": false } },
    "unique_hid_uid": true }

Needs `uefiextract` (extract only) and `iasl` on PATH.
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

DEVICE_PROPERTIES_UUID = "daffd814-6eba-4d8c-8a91-bc9bbf4aa301"
NAMED_BLOCKS = ("Scope", "Device", "ThermalZone", "Processor", "PowerResource")
HEADER = re.compile(r"^\s*(Scope|Device|ThermalZone|Processor|PowerResource|Method)\s*\(\s*([^,)\s]+)")
NAME = re.compile(r"^\s*Name\s*\(\s*([A-Z_][A-Z0-9_]{0,3})\s*,\s*(.*)$")


def extract(fd, outdir):
    """Pull every DSDT/SSDT out of the image's raw sections and decompile it."""
    os.makedirs(outdir, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        image = os.path.join(tmp, "image.fd")
        shutil.copy(fd, image)
        os.chmod(image, 0o644)
        subprocess.run(["uefiextract", image, "all"], check=True, capture_output=True)
        ssdt = 0
        for root, _dirs, files in sorted(os.walk(image + ".dump")):
            if "body.bin" not in files:
                continue
            body = os.path.join(root, "body.bin")
            with open(body, "rb") as f:
                sig = f.read(4)
            if sig == b"DSDT":
                name = "DSDT"
            elif sig == b"SSDT":
                ssdt += 1
                name = f"SSDT-{ssdt}"
            else:
                continue
            shutil.copy(body, os.path.join(outdir, name + ".aml"))
    for aml in sorted(f for f in os.listdir(outdir) if f.endswith(".aml")):
        subprocess.run(["iasl", "-d", aml], cwd=outdir, check=True, capture_output=True)
        os.remove(os.path.join(outdir, aml))


def scalar(text):
    """A decompiled ASL constant as a Python value (strings unquoted)."""
    text = text.strip().rstrip(",").strip()
    m = re.match(r'^"([^"]*)"', text)
    if m:
        return m.group(1)
    m = re.match(r'^EisaId\s*\(\s*"([^"]*)"\s*\)', text)
    if m:
        return m.group(1)
    # A one-line "Name (X, Zero)" leaves the Name's closing paren on the value.
    word = (text.split()[0] if text else text).rstrip(")")
    if word in ("Zero", "One", "Ones"):
        return {"Zero": 0, "One": 1, "Ones": 0xFFFFFFFFFFFFFFFF}[word]
    try:
        return int(word, 0)
    except ValueError:
        return text


def parse(dsl_dir):
    """Map full scope paths of devices and names to what the checker reads."""
    devices, names = {}, {}
    for fname in sorted(os.listdir(dsl_dir)):
        if fname.endswith(".dsl"):
            with open(os.path.join(dsl_dir, fname), errors="replace") as f:
                parse_text(f.read(), devices, names)
    return devices, names


def parse_text(text, devices, names):
    # Strip comments; iasl puts "// _HID: Hardware ID" after most lines.
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    lines = [re.sub(r"//.*", "", line) for line in text.splitlines()]

    stack = []  # (kind, path components, is named block)
    pending = None
    capture = None  # [what, depth, lines] for _DSD / _CID packages and _STA

    def path():
        return stack[-1][1] if stack else []

    def in_method():
        return any(kind == "Method" for kind, _, _ in stack)

    for line in lines:
        if capture is not None:
            capture[2].append(line)
        m = HEADER.match(line)
        if m:
            kind, raw = m.groups()
            if kind in NAMED_BLOCKS:
                if raw.startswith("\\"):
                    comps = [c for c in raw[1:].split(".") if c]
                else:
                    comps = path() + [c for c in raw.split(".") if c]
                pending = (kind, comps)
                if kind != "Scope":
                    devices.setdefault(".".join(comps), {})
            else:
                pending = ("Method", path())
                dev = devices.get(".".join(path()))
                if dev is not None:
                    dev.setdefault("methods", []).append(raw)
                if raw in ("_STA", "_CRS") and stack:
                    capture = [raw[1:].lower(), len(stack), [line]]
        n = NAME.match(line)
        if n and not in_method():
            key, rest = n.groups()
            full = ".".join(path() + [key])
            dev = devices.get(".".join(path()))
            if key in ("_HID", "_UID") and dev is not None:
                dev[key[1:].lower()] = scalar(rest)
            elif key == "_CID" and dev is not None:
                if rest.lstrip().startswith("Package"):
                    capture = ["cid", len(stack), [line]]
                else:
                    dev["cid"] = [scalar(rest)]
            elif key == "_DSD" and dev is not None:
                capture = ["dsd", len(stack), [line]]
            elif key == "_CRS" and dev is not None:
                capture = ["crs", len(stack), [line]]
            elif not rest.lstrip().startswith(("Package", "Buffer", "ResourceTemplate")):
                names[full] = scalar(rest)
        for ch in line:
            if ch == "{":
                kind, comps = pending if pending else ("Anon", path())
                stack.append((kind, comps, pending is not None and kind in NAMED_BLOCKS))
                pending = None
            elif ch == "}":
                if stack:
                    stack.pop()
                if capture is not None and len(stack) == capture[1]:
                    finish(capture, devices.get(".".join(path())))
                    capture = None


class Buffer(list):
    """A Buffer's bytes; compares equal to the plain list of them."""


AGGREGATE = re.compile(r"(Package|Buffer)\s*\([^)]*\)\s*\{")


def aggregate_value(text, i):
    """The Package/Buffer at text[i] as a list (nested packages as lists,
    references as their name), and the index just past its closing brace."""
    m = AGGREGATE.match(text, i)
    items, i = (Buffer() if m.group(1) == "Buffer" else []), m.end()
    while True:
        while i < len(text) and text[i] in " \t\r\n,":
            i += 1
        if i >= len(text) or text[i] == "}":
            return items, i + 1
        if AGGREGATE.match(text, i):
            value, i = aggregate_value(text, i)
        elif text[i] == '"':
            end = text.index('"', i + 1)
            value, i = text[i + 1:end], end + 1
        else:
            end = re.compile(r"[,}]").search(text, i).start()
            value, i = scalar(text[i:end]), end
            if isinstance(value, str):
                value = value.lstrip("^\\")
        items.append(value)


def linux_value_ok(value):
    """Linux's acpi_property_value_ok(): an integer, string or reference, or
    a package of those. Anything else voids the device's whole _DSD."""
    if isinstance(value, Buffer):
        return False
    if isinstance(value, list):
        return not any(isinstance(v, list) for v in value)
    return True


def finish(capture, dev):
    if dev is None:
        return
    what, _depth, lines = capture
    body = "\n".join(lines)
    if what in ("sta", "crs"):
        dev[what] = body
    elif what == "cid":
        dev["cid"] = [scalar(s) for s in re.findall(r'(EisaId\s*\(\s*"[^"]*"\s*\)|"[^"]*")', body)]
    elif what == "dsd":
        start = body.find(DEVICE_PROPERTIES_UUID)
        if start < 0:
            return
        # Every innermost { "key", value } pair after the UUID, at any depth
        # (damian-baseline.json is written against these, e.g. the
        # "\\_SB.MMU0" pair inside raspberrypi,iommu), then the device
        # properties package's own entries with whole Package/Buffer values.
        props = {}
        for key, value in re.findall(r'\{\s*"([^"]+)"\s*,\s*([^{}]+?)\s*\}', body[start:]):
            props[key] = scalar(value)
        text = re.sub(r"/\*.*?\*/|//[^\n]*", "", body[start:], flags=re.S)
        m = AGGREGATE.search(text)
        if m:
            for entry in aggregate_value(text, m.start())[0]:
                if isinstance(entry, list) and len(entry) == 2 and isinstance(entry[0], str):
                    props[entry[0]] = entry[1]
                    if not linux_value_ok(entry[1]):
                        dev.setdefault("linux_bad", []).append(entry[0])
        if "compatible" in props:
            dev["compatible"] = props.pop("compatible")
        dev["properties"] = props


def find(devices, key):
    """Devices whose path is the key (with or without "_SB."), else ends with it."""
    exact = [p for p in devices if p in (key, "_SB." + key)]
    return exact or [p for p in devices if p.endswith("." + key)]


def check(dsl_dir, expect_path):
    with open(expect_path) as f:
        expect = json.load(f)
    devices, names = parse(dsl_dir)
    results = []

    def report(ok, label, detail=""):
        results.append(ok)
        print(("PASS " if ok else "FAIL ") + label + (f": {detail}" if detail and not ok else ""))

    for name, want in expect.get("names", {}).items():
        hits = [p for p in names if p == name or p.endswith("." + name)]
        got = names[hits[0]] if len(hits) == 1 else None
        report(got == want, f"name {name}", f"expected {want!r}, got {got!r} ({len(hits)} match)")

    for key, want in expect.get("devices", {}).items():
        hits = find(devices, key)
        if want.get("absent"):
            report(not hits, f"{key} absent", f"found {hits}")
            continue
        if len(hits) != 1:
            report(False, f"{key} exists", f"{len(hits)} devices match: {hits}")
            continue
        dev = devices[hits[0]]
        for field in ("hid", "compatible"):
            if field in want:
                report(dev.get(field) == want[field], f"{key} {field}",
                       f"expected {want[field]!r}, got {dev.get(field)!r}")
        if "cid" in want:
            got = dev.get("cid", [])
            report(all(c in got for c in want["cid"]), f"{key} cid",
                   f"expected {want['cid']!r} among {got!r}")
        for prop, value in want.get("properties", {}).items():
            got = dev.get("properties", {}).get(prop)
            report(got == value, f"{key} property {prop}", f"expected {value!r}, got {got!r}")
        for method in want.get("methods", []):
            report(method in dev.get("methods", []), f"{key} method {method}", "not defined")
        for text in want.get("crs_has", []):
            report(text in dev.get("crs", ""), f"{key} crs has {text}", "not in _CRS")
        if "sta_uses" in want:
            report(want["sta_uses"] in dev.get("sta", ""), f"{key} sta_uses {want['sta_uses']}",
                   "no _STA referencing it")

    if expect.get("linux_dsd_types"):
        bad = [(p, k) for p, dev in sorted(devices.items()) for k in dev.get("linux_bad", [])]
        for p, k in bad:
            key = p[4:] if p.startswith("_SB.") else p
            report(False, f"{key} linux_dsd_types {k}", "Linux ignores this device's _DSD")
        if not bad:
            report(True, "linux_dsd_types")

    if expect.get("unique_hid_uid"):
        seen = {}
        for p, dev in devices.items():
            if "hid" in dev and "uid" in dev:
                seen.setdefault((dev["hid"], dev["uid"]), []).append(p)
        dups = {k: v for k, v in seen.items() if len(v) > 1}
        for (hid, uid), paths in sorted(dups.items(), key=str):
            report(False, f"unique_hid_uid {hid}/{uid}", ", ".join(paths))
        if not dups:
            report(True, "unique_hid_uid")

    return 0 if all(results) else 1


def dump(dsl_dir):
    devices, _names = parse(dsl_dir)
    out = {}
    for p, dev in sorted(devices.items()):
        if "hid" not in dev and "cid" not in dev:
            continue
        key = p[4:] if p.startswith("_SB.") else p
        entry = {k: dev[k] for k in ("hid", "cid", "compatible", "properties") if dev.get(k)}
        out[key] = entry
    print(json.dumps({"devices": out}, indent=2, sort_keys=True))


def main(argv):
    if len(argv) == 4 and argv[1] == "extract":
        extract(argv[2], argv[3])
        return 0
    if len(argv) == 4 and argv[1] == "check":
        return check(argv[2], argv[3])
    if len(argv) == 3 and argv[1] == "dump":
        dump(argv[2])
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
