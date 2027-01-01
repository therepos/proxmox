#!/usr/bin/env python3
# Purpose: Mount and unmount flows of pve-drivemount.sh against stub commands, a temp fstab and storage.cfg
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_pve_drivemount.py
# =============================================================================

import unittest

from harness import Script, TempCase

UUID = "1111-aaaa"
FREE = "/dev/sdb1 ext4 1.8T  "          # name, type, size, no mount point, no partition type
# The picks and typed answers both come from stdin; the options offered are printed.
MENU = "menu() { printf 'opt:%s\\n' \"$@\"; read -r CHOICE || exit 0; }\n"


class DriveMount(TempCase):
    def setUp(self):
        super().setUp()
        self.fstab = self.write("fstab", "UUID=root / ext4 defaults 0 1\n")
        self.cfg = self.write("storage.cfg")
        self.mounted = self.write("mounted")
        self.mnt = self.tmp / "mnt"
        self.mnt.mkdir()

    def go(self, *answers, lsblk=FREE, parent="echo sda; exit 0", **stubs):
        esc = str(self.mnt).replace("/", r"\/")
        base = {
            "pveversion": "", "pvs": "echo /dev/sda3", "systemctl": "", "pvesm": "", "apt": "",
            "findmnt": f"""case "$1 $2" in
                -M*) grep -qx "$2" "{self.mounted}" ;;
                "-nro TARGET") p="$4"; until grep -qx "$p" "{self.mounted}" || [ "$p" = / ]; do p=$(dirname "$p"); done; echo "$p" ;;
                *) echo /dev/mapper/pve-root ;; esac""",
            "lsblk": f"case \"$*\" in *PKNAME*) {parent} ;; esac\ncat <<'X'\n{lsblk}\nX", "blkid": f"echo {UUID}",
            "mount": "", "umount": "", "findfs": "exit 1", "df": "printf 'h\\nx 10G 1G 9G\\n'",
        }
        return Script("apps/pve-drivemount.sh").main(
            stubs={**base, **stubs}, stdin="\n".join(answers) + "\n",
            paths={"[[ $EUID -eq 0 ]]": "true", "</dev/tty": "", r"\/mnt\/": esc + r"\/", "/mnt/": f"{self.mnt}/",
                   "/etc/fstab": self.fstab, "/etc/pve/storage.cfg": self.cfg,
                   'banner "Drive Mount Manager"': MENU + 'banner "Drive Mount Manager"'})

    def mount(self, *names, reg="n", **kw):
        return self.go("Mount a drive", "/dev/sdb1", *names, reg, **kw)

    def unmount(self, name, **stubs):
        return self.go("Unmount a drive", f"{self.mnt}/{name}", "yes", **stubs)

    def lines(self):
        """fstab lines added to the root line, split into fields."""
        return [x.split() for x in self.fstab.read_text().splitlines()[1:]]


class Mount(DriveMount):
    def test_a_good_name_gives_one_nofail_line_and_success(self):
        r = self.mount("sec2")
        self.assertEqual(r.rc, 0, r)
        (line,) = self.lines()
        self.assertEqual(line[:3], [f"UUID={UUID}", f"{self.mnt}/sec2", "ext4"])
        self.assertIn("nofail", line[3])
        self.assertEqual(len(line), 6)

    def test_names_that_break_fstab_are_asked_again(self):
        for name in ("my drive", "../x", "a|b", "-x", "a/b"):
            with self.subTest(name):
                self.fstab.write_text("UUID=root / ext4 defaults 0 1\n")
                r = self.mount(name, "good")
                self.assertEqual(r.rc, 0, r)
                self.assertEqual([x[1] for x in self.lines()], [f"{self.mnt}/good"])

    def test_a_mounted_folder_is_never_mounted_over(self):
        self.mounted.write_text(f"{self.mnt}/sec\n")
        r = self.mount("sec", "other")
        self.assertEqual([c for c in r.calls if c.startswith("mount ")], [f"mount /dev/sdb1 {self.mnt}/other"], r)

    def test_a_folder_of_another_drive_in_fstab_is_refused(self):
        self.fstab.write_text(f"UUID=root / ext4 defaults 0 1\nUUID=zzz {self.mnt}/sec ext4 nofail 0 2\n")
        r = self.mount("sec", "other")
        self.assertEqual([x[1] for x in self.lines()], [f"{self.mnt}/sec", f"{self.mnt}/other"], r)

    def test_a_folder_with_files_is_refused(self):
        self.write("mnt/sec/file")
        r = self.mount("sec", "other")
        self.assertIn(f"mount /dev/sdb1 {self.mnt}/other", r.calls, r)
        self.assertNotIn(f"mount /dev/sdb1 {self.mnt}/sec", r.calls)

    def test_empty_folders_that_proxmox_made_do_not_count(self):
        (self.mnt / "sec/template/iso").mkdir(parents=True)
        r = self.mount("sec")
        self.assertEqual(r.rc, 0, r)
        self.assertIn(f"mount /dev/sdb1 {self.mnt}/sec", r.calls)

    def test_its_own_line_may_use_a_label(self):
        text = f"UUID=root / ext4 defaults 0 1\nLABEL=data {self.mnt}/sec ext4 nofail 0 2\n"
        for dev, ok in (("/dev/sdb1", True), ("/dev/sdc1", False)):
            with self.subTest(dev):
                self.fstab.write_text(text)
                r = self.mount("sec", "other", findfs=f"echo {dev}")
                self.assertEqual(f"mount /dev/sdb1 {self.mnt}/sec" in r.calls, ok, r)

    def test_a_drive_can_go_back_to_its_own_folder(self):
        text = f"UUID=root / ext4 defaults 0 1\nUUID={UUID} {self.mnt}/sec ext4 nofail 0 2\n"
        self.fstab.write_text(text)
        self.write("mnt/sec/left-behind")
        r = self.mount("sec")
        self.assertEqual(r.rc, 0, r)
        self.assertIn(f"mount /dev/sdb1 {self.mnt}/sec", r.calls)
        self.assertEqual(self.fstab.read_text(), text)

    def test_an_old_line_for_another_folder_does_not_count(self):
        for old in (f"UUID={UUID} {self.mnt}/old ext4 nofail 0 2", f"# UUID={UUID} {self.mnt}/new ext4 nofail 0 2"):
            with self.subTest(old):
                self.fstab.write_text(f"UUID=root / ext4 defaults 0 1\n{old}\n")
                r = self.mount("new")
                self.assertEqual(r.rc, 0, r)
                self.assertIn([f"UUID={UUID}", f"{self.mnt}/new"], [x[:2] for x in self.lines()])
                self.assertIn(old, self.fstab.read_text())

    def test_fstab_without_a_final_newline_keeps_its_last_line(self):
        self.fstab.write_text("UUID=root / ext4 defaults 0 1")
        self.mount("sec2")
        self.assertEqual(self.fstab.read_text().splitlines()[0], "UUID=root / ext4 defaults 0 1")
        self.assertEqual(len(self.lines()), 1)

    def test_a_drive_without_uuid_stops_before_mounting_and_says_so(self):
        r = self.mount("sec2", blkid="exit 2")
        self.assertNotEqual(r.rc, 0)
        self.assertIn("[FAIL]", r.err)
        self.assertFalse([c for c in r.calls if c.startswith("mount ")], r)

    def test_a_failed_mount_leaves_no_folder_and_no_line(self):
        r = self.mount("sec2", mount="exit 32")
        self.assertNotEqual(r.rc, 0, r)
        self.assertFalse((self.mnt / "sec2").exists())
        self.assertEqual(self.lines(), [])

    def test_storage_is_offline_when_the_drive_is_missing(self):
        r = self.mount("sec2", reg="y")
        self.assertEqual(r.rc, 0, r)
        (add,) = [c for c in r.calls if c.startswith("pvesm add")]
        self.assertIn("--is_mountpoint yes", add)

    def test_only_free_filesystems_are_offered(self):
        r = self.mount("sec2", lsblk="\n".join((
            "/dev/sdc  1.8T  ", f"/dev/sdc1 ext4 1.8T {self.mnt}/sec 0fc6", "/dev/sdd1 zfs_member 1T  6a89",
            "/dev/sdd2 LVM2_member 1T  e6d6", "/dev/sdd3 swap 8G  0657", "/dev/sdd4 crypto_LUKS 1T  0fc6",
            "/dev/sdd5 linux_raid_member 1T  0fc6", "/dev/sda9 ext4 1G  0fc6",
            "/dev/sde1 vfat 200M  c12a7328-f81f-11d2-ba4b-00a0c93ec93b", "/dev/zd0p1 ext4 32G  0fc6",
            "/dev/loop0 ext4 8G  ", "/dev/mapper/pve-vm--100--disk--0 ext4 8G  ", "/dev/sdb1 ext4 1.8T  0fc6",
            "/dev/sdb1 ext4 1.8T  0fc6")))
        self.assertEqual([x for x in r.out.splitlines() if x.startswith("opt:/dev")], ["opt:/dev/sdb1|ext4   1.8T"], r)

    def test_a_zfs_root_reaches_the_menu(self):
        r = self.go("Mount a drive", "Back", pvs="", findmnt="echo rpool/ROOT/pve-1", parent="exit 32")
        self.assertIn("opt:Mount a drive", r.out, r)
        self.assertEqual(r.rc, 0, r)


class Unmount(DriveMount):
    def setUp(self):
        super().setUp()
        self.cfg.write_text("".join(f"dir: {n}\n\tpath {self.mnt}/{n}\n\tcontent backup\n\n" for n in ("sec", "sec2")))
        self.keep = (f"# {self.mnt}/sec is the data drive\nUUID=b {self.mnt}/sec2 ext4 nofail 0 2\n"
                     f"//nas/x {self.mnt}/security cifs nofail 0 0\n{self.mnt}/sec/iso /srv/iso none bind 0 0\n")
        self.fstab.write_text(f"UUID=a {self.mnt}/sec ext4 nofail 0 2\n" + self.keep)
        self.mounted.write_text(f"{self.mnt}/sec\n")

    def test_only_its_own_fstab_line_goes(self):
        r = self.unmount("sec")
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(self.fstab.read_text(), self.keep)
        self.assertLess(r.calls.index(f"umount {self.mnt}/sec"), r.calls.index("pvesm remove sec"))

    def test_a_busy_drive_keeps_its_storage_and_line(self):
        before = self.fstab.read_text()
        r = self.unmount("sec", umount="exit 32")
        self.assertNotEqual(r.rc, 0, r)
        self.assertFalse([c for c in r.calls if c.startswith("pvesm")], r)
        self.assertEqual(self.fstab.read_text(), before)

    def test_a_drive_that_is_not_mounted_can_still_be_removed(self):
        self.mounted.write_text("")
        r = self.unmount("sec", umount="exit 32")
        self.assertEqual(r.rc, 0, r)
        self.assertIn("pvesm remove sec", r.calls)
        self.assertEqual(self.fstab.read_text(), self.keep)

    def test_a_folder_on_a_drive_is_not_reported_as_unmounted(self):
        self.cfg.write_text(f"dir: vm\n\tpath {self.mnt}/sec/vm\n")
        before = self.fstab.read_text()
        r = self.unmount("sec/vm")
        self.assertNotEqual(r.rc, 0, r)
        # a long message goes on under its text
        self.assertIn(f"{self.mnt}/sec/vm is a folder on the drive at {self.mnt}/sec.", r.err.replace("\n       ", " "))
        self.assertFalse([c for c in r.calls if c.startswith(("pvesm", "umount"))], r)
        self.assertEqual(self.fstab.read_text(), before)

    def test_nothing_changes_without_a_typed_yes(self):
        before = self.fstab.read_text()
        r = self.go("Unmount a drive", f"{self.mnt}/sec", "y")
        self.assertEqual((r.rc, self.fstab.read_text()), (0, before), r)
        self.assertFalse([c for c in r.calls if c.startswith(("pvesm", "umount"))], r)


if __name__ == "__main__":
    unittest.main()
