#!/usr/bin/env python3
# Purpose: setup-docker.sh: starts as any user, recovers from a failed key download, mails about crash loops
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_setup_docker.py
# =============================================================================

import unittest

from harness import Script, TempCase

D = Script("apps/setup-docker.sh")
ROOT_CHECK = "$EUID -ne 0"
NO_HOST = {"command -v pveversion": "false", "/etc/pve/.version": "/nonexistent"}


class Start(TempCase):
    def paths(self, root):
        return {**NO_HOST, "/var/log": self.tmp / "log", ROOT_CHECK: "0 -ne 0" if root else "1 -ne 0", "[[ $EUID -eq 0 ]]": "true"}

    def test_a_normal_user_reaches_the_root_step_before_the_log(self):
        self.write("log", "a file, so nothing can be written there")
        r = D.main(paths=self.paths(root=False), stubs={"sudo": "exit 0"})
        self.assertEqual(r.rc, 0, r)
        self.assertTrue(any(c.startswith("sudo bash") for c in r.calls), r)

    def test_root_logs_the_run(self):
        units = self.tmp / "units"
        units.mkdir()
        r = D.main(paths=self.paths(root=True), stubs={"docker": "echo Docker version 1, x", "systemctl": ""},
                   env={"UNIT_DIR": str(units), "MAIL_CONF": "/nonexistent"})
        self.assertEqual(r.rc, 0, r)
        self.assertIn("Docker already installed", r.out)
        self.assertEqual(len(list((self.tmp / "log").glob("dockerhost-install-*.log"))), 1)
        self.assertTrue((units / "setup-docker-watchdog.timer").exists())


class Repo(TempCase):
    CURL = 'case "$*" in *gpg) [[ -f "$OK" ]] && echo KEY || exit 22 ;; esac'
    GPG = 'k="$(cat)"; while [[ $# -gt 0 ]]; do [[ "$1" != -o ]] || out="$2"; shift; done; printf %s "$k" > "$out"; [[ -n "$k" ]]'

    def repo(self, ok):
        (self.tmp / "apt/sources.list.d").mkdir(parents=True, exist_ok=True)
        self.write("apt/sources.list")
        if ok:
            self.write("ok")
        # install and rm of the package lists would touch real paths, so /var/lib/apt is swapped too
        return D.run('log(){ ok "$@"; }; OS_ID=debian OS_CODENAME=trixie ARCH=amd64 SUPPORTED_CODENAME=trixie; install_repo', env={"OK": str(self.tmp / "ok")},
                     stubs={"curl": self.CURL, "gpg": self.GPG, "apt-get": ""},
                     paths={"/etc/apt": self.tmp / "apt", "/var/lib/apt": self.tmp / "lists"})

    def key(self):
        return self.tmp / "apt/keyrings/docker.gpg"

    def test_a_failed_download_leaves_no_key_and_the_next_run_gets_it(self):
        r = self.repo(ok=False)
        self.assertNotEqual(r.rc, 0, r)
        self.assertEqual(list(self.key().parent.iterdir()), [])
        self.assertEqual(self.repo(ok=True).rc, 0)
        self.assertEqual(self.key().read_text(), "KEY")

    def test_an_empty_key_of_an_earlier_run_is_replaced(self):
        self.write("apt/keyrings/docker.gpg")
        self.assertEqual(self.repo(ok=True).rc, 0)
        self.assertEqual(self.key().read_text(), "KEY")

    def test_a_good_key_is_kept(self):
        self.write("apt/keyrings/docker.gpg", "MINE")
        self.assertEqual(self.repo(ok=False).rc, 0)
        self.assertEqual(self.key().read_text(), "MINE")


class Watchdog(TempCase):
    def check(self, restarts, now):
        return D.run('send_mail(){ echo "mail: $1"; }; date(){ echo "$NOW"; }; wd_check', vars=("MAIL_CONF", "WD_STATE_DIR"),
                     env={"NOW": str(now), "N": str(restarts), "MAIL_CONF": "/nonexistent", "WD_STATE_DIR": str(self.tmp / "wd")},
                     stubs={"docker": 'case "$1" in ps) echo db ;; inspect) echo "$N" ;; logs) echo oops ;; esac'}).out.count("mail:")

    def test_mails_once_a_day_for_a_crash_loop(self):
        self.assertEqual(self.check(3, 10_000), 0)               # first sight: only remembered
        self.assertEqual(self.check(30, 10_600), 0)              # within the hour
        self.assertEqual(self.check(30, 13_700), 1)
        self.assertEqual(self.check(60, 17_400), 0)              # already mailed today
        self.assertEqual(self.check(90, 103_700), 1)

    def test_a_few_restarts_or_a_new_container_do_not_mail(self):
        self.check(3, 10_000)
        self.assertEqual(self.check(12, 13_700), 0)
        self.assertEqual(self.check(0, 17_400), 0)               # recreated: counts from 0 again
        self.assertEqual(self.check(9, 21_100), 0)


if __name__ == "__main__":
    unittest.main()
