#!/usr/bin/env python3
# Purpose: File sharing (pve-smb.sh) install, repair, status and uninstall against stub commands and temp folders
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_pve_smb.py
# =============================================================================

import stat
import unittest

from harness import Script, TempCase

STOCK = "[global]\n   workgroup = WORKGROUP\n[homes]\n   path = /srv/homes\n[printers]\n   path = /p\n[print$]\n   path = /d\n"


class Smb(TempCase):
    def setUp(self):
        super().setUp()
        self.conf = self.write("samba/smb.conf", STOCK)
        self.sec = self.tmp / "sec"
        self.write("sec/media/a.txt")
        self.installed(True)

    def installed(self, state):
        # dpkg -s answers 0 for a removed package with kept settings too, as the real one does
        self.dpkg = {"dpkg": "exit 0", "dpkg-query": "echo " + ("installed" if state else "config-files")}

    def go(self, *args, env=None, **stubs):
        base = {n: "" for n in ("apt-get", "groupadd", "getent", "useradd", "usermod", "id", "systemctl", "testparm",
                                "chown", "chgrp", "setfacl", "smbpasswd", "pdbedit", "ip", "hostname", "sudo")}
        base["smbpasswd"] = "cat >/dev/null"   # reads the password, as the real one does
        return Script("apps/pve-smb.sh").main(
            *args, stubs={**base, **self.dpkg, **stubs},
            env={"SMB_PASS": "x", "HOST_IP": "192.0.2.1", **(env or {})},
            paths={"[[ $EUID -eq 0 ]]": "true", "/etc/samba": self.tmp / "samba", "/mnt/sec": self.sec,
                   "/etc/cron.d/": f"{self.tmp}/", "/etc/smb-share-autofix.d": self.tmp / "rules",
                   "/etc/fstab": self.tmp / "fstab"})

    def func(self, code, **stubs):
        return Script("apps/pve-smb.sh").run(
            code, vars=["SAMBA_GROUP"], stubs={"systemctl": "exit 3", **self.dpkg, **stubs},
            paths={"/etc/samba": self.tmp / "samba"})


class Install(Smb):
    def test_first_install_writes_a_whole_config_and_shows_the_address(self):
        r = self.go("--server-install")
        self.assertEqual(r.rc, 0, r)
        text = self.conf.read_text()
        self.assertIn(f"[sec]\n   path = {self.sec}\n", text)
        self.assertIn("[global]", text)
        self.assertIn(r"\\192.0.2.1\sec", r.out)
        self.assertEqual(sorted(p.name for p in self.conf.parent.iterdir()), ["smb.conf", "smb.conf.bak"])
        self.assertEqual((self.tmp / "samba/smb.conf.bak").read_text(), STOCK)

    def test_a_refused_owner_or_mode_does_not_cost_the_share(self):
        for cmd in ("chown", "chmod"):
            with self.subTest(cmd):
                self.conf.write_text(STOCK)
                # only the recursive walk fails; chmod of the script's own files works
                body = 'case "$*" in *+*|*2775*|*root*) exit 1 ;; esac\nexec /bin/' + cmd + ' "$@"'
                r = self.go("--server-install", **{cmd: body})
                self.assertEqual(r.rc, 0, r)
                self.assertIn("[sec]", self.conf.read_text())
                self.assertIn("[WARN]", r.err)

    def test_an_invalid_config_leaves_the_old_one(self):
        r = self.go("--server-install", testparm="exit 1")
        self.assertNotEqual(r.rc, 0, r)
        self.assertEqual(self.conf.read_text(), STOCK)

    def test_a_missing_drive_changes_nothing(self):
        self.sec.rename(self.tmp / "gone")
        r = self.go("--server-install")
        self.assertNotEqual(r.rc, 0, r)
        self.assertEqual(self.conf.read_text(), STOCK)
        self.assertFalse([c for c in r.calls if c.startswith(("smbpasswd", "apt"))], r)

    def test_a_removed_package_is_installed_again(self):
        self.installed(False)
        r = self.go("--server-install")
        self.assertEqual(r.rc, 0, r)
        self.assertTrue([c for c in r.calls if c.startswith("apt-get install") and " samba " in c], r)

    def test_private_files_stay_private_and_folders_get_the_group(self):
        key, app = self.write("sec/key", mode=0o600), self.write("sec/apps/db/file", mode=0o600)
        r = self.go("--server-install")
        self.assertEqual(r.rc, 0, r)
        mode = stat.S_IMODE(key.stat().st_mode)
        self.assertEqual(mode & 0o7117, 0, oct(mode))       # nothing for others, not executable, no setgid
        self.assertEqual(stat.S_IMODE(app.stat().st_mode), 0o600)
        self.assertTrue((self.sec / "media").stat().st_mode & stat.S_ISGID)

    def test_a_drive_without_a_media_folder_finishes_and_is_fixed_later(self):
        (self.sec / "media/a.txt").unlink()
        (self.sec / "media").rmdir()
        for flag in ("--server-install", "--server-repair"):
            with self.subTest(flag):
                r = self.go(flag)
                self.assertEqual(r.rc, 0, r)
                self.assertEqual((self.tmp / "rules/media.group").read_text(), f"{self.sec}/media sambausers\n")
        self.assertNotEqual(self.go("--server-autofix", "on").rc, 0)

    def test_the_login_shown_is_the_one_created(self):
        r = self.go("--server-install", env={"SMB_USER": "bob"})
        self.assertIn("smbpasswd -s -a bob", r.calls, r)
        self.assertIn("Login:    bob", r.out)


class Repair(Smb):
    def test_a_file_that_vanishes_does_not_stop_it(self):
        body = 'case "$*" in *+*) exit 1 ;; esac\nexec /bin/chmod "$@"'
        r = self.go("--server-repair", chmod=body)
        self.assertEqual(r.rc, 0, r)
        self.assertTrue((self.tmp / "rules/media.group").exists())


class Shares(Smb):
    def test_a_host_without_samba_is_not_set_up(self):
        self.installed(False)
        self.assertEqual(self.func("check_server").rc, 1)

    def test_a_share_counts_as_set_up(self):
        self.conf.write_text(STOCK + "[sec]\n   path = /data/sec\n")
        r = self.func("check_server")
        self.assertEqual(r.rc, 0, r)
        self.assertIn("[sec] -> /data/sec", r.out)

    def test_enum_shares_gives_names_and_paths_in_order(self):
        self.conf.write_text("[global]\n[sec]\n   path = /data/sec\n[my photos]\n   path = /data/my photos\n[print$]\n path = /d\n")
        r = self.func('enum_shares; printf "%s\\n" "${SHARE_NAMES[@]}" "${SHARE_PATHS[@]}"')
        self.assertEqual(r.out, "sec\nmy photos\n/data/sec\n/data/my photos\n", r)


class Uninstall(Smb):
    PHOTOS = "[photos]\n   path = /data/photos\n   read only = yes\n"

    def setUp(self):
        super().setUp()
        self.conf.write_text("[global]\n   workgroup = W\n[sec]\n   path = /data/sec\n" + self.PHOTOS)

    def test_one_share_goes_and_the_others_stay_whole(self):
        r = self.go("--server-uninstall", "sec")
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(self.conf.read_text(), "[global]\n   workgroup = W\n" + self.PHOTOS)
        self.assertIn("systemctl restart smbd", r.calls)
        self.assertFalse([c for c in r.calls if c.startswith("apt")], r)

    def test_an_unknown_share_changes_nothing(self):
        before = self.conf.read_text()
        r = self.go("--server-uninstall", "nope")
        self.assertIn("[WARN]", r.err)
        self.assertEqual(self.conf.read_text(), before)

    def test_the_acl_tools_stay_on_the_host(self):
        r = self.go("--server-uninstall")
        (remove,) = [c.split() for c in r.calls if c.startswith("apt-get remove")]
        self.assertIn("samba", remove)
        self.assertNotIn("acl", remove)


class Client(Smb):
    def test_removing_one_mount_keeps_a_longer_name(self):
        keep = "//192.0.2.1/media2 /data/media2 cifs nofail 0 0\n"
        fstab = self.write("fstab", "//192.0.2.1/media /data/media cifs nofail 0 0\n" + keep)
        r = self.go("--client-uninstall", "/data/media", sudo='exec "$@"', mountpoint="exit 1", mount="")
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(fstab.read_text(), keep)


if __name__ == "__main__":
    unittest.main()
