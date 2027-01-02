#!/usr/bin/env python3
# Purpose: Report GPU (webmin-gpu.sh) names the cause when the driver does not answer
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_webmin_gpu.py
# =============================================================================

import unittest

from harness import Script, TempCase


class Driver(TempCase):
    def report(self, says):
        return Script("apps/webmin-gpu.sh").main(stubs={"nvidia-smi": f"echo '{says}'; exit 18"},
                                                 paths={"/etc/pve": self.tmp / "pve"})

    def test_an_updated_driver_asks_for_a_restart(self):
        r = self.report("Failed to initialize NVML: Driver/library version mismatch")
        self.assertIn("[FAIL] NVIDIA driver: updated, but the old one is still loaded", r.out, r)
        self.assertTrue(r.out.endswith("       To fix:\n         1. Restart VM (GPU driver was updated).\n"), r)

    def test_any_other_fault_is_not_called_an_update(self):
        r = self.report("NVIDIA-SMI has failed")
        self.assertIn("[FAIL] NVIDIA driver: not responding", r.out, r)


class Readings(TempCase):
    def report(self, temp, use="12", used="19865.50", total="20475.25"):
        smi = f"""case "$*" in
            *temperature.gpu*) echo "0, NVIDIA RTX 4000, 620.85.02, {temp}, 7.31, 70.00, {used}, {total}" ;;
            *utilization.gpu*) echo "0, {use}" ;;
            *hw_thermal*) echo "0, Not Active, Not Active, Not Active" ;;
        esac"""
        return Script("apps/webmin-gpu.sh").main(stubs={"nvidia-smi": smi, "sleep": ""}, paths={"/etc/pve": self.tmp / "pve"})

    def test_decimals_are_rounded(self):
        r = self.report("45.44", use="12.60")
        self.assertEqual((r.rc, r.err), (0, ""), r)
        for line in ("Temperature: 45 C", "GPU use: 13% over 5 seconds", "Memory: 19.4 of 20.0 GB used (97%)"):
            self.assertIn(f"[ OK ] {line}\n", r.out, r)
        self.assertIn("5 passed", r.out)

    def test_too_hot_is_seen_with_and_without_decimals(self):
        for temp, bad in (("91.20", True), ("91", True), ("84.40", False), ("84", False)):
            with self.subTest(temp):
                self.assertEqual("too hot" in self.report(temp).text, bad)

    def test_a_missing_reading_is_not_an_error(self):
        r = self.report("[N/A]", use="[N/A]", used="[N/A]")
        self.assertEqual((r.rc, r.err), (0, ""), r)
        self.assertIn("Temperature: not reported", r.out)


if __name__ == "__main__":
    unittest.main()
