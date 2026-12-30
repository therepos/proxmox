#!/usr/bin/env python3
# Purpose: Tests for pve-cpupower.sh: powersave on and off, and the CPU drivers where it must be refused
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_pve_cpupower.py
# =============================================================================

import unittest

from harness import Script, TempCase

CPU = Script("apps/pve-cpupower.sh")


class Powersave(TempCase):
    def setUp(self):
        super().setUp()
        self.unit = self.tmp / "cpupower.service"
        for n in "01":
            d = f"cpu/cpu{n}/cpufreq"
            self.write(f"{d}/scaling_governor", "performance\n")
            self.write(f"{d}/scaling_available_governors", "performance powersave\n")

    def go(self, *args, driver="intel_pstate"):
        self.write("cpu/cpu0/cpufreq/scaling_driver", driver + "\n")
        return CPU.main(*args, stubs={"pveversion": "", "systemctl": f'[ "$1" != is-enabled ] || [ -f "{self.unit}" ]'},
                        paths={"[[ $EUID -eq 0 ]]": "true", "/sys/devices/system/cpu": self.tmp / "cpu",
                               "/sys/class/hwmon": self.tmp / "hwmon", "/etc/cpupower": self.tmp / "state",
                               "/etc/systemd/system/cpupower-powersave.service": self.unit})

    def modes(self):
        return [(self.tmp / f"cpu/cpu{n}/cpufreq/scaling_governor").read_text().strip() for n in "01"]

    def test_on_then_off_gives_the_old_mode_back(self):
        for driver in ("intel_pstate", "amd-pstate-epp"):
            with self.subTest(driver):
                self.assertEqual(self.go("on", driver=driver).rc, 0)
                self.assertEqual((self.modes(), self.unit.exists()), (["powersave"] * 2, True))
                self.assertEqual(self.go("off", driver=driver).rc, 0)
                self.assertEqual((self.modes(), self.unit.exists()), (["performance"] * 2, False))

    def test_on_is_refused_where_it_means_the_lowest_speed(self):
        for driver in ("acpi-cpufreq", "intel_cpufreq", "amd-pstate"):
            with self.subTest(driver):
                r = self.go("on", driver=driver)
                self.assertEqual((r.rc, self.modes(), self.unit.exists()), (1, ["performance"] * 2, False), r)

    def test_off_still_works_there(self):
        self.go("on")
        r = self.go("off", driver="acpi-cpufreq")
        self.assertEqual((r.rc, self.modes(), self.unit.exists()), (0, ["performance"] * 2, False), r)

    def test_temperature(self):
        self.write("hwmon/hwmon0/name", "nvme\n")
        self.write("hwmon/hwmon0/temp1_input", "30000\n")
        self.write("hwmon/hwmon1/name", "coretemp\n")
        self.write("hwmon/hwmon1/temp1_input", "62000\n")
        self.assertEqual(CPU.run(f'HWMON_SYS="{self.tmp}/hwmon"; cpu_temp').out, "62°C")


if __name__ == "__main__":
    unittest.main()
