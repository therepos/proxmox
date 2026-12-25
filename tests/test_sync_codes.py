#!/usr/bin/env python3
# Purpose: Tests of scripts/sync-codes.sh: copying the shared blocks, and what the shortcut and autofix blocks do
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_sync_codes.py
# =============================================================================

import os
import re
import shutil
import stat
import subprocess
import unittest

from harness import ROOT, Script, TempCase

BLOCKS = ("admonition", "menu", "shortcut", "steps", "autofix", "root")


def sample(*blocks):
    """A small script with an out-of-date copy of each named block."""
    text = "#!/usr/bin/env bash\necho start\n"
    for b in blocks:
        text += f"# >>> {b}\nold {b}\n# <<< {b}\necho after {b}\n"
    return text + "echo end\n"


class Copying(TempCase):
    def setUp(self):
        super().setUp()
        (self.tmp / "scripts").mkdir()
        shutil.copy(ROOT / "scripts/sync-codes.sh", self.tmp / "scripts/sync-codes.sh")

    def sync(self, *args):
        return subprocess.run(["bash", str(self.tmp / "scripts/sync-codes.sh"), *args], text=True,
                              capture_output=True, env={**os.environ, "TMPDIR": str(self.tmp)})

    def test_every_block_is_copied_and_the_rest_stays(self):
        f = self.write("apps/setup-a.sh", sample(*BLOCKS))
        r = self.sync()
        self.assertEqual(r.returncode, 0, r)
        text = f.read_text()
        for b in BLOCKS:
            self.assertNotIn(f"old {b}\n", text)
        outside = re.sub(r"(?ms)^# >>> (\w+)$.*?^# <<< \1$\n", "", text)
        self.assertEqual(outside, "#!/usr/bin/env bash\necho start\n" + "".join(f"echo after {b}\n" for b in BLOCKS)
                         + "echo end\n")
        self.assertIn("All in sync.", self.sync().stdout)
        self.assertEqual(f.read_text(), text)

    def test_check_reports_a_difference_and_changes_nothing(self):
        f = self.write("apps/setup-a.sh", sample("root"))
        r = self.sync("--check")
        self.assertEqual(r.returncode, 1, r)
        self.assertIn("setup-a.sh", r.stdout)
        self.assertEqual(f.read_text(), sample("root"))
        self.sync()
        self.assertEqual(self.sync("--check").returncode, 0)

    def test_a_lost_or_extra_marker_leaves_the_script_alone(self):
        good = sample("admonition", "menu", "root")
        broken = {
            "end lost": good.replace("# <<< menu\n", ""),
            "start lost": good.replace("# >>> menu\n", ""),
            "last end lost": good.replace("# <<< root\n", ""),
            "end twice": good.replace("# <<< menu\n", "# <<< menu\n# <<< menu\n"),
            "block twice": good + "# >>> menu\n# <<< menu\n",
            "end before start": good.replace("# >>> menu\nold menu\n# <<< menu\n", "# <<< menu\nold menu\n# >>> menu\n"),
        }
        for name, text in broken.items():
            for args in ((), ("--check",)):
                with self.subTest(name, args=args):
                    f = self.write("apps/setup-a.sh", text)
                    r = self.sync(*args)
                    self.assertEqual(r.returncode, 1, r)
                    self.assertIn("setup-a.sh", r.stdout)
                    self.assertEqual(f.read_text(), text)

    def test_a_broken_script_does_not_stop_the_others(self):
        self.write("apps/setup-a.sh", sample("menu").replace("# <<< menu\n", ""))
        b = self.write("apps/setup-b.sh", sample("menu"))
        self.assertEqual(self.sync().returncode, 1)
        self.assertNotIn("old menu\n", b.read_text())

    def test_no_temporary_files_stay_behind(self):
        self.write("apps/setup-a.sh", sample("menu"))
        self.write("apps/setup-b.sh", sample("menu").replace("# <<< menu\n", ""))
        self.sync()
        self.assertEqual(sorted(p.name for p in (self.tmp / "apps").iterdir()), ["setup-a.sh", "setup-b.sh"])


if __name__ == "__main__":
    unittest.main()
