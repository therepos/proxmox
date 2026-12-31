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
        self.assertTrue(r.out.endswith("To fix:\n  1. Restart VM (GPU driver was updated).\n"), r)

    def test_any_other_fault_is_not_called_an_update(self):
        r = self.report("NVIDIA-SMI has failed")
        self.assertIn("[FAIL] NVIDIA driver: not responding", r.out, r)


if __name__ == "__main__":
    unittest.main()
