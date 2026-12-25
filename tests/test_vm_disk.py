#!/usr/bin/env python3
# Purpose: vm-disk.sh: finding the disk and its size, Expand on the host and in the VM, Status in the VM
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_vm_disk.py
# =============================================================================

import json
import unittest

from harness import Script, TempCase

DISK = "apps/vm-disk.sh"
CD = "ide2: local:iso/u.iso,media=cdrom,size=2690412K\n"


class Config(unittest.TestCase):
    def ask(self, code, conf, env=None):
        return Script(DISK).run(code, stubs={"qm": 'printf "%s" "$CONF"'}, env={"CONF": conf, "VMID": "200", **(env or {})})

    def test_size_in_every_unit(self):
        for size, gb in (("64G", 64), ("1T", 1024), ("2252M", 2), ("67108864K", 64), ("68719476736", 64)):
            with self.subTest(size):
                r = self.ask('v="$(host_disk_size_gb scsi1)"; echo "<$v>"', f"scsi10: a,size=9G\nscsi1: a,size={size}\n")
                self.assertEqual(r.out, f"<{gb}>\n", r)

    def test_unknown_size_is_empty_and_does_not_end_the_script(self):
        r = self.ask('v="$(host_disk_size_gb scsi1)"; echo "<$v>"', "scsi0: a,size=9G\n")
        self.assertEqual(r.out, "<>\n", r)

    def test_the_cd_drive_is_never_the_disk(self):
        disk = "scsi0: local-lvm:vm-200-disk-1,size=64G\n"
        for conf in ("boot: order=scsi0;ide2;net0\n" + CD + disk, "boot: order=ide2;scsi0\n" + CD + disk, CD + disk):
            with self.subTest(conf):
                self.assertEqual(self.ask('d="$(host_detect_disk)"; echo "<$d>"', conf).out, "<scsi0>\n")
        self.assertEqual(self.ask('d="$(host_detect_disk)"; echo "<$d>"', CD).out, "<>\n")

    def test_disk_named_by_the_user(self):
        self.assertEqual(self.ask("host_detect_disk", CD, {"DISK": "virtio1"}).out, "virtio1\n")


class HostExpand(TempCase):
    QM = r"""
case "$1 $2" in
  "config "*)   echo "scsi0: a,size=$SIZE" ;;
  "guest exec") if [[ "${@: -1}" == *growpart* ]]; then cat "$T/grow"; else cat "$T/layout"; fi ;;
esac"""

    def expand(self, layout, grow, rc=0, add="128", size="64G"):
        self.write("layout", json.dumps({"exitcode": 0, "exited": 1, "out-data": layout}))
        self.write("grow", json.dumps({"exitcode": rc, "exited": 1, "out-data": grow}))
        r = Script(DISK).run("host_expand", stubs={"qm": self.QM, "pveversion": ""}, vars=("VMID",),
                             env={"T": str(self.tmp), "ADD_GB": add, "SIZE": size, "GUEST_GROW": "growpart"})
        self.resized = [c for c in r.calls if c.startswith("qm disk resize")]
        return r

    def test_grows_a_disk_of_whole_terabytes(self):
        r = self.expand("LVM\n", "/dev/mapper/vg-root 1.2T 60G 1.1T 5% /\n", size="1T")
        self.assertEqual((r.rc, self.resized), (0, ["qm disk resize 200 scsi0 +128G"]), r)

    def test_root_not_on_lvm_leaves_the_disk_alone(self):
        r = self.expand("NOT_LVM /dev/sda2\n", "NOT_LVM /dev/sda2\n/dev/sda2 63G 60G 3G 96% /\n")
        self.assertEqual((r.rc, self.resized), (1, []), r)

    def test_unreadable_guest_leaves_the_disk_alone(self):
        r = self.expand("", "")
        self.assertEqual((r.rc, self.resized), (1, []), r)

    def test_root_that_did_not_grow_is_no_success(self):
        r = self.expand("LVM\n", "NOT_GROWN\n/dev/mapper/vg-root 63G 60G 3G 96% /\n")
        self.assertEqual(r.rc, 1, r)
        self.assertNotIn("[ OK ] Disk expanded", r.out)

    def test_failure_in_the_guest_never_advises_to_enlarge_again(self):
        r = self.expand("LVM\n", "", rc=1)
        self.assertEqual(r.rc, 1, r)
        self.assertIn("In the VM", r.err)

    def test_a_wrong_amount_changes_nothing(self):
        for add in ("0", "x"):
            with self.subTest(add):
                self.assertEqual((self.expand("LVM\n", "", add=add).rc, self.resized), (1, []))


class GuestReply(unittest.TestCase):
    def test_output_and_exit_code(self):
        for reply, out, rc in (('{"exitcode":0,"out-data":"a\\nb"}', "a\nb\n", 0),
                               ('{"exitcode" : 3}', "", 3), ('{"pid":7}', "", 1)):
            with self.subTest(reply):
                r = Script(DISK).run("VMID=200; rc=0; guest_run 5 true || rc=$?; exit $rc", strict=False,
                                     stubs={"qm": f"printf '%s' '{reply}'"})
                self.assertEqual((r.out, r.rc), (out, rc), r)


class Grow(TempCase):
    """In the VM: Expand there, and the recipe the host sends into the guest."""

    def stubs(self, pv, after="2000"):
        self.write("size", "1000")
        return {"findmnt": "echo /dev/mapper/vg-root", "lvs": "echo ' vg'", "lvdisplay": "",
                "pvs": f"echo ' {pv} vg'", "lsblk": "echo sda" if pv[-1].isdigit() else "echo",
                "growpart": "", "pvresize": "", "apt-get": "",
                "vgs": f"echo {self.free}", "lvextend": f'echo {after} > "$T/size"',
                "df": 'if [[ "$*" == *output=size* ]]; then echo Size; cat "$T/size"; else echo x; echo "/dev/r 1G"; fi'}

    free = 5 * 1024 ** 3

    def guest(self, pv, **kw):
        code = Script(DISK).text.split("<<'GROWEOF' || true\n", 1)[1].split("\nGROWEOF\n", 1)[0]
        f = self.write("grow.sh", code.replace("/sys/class/scsi_disk", str(self.tmp)))
        return Script(DISK).run(f'bash "{f}"', stubs=self.stubs(pv, **kw), env={"T": str(self.tmp)})

    def vm(self, pv):
        return Script(DISK).run("vm_expand", stubs=self.stubs(pv), env={"T": str(self.tmp)},
                                paths={"/sys/class/scsi_disk": self.tmp})

    def test_lvm_on_a_whole_disk(self):
        for run in (self.guest, self.vm):
            with self.subTest(run.__name__):
                r = run("/dev/vdb")
                self.assertEqual(r.rc, 0, r)
                self.assertIn("pvresize /dev/vdb", r.calls)
                self.assertFalse([c for c in r.calls if c.startswith("growpart")])

    def test_lvm_on_a_partition(self):
        for run in (self.guest, self.vm):
            with self.subTest(run.__name__):
                r = run("/dev/sda3")
                self.assertEqual(r.rc, 0, r)
                self.assertIn("growpart /dev/sda 3", r.calls)
                self.assertNotIn("NOT_GROWN", r.out)

    def test_guest_reports_a_root_that_kept_its_size(self):
        self.assertIn("NOT_GROWN\n", self.guest("/dev/sda3", after="1000").out)

    def test_nothing_free_is_no_error(self):
        self.free = 0
        r = self.vm("/dev/sda3")
        self.assertEqual(r.rc, 0, r)
        self.assertFalse([c for c in r.calls if c.startswith("lvextend")])


class Status(unittest.TestCase):
    def test_reaches_the_conclusion_when_reads_fail(self):
        r = Script(DISK).run("vm_status", stubs={
            "du": "echo '5G /usr'; exit 1", "df": "", "docker": "exit 1", "ctr": "exit 1", "vgs": "exit 5"})
        self.assertEqual(r.rc, 0, r)
        self.assertIn("CONCLUSION", r.out)
        self.assertIn("5G /usr", r.out)

    def test_other_file_systems_are_not_counted(self):
        r = Script(DISK).run("vm_status", stubs={"du": "", "df": "", "docker": "", "ctr": "", "vgs": ""})
        self.assertRegex([c for c in r.calls if "max-depth" in c][0], r"^du -\w*x")


if __name__ == "__main__":
    unittest.main()
