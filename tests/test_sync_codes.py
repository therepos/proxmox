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

BLOCKS = ("admonition", "menu", "question", "shortcut", "steps", "autofix", "root")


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


class Shortcut(TempCase):
    URL = "https://github.com/therepos/proxmox/raw/main/apps/setup-pve.sh"

    def run_block(self, code, env=None, root=False, stubs=None):
        """The shortcut block with HOME in self.tmp/home; root=True: as the root block's second run."""
        script = Script("apps/setup-pve.sh")
        (self.tmp / "home").mkdir(exist_ok=True)
        block = script.block("shortcut")
        if root:
            block = block.replace("$EUID", "0")
        text = "\n".join(["set -euo pipefail", script.block("admonition"), f'SCRIPT_URL="{self.URL}"', block, code]) + "\n"
        return Script._go(text, [], stubs, {"HOME": str(self.tmp / "home"), **(env or {})}, "", 30)

    def rc(self, text=None):
        f = self.tmp / "home/.bashrc"
        if text is not None:
            f.parent.mkdir(exist_ok=True)
            f.write_text(text)
        return f

    def test_on_adds_one_line_and_off_removes_it(self):
        rc = self.rc("alias ll='ls -l'\n# mine\n")
        r = self.run_block("shortcut_state; shortcut_toggle >/dev/null; shortcut_state")
        self.assertEqual((r.rc, r.out), (0, "offon"), r)
        lines = rc.read_text().splitlines()
        self.assertEqual(lines[:2], ["alias ll='ls -l'", "# mine"])
        self.assertEqual(len(lines), 3)
        self.assertTrue(lines[2].startswith("setup-pve() { ") and self.URL in lines[2])
        r = self.run_block("shortcut_state; shortcut_toggle >/dev/null; shortcut_state")
        self.assertEqual((r.rc, r.out), (0, "onoff"), r)
        self.assertEqual(rc.read_text(), "alias ll='ls -l'\n# mine\n")

    def test_a_last_line_without_a_newline_stays_whole(self):
        rc = self.rc("alias ll='ls -l'")
        r = self.run_block("shortcut_toggle >/dev/null; shortcut_state")
        self.assertEqual(r.out, "on", r)
        self.assertEqual(rc.read_text().splitlines()[0], "alias ll='ls -l'")
        self.assertEqual(subprocess.run(["bash", "-n", str(rc)]).returncode, 0)

    def test_an_older_line_is_replaced_once(self):
        rc = self.rc('x=1\nsetup-pve() { bash -c "$(wget -qLO- old)" -- "$@"; }\n')
        self.assertEqual(self.run_block("shortcut_state").out, "on")
        self.assertEqual(self.run_block("shortcut_state").out, "on")
        text = rc.read_text()
        self.assertEqual(text.count("setup-pve() {"), 1)
        self.assertNotIn("bash -c", text)
        self.assertTrue(text.startswith("x=1\n"))

    def test_a_sudo_user_gets_it_in_their_own_shell(self):
        root_rc = self.rc("# root\n")
        bob = self.tmp / "bob"
        bob.mkdir()
        stubs = {"getent": f'[ "$2" = bob ] && echo "bob:x:1000:1000::{bob}:/bin/bash"'}
        # what sudo sets when the root block runs the script again
        again = re.search(r"exec sudo (bash -c '.*?') ", Script("apps/setup-pve.sh").block("root"), re.S).group(1)
        env = {"SUDO_USER": "bob", "SUDO_COMMAND": "/usr/bin/" + again.replace("'", "")}
        r = self.run_block("shortcut_toggle >/dev/null; shortcut_state", env, root=True, stubs=stubs)
        self.assertEqual(r.out, "on", r)
        self.assertIn("setup-pve() {", (bob / ".bashrc").read_text())
        self.assertEqual((bob / ".bashrc").stat().st_uid, bob.stat().st_uid)
        self.assertEqual(root_rc.read_text(), "# root\n")

    def test_a_root_shell_from_sudo_keeps_its_own(self):
        bob = self.tmp / "bob"
        bob.mkdir()
        rc = self.rc("# root\n")
        stubs = {"getent": f'echo "bob:x:1000:1000::{bob}:/bin/bash"'}
        for env in ({"SUDO_USER": "bob", "SUDO_COMMAND": "/bin/bash"}, {"SUDO_USER": "root"}, {}):
            with self.subTest(env):
                rc.write_text("# root\n")
                self.assertEqual(self.run_block("shortcut_toggle >/dev/null; shortcut_state", env, root=True, stubs=stubs).out, "on")
                self.assertIn("setup-pve() {", rc.read_text())
                self.assertFalse((bob / ".bashrc").exists())


class Autofix(TempCase):
    """autofix_run changes groups through a stub, because a test user may own only one group."""

    def setUp(self):
        super().setUp()
        self.share = self.tmp / "share"
        self.rules = self.tmp / "rules"
        self.cron = self.tmp / "cron"
        self.share.mkdir()
        self.rules.mkdir()

    def go(self, code, stubs=None):
        script = Script("apps/pve-smb.sh")
        text = "set -euo pipefail\n" + script.block("autofix") + "\n" + code + "\n"
        r = Script._go(text, [], stubs, {"AUTOFIX_DIR": str(self.rules), "AUTOFIX_CRON": str(self.cron)}, "", 30)
        self.assertEqual(r.rc, 0, r)
        return r

    def mode(self, path):
        return stat.S_IMODE(path.lstat().st_mode)

    def test_a_link_never_changes_the_file_it_points_to(self):
        self.write("outside", "secret")
        (self.share / "link").symlink_to(self.tmp / "outside")
        self.write("rules/a.group", f"{self.share} 1\n")
        before = (self.tmp / "outside").stat()
        r = self.go("autofix_run", {"chgrp": ""})
        changed = [c for c in r.calls if c.startswith("chgrp") and "link" in c]
        self.assertTrue(changed and all(c.startswith("chgrp -h ") for c in changed), r)
        after = (self.tmp / "outside").stat()
        self.assertEqual((before.st_gid, before.st_mode), (after.st_gid, after.st_mode))

    @unittest.skipUnless(os.geteuid() == 0, "changing a file's group needs root")
    def test_a_link_never_changes_the_file_it_points_to_as_root(self):
        self.write("outside", "secret", 0o4755)
        self.write("share/file", "x", 0o600)
        (self.share / "link").symlink_to(self.tmp / "outside")
        self.write("rules/a.group", f"{self.share} 1\n")
        self.go("autofix_run")
        self.assertEqual(((self.tmp / "outside").stat().st_gid, self.mode(self.tmp / "outside")), (0, 0o4755))
        self.assertEqual((self.share / "file").stat().st_gid, 1)

    def test_a_group_rule_opens_files_to_the_group(self):
        gid = self.share.stat().st_gid
        self.write("share/sub/file", "x", 0o600)
        os.chmod(self.share / "sub", 0o700)
        self.write("rules/a.group", f"{self.tmp}/gone {gid}\n{self.share} {gid}\n")
        self.go("autofix_run")
        self.assertEqual(self.mode(self.share / "sub/file"), 0o660)
        self.assertEqual(self.mode(self.share / "sub"), 0o2770)

    def test_a_private_rule_closes_files_and_then_changes_nothing(self):
        f = self.write("share/sub/file", "x", 0o644)
        self.write("rules/a.rule", f"{self.share} {f.stat().st_uid} {f.stat().st_gid}\n")
        self.go("autofix_run")
        self.assertEqual((self.mode(f), self.mode(f.parent)), (0o600, 0o700))
        r = self.go("autofix_run", {"chown": "", "chmod": "", "chgrp": ""})
        self.assertEqual(r.calls, [])

    def test_the_cron_file_follows_the_rules(self):
        self.write("rules/a.group", f"{self.share} 1\n")
        self.go("autofix_sync 7")
        self.go("autofix_sync")
        text = self.cron.read_text()
        job = [line for line in text.splitlines() if not line.startswith("#")]
        self.assertEqual(len(job), 1)
        self.assertTrue(job[0].startswith("*/7 * * * * root "))
        self.assertNotIn("%", job[0])            # cron reads % as a new line
        self.assertLess(len(job[0]), 1000)       # and cuts a command at about that length
        self.assertEqual(self.mode(self.cron), 0o644)
        (self.rules / "a.group").unlink()
        self.go("autofix_sync")
        self.assertFalse(self.cron.exists())


if __name__ == "__main__":
    unittest.main()
