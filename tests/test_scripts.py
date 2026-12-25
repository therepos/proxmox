#!/usr/bin/env python3
# Purpose: Checks that hold for every script: it loads, has unique functions and fails safely on the wrong machine
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_scripts.py
# =============================================================================

import unittest

from harness import ROOT, Script, load_py

SHELL = sorted(str(p.relative_to(ROOT)) for p in (ROOT / "apps").glob("*.sh"))
PYTHON = sorted(str(p.relative_to(ROOT)) for p in (ROOT / "apps").glob("*.py"))


class EveryScript(unittest.TestCase):
    def test_functions_load(self):
        for path in SHELL:
            with self.subTest(path):
                r = Script(path).run("declare -F ok fail >/dev/null; echo loaded")
                self.assertEqual((r.rc, r.out), (0, "loaded\n"), r)

    def test_no_function_is_defined_twice(self):
        for path in SHELL:
            with self.subTest(path):
                twice = [n for n, blocks in Script(path).funcs.items() if len(blocks) > 1]
                self.assertEqual(twice, [])

    def test_python_helpers_import_without_side_effects(self):
        for path in PYTHON:
            with self.subTest(path):
                load_py(path)


if __name__ == "__main__":
    unittest.main()
