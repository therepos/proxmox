#!/usr/bin/env python3
# Purpose: Tests for llama-remote.py: who may call it, what it keeps, and that one switch runs at a time
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_llama_remote.py
# =============================================================================

import io
import json
import socket
import struct
import threading
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from unittest import mock

from harness import TempCase, load_py

PRESETS = b"Good|Good one|running\nSmall|Small one|\nOld|Old one|downloaded\n$(x)|bad|\n"


class RemoteCase(TempCase):
    def setUp(self):
        super().setUp()
        self.m = load_py("apps/llama-remote.py")
        self.log = self.write("log")
        self.is_busy = False
        self.calls = []
        self.answers = {"presets": (0, PRESETS), "fits": (0, b"@@fit 24 64\nq/a-Q4.gguf|5|rec\n$(x).gguf|6|\n")}
        self.set(ENV_FILE=str(self.write("env", "LLAMA_API_KEY='secret'\nPORT='1'\n")), LOG=str(self.log),
                 STATE_DIR=str(self.tmp / "state"), busy=lambda: self.is_busy, llama=self.llama)

    def set(self, **values):
        for k, v in values.items():
            p = mock.patch.object(self.m, k, v)
            p.start()
            self.addCleanup(p.stop)

    def llama(self, *args, timeout=0):
        self.calls.append(args)
        return self.answers[args[0]]


class Kept(RemoteCase):
    def test_an_answer_is_kept(self):
        self.assertEqual(self.m.fits("o/n"), self.m.fits("o/n"))
        self.assertEqual(len(self.calls), 1)

    def test_no_model_files_is_asked_again(self):
        good, self.answers["fits"] = self.answers["fits"], (2, b"")
        self.assertIsNone(self.m.fits("o/n"))
        self.answers["fits"] = good
        self.assertEqual(self.m.fits("o/n")["files"], [{"file": "q/a-Q4.gguf", "gb": "5", "rec": True}])

    def test_nothing_fits_is_an_answer(self):
        self.answers["fits"] = (3, b"@@fit 24 64\n")
        self.assertEqual(self.m.fits("o/n"), {"gpu": "24", "ram": "64", "files": []})

    def test_a_failed_script_is_an_error_and_not_kept(self):
        for name, call in (("presets", self.m.models), ("fits", lambda: self.m.fits("o/n"))):
            with self.subTest(name):
                good, self.answers[name] = self.answers[name], (1, b"")
                with self.assertRaises(RuntimeError):
                    call()
                self.answers[name] = good
                self.assertTrue(call())

    def test_a_list_read_during_a_switch_is_not_kept(self):
        self.is_busy = True
        self.m.models()
        self.m.models()
        self.assertEqual(len(self.calls), 2)


class Web(RemoteCase):
    def setUp(self):
        super().setUp()
        self.srv = ThreadingHTTPServer(("127.0.0.1", 0), self.m.Handler)
        self.srv.daemon_threads = True
        threading.Thread(target=self.srv.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True).start()
        self.addCleanup(self.srv.server_close)
        self.addCleanup(self.srv.shutdown)
        self.started = []

        def start(args, extra=""):
            self.started.append((args, extra))
            self.log.write_text("Step 1/7")
            self.is_busy = True
            return True
        self.set(start_switch=start, _unit=lambda: ("active", 0), server_state=lambda: "on")
        self.turned = []
        self.set(turn=lambda on, now=False: self.turned.append((on, now)) or (200, {"on": on, "changed": True}))

    def call(self, path, body=None, key="secret"):
        req = urllib.request.Request(f"http://127.0.0.1:{self.srv.server_port}{path}",
                                     data=None if body is None else json.dumps(body).encode(),
                                     headers={"Authorization": f"Bearer {key}"} if key else {})
        try:
            with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(req, timeout=10) as r:
                return r.status, json.loads(r.read())
        except urllib.error.HTTPError as e:
            with e:
                return e.code, json.loads(e.read())

    def test_every_call_but_health_needs_the_key(self):
        self.assertEqual(self.call("/health", key="")[0], 200)
        for key in ("", "wrong", "s\xe9cret"):
            for path, body in (("/models", None), ("/diag", None), ("/switch", {"model": "Small"})):
                with self.subTest(path, key=key):
                    self.assertEqual(self.call(path, body, key)[0], 401)
        self.assertEqual(self.started, [])

    def test_no_saved_key_lets_nobody_in(self):
        self.write("env", "PORT='1'\n")
        self.assertEqual(self.call("/models", key="")[0], 401)

    def test_models(self):
        code, out = self.call("/models")
        self.assertEqual((code, [m["name"] for m in out["models"]]), (200, ["Good", "Small", "Old"]))

    def test_switch_answers(self):
        for body, code in (({"model": "Nope"}, 404), ({"model": "Good"}, 200), ({"repo": "o/n", "file": "b.gguf"}, 404),
                           ({"repo": "o/n", "file": "$(x).gguf"}, 400), ({"repo": "o;n", "file": "a.gguf"}, 400),
                           ({"model": "Small", "extra": "--a $(x)"}, 400), ([], 400)):
            with self.subTest(body):
                self.assertEqual(self.call("/switch", body)[0], code)
        self.assertEqual(self.started, [])

    def test_a_switch_starts(self):
        self.assertEqual(self.call("/switch", {"model": "Old"}), (202, {"started": True, "downloaded": True, "was_off": False}))
        self.is_busy = False
        self.assertEqual(self.call("/switch", {"repo": "o/n", "file": "q/a-Q4.gguf"})[0], 202)
        self.assertEqual(self.started, [("Old", ""), ("o/n q/a-Q4.gguf", "")])

    def test_two_at_once_start_one(self):
        both = threading.Barrier(2)

        def slow(*args, timeout=0):  # both requests pass the first busy check before either starts
            both.wait(5)
            return 0, PRESETS
        self.set(llama=slow)
        got = []
        threads = [threading.Thread(target=lambda n=n: got.append(self.call("/switch", {"model": n})[0]))
                   for n in ("Small", "Old")]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        self.assertEqual(sorted(got), [202, 409])
        self.assertEqual(len(self.started), 1)

    def test_server(self):
        for body in ({}, {"on": "yes"}, {"on": 1}, []):
            self.assertEqual(self.call("/server", body)[0], 400)
        self.assertEqual(self.call("/server", {"on": False}, key="wrong")[0], 401)
        self.assertEqual(self.turned, [])
        self.assertEqual(self.call("/server", {"on": False}), (200, {"on": False, "changed": True}))
        self.call("/server", {"on": False, "now": True})
        self.call("/server", {"on": True})
        self.assertEqual(self.turned, [(False, False), (False, True), (True, False)])

    def test_picking_the_model_in_use_turns_it_on(self):
        code, out = self.call("/switch", {"model": "Good"})
        self.assertEqual((code, out["running"], out["changed"], self.turned), (200, True, True, [(True, False)]))

    def test_a_switch_says_when_it_was_off(self):
        self.set(_unit=lambda: ("inactive", 0))
        self.assertIs(self.call("/switch", {"model": "Old"})[1]["was_off"], True)

    def test_a_silent_connection_is_closed(self):
        self.assertLessEqual(self.m.Handler.timeout or 9999, 60)
        with mock.patch.object(self.m.Handler, "timeout", 0.2), \
                socket.create_connection(("127.0.0.1", self.srv.server_port), timeout=5) as s:
            self.assertEqual(s.recv(1), b"")

    def test_a_negative_length_reads_nothing(self):
        with socket.create_connection(("127.0.0.1", self.srv.server_port), timeout=5) as s:
            s.sendall(b"POST /switch HTTP/1.0\r\nAuthorization: Bearer secret\r\nContent-Length: -1\r\n\r\n")
            self.assertIn(b" 404 ", s.recv(100))

    def test_diag_hides_the_key(self):
        self.log.write_text("key is secret\n")
        self.set(TUNE_LOG=str(self.tmp / "none"))
        with mock.patch.object(self.m.subprocess, "run", side_effect=OSError):
            code, out = self.call("/diag")
        self.assertEqual((code, out["switch_log"]), (200, "key is <key>"))


class Status(RemoteCase):
    def status(self, log, busy):
        self.log.write_bytes(log)
        self.is_busy = busy
        with mock.patch.object(self.m, "server_state", lambda: "on"):
            return self.m.status()

    def test_progress_of_a_running_download(self):
        s = self.status(b"\x1b[96mStep 3/7  Download\x1b[0m\n##  1.0%\r####  42.5%", True)
        self.assertEqual((s["step"], s["progress"], s["rc"]), ("Download", "42.5%", None))

    def test_result_after_it_ended(self):
        self.write("state/rc", "1\n")
        s = self.status(b"Step 3/7  Download\n[FAIL] No space\n", False)
        self.assertEqual((s["step"], s["progress"], s["rc"], s["last"]), ("", "", 1, "No space"))

    def test_on_demand(self):
        for choice, props, want in ((None, {"is_sleeping": True}, (False, False)), ("on", {"is_sleeping": True}, (True, True)),
                                    ("on", {"is_sleeping": False}, (True, False)), ("on", {}, (True, False)),
                                    ("on", TimeoutError(), (True, False))):
            with self.subTest(choice, props=props):
                self.write("env", "LLAMA_API_KEY='secret'\nPORT='1'\n" + (f"ON_DEMAND='{choice}'\n" if choice else ""))
                asked = []

                def answer(req, timeout=0, props=props, asked=asked):
                    asked.append(req.full_url)
                    if isinstance(props, Exception):
                        raise props
                    return io.BytesIO(json.dumps(props).encode())
                with mock.patch.object(self.m.urllib.request, "urlopen", answer):
                    m = self.status(b"", False)["model"]
                self.assertEqual((m["on_demand"], m["asleep"]), want)
                self.assertLessEqual(set(asked), {"http://127.0.0.1:1/props"})  # does not load the model


class OnOff(RemoteCase):
    """POST /server: the switch of the model server, with systemd and the server as stand-ins."""

    def setUp(self):
        super().setUp()
        self.active, self.restarts, self.after_stop, self.after_start = "active", 0, "inactive", "active"
        self.ran, self.asked, self.props = [], [], {}
        self.slots = [{"is_processing": False}]
        for name, new in (("subprocess.run", self.systemctl), ("urllib.request.urlopen", self.answer)):
            patch = mock.patch(name, new)
            patch.start()
            self.addCleanup(patch.stop)

    def systemctl(self, cmd, **_kw):
        if cmd[1] == "show":
            return mock.Mock(stdout=f"NRestarts={self.restarts}\nActiveState={self.active}\n")
        self.ran.append(" ".join(cmd[1:]))
        self.active = {"stop": self.after_stop, "start": self.after_start, "reset-failed": "inactive"}[cmd[1]]
        return mock.Mock(returncode=0)

    def answer(self, req, timeout=0):
        url = getattr(req, "full_url", req)
        self.asked.append(url.rsplit("/", 1)[1])
        got = {"slots": self.slots, "props": self.props, "health": {}}[self.asked[-1]]
        if isinstance(got, Exception):
            raise got
        return io.BytesIO(json.dumps(got).encode())

    def test_off_and_on(self):
        code, out = self.m.turn(False)
        self.assertEqual((code, out["on"], out["changed"], self.m.server_state()), (200, False, True, "off"))
        self.assertEqual(self.m.turn(False)[1]["changed"], False)
        code, out = self.m.turn(True)
        self.assertEqual((code, out["on"], out["changed"], out["state"]), (200, True, True, "loading"))
        self.assertEqual(self.m.turn(True)[1]["changed"], False)
        self.assertEqual(self.ran, ["stop llama", "start llama"])

    def test_a_reply_is_not_cut_without_a_yes(self):
        for slots, sure in (([{"is_processing": True}], True), (TimeoutError(), False),
                            (urllib.error.HTTPError("u", 501, "no slots", {}, None), False)):
            with self.subTest(slots):
                self.slots = slots
                self.assertEqual(self.m.turn(False), (409, {"error": "answering", "sure": sure}))
                self.assertEqual(self.ran, [])
        self.assertEqual(self.m.turn(False, now=True)[0], 200)
        self.assertEqual(self.ran, ["stop llama"])

    def test_a_model_that_still_loads_has_no_reply_to_cut(self):
        for slots in (urllib.error.HTTPError("u", 503, "loading", {}, None), urllib.error.URLError(ConnectionRefusedError())):
            with self.subTest(slots):
                self.active, self.slots = "active", slots
                self.assertEqual(self.m.turn(False)[0], 200)

    def test_a_sleeping_model_is_not_loaded_to_ask(self):
        self.write("env", "LLAMA_API_KEY='secret'\nON_DEMAND='on'\n")
        self.props = {"is_sleeping": True}
        self.assertEqual(self.m.turn(False)[0], 200)
        self.assertEqual(self.asked, ["props"])

    def test_a_server_that_had_to_be_killed_reads_as_off(self):
        self.after_stop = "failed"
        self.assertEqual(self.m.turn(False)[0], 200)
        self.assertEqual(self.m.server_state(), "off")

    def test_failures_are_not_reported_as_done(self):
        self.after_stop = "active"
        self.assertEqual(self.m.turn(False)[0], 500)
        self.active, self.after_start = "inactive", "failed"
        self.assertEqual(self.m.turn(True)[0], 500)

    def test_nothing_changes_during_a_switch(self):
        self.is_busy = True
        for on in (True, False):
            self.assertEqual(self.m.turn(on, now=True), (409, {"error": "busy"}))
        self.assertEqual(self.ran, [])

    def test_states(self):
        down = urllib.error.HTTPError("u", 503, "loading", {}, None)
        for active, restarts, health, want in (
                ("active", 0, None, "on"), ("active", 3, None, "on"), ("active", 0, down, "loading"),
                ("active", 3, down, "failed"), ("activating", 3, down, "failed"), ("failed", 0, down, "failed"),
                ("inactive", 0, down, "off")):
            with self.subTest(active, restarts=restarts, health=health):
                self.active, self.restarts = active, restarts
                with mock.patch("urllib.request.urlopen", side_effect=health or (lambda *a, **k: io.BytesIO(b"{}"))):
                    self.assertEqual(self.m.server_state(), want)


class Layers(RemoteCase):
    def gguf(self, *pairs, magic=b"GGUF"):
        def s(t):
            return struct.pack("<Q", len(t)) + t
        data = magic + struct.pack("<IQQ", 3, 0, len(pairs))
        for key, kind, value in pairs:
            data += s(key) + struct.pack("<I", kind) + value
        f = self.tmp / f"m{len(data)}.gguf"
        f.write_bytes(data)
        return str(f)

    def test_layers(self):
        text = struct.pack("<Q", 3) + b"abc"
        words = struct.pack("<IQ", 8, 2) + text + text
        path = self.gguf((b"name", 8, text), (b"words", 9, words), (b"x.block_count", 4, struct.pack("<I", 48)))
        self.assertEqual(self.m._layers(path), "48")

    def test_unreadable_files(self):
        self.assertEqual(self.m._layers(self.gguf((b"name", 8, struct.pack("<Q", 99)))), "")
        self.assertEqual(self.m._layers(self.gguf(magic=b"ZIP!")), "")
        self.assertEqual(self.m._layers(str(self.tmp / "none")), "")


if __name__ == "__main__":
    unittest.main()
