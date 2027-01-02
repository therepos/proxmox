#!/usr/bin/env python3
# Purpose: setup-pve.sh: running a supporting script from the menu
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_setup_pve.py
# =============================================================================

import unittest

from harness import Script

PVE = "apps/setup-pve.sh"


class RunPart(unittest.TestCase):
    def part(self, code, wget):
        return Script(PVE).run(code, vars=("APPS_URL", "PART_SRC"), stubs={"wget": wget})

    def test_exit_codes(self):
        for rc, back in ((0, 0), (20, 0), (21, 21), (1, 1), (10, 10)):
            with self.subTest(rc):
                r = self.part('rc=0; run_part x.sh || rc=$?; echo "rc=$rc"', f"echo 'exit {rc}'")
                self.assertEqual(r.out, f"rc={back}\n", r)

    def test_a_failed_or_empty_download_is_reported(self):
        for wget in ("exit 4", ""):
            with self.subTest(wget):
                r = self.part("run_part x.sh", wget)
                self.assertEqual(r.rc, 1, r)
                self.assertIn("Could not download", r.err)

    def test_one_download_a_run(self):
        r = self.part("run_part x.sh a; run_part x.sh b", "echo 'echo \"got $1\"'")
        self.assertEqual((r.out, len(r.calls)), ("got a\ngot b\n", 1), r)


if __name__ == "__main__":
    unittest.main()
