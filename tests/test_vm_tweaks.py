#!/usr/bin/env python3
# Purpose: vm-tweaks.sh: No sudo finds, writes and removes the rule
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_vm_tweaks.py
# =============================================================================

import unittest

from harness import Script, TempCase

TWEAKS = "apps/vm-tweaks.sh"


class NoSudo(TempCase):
    def setUp(self):
        super().setUp()
        self.dir = self.tmp / "sudoers.d"
        self.dir.mkdir()

    ADMIN = "    (ALL : ALL) ALL"       # as sudo -l -U lists the sudo group's rule

    def run_t(self, code, password="P", visudo="", left=ADMIN, by="ann"):
        return Script(TWEAKS).run(f'NOSUDO_DIR="{self.dir}"; ' + code, env={"SUDO_USER": by}, stubs={
            "passwd": f"echo 'ann {password} 2026-01-01'", "visudo": visudo, "sudo": f"echo '{left}'",
            "install": ': > "${@: -1}"'})

    def files(self):
        return sorted(p.name for p in self.dir.iterdir())

    def test_finds_the_rule_however_it_is_written(self):
        for rule in ("NOPASSWD: ALL", "NOPASSWD:ALL"):
            for who in ("(ALL)", "(ALL:ALL)", "(ALL : ALL)"):
                with self.subTest(rule + who):
                    self.write("sudoers.d/90-x", f"# by hand\n\nann\tALL={who} {rule}\n")
                    self.assertEqual(self.run_t("nosudo_state").out, "on")

    def test_ignores_other_rules(self):
        for body in ("#ann ALL=(ALL) NOPASSWD: ALL", "bob ALL=(ALL) NOPASSWD: ALL", "ann ALL=(ALL) ALL",
                     "ann ALL=(ALL) NOPASSWD: /bin/ls", "ann ALL=(ALL) NOPASSWD: ALL\nbob ALL=(ALL) ALL"):
            with self.subTest(body):
                self.write("sudoers.d/90-x", body + "\n")
                self.assertEqual(self.run_t("nosudo_state").out, "off")

    def test_off_removes_only_files_with_just_that_rule(self):
        self.write("sudoers.d/90-cloud-init-users", "ann ALL=(ALL) NOPASSWD:ALL\n")
        self.write("sudoers.d/keep", "ann ALL=(ALL) NOPASSWD: ALL\nbob ALL=(ALL) ALL\n")
        r = self.run_t("nosudo_set ann off")
        self.assertEqual((r.rc, self.files()), (0, ["keep"]), r)

    def test_off_is_refused_for_an_account_without_a_password(self):
        self.write("sudoers.d/90-cloud-init-users", "ann ALL=(ALL) NOPASSWD: ALL\n")
        r = self.run_t("nosudo_toggle", password="L")
        self.assertEqual((r.rc, self.files()), (0, ["90-cloud-init-users"]), r)
        self.assertNotIn("[ OK ]", r.out)

    def test_off_is_refused_when_the_rule_is_the_only_way_to_sudo(self):
        for name, by in (("90-by-hand", "root"), ("90-by-hand", "ann"), ("90-nopasswd-ann", "ann")):
            with self.subTest(name=name, by=by):
                f = self.write(f"sudoers.d/{name}", "ann ALL=(ALL) NOPASSWD: ALL\n")
                r = self.run_t("nosudo_set ann off", left="    (ALL) NOPASSWD: ALL", by=by)
                self.assertEqual((r.rc, self.files()), (1, [name]), r)
                f.unlink()

    def test_off_takes_back_what_all_on_gave_an_ordinary_account(self):
        self.write("sudoers.d/90-nopasswd-ann", "ann ALL=(ALL) NOPASSWD: ALL\n")
        r = self.run_t("nosudo_set ann off", password="L", left="", by="root")
        self.assertEqual((r.rc, self.files(), r.err), (0, [], ""), r)

    def test_off_is_quiet_for_an_account_that_was_off(self):
        r = self.run_t("nosudo_set ann off", password="L")
        self.assertEqual((r.rc, r.err), (0, ""), r)

    def test_off_says_when_another_rule_remains(self):
        self.write("sudoers.d/90-x", "ann ALL=(ALL) NOPASSWD: ALL\n")
        r = self.run_t("nosudo_toggle", left=self.ADMIN + "\n    (ALL) NOPASSWD: ALL")
        self.assertEqual(r.rc, 0, r)
        self.assertIn("[WARN]", r.err)
        self.assertNotIn("[ OK ]", r.out)

    def test_on_writes_one_file(self):
        self.write("sudoers.d/90-by-hand", "ann ALL=(ALL) NOPASSWD:ALL\n")
        r = self.run_t("nosudo_set ann on")
        self.assertEqual((r.rc, self.files()), (0, ["90-nopasswd-ann"]), r)

    def test_a_rule_that_fails_its_check_changes_nothing(self):
        self.write("sudoers.d/90-by-hand", "ann ALL=(ALL) NOPASSWD: ALL\n")
        r = self.run_t("nosudo_set ann on", visudo="exit 1")
        self.assertEqual((r.rc, self.files()), (1, ["90-by-hand"]), r)


if __name__ == "__main__":
    unittest.main()
