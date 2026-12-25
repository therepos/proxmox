#!/usr/bin/env python3
# Purpose: hermes-tasks and hermes-help: tasks added once, and what /gt and /menu answer
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_hermes_tasks.py
# =============================================================================

import asyncio
import contextlib
import io
import unittest
from unittest import mock

from harness import TempCase, load_py


class FakeGoogle:
    """The task list at Google. lose: how many inserts are saved but never answered; refuse: titles it fails on."""

    def __init__(self, mod, tasks=(), lose=0, drop=0, refuse=()):
        self.mod, self.lose, self.drop, self.refuse = mod, lose, drop, refuse
        self.tasks = [{"id": str(i), "title": t, "status": "needsAction", "position": f"{i:03}"}
                      for i, t in enumerate(tasks)]
        self.log = []

    def titles(self):
        return [t["title"] for t in self.tasks]

    def __call__(self, req, timeout=None):
        method = req.get_method()
        self.log.append(method)
        if method == "GET":
            return io.BytesIO(self.mod.json.dumps({"items": self.tasks}).encode())
        if method == "PATCH":
            self.log.append(req.full_url.rsplit("/", 1)[1])
            return io.BytesIO(b"{}")
        title = self.mod.json.loads(req.data)["title"]
        if self.drop:  # never reached Google
            self.drop -= 1
            raise ConnectionResetError
        if title in self.refuse:
            raise TimeoutError
        self.tasks.append({"id": title, "title": title, "status": "needsAction", "position": "999"})
        if self.lose:
            self.lose -= 1
            raise TimeoutError
        return io.BytesIO(b"{}")


class Tasks(TempCase):
    def setUp(self):
        super().setUp()
        self.mod = load_py("apps/hermes-tasks.py")
        self.mod.STATE = str(self.tmp / "state" / "preview.json")
        self.mod._access_token = lambda: "token"

    def google(self, *args, **kw):
        g = FakeGoogle(self.mod, *args, **kw)
        for p in (mock.patch.object(self.mod.urllib.request, "urlopen", g), mock.patch.object(self.mod.time, "sleep")):
            p.start()
            self.addCleanup(p.stop)
        return g

    def run_(self, *argv, stdin=""):
        self.mod._stdin_text = lambda: stdin
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            try:
                rc = self.mod.main(list(argv))
            except self.mod.Fail as f:
                return f.code, out.getvalue() + f.msg
        return rc, out.getvalue()


class Add(Tasks):
    def test_a_lost_answer_does_not_add_it_twice(self):
        g = self.google(lose=1)
        self.assertEqual(self.run_("add", "milk")[0], 0)
        self.assertEqual(g.titles(), ["milk"])

    def test_a_task_google_never_got_is_sent_again(self):
        g = self.google(drop=1)
        self.assertEqual(self.run_("add", "milk")[0], 0)
        self.assertEqual(g.titles(), ["milk"])

    def test_no_answer_twice_is_an_error(self):
        g = self.google(drop=9)
        self.assertEqual(self.run_("add", "milk")[0], 5)
        self.assertEqual((g.titles(), g.log.count("POST")), ([], 2))

    def test_a_task_already_there_is_not_added(self):
        g = self.google(["Milk"])
        self.assertEqual(self.run_("add", "milk")[0], 0)
        self.assertNotIn("POST", g.log)


class AddMany(Tasks):
    def preview(self, text):
        rc, out = self.run_("preview", stdin=text)
        self.assertEqual(rc, 0, out)
        return self.mod._load_preview()[0]

    def test_items_from_a_pasted_list(self):
        self.assertEqual(self.mod._parse_items("- milk\n1. rice\n2) 1.5kg flour\nMILK\n\n"),
                         ["milk", "rice", "1.5kg flour"])

    def test_adds_exactly_the_previewed_items(self):
        g = self.google(["rice"])
        code = self.preview("milk\nrice\neggs")
        self.assertEqual(self.run_("add-many", "--yes", "000000", stdin="junk")[0], 6)
        self.assertEqual(g.titles(), ["rice"])
        self.assertEqual(self.run_("add-many", "--yes", code.lower(), stdin="junk")[0], 0)
        self.assertEqual(g.titles(), ["rice", "milk", "eggs"])

    def test_after_a_failure_the_same_code_adds_only_the_rest(self):
        g = self.google(refuse=("rice",))
        code = self.preview("milk\nrice\neggs")
        rc, out = self.run_("add-many", "--yes", code)
        self.assertEqual(rc, 5)
        self.assertIn("rice, eggs", out)
        g.refuse = ()
        self.assertEqual(self.run_("add-many", "--yes", code)[0], 0)
        self.assertEqual(g.titles(), ["milk", "rice", "eggs"])


class Done(Tasks):
    def test_an_exact_title_wins(self):
        g = self.google(["oat milk", "milk"])
        self.assertEqual(self.run_("done", "Milk")[0], 0)
        self.assertEqual(g.log[-2:], ["PATCH", "1"])

    def test_several_or_no_matches_change_nothing(self):
        g = self.google(["oat milk", "soy milk"])
        for text in ("milk", "bread"):
            with self.subTest(text):
                self.assertEqual(self.run_("done", text)[0], 3)
        self.assertNotIn("PATCH", g.log)


class Commands(Tasks):
    """The plugins as Hermes loads them."""

    def install(self, helper, plugin):
        mod = load_py(f"apps/{helper}.py")
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(mod.cmd_install(["--home", str(self.tmp), "--no-enable"]), 0)
        return load_py(self.tmp / "plugins" / plugin / "__init__.py", f"plugin_{plugin}")

    def test_gt(self):
        gt = self.install("hermes-tasks", "gt")
        for text, want in (("list.", ["list"]), ("add milk, eggs.", ["add", "milk, eggs."]), ("DONE milk.", ["done", "milk"])):
            with self.subTest(text):
                self.assertEqual(gt._route(text), ("run", want))
        for text in ("", "add", "done .", "foo", "add a\nb"):
            with self.subTest(text):
                self.assertEqual(gt._route(text)[0], "reply")
        self.assertEqual(asyncio.run(gt._task("list", source={"chat_type": "group"})), gt.GROUP_REPLY)

    def test_menu_lists_ours_and_hermes_own_but_not_bundled_skills(self):
        self.install("hermes-tasks", "gt")
        menu = self.install("hermes-help", "menu")
        self.write("skills/a/bundled/SKILL.md", "---\nname: bundled\nauthor: x\n---\n")
        self.write("skills/a/own/SKILL.md", "---\nname: own\nauthor: hermes\n---\n")
        self.write("skills/.bundled_manifest", "bundled:abc\n")
        lines = menu.menu_text().splitlines()
        self.assertTrue([x for x in lines if x.startswith("/gt")])
        self.assertIn("google-tasks-add", lines)
        self.assertIn("own", lines)
        self.assertNotIn("bundled", lines)


if __name__ == "__main__":
    unittest.main()
