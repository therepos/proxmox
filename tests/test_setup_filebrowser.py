#!/usr/bin/env python3
# Purpose: setup-filebrowser.sh: a rerun leaves a running service alone and finishes an install that stopped halfway
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_setup_filebrowser.py
# =============================================================================

import os
import unittest

from harness import Script, TempCase

F = Script("apps/setup-filebrowser.sh")


class FileBrowser(TempCase):
    """The whole script with its own folders swapped to temp ones and a stub service that locks its database while it runs."""

    BIN = ('case "$1 ${2:-}" in "config cat") [[ ! -f "$T/up" ]] || { echo timeout >&2; exit 1; }; printf "Server:\\n\\tPort:\\t%s\\n" '
           '"$(cat "$T/port")" ;; "config init") [[ ! -f "$T/etc/fb.db" ]] || exit 1; touch "$T/etc/fb.db" ;; '
           '"config set") [[ "$*" != *"-p "* ]] || echo 3105 > "$T/port" ;; esac')
    CTL = ('case "$1" in cat|is-active) [[ -f "$T/etc/fb.service" ]] ;; stop) mv -f "$T/up" "$T/down" ;; '
           'start|enable) touch "$T/up" ;; esac')
    SS = '[[ ! -f "$T/up" ]] || echo "LISTEN 0 4096 *:$(cat "$T/port") *:* users:((\\"filebrowser\\",pid=1,fd=7))"'

    def script(self):
        (self.tmp / "etc").mkdir(exist_ok=True)
        stubs = {"systemctl": self.CTL, "ss": self.SS, "pgrep": '[[ -f "$T/up" ]]', "hostname": "echo host", "curl": "echo true",
                 "filebrowser": self.BIN}
        return F.main(stubs=stubs, env={"T": str(self.tmp)}, paths={
            "$EUID -ne 0": "0 -ne 0", "/etc/filebrowser": self.tmp / "etc",
            "/etc/systemd/system/filebrowser.service": self.tmp / "etc/fb.service"})

    def installed(self, port, up=True):
        self.write("etc/fb.db", "users")
        self.write("etc/fb.service")
        self.write("port", port)
        if up:
            self.write("up")

    def test_a_rerun_leaves_a_running_one_alone(self):
        for port in ("3105", "8080"):
            with self.subTest(port):
                self.installed(port)
                r = self.script()
                self.assertEqual(r.rc, 0, r)
                self.assertNotIn("systemctl stop filebrowser", r.calls)
                self.assertNotIn("moved", r.out)
                self.assertEqual((self.tmp / "port").read_text(), port)

    def test_the_old_port_is_moved(self):
        for up in (True, False):
            with self.subTest(up=up):
                self.installed("3001", up)
                self.assertEqual(self.script().rc, 0)
                self.assertEqual((self.tmp / "port").read_text(), "3105\n")
                if (self.tmp / "up").exists():
                    os.unlink(self.tmp / "up")

    def test_no_terminal_keeps_the_install(self):
        self.installed("3105")
        self.assertEqual(self.script().rc, 0)
        self.assertEqual((self.tmp / "etc/fb.db").read_text(), "users")

    def test_an_install_that_stopped_halfway_is_finished(self):
        self.write("etc/fb.db", "half")
        r = self.script()
        self.assertEqual(r.rc, 0, r)
        self.assertTrue((self.tmp / "etc/fb.service").exists())
        self.assertTrue(any(c.startswith("filebrowser users add admin ") for c in r.calls))
        kept = [p.read_text() for p in (self.tmp / "etc").glob("fb.db.*")]
        self.assertEqual(kept, ["half"])


if __name__ == "__main__":
    unittest.main()
