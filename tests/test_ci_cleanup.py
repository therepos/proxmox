#!/usr/bin/env python3
# Purpose: Tests of the branch cleanup in .github/workflows/ci-cleanup.yml, run against a stub gh
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_ci_cleanup.py
# =============================================================================

import re
import textwrap
import unittest

from harness import ROOT, Script, TempCase

STEP = re.search(r"(?ms)^        run: \|\n(.*)\Z", (ROOT / ".github/workflows/ci-cleanup.yml").read_text())
KEEP = re.search(r"KEEP: '(.*)'", (ROOT / ".github/workflows/ci-cleanup.yml").read_text())[1]

# As gh does, an error prints GitHub's JSON on stdout and exits 1. ERR names the call that fails.
GH = r'''
fail() { echo '{"message":"API rate limit exceeded","status":"403"}'; exit 1; }
case "$*" in
  *"/branches?"*)  printf 'main\ttrue\tm1\n'; printf "$BRANCHES" ;;
  *"/compare/"*)   [ "${ERR:-}" != compare ] || fail; echo "${AHEAD:-3}" ;;
  *"/pulls?"*)     [ "${ERR:-}" != pulls ] || fail; echo "${MERGED:-0}" ;;
  *"/git/ref/"*)   [ "${ERR:-}" != ref ] || fail; echo "${NOW:-b1}" ;;
  *"-X DELETE"*)   [ "${ERR:-}" != delete ] || fail ;;
  *)               exit 9 ;;
esac
'''


class Cleanup(TempCase):
    def clean(self, branches=r"claude/x\tfalse\tb1\n", **env):
        self.write("summary")
        code = "set -e\n" + textwrap.dedent(STEP[1])
        r = Script._go(code, [], {"gh": GH}, {
            "REPO": "o/r", "OWNER": "o", "DEFAULT": "main", "DRY_RUN": "false", "KEEP": KEEP, "BRANCHES": branches,
            "GITHUB_STEP_SUMMARY": str(self.tmp / "summary"), **env}, "", 30)
        self.assertEqual(r.rc, 0, r)
        r.deleted = [c.split("/heads/")[1] for c in r.calls if "-X DELETE" in c]
        return r

    def test_a_merged_branch_is_deleted(self):
        self.assertEqual(self.clean(AHEAD="0").deleted, ["claude/x"])
        self.assertEqual(self.clean(MERGED="1").deleted, ["claude/x"])
        self.assertIn("b1", (self.tmp / "summary").read_text())

    def test_unmerged_work_stays(self):
        self.assertEqual(self.clean().deleted, [])

    def test_only_a_pull_request_merged_into_main_at_this_commit_counts(self):
        # one merged into another branch leaves its work outside main
        call = next(c for c in self.clean().calls if "/pulls?" in c)
        for part in ('.merged_at != null', '.base.ref == "main"', '.head.sha == "b1"'):
            self.assertIn(part, call)

    def test_a_failed_check_keeps_the_branch(self):
        for err in ("compare", "pulls", "ref"):
            with self.subTest(err):
                env = {"MERGED": "1"} if err == "ref" else {}
                self.assertEqual(self.clean(ERR=err, **env).deleted, [])

    def test_work_pushed_meanwhile_keeps_the_branch(self):
        for env in ({"AHEAD": "0"}, {"MERGED": "1"}):
            self.assertEqual(self.clean(NOW="b2", **env).deleted, [], env)

    def test_protected_and_long_lived_branches_stay(self):
        r = self.clean(r"a\ttrue\tb1\nrelease/1\tfalse\tb1\ngh-pages\tfalse\tb1\nold\tfalse\tb1\n", AHEAD="0")
        self.assertEqual(r.deleted, ["old"])

    def test_a_dry_run_deletes_nothing(self):
        r = self.clean(AHEAD="0", DRY_RUN="true")
        self.assertEqual(r.deleted, [])
        self.assertIn("claude/x", (self.tmp / "summary").read_text())

    def test_a_failed_delete_does_not_stop_the_rest(self):
        r = self.clean(r"one\tfalse\tb1\ntwo\tfalse\tb1\n", AHEAD="0", ERR="delete")
        self.assertEqual(r.deleted, ["one", "two"])
        self.assertIn("deleted=0", r.out)


if __name__ == "__main__":
    unittest.main()
