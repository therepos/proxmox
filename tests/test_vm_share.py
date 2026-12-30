#!/usr/bin/env python3
# Purpose: vm-share.sh: Share and Stop sharing on the host, Mount and Unmount in the VM
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_vm_share.py
# =============================================================================

import unittest

from harness import Script, TempCase

SHARE = "apps/vm-share.sh"
VARS = ("VMID", "VIRTIOFS_TAG", "MOUNT_POINT", "HOST_SHARE_PATH", "CHOWN_ENABLE", "SHUTDOWN_TIMEOUT")


class Host(TempCase):
    QM = r"""
case "$1" in
  status)   echo "status: $(cat "$T/state")" ;;
  config)   cat "$T/nodes/pve/qemu-server/200.conf" ;;
  shutdown) echo stopped > "$T/state" ;;
  start)    echo running > "$T/state" ;;
  set)      [ ! -e "$T/refuse" ] || exit 1
            [ "$3" != --delete ] || sed -i "/^$4:/d" "$T/nodes/pve/qemu-server/200.conf" ;;
esac"""
    PVESH = r"""
if [[ "$1" == get && "$*" == *json* ]]; then cat "$T/maps.json"
elif [[ "$1" == get ]]; then cat "$T/maps.txt"; fi"""

    def host(self, code, conf, maps=("sec",), others=None, state="running", refuse=False):
        for vmid, text in {"200": conf, **(others or {})}.items():
            self.write(f"nodes/pve/qemu-server/{vmid}.conf", text)
        self.write("state", state)
        self.write("maps.json", "[%s]" % ",".join(
            '{"digest":"0","id":"%s","map":["node=pve,path=/mnt/sec/%s"]}' % (m, m) for m in maps))
        self.write("maps.txt", "".join(f"| {m} | node=pve,path=/mnt/sec/{m} |\n" for m in maps))
        if refuse:
            self.write("refuse")
        return Script(SHARE).run(code, vars=VARS, stubs={"qm": self.QM, "pvesh": self.PVESH, "pveversion": ""},
                                 env={"T": str(self.tmp), "CHOWN_ENABLE": "0", "HOST_SHARE_PATH": str(self.tmp)},
                                 paths={"/dev/tty": self.write("tty", "y\n"), "/etc/pve/nodes": self.tmp / "nodes"})

    def state(self):
        return (self.tmp / "state").read_text().strip()

    TWO = "virtiofs0: dirid=media\nvirtiofs1: dirid=sec,cache=auto\n"
    DROP = "pvesh delete /cluster/mapping/dir/sec"

    def test_stop_sharing_detaches_this_share_and_starts_the_vm_again(self):
        r = self.host("host_remove", self.TWO)
        self.assertEqual(r.rc, 0, r)
        self.assertEqual([c for c in r.calls if c.startswith("qm set")], ["qm set 200 --delete virtiofs1"])
        self.assertIn(self.DROP, r.calls)
        self.assertEqual(self.state(), "running")
        self.assertIn("restarts", r.err)

    def test_stop_sharing_leaves_a_vm_off_that_was_off(self):
        self.host("host_remove", self.TWO, state="stopped")
        self.assertEqual(self.state(), "stopped")

    def test_stop_sharing_with_a_failed_detach_keeps_the_mapping(self):
        r = self.host("host_remove", self.TWO, refuse=True)
        self.assertNotEqual(r.rc, 0, r)
        self.assertNotIn(self.DROP, r.calls)
        self.assertEqual(self.state(), "running")

    def test_stop_sharing_keeps_a_mapping_another_vm_uses(self):
        r = self.host("host_remove", self.TWO, others={"201": "virtiofs0: sec\n"})
        self.assertEqual(r.rc, 0, r)
        self.assertNotIn(self.DROP, r.calls)

    def test_a_device_in_an_old_snapshot_does_not_count(self):
        r = self.host("host_remove", self.TWO, others={"201": "memory: 1\n[old]\nvirtiofs0: dirid=sec\n"})
        self.assertIn(self.DROP, r.calls)

    def test_share_takes_a_free_device(self):
        r = self.host("host_setup", "virtiofs0: dirid=media\nvirtiofs1: dirid=sec2\n")
        self.assertEqual(r.rc, 0, r)
        self.assertEqual([c for c in r.calls if c.startswith("qm set")], ["qm set 200 -virtiofs2 dirid=sec"])
        self.assertEqual(self.state(), "running")

    def test_share_that_exists_changes_nothing(self):
        for line in ("virtiofs3: dirid=sec", "virtiofs0: sec,cache=auto", "virtiofs0: cache=auto,dirid=sec"):
            with self.subTest(line):
                r = self.host("host_setup", line + "\n")
                self.assertEqual(r.rc, 0, r)
                self.assertFalse([c for c in r.calls if c.startswith(("qm set", "qm shutdown", "pvesh create"))])

    def test_a_folder_below_mnt_sec_is_not_the_mapping(self):
        r = self.host("host_setup", "memory: 1\n", maps=("media",))
        self.assertTrue([c for c in r.calls if c.startswith("pvesh create")], r)

    def test_a_failed_attach_starts_the_vm_again(self):
        r = self.host("host_setup", "memory: 1\n", refuse=True)
        self.assertNotEqual(r.rc, 0, r)
        self.assertEqual(self.state(), "running")


class Guest(TempCase):
    LINE = "sec  {}  virtiofs  defaults,nofail  0  0\n"

    def vm(self, code, fstab="UUID=1 / ext4 defaults 0 1\n", mounted="", umount=""):
        self.mnt = self.tmp / "mnt"
        self.line = self.LINE.format(self.mnt)
        self.fstab = self.write("fstab", fstab.replace("MNT", str(self.mnt)))
        return Script(SHARE).run(code, vars=VARS, env={"MOUNT_POINT": str(self.mnt)}, paths={"/etc/fstab": self.fstab},
                                 stubs={"mountpoint": "" if mounted else "exit 1", "findmnt": f"echo '{mounted}'",
                                        "mount": "", "umount": umount, "modprobe": ""})

    def test_mount_twice_saves_one_line(self):
        r = self.vm("vm_mount; vm_mount")
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(self.fstab.read_text(), "UUID=1 / ext4 defaults 0 1\n" + self.line)

    def test_a_share_mounted_by_hand_is_saved(self):
        self.vm("vm_mount", mounted="virtiofs sec")
        self.assertIn(self.line, self.fstab.read_text())

    def test_a_mounted_folder_with_its_own_line_gets_no_second_one(self):
        own = "sec MNT virtiofs rw 0 0\n"
        for mounted, line in (("virtiofs sec", own), ("virtiofs data", ""), ("ext4 /dev/sdb1", "")):
            with self.subTest(mounted):
                r = self.vm("vm_mount", fstab=line, mounted=mounted)
                self.assertEqual((r.rc, self.fstab.read_text()), (0, line.replace("MNT", str(self.mnt))), r)

    def test_unmount_that_fails_keeps_the_line(self):
        r = self.vm("vm_unmount", fstab="a\n" + "sec  MNT  virtiofs  defaults,nofail  0  0\n", mounted="virtiofs sec",
                    umount="exit 32")
        self.assertEqual(self.fstab.read_text(), "a\n" + self.line, r)

    def test_unmount_removes_only_its_line(self):
        self.vm("vm_unmount", fstab="a\nsec  MNT  virtiofs  defaults,nofail  0  0\nsec2 MNT2 virtiofs x 0 0\n",
                mounted="virtiofs sec")
        self.assertEqual(self.fstab.read_text(), f"a\nsec2 {self.mnt}2 virtiofs x 0 0\n")


if __name__ == "__main__":
    unittest.main()
