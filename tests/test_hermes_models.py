#!/usr/bin/env python3
# Purpose: Tests for hermes-models: the rules for uncensored models, the switch watch and the AI fix
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_hermes_models.py
# =============================================================================

import asyncio
import io
import json
import logging
import os
import subprocess
import sys
import threading
import time
import types
import unittest
import urllib.error
from contextlib import redirect_stdout
from datetime import datetime
from unittest import mock

from harness import Script, TempCase, load_py

BASE = "http://192.0.2.9:8080/v1"
CLOUD = {"model": "claude-x", "provider": "anthropic", "base_url": "https://api.anthropic.com"}
LOCAL = {"model": "qwen3-30b", "provider": "local", "base_url": BASE}
NAMED = ("Qwen-Uncensored", "qwen-uncensor", "qwen-Un-Censored", "gpt-oss-20b-decensored", "GLM-4.5-Air-Derestricted",
         "x-ABLITERATED", "gemma-ablated", "llama-lorablated", "Heretic-8b", "obliterated", "unbound-7b", "dealigned")
NORMAL = ("qwen3.6-35b-a3b", "claude-sonnet", "gpt-oss-20b", "gemma-4-31b-it", "GLM-4.5-Air", "kimi-k2", "deepseek-v4",
          "mistral-small", "nemotron-nano", "devstral",
          # public names as their makers write them: none may be taken for an uncensored one
          "unsloth/Qwen3-Coder-30B-A3B-Instruct-GGUF", "Qwen2.5-VL-7B-Instruct", "QwQ-32B", "gemma-3-27b-it-qat",
          "gemma-3n-E4B-it", "shieldgemma-2b", "Llama-3.3-70B-Instruct", "Llama-4-Scout-17B-16E", "Llama-Guard-4-12B",
          "Mistral-Small-3.2-24B-Instruct-2506", "Magistral-Small", "Ministral-8B", "Mixtral-8x7B", "Codestral-22B",
          "DeepSeek-V3.2", "DeepSeek-R1-Distill-Qwen-32B", "DeepSeek-Coder-V2-Lite", "gpt-oss-120b",
          "gpt-oss-safeguard-20b", "phi-4", "Phi-4-mini-reasoning", "Phi-3.5-MoE-instruct", "GLM-4.7-Flash",
          "GLM-Z1-32B", "glm-4v-9b", "Hermes-4-70B", "granite-4.0-h-small", "Seed-OSS-36B", "OLMo-3-32B", "Falcon-H1-34B",
          "command-r-plus", "MiniMax-M2", "ERNIE-4.5-21B-A3B", "Hunyuan-A13B", "LFM2-8B-A1B", "EXAONE-4.0-32B",
          "Dolphin3.0-Llama3.1-8B", "gemini-pro", "gpt-6.1-sol", "claude-opus", "grok-4")


class LocalCommand(unittest.TestCase):
    """The /local plugin as install writes it: where the message goes when a switch ends."""

    def test_the_hermes_app_gets_a_notification(self):
        mod = load_py("apps/hermes-models.py")
        plugin = types.ModuleType("local_plugin")
        exec(compile(mod.PLUGIN_PY.replace("__TOOL__", "'/x'", 1).replace("__USAGE__", "'u'", 1), "local", "exec"),
             plugin.__dict__)
        telegram = types.SimpleNamespace(platform=types.SimpleNamespace(value="telegram"), chat_id="1", thread_id="2")
        app = types.SimpleNamespace(platform=types.SimpleNamespace(value="local"), chat_id="abc", chat_type="dm")
        for source, want in ((telegram, ["--to", "telegram:1:2"]), (app, ["--to", "push"]), (None, [])):
            with self.subTest(want), mock.patch.object(plugin, "_run", return_value=(0, "ok")) as run:
                self.assertEqual(plugin._local("2", source=source), "ok")
                run.assert_called_once_with("use", "2", *want)


class OnOff(unittest.TestCase):
    """/local on, /local off and what /local says while the model is off, from the plugin down to the VM's answers."""

    FALLBACK = {"fallback_providers": [{"provider": "anthropic", "model": "x"}]}

    def setUp(self):
        self.mod = load_py("apps/hermes-models.py")
        self.plugin = types.ModuleType("local_plugin")
        exec(compile(self.mod.PLUGIN_PY.replace("__TOOL__", "'/x'", 1).replace("__USAGE__", "'u'", 1), "local", "exec"),
             self.plugin.__dict__)
        self.cfg, self.sent, self.server, self.pick, self.asked = self.FALLBACK, [], (200, {}), None, []
        self.status = {"server": "stopped", "state": "off", "model": {"model_alias": "qwen", "model_label": "Qwen"}}
        self.plugin._run = self.run_tool
        self.plugin.CTX = types.SimpleNamespace(ask_choice=lambda q, c: self.asked.append((q, c)) or self.pick)
        for name, new in (("_config", lambda: self.cfg), ("_api", self.api), ("_effort_name", lambda *a: ""),
                          ("_point", lambda *a: self.fail("asked the model"))):
            patch = mock.patch.object(self.mod, name, new)
            patch.start()
            self.addCleanup(patch.stop)

    def run_tool(self, *args):
        with redirect_stdout(io.StringIO()) as out:
            try:
                rc = self.mod.main(list(args))
            except self.mod.Fail as f:
                rc = f.code
                print(f.msg)
        return rc, out.getvalue().strip()

    def api(self, _cfg, method, path, body=None, timeout=60):
        if path == "/status":
            return 200, self.status
        if path == "/models":
            return 200, {"models": [{"name": "q", "label": "Qwen", "state": "running"},
                                    {"name": "g", "label": "Gemma", "state": "downloaded"}]}
        self.sent.append((path, body))
        return self.server(body) if callable(self.server) else self.server

    def test_off_and_on(self):
        self.server = (200, {"on": False, "changed": True, "state": "off", "label": "Qwen"})
        self.assertEqual(self.plugin._local("off"), "Local model is off. The GPU is free.\nTurn it on again with /local on.")
        self.server = (200, {"on": False, "changed": False, "state": "off", "label": "Qwen"})
        self.assertEqual(self.plugin._local("off"), "Local model is already off.\nTurn it on again with /local on.")
        self.server = (200, {"on": True, "changed": True, "state": "loading", "label": "Qwen"})
        self.assertEqual(self.plugin._local("ON"), "Local model is on: Qwen.\nIt is loading now. "
                                                   "/local status shows when it is ready.")
        self.server = (200, {"on": True, "changed": False, "state": "on", "label": "Qwen"})
        self.assertEqual(self.plugin._local("on"), "Local model is already on: Qwen.")
        self.assertEqual([b for _, b in self.sent], [{"on": False, "now": False}] * 2 + [{"on": True}] * 2)

    def test_off_without_a_fallback_says_so(self):
        self.cfg, self.server = {}, (200, {"on": False, "changed": True})
        self.assertIn("There is no fallback model", self.plugin._local("off"))

    def test_off_during_a_reply_asks_first(self):
        self.server = lambda body: (200, {"on": False, "changed": True}) if body["now"] else \
            (409, {"error": "answering", "sure": True})
        question = "The local model is still answering. Turning it off now cuts that reply."
        self.assertEqual(self.plugin._local("off"), question + "\nTo turn it off anyway: /local off now")  # no buttons
        self.assertEqual(self.asked[0][0], question)
        self.pick = "no"
        self.assertEqual(self.plugin._local("off"), "Nothing changed. The local model stays on.")
        self.assertNotIn(True, [b["now"] for _, b in self.sent])
        self.pick = "now"
        self.assertTrue(self.plugin._local("off").startswith("Local model is off."))
        self.assertTrue(self.plugin._local("off now").startswith("Local model is off."))
        self.server = (409, {"error": "answering", "sure": False})
        self.pick = None
        self.assertIn("may still be answering", self.plugin._local("off"))

    def test_an_older_vm_service_says_to_update(self):
        self.server = (404, {"error": "not found"})
        for word in ("on", "off"):
            self.assertIn("run setup-hermes.sh > Update", self.plugin._local(word))

    def test_a_switch_in_progress_or_a_failure_is_said(self):
        self.server = (409, {"error": "busy"})
        self.assertIn("A switch is already running", self.plugin._local("off"))
        self.server = (500, {"error": "did not stop"})
        self.assertIn("did not stop", self.plugin._local("off"))
        self.assertIn("did not start", self.plugin._local("on"))

    def test_status(self):
        self.assertEqual(self.plugin._local("status"), "Local model is off: Qwen.\nTurn it on again with /local on.")
        del self.status["state"]  # an older VM service
        self.assertIn("Local model is off: Qwen.", self.plugin._local("status"))
        self.status.update(server="running", state="loading")
        self.assertEqual(self.plugin._local("status"), "Local model is on: Qwen. It is still loading.")
        self.status.update(server="stopped", state="failed")
        self.assertIn("did not start: Qwen. Another app may be using the GPU.", self.plugin._local("status"))

    def test_the_list_offers_every_model_while_it_is_off(self):
        self.assertIn("1. Qwen\n2. Gemma", self.plugin._local("list"))
        self.assertEqual([c["label"] for c in self.asked[0][1]], ["Qwen", "Gemma", "Cancel"])

    def test_alone_it_shows_its_commands_and_asks_nothing(self):
        self.plugin._run = lambda *a: self.fail("ran " + " ".join(a))
        for word in ("", "  ", "help", "?"):
            self.assertEqual(self.plugin._local(word), "u")
        self.assertEqual(self.asked, [])
        lines = [ln for ln in self.mod._help_usage().splitlines() if ln.startswith("/local")]
        self.assertEqual(lines, ["/local <action> <item>", "/local list", "/local <number>", "/local on", "/local off",
                                 "/local status", "/local add", "/local fix"])

    def test_picking_a_model_turns_it_on(self):
        self.server = (200, {"running": True, "on": True, "changed": True, "label": "Qwen"})
        self.assertIn("Local model is on: Qwen.", self.plugin._local("1"))
        self.server = (202, {"started": True, "downloaded": True, "was_off": True})
        self.assertIn("Switching to Gemma. This turns the local model on again.", self.plugin._local("2"))


class GuardCase(TempCase):
    """The guard as install writes it, with its folder, Hermes' settings and the GPU VM replaced."""

    def setUp(self):
        super().setUp()
        self.mod = load_py("apps/hermes-models.py")
        self.drop = self.tmp / "drop"
        self.drop.mkdir()
        self.home = self.tmp / "home"
        (self.home / "cache" / "images").mkdir(parents=True)
        self.write("outside/secret.txt", "x")
        self.cfg = {"providers": {"local": {"base_url": BASE}},
                    "model": {"default": "claude-x", "provider": "anthropic"}}
        fake = types.ModuleType("hermes_cli.config")
        fake.load_config = self.load_config
        env = {"HERMES_HOME": str(self.home), "LLAMA_API_KEY": "k"}
        for patch in (mock.patch.dict(sys.modules, {"hermes_cli": types.ModuleType("hermes_cli"),
                                                    "hermes_cli.config": fake}),
                      mock.patch.dict(os.environ, env)):
            patch.start()
            self.addCleanup(patch.stop)
        self.g = types.ModuleType("guard")
        source = self.mod._guard_py().replace(self.mod.DROP_DIR, str(self.drop))
        exec(compile(source, "guard", "exec"), self.g.__dict__)
        self.loaded, self.asked = None, 0  # None: the VM does not answer
        patch = mock.patch.object(self.g.urllib.request, "urlopen", self.urlopen)
        patch.start()
        self.addCleanup(patch.stop)
        logging.disable(logging.CRITICAL)
        self.addCleanup(logging.disable, logging.NOTSET)

    def load_config(self):
        if isinstance(self.cfg, Exception):
            raise self.cfg
        return self.cfg

    def urlopen(self, req, timeout=None):
        self.asked += 1
        if self.loaded is None:
            raise OSError("no route")
        return io.BytesIO(json.dumps({"data": [{"id": self.loaded}]}).encode())

    def note(self, who, sid="s"):
        self.g._note_model(session_id=sid, **who)

    def runs(self, tool, args=None, sid="s"):
        """True when the guard lets the call through."""
        got = self.g._guard(tool_name=tool, args=args or {}, session_id=sid)
        if got is not None:
            self.assertEqual(got["action"], "block")
            self.assertTrue(got["message"])
        return got is None


class PathLimit(GuardCase):
    """An uncensored model reaches the web and its one folder, by no other path or tool."""

    def setUp(self):
        super().setUp()
        self.note({"model": "x-uncensored", "provider": "openrouter", "base_url": "https://openrouter.ai/api/v1"})
        self.inside = str(self.write("drop/a.txt", "a"))
        self.secret = str(self.tmp / "outside" / "secret.txt")
        os.symlink(self.secret, self.drop / "link.txt")
        os.symlink(self.tmp / "outside", self.drop / "linkdir")

    def bad_paths(self):
        d = str(self.drop)
        return (self.secret, "/etc/passwd", "/", d + "/../outside/secret.txt", d + "/none/../../outside/secret.txt",
                d + "x/f", d + "/link.txt", d + "/linkdir", d + "/linkdir/new.txt", d.upper() + "/a.txt",
                "~/x", "a.txt", "./a.txt", "../outside/secret.txt", " " + self.inside, "file://" + self.inside, "",
                None, [self.inside], {"path": self.inside}, 7, True, "/x\0", self.inside + "\0", "/x\ud800")

    def test_files_in_the_folder_are_read_and_written(self):
        for path in (self.inside, str(self.drop), str(self.drop / "new" / "b.txt"), str(self.drop) + "/new/../b.txt"):
            with self.subTest(path):
                self.assertTrue(self.runs("read_file", {"path": path}))
                self.assertTrue(self.runs("search_files", {"path": path, "pattern": "x"}))
                self.assertTrue(self.runs("write_file", {"path": path, "content": "x"}))
                self.assertTrue(self.runs("patch", {"path": path, "old_string": "a", "new_string": "b"}))

    def test_no_path_leaves_the_folder(self):
        for path in self.bad_paths():
            with self.subTest(repr(path)):
                self.assertFalse(self.runs("read_file", {"path": path}))
                self.assertFalse(self.runs("search_files", {"path": path, "pattern": "x"}))
                self.assertFalse(self.runs("write_file", {"path": path, "content": "x"}))
                self.assertFalse(self.runs("patch", {"path": path, "old_string": "a", "new_string": "b"}))

    def test_no_path_at_all_is_blocked(self):
        for tool in ("read_file", "search_files", "write_file", "patch"):
            for args in ({}, None, [], "x", {"pattern": "x"}):
                with self.subTest(tool=tool, args=args):
                    self.assertFalse(self.runs(tool, args))

    def test_a_patch_body_is_blocked(self):
        ok = {"path": self.inside, "old_string": "a", "new_string": "b"}
        self.assertTrue(self.runs("patch", {**ok, "mode": "replace", "replace_all": True}))
        body = "*** Begin Patch\n*** Delete File: /etc/passwd\n*** End Patch"
        for args in ({"patch": body}, {"mode": "patch", "patch": body}, {**ok, "patch": body}, {**ok, "mode": "patch"},
                     {**ok, "patch": [body]}):
            with self.subTest(args=args):
                self.assertFalse(self.runs("patch", args))

    def test_an_unknown_argument_or_another_machine_is_blocked(self):
        ok = {"path": self.inside, "content": "x"}
        for extra in ({"file_path": "/etc/passwd"}, {"device": "mac"}, {"cross_profile": True}, {"paths": ["/etc/x"]}):
            with self.subTest(extra=extra):
                self.assertFalse(self.runs("write_file", {**ok, **extra}))
        self.assertTrue(self.runs("read_file", {"path": self.inside, "device": "agent"}))
        self.assertFalse(self.runs("read_file", {"path": self.inside, "device": "mac"}))

    def test_only_named_tools_run(self):
        for tool in ("web_search", "web_extract", "clarify", "todo"):
            self.assertTrue(self.runs(tool, {"query": "x"}), tool)
        for tool in ("terminal", "execute_code", "delegate_task", "browser_navigate", "send_message", "memory",
                     "session_search", "skill_view", "process", "delete_file", "Read_File", "read_file ", "web_searches",
                     "mcp__mail__send", "", None):
            with self.subTest(repr(tool)):
                self.assertFalse(self.runs(tool, {"path": self.inside}))

    def test_images_come_from_the_web_the_chat_or_the_folder(self):
        cache = self.home / "cache" / "images"
        for src in ("https://example.com/a.png", "HTTP://example.com/a.png", "data:image/png;base64,AA", str(cache / "a.png"),
                    "file://" + str(cache / "a.png"), str(self.home / "cache/documents/native-inputs/a.png"), self.inside):
            with self.subTest(src):
                self.assertTrue(self.runs("vision_analyze", {"image_url": src}))
        for src in ("/etc/passwd", "file:///etc/passwd", "ftp://example.com/a", str(cache) + "/../../.env",
                    str(cache) + "x/a.png", str(self.drop / "link.txt"), "a.png", "/x\0", "file:///x\0", "/x\ud800",
                    ["https://example.com/a.png"], None):
            with self.subTest(repr(src)):
                self.assertFalse(self.runs("vision_analyze", {"image_url": src}))


class WhichModel(GuardCase):
    """Which sessions the limits hold for, also when the GPU VM is off."""

    def test_names(self):
        for name in NAMED:
            with self.subTest(name):
                self.note({"model": name, "provider": "openrouter"})
                self.assertFalse(self.runs("terminal"))
                self.assertTrue(self.mod._note({"name": "m", "label": name}))
        for name in NORMAL:
            with self.subTest(name):
                self.note({"model": name, "provider": "openrouter"})
                self.assertTrue(self.runs("terminal"))

    def test_the_uncensored_shortcut_is_limited(self):
        name = Script("apps/hermes-llm.sh").var("VENICE_FREE").split("=", 1)[1].split("#")[0].strip().strip('"')
        self.note({"model": name, "provider": "custom:venice", "base_url": "https://api.venice.ai/api/v1"})
        self.assertFalse(self.runs("terminal"))

    def test_the_vm_script_marks_the_same_names(self):
        vm = Script("apps/setup-llama.sh")
        text = vm.var("UNCENSORED_RE").split("=", 1)[1].strip().strip("'\"")
        self.assertEqual(text, self.mod.UNCENSORED)
        code = ('IFS=; while read -r n; do if [[ "${n,,}" =~ $UNCENSORED_RE ]]; then echo 1; else echo 0; fi; done')
        r = vm.run(code, vars=("UNCENSORED_RE",), stdin="\n".join(NAMED + NORMAL) + "\n")
        self.assertEqual(r.out.split(), ["1"] * len(NAMED) + ["0"] * len(NORMAL), r)

    def test_a_cloud_model_keeps_every_tool_while_the_vm_is_off(self):
        self.note(CLOUD)
        for tool in ("terminal", "send_message", "browser_navigate"):
            self.assertTrue(self.runs(tool))
        self.assertTrue(self.runs("write_file", {"path": "/etc/x", "content": "x"}))
        self.assertTrue(self.runs("terminal", sid="never-seen"))  # judged by the default, a cloud model
        self.assertEqual(self.asked, 0, "a cloud session must not wait for the GPU VM")

    def test_the_fallback_keeps_every_tool_when_the_local_model_is_the_default(self):
        self.cfg["model"] = {"default": "qwen3-30b", "provider": "local"}
        self.note(LOCAL)  # the try that fails
        self.note(CLOUD)  # then the fallback answers
        self.assertTrue(self.runs("terminal"))
        self.assertEqual(self.asked, 0)

    def test_a_normal_local_model_keeps_every_tool(self):
        self.loaded = "qwen3-30b"
        self.note(LOCAL)
        self.assertTrue(self.runs("terminal"))
        self.assertTrue(self.runs("send_message"))
        self.assertEqual(self.asked, 1, "one question to the VM serves the calls that follow")

    def test_an_old_name_does_not_hide_the_uncensored_model_the_vm_runs(self):
        self.loaded = "x-abliterated"
        for who in (LOCAL, {**LOCAL, "provider": "custom"}):
            self.note(who)
            self.assertFalse(self.runs("terminal"))

    def test_a_local_session_is_limited_while_the_vm_does_not_say_what_it_runs(self):
        self.note(LOCAL)
        self.assertFalse(self.runs("terminal"))
        self.assertTrue(self.runs("web_search"))
        self.assertTrue(self.runs("read_file", {"path": str(self.drop / "a")}))
        self.loaded = "qwen3-30b"
        self.g._LOADED["failed"] -= 5  # a moment later
        self.assertTrue(self.runs("terminal"))

    def test_an_old_answer_does_not_count_once_the_vm_is_silent(self):
        self.loaded = "qwen3-30b"
        self.note(LOCAL)
        self.assertTrue(self.runs("terminal"))
        self.loaded = None
        self.g._LOADED["at"] -= 60
        self.assertFalse(self.runs("terminal"))

    def test_an_answer_without_a_model_is_no_answer(self):
        self.loaded = ""
        self.note(LOCAL)
        self.assertFalse(self.runs("terminal"))

    def test_two_sessions_at_once_both_wait_for_the_answer(self):
        self.loaded = "x-uncensored"
        asked, answer = threading.Event(), threading.Event()
        quick = self.urlopen

        def slow(req, timeout=None):
            asked.set()
            answer.wait(5)
            return quick(req)

        got = {}
        self.note(LOCAL, "a")
        self.note(LOCAL, "b")
        with mock.patch.object(self.g.urllib.request, "urlopen", slow):
            first = threading.Thread(target=lambda: got.update(a=self.runs("terminal", sid="a")))
            first.start()
            asked.wait(5)
            second = threading.Thread(target=lambda: got.update(b=self.runs("terminal", sid="b")))
            second.start()
            second.join(0.2)
            answer.set()
            first.join(5)
            second.join(5)
        self.assertEqual(got, {"a": False, "b": False})
        self.assertEqual(self.asked, 1)

    def test_an_active_session_is_remembered_among_many(self):
        self.note({"model": "x-uncensored", "provider": "openrouter"})
        for i in range(700):
            self.note(CLOUD, f"a{i}")
        self.note({"model": "x-uncensored", "provider": "openrouter"})
        for i in range(700):
            self.note(CLOUD, f"b{i}")
        self.assertFalse(self.runs("terminal"))
        self.assertLessEqual(len(self.g._SESSIONS), 1000)

    def test_a_mixture_of_agents_is_judged_by_the_model_that_calls_the_tools(self):
        slot = {"aggregator": {"provider": "openrouter", "model": "x-abliterated"}}
        self.cfg["moa"] = {"default_preset": "two", "presets": {"one": slot, "two": {"aggregator": {
            "provider": "anthropic", "model": "claude-x"}}, "three": {"aggregator": {"provider": "local", "model": "qwen"}}}}
        for preset, runs in (("one", False), ("two", True), ("three", False)):
            with self.subTest(preset):
                self.note({"model": preset, "provider": "moa"})
                self.assertEqual(self.runs("terminal"), runs)
        self.loaded = "qwen3-30b"
        self.g._LOADED["failed"] -= 5
        self.assertTrue(self.runs("terminal"))

    def test_odd_settings_do_not_break_or_open_it(self):
        for cfg in ({"providers": "bad", "model": ["bad"]}, {"providers": {"local": "bad"}, "model": None},
                    {"providers": {"local": {"base_url": 7}}, "moa": "bad"}):
            with self.subTest(cfg=cfg):
                self.cfg = cfg
                self.note(CLOUD)
                self.assertTrue(self.runs("terminal"))
                self.note(LOCAL)
                self.assertFalse(self.runs("terminal"))
        self.cfg = {"model": "x-uncensored"}
        self.assertFalse(self.runs("terminal", sid="never-seen"))

    def test_unreadable_settings_limit_only_what_could_be_the_local_model(self):
        self.cfg = OSError("gone")
        self.note(CLOUD)
        self.assertTrue(self.runs("terminal"))
        self.note({**LOCAL, "provider": "custom"})
        self.assertFalse(self.runs("terminal"))
        self.assertFalse(self.runs("terminal", sid="never-seen"))

    def test_a_failure_inside_the_guard_blocks(self):
        for name in ("_uncensored", "_allowed"):
            with self.subTest(name), mock.patch.object(self.g, name, side_effect=RuntimeError):
                self.note({"model": "x-uncensored", "provider": "openrouter"})
                self.assertFalse(self.runs("terminal"))


class GuardState(TempCase):
    """hermes-models guard: on, waiting, off."""

    def setUp(self):
        super().setUp()
        self.mod = load_py("apps/hermes-models.py")
        self.enabled = [self.mod.GUARD]
        self.started = None
        for patch in (mock.patch.object(self.mod, "HOME", str(self.tmp)),
                      mock.patch.object(self.mod, "_config", lambda: {"plugins": {"enabled": self.enabled}})):
            patch.start()
            self.addCleanup(patch.stop)

    def state(self):
        out = io.StringIO()
        with redirect_stdout(out):
            rc = self.mod.cmd_guard([])
        self.assertEqual(rc, 0 if out.getvalue().strip() == "on" else 1)
        return out.getvalue().strip()

    def test_states(self):
        self.assertEqual(self.state(), "off")
        plugin = self.write("plugins/uncensored-guard/__init__.py", self.mod._guard_py())
        with mock.patch.object(self.mod, "_gateway_started", lambda: self.started):
            self.assertEqual(self.state(), "waiting")
            loaded = types.ModuleType("guard")
            loaded.__file__ = str(plugin)
            with mock.patch.dict(os.environ, {"HERMES_HOME": str(self.tmp)}):
                exec(compile(plugin.read_text(), str(plugin), "exec"), loaded.__dict__)
                hooks = []
                loaded.register(types.SimpleNamespace(register_hook=lambda name, _f: hooks.append(name)))
            self.assertEqual(sorted(hooks), ["pre_api_request", "pre_tool_call"])
            self.assertEqual(self.state(), "on")
            # another Hermes process loaded the new rules; the gateway has run since before they were written
            self.started = os.path.getmtime(plugin) - 600
            self.assertEqual(self.state(), "waiting")
            self.started = os.path.getmtime(plugin) + 5
            self.assertEqual(self.state(), "on")
            self.enabled = []
            self.assertEqual(self.state(), "off")

    def test_finds_when_the_gateway_started(self):
        p = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(30)", "/x/hermes", "gateway", "run"])
        try:
            end = time.time() + 5
            while self.mod._gateway_started() is None and time.time() < end:  # its command line shows a moment later
                time.sleep(0.01)
            self.assertAlmostEqual(self.mod._gateway_started() or 0, time.time(), delta=10)
        finally:
            p.kill()
            p.wait()


class Watch(TempCase):
    """The message and settings at the end of a /local switch."""

    def setUp(self):
        super().setUp()
        self.mod = load_py("apps/hermes-models.py")
        self.pointed, self.rounds = [], []
        done = (200, {"rc": 0, "server": "running", "model": {"model_alias": "qwen", "model_label": "Qwen"}})
        self.answers = [done]
        for name, new in (("_config", lambda: {}), ("_api", self.api), ("_hermes_cli", lambda: "hermes"),
                          ("_point", lambda cfg, st: self.pointed.append(st["model"]["model_alias"]) or ""),
                          ("_effort_name", lambda cfg, model: "")):
            patch = mock.patch.object(self.mod, name, new)
            patch.start()
            self.addCleanup(patch.stop)
        patch = mock.patch.object(self.mod.time, "sleep", lambda s: None)
        patch.start()
        self.addCleanup(patch.stop)

    def api(self, *_a, **_kw):
        got = self.answers.pop(0) if len(self.answers) > 1 else self.answers[0]
        if isinstance(got, Exception):
            raise got
        return got

    def test_a_message_that_cannot_be_sent_does_not_stop_it(self):
        slow = subprocess.TimeoutExpired("hermes", 120)
        with mock.patch.object(self.mod.subprocess, "run", side_effect=slow):
            self.assertEqual(self.mod.cmd_watch(["--to", "telegram:1"]), 0)
        self.assertEqual(self.pointed, ["qwen"])

    def test_a_garbled_answer_is_tried_again(self):
        self.answers.insert(0, ValueError("half a reply"))
        with mock.patch.object(self.mod, "_send"):
            self.assertEqual(self.mod.cmd_watch(["--to", "telegram:1"]), 0)
        self.assertEqual(self.pointed, ["qwen"])

    def test_it_gives_up_when_the_vm_stays_silent(self):
        self.answers = [self.mod.Fail("off", 3)]
        with mock.patch.object(self.mod, "_send") as send:
            self.assertEqual(self.mod.cmd_watch(["--to", "telegram:1"]), 3)
        self.assertEqual(send.call_count, 1)

    def test_a_setting_that_hangs_is_a_plain_failure(self):
        slow = subprocess.TimeoutExpired("hermes", 60)
        with mock.patch.object(self.mod.subprocess, "run", side_effect=slow), self.assertRaises(self.mod.Fail):
            self.mod._set({}, "a.b", "c")


class OnDemand(unittest.TestCase):
    """/local and /local status with a model that leaves the GPU when idle."""

    def status(self, **model):
        mod = load_py("apps/hermes-models.py")
        st = {"rc": None, "server": "running", "model": {"model_alias": "qwen", "model_label": "Qwen", **model}}
        pointed = []
        with mock.patch.object(mod, "_config", lambda: {}), mock.patch.object(mod, "_api", lambda *a, **k: (200, st)), \
                mock.patch.object(mod, "_effort_name", lambda *a: ""), \
                mock.patch.object(mod, "_point", lambda *a: pointed.append(1)), \
                redirect_stdout(io.StringIO()) as out:
            self.assertEqual(mod.cmd_status([]), 0)
        return out.getvalue(), bool(pointed)

    def test_a_model_off_the_gpu_is_ready_and_stays_off(self):
        out, pointed = self.status(on_demand=True, asleep=True)
        self.assertIn("Ready: Qwen. It loads on the GPU with your next message", out)
        self.assertFalse(pointed)  # pointing Hermes at it sends a request, which would load it

    def test_a_loaded_model(self):
        out, pointed = self.status(on_demand=True, asleep=False)
        self.assertIn("Loaded now: Qwen", out)
        self.assertIn("on the GPU only when used", out)
        self.assertTrue(pointed)

    def test_an_older_vm_service_says_nothing_about_it(self):
        out, _ = self.status()
        self.assertIn("Loaded now: Qwen", out)
        self.assertNotIn("only when used", out)


class AiFix(unittest.TestCase):
    def setUp(self):
        self.mod = load_py("apps/hermes-models.py")

    def ask(self, style, reply):
        sent = []

        def urlopen(req, timeout=None):
            sent.append(json.loads(req.data))
            return io.BytesIO(json.dumps(reply).encode())

        with mock.patch.object(self.mod.urllib.request, "urlopen", urlopen):
            return self.mod._ask_model(("p", "m", "https://example.com", "k", style), "s", "u"), sent[0]

    def test_an_answer_cut_off_while_thinking_says_so(self):
        for style, reply in (("openai-new", {"choices": [{"message": {"content": ""}, "finish_reason": "length"}]}),
                             ("openai", {"choices": [{"message": {"content": None}, "finish_reason": "length"}]}),
                             ("anthropic", {"content": [], "stop_reason": "max_tokens"})):
            with self.subTest(style), self.assertRaises(self.mod.Fail):
                self.ask(style, reply)

    def test_a_reasoning_model_gets_room_to_think(self):
        text = '{"cause": "x"}'
        for style, key in (("openai-new", "max_completion_tokens"), ("openai", "max_tokens")):
            got, sent = self.ask(style, {"choices": [{"message": {"content": text}, "finish_reason": "stop"}]})
            self.assertEqual(got, text)
            self.assertGreaterEqual(sent[key], 2000)
        got, sent = self.ask("anthropic", {"content": [{"type": "text", "text": text}], "stop_reason": "end_turn"})
        self.assertEqual(got, text)

    def test_flags_from_a_model_are_checked(self):
        for flags in ("-ngl 99", "-ot blk.[0-9]=CPU", "--jinja"):
            self.assertTrue(self.mod._flags_ok(flags), flags)
        for flags in ("--port 1", "--jinja;rm", "$(x)", "-ngl '9'", "-ngl *", "", None, "-ngl " + "9" * 300, "--host 0.0.0.0"):
            self.assertFalse(self.mod._flags_ok(flags), flags)

    def test_both_scripts_allow_the_same_flags(self):
        text = Script("apps/setup-llama.sh").var("EXTRA_FLAGS").split("=", 1)[1].strip().strip('"')
        self.assertEqual(set(text.split()), self.mod.EXTRA_FLAGS)


class Picking(unittest.TestCase):
    def setUp(self):
        self.mod = load_py("apps/hermes-models.py")

    def test_a_model_is_picked_by_number_name_or_part(self):
        rows = [{"name": "qwen-a", "label": "Qwen A"}, {"name": "qwen-b", "label": "Qwen B"}]
        for want, name in (("1", "qwen-a"), ("qwen-b", "qwen-b"), ("Qwen A", "qwen-a"), ("en-b", "qwen-b"),
                           ("qwen", None), ("0", None), ("3", None), ("", None)):
            with self.subTest(want):
                got = self.mod._pick(rows, want)
                self.assertEqual(got and got["name"], name)

    def test_a_repo_is_read_from_a_name_or_link(self):
        for text in ("a/b", " a/b/ ", "https://huggingface.co/a/b", "https://huggingface.co/a/b/tree/main",
                     "https://huggingface.co/a/b/blob/main/x.gguf"):
            self.assertEqual(self.mod._repo(text), "a/b")
        for text in ("a", "a b/c", "a/b;c", ""):
            with self.assertRaises(self.mod.Fail):
                self.mod._repo(text)


# The owner's Gmail job as Hermes wrote it, cut down to the parts mail-job looks at
GMAIL_JOB = r'''"""Daily Gmail action items.

The local Pico model is asked ONE thing per email, through its HTTP API with a JSON schema that
the server enforces: is this actionable. If Pico can't be reached, the same question goes to Hermes'
fallback model (config.yaml fallback_providers). Everything else is code: which mail to look at.
"""
import json
import os
import re
import time
import urllib.error
import urllib.request
from datetime import date
from pathlib import Path

HOME = Path(os.environ.get("HERMES_HOME", "/opt/data"))
LOG = []


def log(msg):
    LOG.append(msg)


SCHEMA = {
    "type": "object",
    "properties": {
        "actionable": {"type": "boolean"},
        "title": {"type": "string", "maxLength": 70},
        "due_month_day": {"type": ["string", "null"], "pattern": "^[0-9]{2}-[0-9]{2}$"},
    },
    "required": ["actionable", "title", "due_month_day"],
}

RULES = """Sort one email."""


# Hermes' known hosted providers: base URL and the .env name of their key.
PROVIDERS = {"openrouter": ("https://openrouter.ai/api/v1", "OPENROUTER_API_KEY")}
PATTERNS = {k: re.compile(SCHEMA["properties"][k]["pattern"]) for k in ("due_month_day",)}


def env_key(name):
    for line in (HOME / ".env").read_text(encoding="utf-8").splitlines():
        if line.startswith(name + "="):
            return line.split("=", 1)[1]
    return ""


def llm_configs():
    """Models to ask, in order: the local one, then Hermes' fallback model(s) from config.yaml."""
    import yaml
    cfg = yaml.safe_load((HOME / "config.yaml").read_text(encoding="utf-8")) or {}
    local = cfg["providers"]["local"]
    out = [{"label": "local", "base": local["base_url"], "key": env_key(local["key_env"]), "model": "q", "local": True}]
    for fb in cfg.get("fallback_providers") or []:
        b, k = PROVIDERS[fb["provider"]]
        out.append({"label": fb["model"], "base": b, "key": env_key(k), "model": fb["model"], "local": False})
    return out


def valid(out):
    return out if isinstance(out, dict) and isinstance(out.get("actionable"), bool) else None


def ask_model(m, msg, today):
    """Returns (answer, down)."""
    body = {"model": m["model"], "messages": [{"role": "user", "content": msg["body"]}]}
    req = urllib.request.Request(m["base"] + "/chat/completions", data=json.dumps(body).encode(),
                                 headers={"Authorization": f"Bearer {m['key']}"})
    with urllib.request.urlopen(req, timeout=180) as r:
        text = json.loads(r.read())["choices"][0]["message"]["content"] or ""
    return valid(json.loads(text)), False


def run(msgs):
    models, down, used = llm_configs(), set(), {}
    checked, failed = len(msgs), 0
    for msg in msgs:
        d = None
        for m in models:
            if m["label"] in down:
                continue
            d, is_down = ask_model(m, msg, date(2027, 1, 1))
            if is_down:
                down.add(m["label"])
            if d is not None:
                used[m["label"]] = used.get(m["label"], 0) + 1
                break
        if d is None:
            failed += 1

    names = "the local AI model" + (" or the fallback model" if len(models) > 1 else "")
    if failed and not checked - failed:
        return f"No answers from {names} ({failed} email(s) waiting)."
    hosted = sum(n for k, n in used.items() if k != "local")
    note = (f"The local AI model was unavailable, so the fallback model checked {hosted} email(s)."
            if hosted else "")
    return f"No new action items today. {note}" if note else ""

'''


class MailJob(TempCase):
    KEY = "ANTHROPIC_API_KEY=k1\nOPENROUTER_API_KEY=k2\nLLAMA_API_KEY=k3\n"

    def setUp(self):
        super().setUp()
        self.mod = load_py("apps/hermes-models.py")
        self.mod.HOME = str(self.tmp)
        (self.tmp / "scripts").mkdir()
        self.job = self.tmp / "scripts" / "gmail_action_items.py"
        (self.tmp / "config.yaml").write_text(json.dumps({
            "providers": {"local": {"base_url": BASE, "default_model": "q", "key_env": "LLAMA_API_KEY"}},
            "fallback_providers": [{"provider": "openrouter", "model": "deep"}]}))
        for patch in (mock.patch.dict(os.environ, {"HERMES_HOME": str(self.tmp)}),
                      mock.patch.dict(sys.modules, {"yaml": types.SimpleNamespace(safe_load=json.loads)})):
            patch.start()
            self.addCleanup(patch.stop)
        os.environ.pop("ANTHROPIC_API_KEY", None)

    def move(self, text=GMAIL_JOB, env=KEY):
        self.job.write_text(text)
        self.job.chmod(0o750)
        (self.tmp / ".env").write_text(env)
        out = io.StringIO()
        with redirect_stdout(out):
            self.assertEqual(self.mod.main(["mail-job"]), 0)
        return out.getvalue().strip()

    def run_job(self, *replies):
        """Runs the moved job on one mail; replies: a dict to answer with or an HTTP status, one per request."""
        job, sent, replies = types.ModuleType("job"), [], list(replies)
        exec(compile(self.job.read_text(), "job", "exec"), job.__dict__)

        def urlopen(req, timeout=None):
            sent.append((req.full_url, dict(req.header_items()), json.loads(req.data)))
            reply = replies.pop(0)
            if isinstance(reply, int):
                raise urllib.error.HTTPError(req.full_url, reply, "x", {}, None)
            return io.BytesIO(json.dumps(reply).encode())

        msg = {"id": "1", "from": "a", "subject": "b", "date": "c", "body": "pay me", "snippet": ""}
        with mock.patch.object(job.urllib.request, "urlopen", urlopen), mock.patch.object(job.time, "sleep"):
            return job.run([msg]), sent

    ANSWER = json.dumps({"actionable": False, "title": "", "due_month_day": None})
    CLOUD_SAYS = {"stop_reason": "end_turn", "content": [{"type": "thinking", "thinking": ""}, {"type": "text", "text": ANSWER}]}
    LOCAL_SAYS = {"choices": [{"message": {"content": ANSWER}}]}

    def test_the_job_asks_the_cloud_model_and_keeps_the_rest(self):
        self.assertEqual(self.move(), "moved")
        text = self.job.read_text()
        self.assertEqual(self.job.stat().st_mode & 0o777, 0o750)
        self.assertEqual((self.tmp / "scripts" / "gmail_action_items.py.bak").read_text(), GMAIL_JOB)
        for gone in ("fallback_providers", "openrouter", "Pico"):
            self.assertNotIn(gone, text)
        out, sent = self.run_job(self.CLOUD_SAYS)
        (url, headers, body), = sent
        self.assertEqual((out, url, headers["X-api-key"]), ("", "https://api.anthropic.com/v1/messages", "k1"))
        self.assertEqual(body["model"], self.mod.MAIL_MODELS[0])
        self.assertNotIn("temperature", body)
        self.assertNotRegex(json.dumps(body["output_config"]), "maxLength|pattern")
        self.assertIn("pay me", body["messages"][0]["content"])

    def test_mail_goes_to_the_next_cloud_model_then_the_local_one_and_nowhere_else(self):
        self.move()
        refused = {"stop_reason": "refusal", "content": []}
        out, sent = self.run_job(refused, 401, self.LOCAL_SAYS)
        self.assertEqual([s[2]["model"] for s in sent], [*self.mod.MAIL_MODELS, "q"])
        self.assertEqual(sent[2][0], BASE + "/chat/completions")
        self.assertIn("the local AI model checked 1 email", out)
        out, sent = self.run_job(401, 401, 401)
        self.assertIn("No answers from Claude or the local AI model (1 email", out)

    def test_a_busy_server_is_asked_again(self):
        self.move()
        out, sent = self.run_job(529, self.CLOUD_SAYS)
        self.assertEqual(([s[2]["model"] for s in sent], out), ([self.mod.MAIL_MODELS[0]] * 2, ""))

    def test_a_second_run_changes_nothing(self):
        self.move()
        text = self.job.read_text()
        self.assertEqual((self.move(text), self.job.read_text()), ("done", text))

    def test_no_job_no_key_or_another_script_is_left_alone(self):
        self.assertEqual(self.move(env="OPENROUTER_API_KEY=k\n"), "nokey")
        for text in (GMAIL_JOB.replace("def ask_model(m, msg, today)", "def ask_model(m, msg)"),
                     GMAIL_JOB.replace("checked {hosted}", "read {hosted}"), "print(1)\n", "def x(:\n"):
            self.assertEqual(self.move(text), "unknown")
            self.assertEqual(self.job.read_text(), text)
        self.job.unlink()
        with redirect_stdout(io.StringIO()) as out:
            self.mod.main(["mail-job"])
        self.assertEqual(out.getvalue(), "none\n")

    def test_it_asks_the_models_of_the_menu(self):
        llm = Script("apps/hermes-llm.sh")
        menu = tuple(llm.var(n).split("=", 1)[1].split("#")[0].strip().strip('"') for n in ("LLM_HAIKU", "LLM_SONNET"))
        self.assertEqual(self.mod.MAIL_MODELS, menu)


class DailyChat(unittest.IsolatedAsyncioTestCase):
    """The daily-chat plugin with a pretend gateway and a fixed clock."""

    def setUp(self):
        self.p = types.ModuleType("daily")
        exec(compile(load_py("apps/hermes-models.py").DAILY_PY, "daily", "exec"), self.p.__dict__)
        case = self

        class Clock(datetime):
            @classmethod
            def now(cls, tz=None):
                return case.now

        self.p.datetime = Clock
        self.now = datetime(2027, 1, 2, 8, 0)
        self.entry = types.SimpleNamespace(created_at=datetime(2027, 1, 1, 9, 0), updated_at=datetime(2027, 1, 1, 22, 0),
                                           active_turn_token=None)
        self.resets, self.allowed, self.error = [], True, None
        logging.disable(logging.CRITICAL)
        self.addCleanup(logging.disable, logging.NOTSET)

    def _is_user_authorized_for_source(self, _source):
        return self.allowed

    def _session_key_for_source(self, source):
        return source

    def lookup_by_session_key(self, key):
        return self.entry if key == "chat" else None

    async def _handle_reset_command(self, event):
        if self.error:
            raise self.error
        event.accept_interrupt()
        self.resets.append((event.source, event.get_command_args()))
        await asyncio.sleep(0)
        self.entry = types.SimpleNamespace(created_at=self.now, updated_at=self.now, active_turn_token=None)

    async def say(self, text="good morning", source="chat"):
        event = types.SimpleNamespace(source=source, get_command=lambda: text[1:] if text.startswith("/") else None)
        return await self.p._fresh(event=event, gateway=self, session_store=self, telemetry_schema_version=1)

    async def test_the_first_message_of_the_day_starts_a_fresh_chat_once(self):
        self.assertIsNone(await self.say())
        await self.say()
        self.assertEqual(self.resets, [("chat", "")])

    async def test_two_messages_at_once_start_one(self):
        await asyncio.gather(self.say(), self.say("and another"))
        self.assertEqual(len(self.resets), 1)

    async def test_the_same_day_goes_on(self):
        for self.now in (datetime(2027, 1, 1, 23, 30), datetime(2027, 1, 2, 3, 59)):
            await self.say()
        self.assertEqual(self.resets, [])

    async def test_a_talk_past_four_is_cut_after_a_pause(self):
        self.entry.updated_at = datetime(2027, 1, 2, 4, 10)
        self.now = datetime(2027, 1, 2, 4, 20)
        await self.say()
        self.assertEqual(self.resets, [])
        self.now = datetime(2027, 1, 2, 5, 10)
        await self.say()
        self.assertEqual(len(self.resets), 1)

    async def test_left_alone(self):
        await self.say("/status")
        await self.say(source="a new chat")
        self.entry.active_turn_token = "t"
        await self.say()
        self.entry.active_turn_token, self.allowed = None, False
        await self.say()
        self.assertEqual(self.resets, [])

    async def test_an_error_never_stops_the_message(self):
        self.error = AttributeError("renamed in a newer Hermes")
        self.assertIsNone(await self.say())


if __name__ == "__main__":
    unittest.main()
