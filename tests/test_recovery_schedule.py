#!/usr/bin/env python3
# Purpose: Scheduled backup units run the downloaded script after systemd expands them, and old units are repaired
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_recovery_schedule.py
# =============================================================================

import re
import shlex
import subprocess
import unittest

from harness import ROOT, Script, TempCase

RECOVERY = Script("apps/setup-recovery.sh")
STUBS = {"systemctl": "exit 0", "udevadm": "exit 0"}
SETTINGS = ('UNIT=setup-recovery; UNIT_DIR={tmp}; PLUG_RULE={tmp}/plug.rules; APPS_DIR=/mnt/sec/apps; '
            'SCRIPT_URL=https://example.invalid/setup-recovery.sh; BACKUP_PASSWORD=x; USB_UUID=1234; '
            'DESTS="usb onedrive"; SCHEDULE_usb="daily 03:00"; SCHEDULE_onedrive="weekly 04:00"\n')


def systemd_exec(unit):
    """The argv systemd runs for ExecStart=: specifiers first, then its quoting, then $$."""
    line = re.search(r"^ExecStart=(.*)$", unit, re.M).group(1)
    line = re.sub(r"%(.)", lambda m: {"%": "%", "s": "/bin/bash"}.get(m.group(1), "<%" + m.group(1) + ">"), line)
    return [a.replace("$$", "$") for a in shlex.split(line)]


class ScheduleUnits(TempCase):
    def run_code(self, code):
        r = RECOVERY.run(SETTINGS.format(tmp=self.tmp) + code, stubs=STUBS)
        self.assertEqual(r.rc, 0, r)
        return r

    def assert_unit_runs_backup(self, name, args):
        unit = (self.tmp / name).read_text()
        bin_ = self.tmp / "bin"
        bin_.mkdir(exist_ok=True)
        wget = bin_ / "wget"
        wget.write_text("#!/bin/sh\necho 'echo ran \"$@\"'\n")   # the download: a script that names its arguments
        wget.chmod(0o755)
        p = subprocess.run(systemd_exec(unit), text=True, capture_output=True, stdin=subprocess.DEVNULL,
                           env={"PATH": f"{bin_}:/usr/bin:/bin"})
        self.assertEqual((p.returncode, p.stdout.strip()), (0, f"ran {args}"), unit)

    def test_timer_units_run_the_backup(self):
        self.run_code("schedule_apply usb; schedule_apply onedrive")
        self.assert_unit_runs_backup("setup-recovery-usb-schedule.service", "run usb")
        self.assert_unit_runs_backup("setup-recovery-onedrive-schedule.service", "run onedrive")

    def test_plug_in_unit_runs_the_backup(self):
        self.run_code("plug_enable")
        self.assert_unit_runs_backup("setup-recovery-usb.service", "run usb")

    def test_units_from_an_older_version_are_repaired_once(self):
        self.run_code("schedule_apply usb; schedule_apply onedrive")
        for f in self.tmp.glob("*.service"):
            f.write_text(f.read_text().replace("printf %%s", "printf %s"))
        first = self.run_code("schedule_heal")
        self.assertIn("Scheduled backups had stopped", first.err)
        for f in self.tmp.glob("*.service"):
            self.assertIn("printf %%s", f.read_text())
        self.assertNotIn("[WARN]", self.run_code("schedule_heal").err)

    def test_nothing_is_written_when_not_set_up(self):
        self.run_code('DESTS=""; schedule_heal')
        self.assertEqual(list(self.tmp.glob("setup-recovery*")), [])


class EveryUnit(unittest.TestCase):
    def test_no_script_writes_a_bare_specifier_into_execstart(self):
        for path in sorted((ROOT / "apps").glob("*.sh")):
            for n, line in enumerate(path.read_text().split("\n"), 1):
                if line.startswith("Exec") and re.search(r"(?<!%)%(?:%%)*[a-zA-Z]", line):
                    self.fail(f"{path.name}:{n}: write %% for a percent sign in a unit: {line[:120]}")


if __name__ == "__main__":
    unittest.main()
