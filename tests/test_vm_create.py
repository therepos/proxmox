#!/usr/bin/env python3
# Purpose: vm-create.sh: what Create asks Proxmox for, Remove, and the GPU group check
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_vm_create.py
# =============================================================================

import unittest

from harness import Script, TempCase

CREATE = "apps/vm-create.sh"
VARS = ("VMID", "VM_NAME", "VM_CORES", "VM_MEMORY", "VM_BALLOON", "VM_DISK", "VM_BRIDGE", "VM_STORAGE",
        "ISO_STORAGE", "GPU_PCI", "VM_ISO")


class Create(TempCase):
    def create(self, functions=(), threads=8, **env):
        for f in functions:
            self.write(f"pci/0000:01:00.{f}")
        r = Script(CREATE).run(
            "run_prereqs() { :; }; do_create", vars=VARS, env={"VM_ISO": "u.iso", **env},
            paths={"/dev/tty": "/nonexistent", "/sys/bus/pci/devices": self.tmp / "pci"},
            stubs={"qm": '[[ "$1" != status ]]', "nproc": f"echo {threads}", "lspci": "echo NVIDIA" if functions else ""})
        self.assertEqual(r.rc, 0, r)
        self.made = next(c for c in r.calls if c.startswith("qm create"))
        self.gpu = [c for c in r.calls if c.startswith("qm set")]
        return r

    def test_never_more_cores_than_the_host_has(self):
        self.create()
        self.assertIn("--cores 8 ", self.made)
        self.create(threads=32)
        self.assertIn("--cores 16 ", self.made)

    def test_plain_vm_keeps_its_balloon_floor(self):
        self.create()
        self.assertIn("--balloon 16384 ", self.made)
        self.assertEqual(self.gpu, [])

    def test_card_with_audio(self):
        self.create("01", GPU_PCI="01:00")
        self.assertIn("--balloon 0 ", self.made)
        self.assertEqual(self.gpu, ["qm set 200 --hostpci0 01:00.0,pcie=1 --hostpci1 01:00.1,pcie=1"])

    def test_card_without_audio(self):
        self.create("0", GPU_PCI="01:00")
        self.assertEqual(self.gpu, ["qm set 200 --hostpci0 01:00.0,pcie=1"])

    def test_review_has_one_title(self):
        r = self.create()
        review = r.out.split("Review", 1)[1].split("Creating VM", 1)[0]
        self.assertEqual(review.count("=" * 40), 1, r)     # only the line below its own title


class Remove(TempCase):
    QM = r"""
case "$1" in
  status)   echo "status: $(cat "$T/state")" ;;
  config)   echo "$CONF" ;;
  shutdown) [ -n "$STUCK" ] && exit 1; echo stopped > "$T/state" ;;
  stop)     echo stopped > "$T/state" ;;
esac"""

    def remove(self, answer="200", conf="memory: 1", stuck=""):
        self.write("state", "running")
        r = Script(CREATE).run("do_remove", vars=VARS, stubs={"qm": self.QM},
                               env={"T": str(self.tmp), "CONF": conf, "STUCK": stuck},
                               paths={"/dev/tty": "/dev/stdin"}, stdin=answer + "\n")
        self.did = [c.split()[1] for c in r.calls if c.split()[1] not in ("status", "config")]
        return r

    def test_a_wrong_number_removes_nothing(self):
        for answer in ("", "y", "20"):
            with self.subTest(answer):
                self.assertEqual((self.remove(answer).rc, self.did), (0, []))

    def test_plain_vm(self):
        self.assertEqual((self.remove().rc, self.did), (0, ["stop", "destroy"]))

    def test_gpu_vm_shuts_down(self):
        self.assertEqual((self.remove(conf="hostpci0: 01:00.0").rc, self.did), (0, ["shutdown", "destroy"]))

    def test_gpu_vm_that_does_not_shut_down_is_kept(self):
        self.assertEqual((self.remove(conf="hostpci0: 01:00.0", stuck="1").rc, self.did), (1, ["shutdown"]))

    def test_gpu_vm_that_never_answers_can_be_stopped_by_force_after_a_yes(self):
        r = self.remove("200\ny", conf="hostpci0: 01:00.0", stuck="1")
        self.assertEqual((r.rc, self.did), (0, ["shutdown", "stop", "destroy"]), r)


class Group(TempCase):
    def check(self, *devices):
        for d in devices:
            self.write(f"g/7/devices/0000:{d}")
        return Script(CREATE).run("check_iommu_group 01:00", stubs={"lspci": ""},
                                  paths={"/sys/kernel/iommu_groups": self.tmp / "g"}).rc

    def test_only_the_card_itself(self):
        self.assertEqual(self.check("01:00.0", "01:00.1"), 0)

    def test_another_device_in_the_group(self):
        self.assertEqual(self.check("01:00.0", "02:00.0"), 1)


if __name__ == "__main__":
    unittest.main()
