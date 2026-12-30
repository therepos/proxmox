#!/usr/bin/env python3
# Purpose: Tests for pve-sensors.sh: the install step
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_pve_sensors.py
# =============================================================================

import unittest

from harness import Script, TempCase

SENSORS = Script("apps/pve-sensors.sh")


class Install(TempCase):
    def install(self, modules):
        f = self.write("modules", modules)
        cpu = self.write("cpuinfo", "vendor_id : GenuineIntel\n")
        r = SENSORS.run("do_install", stubs={"apt-get": "", "modprobe": "", "sensors": "echo Package id 0"},
                        paths={"/etc/modules": f, "/proc/cpuinfo": cpu})
        self.assertEqual(r.rc, 0, r)
        return r, f.read_text()

    def test_module_gets_its_own_line_once(self):
        self.assertEqual(self.install("nct6775")[1], "nct6775\ncoretemp\n")
        self.assertEqual(self.install("nct6775\n")[1], "nct6775\ncoretemp\n")
        self.assertEqual(self.install("coretemp\n")[1], "coretemp\n")

    def test_the_upgrade_never_waits_for_an_answer_nobody_sees(self):
        upgrade = [c for c in self.install("")[0].calls if "dist-upgrade" in c]
        for c in upgrade:
            self.assertIn("--force-confdef", c)
            self.assertIn("--force-confold", c)


if __name__ == "__main__":
    unittest.main()
