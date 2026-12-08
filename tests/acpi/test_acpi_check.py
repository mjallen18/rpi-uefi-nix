"""Unit tests for acpi_check.py, run against an iasl-compiled fixture.

    python3 test_acpi_check.py   (needs iasl on PATH)
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
CHECKER = os.path.join(HERE, "acpi_check.py")

MATCHING = {
    "names": {"WOSF": 0},
    "devices": {
        "RP1B.ETH0": {
            "hid": "RPI0001",
            "cid": ["PRP0001"],
            "compatible": "raspberrypi,rp1-gem",
            "properties": {"phy-mode": "rgmii-id"},
        },
        "CPUF": {"hid": "PRP0001", "sta_uses": "WOSF"},
    },
}


class AcpiCheckTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp()
        shutil.copy(os.path.join(HERE, "fixture.asl"), cls.tmp)
        subprocess.run(["iasl", "-p", "dsdt", "fixture.asl"], cwd=cls.tmp,
                       check=True, capture_output=True)
        cls.dsl = os.path.join(cls.tmp, "dsl")
        os.mkdir(cls.dsl)
        shutil.move(os.path.join(cls.tmp, "dsdt.aml"), cls.dsl)
        subprocess.run(["iasl", "-d", "dsdt.aml"], cwd=cls.dsl, check=True,
                       capture_output=True)
        os.remove(os.path.join(cls.dsl, "dsdt.aml"))

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp)

    def check(self, expectations):
        path = os.path.join(self.tmp, "expect.json")
        with open(path, "w") as f:
            json.dump(expectations, f)
        return subprocess.run([sys.executable, CHECKER, "check", self.dsl, path],
                              capture_output=True, text=True)

    def test_matching_expectations_pass(self):
        r = self.check(MATCHING)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertNotIn("FAIL", r.stdout)

    def test_wrong_hid_fails(self):
        e = json.loads(json.dumps(MATCHING))
        e["devices"]["RP1B.ETH0"]["hid"] = "PRP0001"
        r = self.check(e)
        self.assertEqual(r.returncode, 1)
        self.assertIn("FAIL RP1B.ETH0 hid", r.stdout)

    def test_absent_fails_for_present_device(self):
        r = self.check({"devices": {"CPUF": {"absent": True}}})
        self.assertEqual(r.returncode, 1)
        self.assertIn("FAIL CPUF absent", r.stdout)

    def test_duplicate_hid_uid_fails(self):
        r = self.check({"unique_hid_uid": True})
        self.assertEqual(r.returncode, 1)
        self.assertIn("FAIL unique_hid_uid RPI1012/0", r.stdout)

    def test_exact_path_wins_over_suffix(self):
        r = self.check({"devices": {"DMA0": {"hid": "RPI1010"},
                                    "RP1B.DMA0": {"hid": "RPI0004"}}})
        self.assertEqual(r.returncode, 0, r.stdout)

    def test_methods_checked(self):
        self.assertEqual(self.check({"devices": {"CPUF": {"methods": ["_STA"]}}}).returncode, 0)
        r = self.check({"devices": {"CPUF": {"methods": ["SSCN"]}}})
        self.assertEqual(r.returncode, 1)
        self.assertIn("FAIL CPUF method SSCN", r.stdout)

    def test_crs_contents_checked(self):
        self.assertEqual(self.check({"devices": {"CPUF": {"crs_has": ["0x00000308"]}}}).returncode, 0)
        r = self.check({"devices": {"CPUF": {"crs_has": ["0x00000604"]}}})
        self.assertEqual(r.returncode, 1)
        self.assertIn("FAIL CPUF crs has 0x00000604", r.stdout)

    def test_nested_property_values_parsed(self):
        props = {
            "bank-widths": [32, 22],
            "reset-gpios": ["ETH0", 0, 0, 1],
            "local-mac-address": [0x89, 0x67, 0x45, 0x23, 0x01, 0xEF],
        }
        r = self.check({"devices": {"RP1B.ETH0": {"properties": props}}})
        self.assertEqual(r.returncode, 0, r.stdout)
        r = self.check({"devices": {"RP1B.ETH0": {"properties": {"bank-widths": [32, 21]}}}})
        self.assertEqual(r.returncode, 1)
        self.assertIn("FAIL RP1B.ETH0 property bank-widths", r.stdout)

    def test_flat_properties_beside_nested_ones(self):
        r = self.check({"devices": {"RP1B.ETH0": {"compatible": "raspberrypi,rp1-gem",
                                                  "properties": {"phy-mode": "rgmii-id"}}}})
        self.assertEqual(r.returncode, 0, r.stdout)

    def test_linux_dsd_types_flag_buffers(self):
        # Linux's acpi_property_value_ok() drops a device's whole property
        # set when one value is a Buffer or a package holding anything but
        # integers, strings and references.
        r = self.check({"linux_dsd_types": True})
        self.assertEqual(r.returncode, 1)
        self.assertIn("FAIL RP1B.ETH0 linux_dsd_types local-mac-address", r.stdout)
        self.assertNotIn("bank-widths", r.stdout)
        self.assertNotIn("reset-gpios", r.stdout)

    def test_name_value_checked(self):
        r = self.check({"names": {"WOSF": 1}})
        self.assertEqual(r.returncode, 1)
        self.assertIn("FAIL name WOSF", r.stdout)


if __name__ == "__main__":
    unittest.main(verbosity=2)
