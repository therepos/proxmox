#!/usr/bin/env python3
# Purpose: Tests of setup-webmin.sh: Install, Status, Guide and the commands it adds to Webmin
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_setup_webmin.py
# =============================================================================

import stat
import subprocess
import unittest

from harness import Script, TempCase

WEBMIN = Script("apps/setup-webmin.sh")
VARS = ("SCRIPT_URL", "GITHUB_BASE", "WEBMIN_CUSTOM", "WEBMIN_TMP", "BUTTONS", "BUTTON_IDS", "RETIRED_IDS",
        "LLAMA_UNIT", "CLAUDE_UNIT")
INSTALLED = "echo 'install ok installed'"
# is-active fails, everything else works: a Webmin that never comes up
DOWN = '[ "$1" != is-active ] || exit 3'


class WebminCase(TempCase):
    def setUp(self):
        super().setUp()
        self.config = self.write("etc-webmin/config", "os_type=debian-linux\n")
        self.write("etc-webmin/miniserv.conf", "port=10000\n")
        self.shared = self.tmp / "shared"
        self.shared.mkdir()
        (self.tmp / "root").mkdir()

    def run_code(self, code, stubs=None, **kw):
        base = {"dpkg-query": INSTALLED, "dpkg": "exit 0", "systemctl": "", "apt-get": "", "curl": "echo true",
                "wget": "exit 4", "findmnt": "echo ext4", "hostname": 'echo "host1"', "arp-scan": "", "ip": "",
                "docker": "exit 1"}
        paths = {"/etc/webmin": self.tmp / "etc-webmin", "/mnt/sec/media/shared": self.shared,
                 "=/root;": f"={self.tmp}/root;", "/var/tmp/.webmin": self.tmp / "webmin-tmp",
                 "/etc/pve": self.tmp / "pve", "/etc/llama": self.tmp / "llama", "/etc/systemd": self.tmp / "systemd"}
        return WEBMIN.run(code, VARS, {**base, **(stubs or {})}, paths=paths, **kw)


class Install(WebminCase):
    def test_ready_when_it_runs(self):
        r = self.run_code("do_install")
        self.assertEqual(r.rc, 0, r)
        self.assertIn("Webmin ready", r.out)
        self.assertFalse([c for c in r.calls if c.startswith("apt-get")])

    def test_not_ready_when_it_does_not_start(self):
        r = self.run_code("do_install", {"systemctl": DOWN})
        self.assertNotEqual(r.rc, 0, r)
        self.assertNotIn("Webmin ready", r.out)
        self.assertIn("[FAIL]", r.err)
        self.assertIn("systemctl start webmin", r.calls)

    def test_a_failed_restart_is_reported_too(self):
        r = self.run_code("do_install", {"systemctl": "exit 3", "findmnt": "echo tmpfs"})
        self.assertNotEqual(r.rc, 0, r)
        self.assertIn("[FAIL]", r.err)

    def test_a_removed_webmin_is_installed_again(self):
        r = self.run_code("do_install", {"dpkg-query": "echo 'deinstall ok config-files'"})
        self.assertEqual(r.rc, 0, r)
        self.assertTrue([c for c in r.calls if c.startswith("apt-get install") and " webmin" in c], r)

    def test_a_failed_download_names_the_repository(self):
        for name, curl in (("no connection", "exit 6"), ("empty answer", ""), ("script fails", "echo exit 1")):
            with self.subTest(name):
                r = self.run_code("do_install", {"dpkg-query": "exit 1", "curl": curl})
                self.assertNotEqual(r.rc, 0, r)
                self.assertIn("repository not added", r.err)
                self.assertFalse([c for c in r.calls if c.startswith("apt-get install")], r)

    def test_temp_files_leave_a_ram_disk_once(self):
        ram = {"findmnt": "echo tmpfs"}
        first = self.run_code("do_install", ram)
        self.assertIn("systemctl restart webmin", first.calls)
        self.assertEqual(self.config.read_text().count("tempdir="), 1)
        self.assertNotIn("systemctl restart webmin", self.run_code("do_install", ram).calls)
        self.assertEqual(self.config.read_text().count("tempdir="), 1)


class TrustedSites(WebminCase):
    """referer=<x> in Webmin's config trusts every site; referers=<x> trusts that one."""

    def test_guide_names_the_setting_that_trusts_one_site(self):
        r = self.run_code("action_guide")
        self.assertIn("referers=<domain>", r.out)
        self.assertNotIn("referer=", r.out)

    def test_status_warns_only_when_every_site_is_trusted(self):
        for line, warns in (("referer=web.example.com", True), ("referer=1", True), ("referer=0", False),
                            ("referer=", False), ("referers=web.example.com", False), ("referers_none=1", False)):
            with self.subTest(line):
                self.config.write_text(f"os_type=debian-linux\n{line}\n")
                r = self.run_code("action_status")
                self.assertEqual(r.rc, 0, r)
                self.assertEqual("any website" in r.err, warns, r)
                self.assertEqual("To fix:" in r.out, warns, r)


class Commands(WebminCase):
    def test_ids_are_fixed_and_unique(self):
        r = self.run_code('echo "${#BUTTONS[@]} ${#BUTTON_IDS[@]}"; printf "%s\\n" "${BUTTON_IDS[@]}" "${RETIRED_IDS[@]}"')
        first, *ids = r.out.split("\n")[:-1]
        self.assertEqual(*first.split())
        self.assertEqual(len(ids), len(set(ids)))

    def test_each_command_is_one_line_the_shell_accepts(self):
        for host in (False, True):
            if host:
                self.write("pve/.version", "9")
            r = self.run_code('for b in "${BUTTONS[@]}"; do button_cmd "$b" >"$OUT/$b"; done', env={"OUT": str(self.tmp)})
            self.assertEqual(r.rc, 0, r)
            for name in self.run_code('printf "%s\\n" "${BUTTONS[@]}"').out.splitlines():
                with self.subTest(name, host=host):
                    cmd = (self.tmp / name).read_text()
                    self.assertTrue(cmd and "\n" not in cmd)
                    self.assertEqual(subprocess.run(["sh", "-n", "-c", cmd]).returncode, 0)

    def test_each_dropdown_has_five_fields(self):
        """Webmin splits a dropdown line on ":"."""
        for name, count in (("USB Attach", 2), ("USB Detach", 1), ("Report GPU", 0)):
            lines = self.run_code(f'button_params "{name}"').out.split("\n")[1:]
            self.assertEqual([len(line.split(":")) for line in lines], [5] * count, name)

    def test_a_command_file_is_written_once(self):
        r = self.run_code('write_button "Disk Cleanup" && echo new; write_button "Disk Cleanup" || echo same')
        self.assertEqual(r.out, "new\nsame\n", r)
        f = self.tmp / "etc-webmin/custom/1790200007.cmd"
        lines = f.read_text().splitlines()
        self.assertEqual(lines[1:], ["Disk Cleanup", "root 1 0 0 1 0 0 0 -"])
        self.assertEqual(stat.S_IMODE(f.stat().st_mode), 0o600)

    def test_own_commands_of_the_same_name_are_found(self):
        self.write("etc-webmin/custom/1.cmd", "mine\ndisk cleanup\nroot\n")
        self.write("etc-webmin/custom/2.cmd", "mine\nSomething Else\nroot\n")
        r = self.run_code('write_button "Disk Cleanup"; own_copies "Disk Cleanup"')
        self.assertEqual(r.out, f"{self.tmp}/etc-webmin/custom/1.cmd\n", r)

    def test_without_a_terminal_own_commands_stay(self):
        own = self.write("etc-webmin/custom/1.cmd", "mine\nDisk Cleanup\nroot\n")
        r = self.run_code("cmd_buttons")
        self.assertEqual(r.rc, 0, r)
        self.assertTrue(own.exists())

    def test_update_rewrites_only_commands_that_are_on(self):
        f = self.write("etc-webmin/custom/1790200007.cmd", "old\nDisk Cleanup\nroot\n")
        self.write("etc-webmin/custom/1790100003.cmd", "retired\n")
        r = self.run_code("cmd_update")
        self.assertEqual(r.rc, 0, r)
        self.assertNotIn("old", f.read_text().splitlines())
        self.assertEqual(sorted(p.name for p in f.parent.iterdir()), [f.name, "live.pl"])


class SavedReport(WebminCase):
    """save_cmd: what a report button runs, with sh, as Webmin does."""

    def click(self, what="echo line one; echo line two >&2", now="20261231-1435", save="save_cmd"):
        cmd = self.run_code(f"{save} gpu '{what}'").out
        self.base = "report-gpu-" + subprocess.run("hostname -s | tr -cd 'A-Za-z0-9._-'", shell=True, text=True,
                                                   capture_output=True).stdout
        self.name = f"{self.base}-{now}.txt"
        (self.tmp / "t").mkdir(exist_ok=True)
        self.write("clock/date", f'#!/bin/sh\n[ "$1" = +%Y%m%d-%H%M ] && echo {now}\n', 0o755)
        return subprocess.run(["sh", "-c", cmd], text=True, capture_output=True,
                              env={"PATH": f"{self.tmp}/clock:/usr/bin:/bin", "TMPDIR": str(self.tmp / "t")})

    def test_the_newest_five_stay_and_other_files_are_left_alone(self):
        self.click()
        other = [f"{self.base}.txt", f"{self.base}-notes.txt", f"{self.base}-2-20250101-0000.txt",
                 "report-network-x-20250101-0000.txt", f"{self.base}-abcdefgh-ijkl.txt"]
        for save, what in (("save_cmd", "echo hi"), ("save_own", 'echo hi >"$REPORT_FILE"')):
            with self.subTest(save):
                for f in self.shared.iterdir():
                    f.unlink()
                for name in other:
                    self.write(f"{self.shared.relative_to(self.tmp)}/{name}")
                for day in range(1, 9):
                    self.click(what, f"202701{day:02}-0900", save)
                self.assertEqual({p.name for p in self.shared.iterdir()},
                                 {*other, *(f"{self.base}-202701{d:02}-0900.txt" for d in range(4, 9))})

    def test_the_report_is_shown_and_saved(self):
        for _ in range(2):   # the second one replaces the first
            r = self.click()
            self.assertEqual(r.stdout.splitlines()[:2], ["line one", "line two"], r)
            self.assertIn("[ OK ]", r.stdout)
            f = self.shared / self.name
            self.assertEqual(f.read_text(), "line one\nline two\n")
            self.assertEqual(stat.S_IMODE(f.stat().st_mode), 0o644)
            self.assertEqual([p.name for p in self.shared.iterdir()], [self.name])
        self.assertEqual(list((self.tmp / "t").iterdir()), [])

    def test_a_link_in_the_shared_folder_is_replaced_not_followed(self):
        self.click()
        victim = self.write("victim", "keep me")
        (self.shared / self.name).unlink()
        (self.shared / self.name).symlink_to(victim)
        r = self.click()
        self.assertEqual(victim.read_text(), "keep me")
        self.assertFalse((self.shared / self.name).is_symlink())
        self.assertEqual((self.shared / self.name).read_text(), "line one\nline two\n", r)

    def test_a_report_that_cannot_be_saved_says_so(self):
        self.click()
        (self.shared / self.name).unlink()
        (self.shared / self.name).mkdir()
        r = self.click()
        self.assertIn("line one", r.stdout)
        self.assertIn("[FAIL]", r.stdout)
        self.assertNotIn("[ OK ]", r.stdout)

    def test_without_the_shared_folder_it_goes_to_root(self):
        self.shared.rmdir()
        self.click()
        self.assertTrue((self.tmp / "root" / self.name).is_file())


if __name__ == "__main__":
    unittest.main()
