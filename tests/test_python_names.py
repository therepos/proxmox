#!/usr/bin/env python3
# Purpose: No Python helper uses a function or name that nothing defines
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_python_names.py
# =============================================================================

import builtins
import symtable
import unittest

from harness import ROOT, TempCase, load_py

MODULE = {"__name__", "__file__", "__doc__", "__spec__", "__loader__", "__package__", "__builtins__"}


def undefined(text, name="x.py"):
    """Names that a function or the module reads, but that neither the module nor Python defines."""
    top = symtable.symtable(text, name, "exec")
    scopes = [top]
    for scope in scopes:
        scopes += scope.get_children()
    known = set(dir(builtins)) | MODULE
    for s in top.get_symbols():
        if s.is_assigned() or s.is_imported() or s.is_namespace():
            known.add(s.get_name())
    for scope in scopes[1:]:  # "global x" with an assignment inside a function
        known |= {s.get_name() for s in scope.get_symbols() if s.is_declared_global() and s.is_assigned()}
    return sorted({s.get_name() for scope in scopes for s in scope.get_symbols()
                   if s.is_referenced() and (scope is top or s.is_global()) and s.get_name() not in known})


class Names(TempCase):
    def test_every_name_a_helper_uses_exists(self):
        for path in sorted((ROOT / "apps").glob("*.py")):
            with self.subTest(path.name):
                self.assertEqual(undefined(path.read_text(encoding="utf-8")), [])

    def test_every_name_the_written_plugins_use_exists(self):
        for helper, plugin in (("hermes-tasks", "gt"), ("hermes-help", "menu"), ("hermes-models", "daily-chat")):
            with self.subTest(plugin):
                mod = load_py(f"apps/{helper}.py")
                mod.print = lambda *a, **k: None
                self.assertEqual(mod.cmd_install(["--home", str(self.tmp), "--no-enable"]), 0)
                text = (self.tmp / "plugins" / plugin / "__init__.py").read_text(encoding="utf-8")
                self.assertEqual(undefined(text), [])

    def test_the_check_itself(self):
        self.assertEqual(undefined("def f():\n    return gone()\n"), ["gone"])
        self.assertEqual(undefined("if x:\n    gone()\n"), ["gone", "x"])
        ok = ("import os\nfrom a import b as c\ndef f(p):\n    global g\n    g = [i for i in p]\n    return os, c, len(g)\n"
              "class K:\n    v = 1\n    w = v\n    def m(self):\n        return K, __class__\n"
              "try:\n    pass\nexcept OSError as e:\n    print(e, g, __file__)\n")
        self.assertEqual(undefined(ok), [])


if __name__ == "__main__":
    unittest.main()
