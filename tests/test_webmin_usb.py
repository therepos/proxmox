#!/usr/bin/env python3
# Purpose: USB Attach and USB Detach (webmin-usb.sh) against temp USB and VM config folders
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_webmin_usb.py
# =============================================================================

import unittest

from harness import Script, TempCase

ID = "0bc2:2323"


class Usb(TempCase):
    def setUp(self):
        super().setUp()
        for name, text in {"idVendor": "0bc2\n", "idProduct": "2323\n", "product": "Expansion\n"}.items():
            self.write(f"usb/2-1/{name}", text)
        (self.tmp / "block").mkdir()
        self.vm(100)
        self.vm(101)

    def vm(self, vmid, *lines):
        self.write(f"vm/{vmid}.conf", "\n".join((f"name: vm{vmid}", *lines)) + "\n")

    def go(self, *args, status="stopped"):
        r = Script("apps/webmin-usb.sh").main(
            *args, env={"SYS_USB": f"{self.tmp}/usb", "QM_CONF": f"{self.tmp}/vm"}, paths={"/sys/block": self.tmp / "block"},
            stubs={"pveversion": "", "qm": f'[ "$1" != status ] || echo "status: {status}"', "umount": "", "lsblk": ""})
        return r, [c for c in r.calls if c.startswith("qm set")]

    def test_attach_takes_the_first_free_slot(self):
        for lines, slot in (((), 0), (("usb0: spice",), 1), (("usb0: spice", "usb1: host=1:2"), 2)):
            with self.subTest(slot):
                self.vm(100, *lines)
                r, sets = self.go("attach", "2-1", "100")
                self.assertEqual((r.rc, sets), (0, [f"qm set 100 --usb{slot} host={ID},usb3=1"]), r)

    def test_attach_moves_it_from_another_vm(self):
        for how in (f"host={ID}", "host=2-1"):          # by model, and by port as 'Use USB Port' in Proxmox does
            with self.subTest(how):
                self.vm(100, f"usb3: {how},usb3=1")
                r, sets = self.go("attach", "2-1", "101")
                self.assertEqual((r.rc, sets), (0, ["qm set 100 --delete usb3", f"qm set 101 --usb0 host={ID},usb3=1"]), r)

    def test_attach_to_the_same_vm_changes_nothing(self):
        for how in (f"host={ID}", "host=2-1"):
            with self.subTest(how):
                self.vm(100, f"usb0: {how}")
                r, sets = self.go("attach", "2-1", "100")
                self.assertEqual((r.rc, sets), (0, []), r)

    def test_detach_finds_a_drive_passed_by_port(self):
        self.vm(100, "usb0: host=2-1,usb3=1")
        r, sets = self.go("detach", "2-1")
        self.assertEqual((r.rc, sets), (0, ["qm set 100 --delete usb0"]), r)

    def test_other_ports_and_snapshots_do_not_count(self):
        self.vm(100, "usb0: host=2-10", "usb1: host=2-1.4", "[before-upgrade]", f"usb2: host={ID}", "usb3: host=2-1")
        r, sets = self.go("detach", "2-1")
        self.assertEqual((r.rc, sets), (0, []), r)
        r, sets = self.go("attach", "2-1", "100")
        self.assertEqual(sets, [f"qm set 100 --usb2 host={ID},usb3=1"], r)

    def test_a_vm_without_usb_hotplug_needs_a_restart(self):
        for line, status, told in (("hotplug: disk,network", "running", True), ("hotplug: disk,network", "stopped", False),
                                   ("hotplug: disk,usb", "running", False), ("hotplug: 1", "running", False),
                                   ("cores: 2", "running", False)):
            with self.subTest(line=line, status=status):
                self.vm(100, line)
                r, _ = self.go("attach", "2-1", "100", status=status)
                self.assertEqual("Restart VM 100" in r.out, told, r)


if __name__ == "__main__":
    unittest.main()
