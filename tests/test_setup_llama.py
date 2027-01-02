#!/usr/bin/env python3
# Purpose: Checks setup-llama.sh: a failed or stopped change undoes itself, downloads never harm a model, names are safe
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_setup_llama.py
# =============================================================================

import functools
import json
import os
import re
import shutil
import signal
import socket
import subprocess
import time
import unittest
from hashlib import sha256
from pathlib import Path

from harness import ROOT, Script, TempCase

VARS = ["PORT", "CTX", "QUANT", "THINKING", "YES", "QUIET", "VIRTIOFS_TAG", "MOUNT_POINT", "PRESETS", "SPLIT_SEEDS",
        "MODEL_ALIAS", "DEFAULT_SUBDIR", "MIN_FREE_GB", "IMAGE_MAX_TOKENS", "TEST_IMAGE_PX", "VISION_HEADROOM_MB",
        "APP_DIR", "CONF_DIR", "ENV_FILE", "UNCENSORED_RE", "KNOWN_FILE", "TUNING_FILE", "EXTRA_FILE", "EXTRA_FLAGS",
        "REMOTE_PY", "REMOTE_SERVICE", "REMOTE_UNIT", "SERVICE", "UNIT_FILE", "UNDO_DIR", "TUNE_LOG", "TEST_PORT",
        "IDLE_SECONDS",
        "GITHUB_BASE", "LLAMA_RELEASES", "HERMES_CT", "STATE_DIR"]
OFFICIAL = "unsloth/Qwen3.6-35B-A3B-GGUF"
Q4, Q3 = "Qwen3.6-35B-A3B-UD-Q4_K_XL.gguf", "Qwen3.6-35B-A3B-UD-Q3_K_XL.gguf"

# Hugging Face and the servers. hf/<path> are the repo's files, "bad" a word in the unit of a server that crashes,
# "badbuild" one in the name of a llama.cpp build that does.
CURL = r'''
T="{tmp}"; a="$*"; url="${{!#}}"; for w in "$@"; do [[ "$w" != http* ]] || url="$w"; done
case "$url" in
  *huggingface.co/api/*) [[ -f "$T/tree.json" ]] && cat "$T/tree.json" || exit 6 ;;
  *huggingface.co/*/resolve/main/*)
     src="$T/hf/${{url##*/resolve/main/}}"; while [[ "$1" != -o ]]; do shift; done
     tail -c +$(( $(stat -c %s "$2" 2>/dev/null || echo 0) + 1 )) "$src" >> "$2"
     [[ ! -f "$T/cut" ]] || {{ truncate -s "$(cat "$T/cut")" "$2"; exit 18; }} ;;
  *127.0.0.1:{port}/*) exec /usr/bin/env PATH="${{PATH#*:}}" curl "$@" ;;
  */health) [[ ! -f "$T/loading" ]] || {{ n=$(cat "$T/loading"); (( n == 0 )) || {{ echo $((n - 1)) > "$T/loading"; exit 7; }}; }}
     systemctl is-active -q llama || exit 7 ;;
  */props) echo "{{\"default_generation_settings\":{{\"n_ctx\":65536}},\"is_sleeping\":$(cat "$T/asleep" 2>/dev/null || echo false)}}" ;;
  */completion) echo '{{"timings":{{"predicted_per_second":30.5}}}}' ;;
  *) echo '{{}}' ;;
esac
'''
SYSTEMCTL = r'''
T="{tmp}"
case "$1" in
  start|restart|enable) echo active > "$T/state" ;;
  stop) echo inactive > "$T/state" ;;
  is-active)
     # a server that cannot load has crashed by the time anyone looks
     if grep -qE "$(cat "$T/bad")" "$T/units/llama.service"; then exit 3; fi
     b=$(cat "$T/badbuild"); [[ -z "$b" || "$(readlink "$T/opt/current")" != *"$b"* ]] || exit 3
     [[ "$*" == *quiet* || "$*" == *-q* ]] || cat "$T/state"; grep -qx active "$T/state" ;;
  show) cat "$T/mainpid" 2>/dev/null || echo 0 ;;
esac
'''
# Trial server: loads when its --n-cpu-moe is at least "fits", then answers only with the key in its environment.
SERVER = r'''#!/usr/bin/env python3
import json, os, sys, time
from http.server import BaseHTTPRequestHandler, HTTPServer
T = "{tmp}"
a = sys.argv
if "--list-devices" in a or "--help" in a:
    print("CUDA0 --image-max-tokens" + ("" if "/b1/" in os.path.realpath(a[0]) and os.path.exists(T + "/oldbuild")
                                        else " --sleep-idle-seconds"))
    sys.exit()
open(T + "/trials", "a").write(a[a.index("--n-cpu-moe") + 1] + "\n")
open(T + "/trial.pid", "w").write(str(os.getpid()))
if int(a[a.index("--n-cpu-moe") + 1]) < int(open(T + "/fits").read()):
    sys.exit(1)
if os.path.exists(T + "/hang"):
    time.sleep(30)
class H(BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def go(self, code, body):
        self.send_response(code); self.end_headers(); self.wfile.write(json.dumps(body).encode())
    def do_GET(self): self.go(200, {{}})
    def do_POST(self):
        self.rfile.read(int(self.headers["Content-Length"]))
        key = os.environ.get("LLAMA_API_KEY")
        ok = not key or self.headers.get("Authorization") == "Bearer " + key
        self.go(200 if ok else 401, {{"timings": {{"predicted_per_second": 42.7}}}} if ok else {{}})
HTTPServer.allow_reuse_address = True
HTTPServer(("127.0.0.1", int(a[a.index("--port") + 1])), H).serve_forever()
'''


# Draws the live line into the captured output, as in a Webmin button
LIVE = '{ LIVE_PIPE="$(readlink /proc/self/fd/9)"; } 9>&1; export LIVE_PIPE\n'

SCRIPT = Script("apps/setup-llama.sh")
SCRIPT.var = functools.lru_cache(None)(SCRIPT.var)  # asked for in every run


class Llama(TempCase):
    def setUp(self):
        super().setUp()
        for d in ("etc", "opt/releases/b1", "units", "log", "sec/models", "hf"):
            (self.tmp / d).mkdir(parents=True)
        self.write("state", "active\n")
        self.write("bad", "NEVER\n")
        self.write("badbuild", "\n")
        self.write("opt/releases/b1/llama-server", SERVER.format(tmp=self.tmp), 0o755)
        self.write("fits", "0")
        with socket.socket() as s:  # a free port for the trial servers, not the script's own
            s.bind(("127.0.0.1", 0))
            self.port = s.getsockname()[1]
        os.symlink(self.tmp / "opt/releases/b1", self.tmp / "opt/current")

    def go(self, code, env=None, stubs=None):
        paths = {"/etc/llama": self.tmp / "etc", "/opt/llama": self.tmp / "opt", "/var/log/": f"{self.tmp}/log/",
                 "/etc/systemd/system": self.tmp / "units", "/run/llama-undo": self.tmp / "undo",
                 "/mnt/sec": self.tmp / "sec", "TEST_PORT=18080": f"TEST_PORT={self.port}"}
        have = [v for v in VARS if f"\n{v}=" in SCRIPT.text]
        setup = f'''
IFS='|' read -r _ HF_REPO MODEL_FILE_NAME MODEL_LABEL <<< "${{PRESETS[0]}}"; DEFAULT_REPO="$HF_REPO"; SVC_USER=root
PRESETS_DEFAULT_FILE="$MODEL_FILE_NAME"
require_root() {{ :; }}; require_gpu_vm() {{ :; }}; step_driver() {{ :; }}
'''
        base = {"curl": CURL.format(tmp=self.tmp, port=self.port), "systemctl": SYSTEMCTL.format(tmp=self.tmp),
                "sleep": "exec /bin/sleep 0.05", "wget": "exit 1", "mountpoint": "exit 0", "apt-get": "exit 0",
                "nvidia-smi": 'case "$*" in *driver_version*) echo 590.1 ;; *) echo "20000" ;; esac',
                "journalctl": "exit 0", "ip": "echo '1.1.1.1 src 192.0.2.5'", "pkill": "exit 1",
                "id": "exit 0"}
        return SCRIPT.run(setup + code, vars=have, stubs={**base, **(stubs or {})}, env=env, paths=paths)

    def env(self):
        text = (self.tmp / "etc/env").read_text()
        return dict(ln.replace("'", "").split("=", 1) for ln in text.splitlines())

    def model(self, folder, file, data="x" * 100):
        return self.write(f"sec/models/{folder}/{file}", data)

    def installed(self, repo="a/Foo-GGUF", file="Foo-Q4_K_M.gguf", folder="foo", split="7", **more):
        """A server that runs folder/file, as an earlier install left it."""
        path = self.model(folder, file) if not (self.tmp / f"sec/models/{folder}/{file}").exists() \
            else self.tmp / f"sec/models/{folder}/{file}"
        env = {"LLAMA_API_KEY": "k" * 40, "MODEL_PATH": path, "MODEL_ALIAS": "foo", "MODEL_REPO": repo,
               "MODEL_FILE": file, "MODEL_LABEL": "Foo", "CTX": "65536", "PORT": "8080", "THINKING": "off",
               "N_CPU_MOE": split, "TOKENS_PER_SEC": "30", "TUNED_FOR": f"{file}:65536", "VISION": "off", **more}
        self.write("etc/env", "".join(f"{k}='{v}'\n" for k, v in env.items()), 0o600)
        self.write("etc/tuning", f"{file}:65536|{split}|30|1|off|\n", 0o600)
        self.write("units/llama.service", "[Service]\nExecStart=/opt/llama/current/llama-server "
                   f"-m {path} --alias foo -c 65536 --port ${{PORT}} \n")

    def repo(self, files):
        """What Hugging Face has: {path: bytes as text}."""
        rows = []
        for path, data in files.items():
            self.write(f"hf/{path}", data)
            rows.append({"type": "file", "path": path, "size": len(data),
                         "lfs": {"size": len(data), "oid": sha256(data.encode()).hexdigest()}})
        self.write("tree.json", json.dumps(rows))

    def snapshot(self):
        return {f: (self.tmp / f).read_text() for f in ("units/llama.service", "etc/tuning")}, self.env()


class Undo(Llama):
    def test_failed_switch_brings_back_unit_and_settings(self):
        self.installed()
        self.repo({"Bar-Q4_K_M.gguf": "bar" * 50})
        self.write("bad", "Bar-Q4")
        before = self.snapshot()
        r = self.go("action_switch b/Bar-GGUF Bar-Q4_K_M.gguf")
        self.assertEqual(r.rc, 1, r)
        after = self.snapshot()
        self.assertEqual(after[0]["units/llama.service"], before[0]["units/llama.service"], r)
        self.assertEqual(after[1], before[1])
        self.assertTrue(after[0]["etc/tuning"].startswith(before[0]["etc/tuning"]))
        self.assertIn("previous model is running again", r.text)
        self.assertEqual([c for c in r.calls if c.startswith("systemctl ") and "start" in c][-1], "systemctl restart llama")
        self.assertEqual(sorted(p.name for p in (self.tmp / "etc").iterdir()), ["env", "tuning"])

    def test_says_so_when_the_previous_model_does_not_answer(self):
        self.installed()
        self.repo({"Bar-Q4_K_M.gguf": "bar" * 50})
        self.write("bad", "Q4")
        r = self.go("action_switch b/Bar-GGUF Bar-Q4_K_M.gguf")
        self.assertEqual(r.rc, 1, r)
        self.assertNotIn("running again", r.text)

    def test_switch_that_works(self):
        self.installed(PORT="9000", CTX="131072")
        self.repo({"q/Bar-Q4_K_M.gguf": "bar" * 50, "mmproj-F16.gguf": "eye" * 9})
        r = self.go("action_switch b/Bar-GGUF q/Bar-Q4_K_M.gguf", env={"LLM_CALLER": "hermes"})
        self.assertEqual(r.rc, 0, r)
        e = self.env()
        self.assertEqual((e["MODEL_REPO"], e["MODEL_FILE"], e["MODEL_ALIAS"]), ("b/Bar-GGUF", "q/Bar-Q4_K_M.gguf", "bar"))
        self.assertEqual((e["PORT"], e["CTX"], e["LLAMA_API_KEY"]), ("9000", "131072", "k" * 40))
        self.assertIn("/models/bar/Bar-Q4_K_M.gguf ", (self.tmp / "units/llama.service").read_text())
        self.assertIn(f"EnvironmentFile={self.tmp}/etc/env\n", (self.tmp / "units/llama.service").read_text())
        self.assertEqual((self.tmp / "sec/apps/llama/env").read_text(), (self.tmp / "etc/env").read_text())
        self.assertEqual((self.tmp / "etc/env").stat().st_mode & 0o777, 0o600)
        self.assertEqual((self.tmp / "etc/models").read_text(), "bar|b/Bar-GGUF|q/Bar-Q4_K_M.gguf|Bar-GGUF (Bar-Q4_K_M)\n")
        self.assertFalse((self.tmp / "undo").exists())
        self.assertFalse((self.tmp / "etc/env.new").exists())

    def test_settings_stay_the_old_ones_until_the_new_model_is_ready(self):
        self.installed()
        self.repo({"Bar-Q4_K_M.gguf": "bar" * 50})
        before = self.env()
        # power loss during the download: nothing of the script runs any more
        r = self.go("step_model() { kill -9 $$ $BASHPID; }\naction_switch b/Bar-GGUF Bar-Q4_K_M.gguf")
        self.assertNotEqual(r.rc, 0)
        self.assertEqual(self.env(), before)
        self.assertEqual(self.go("list_presets sizes | cut -d'|' -f1,3 | grep '|running'").out.count("\n"), 1)
        r = self.go("action_remove foo-q4_k_m || true; action_remove foo")
        self.assertEqual(r.rc, 1, r)
        self.assertTrue((self.tmp / "sec/models/foo/Foo-Q4_K_M.gguf").exists())

    def test_flags_no_split_can_load_leave_the_server_as_it_was(self):
        self.installed()
        self.write("fits", "99")
        before = self.snapshot()
        r = self.go("action_extra -ub 4096")
        self.assertEqual(r.rc, 1, r)
        self.assertEqual(self.snapshot(), before)
        self.assertEqual((self.tmp / "state").read_text(), "active\n", r)
        self.assertFalse((self.tmp / "etc/extra").exists())

    def test_split_auto_that_fails_keeps_the_pinned_split(self):
        self.installed()
        self.write("fits", "99")
        before = self.snapshot()
        self.assertEqual(self.go("action_split auto").rc, 1)
        self.assertEqual(self.snapshot(), before)
        self.assertEqual((self.tmp / "state").read_text(), "active\n")

    def test_only_one_change_at_a_time(self):
        self.installed()
        self.repo({"Bar-Q4_K_M.gguf": "bar" * 50})
        self.write("undo/pid", str(os.getpid()))
        r = self.go("action_switch b/Bar-GGUF Bar-Q4_K_M.gguf")
        self.assertEqual(r.rc, 1, r)
        self.assertTrue((self.tmp / "undo/pid").exists())


class UpdateScreen(Llama):
    """What an update shows when the newest build for this driver is missing from the release."""

    def test_a_missing_build_leaves_no_raw_error_and_the_lines_are_aligned(self):
        self.installed(VISION="cpu")
        fake = '''a="$*"
case "$a" in
  *cuda-13.4*) [[ ! "$1" =~ ^-[a-zA-Z]*S ]] || echo "curl: (22) The requested URL returned error: 404" >&2; exit 22 ;;
  *cuda-12.8*) while [[ "$1" != -o ]]; do shift; done; tar -czf "$2" -C "{tmp}/opt/releases/b1" llama-server; exit 0 ;;
  *get_weather*) echo '{{"choices":[{{"message":{{"tool_calls":[{{"function":{{"name":"get_weather"}}}}]}}}}]}}'; exit 0 ;;
esac
'''.format(tmp=self.tmp)
        r = self.go("latest_tag() { echo b2; }\nvision_ask() { echo '{\"choices\":[{\"message\":{\"content\":\"Red\"}}]}'; }\n"
                    "action_update", stubs={"curl": fake + CURL.format(tmp=self.tmp, port=self.port),
                    "nvidia-smi": 'case "$*" in *driver_version*) echo 590.1 ;; *) echo "19832 MiB, 20475 MiB, 1 %" ;; esac'})
        self.assertEqual(r.rc, 0, r)
        self.assertNotIn("curl:", r.text)
        self.assertEqual([re.sub(r" +\d:\d\d$", "", line) for line in r.text.splitlines()], [
            "[INFO] Downloading llama.cpp b2 (CUDA 13.4, prebuilt)",
            "[INFO] Downloading llama.cpp b2 (CUDA 12.8, prebuilt)",
            "[ OK ] llama.cpp b2 installed (prebuilt CUDA 12.8).",
            "[INFO] Starting the server",
            "[ OK ] Context: 65536 tokens (Hermes needs 64,000+).",
            "[INFO] Sending one tool-calling request...",
            "[ OK ] Tool call works.",
            "[INFO] Sending one image...",
            "[ OK ] Image reading works (on the CPU).",
            "[ OK ] Speed: ~30 tokens/sec",
            "       GPU now: 19832 MiB, 20475 MiB, 1 %",
        ], r)


class Update(Llama):
    LATEST = '''latest_tag() { echo b2; }
fetch_prebuilt() { mkdir -p "$APP_DIR/releases/$1"; cp "$APP_DIR/releases/b1/llama-server" "$APP_DIR/releases/$1/"
  ln -sfn "$APP_DIR/releases/$1" "$APP_DIR/current"; }
verify_binary() { :; }
action_update'''

    def test_waits_while_the_model_loads(self):
        self.installed()
        self.write("loading", "6")
        r = self.go(self.LATEST)
        self.assertEqual(r.rc, 0, r)
        self.assertTrue(os.readlink(self.tmp / "opt/current").endswith("/b2"))
        self.assertIn("Speed", r.text)

    def test_goes_back_when_the_new_build_does_not_work(self):
        self.installed()
        self.write("badbuild", "b2")
        r = self.go(self.LATEST)
        self.assertEqual(r.rc, 1, r)
        self.assertTrue(os.readlink(self.tmp / "opt/current").endswith("/b1"), r)
        self.assertIn("previous model is running again", r.text)

    def test_keeps_the_build_in_use_when_it_cleans_up(self):
        self.installed()
        for n, tag in enumerate(("b1", "b8", "b9")):
            (self.tmp / "opt/releases" / tag).mkdir(exist_ok=True)
            os.utime(self.tmp / "opt/releases" / tag, (n * 100, n * 100))
        self.assertEqual(self.go(self.LATEST).rc, 0)
        self.assertEqual(sorted(p.name for p in (self.tmp / "opt/releases").iterdir()), ["b1", "b2", "b9"])


@unittest.skipUnless(shutil.which("jq"), "needs jq")
class Tuning(Llama):
    def test_speed_is_measured_with_the_api_key_exported(self):
        self.installed()
        r = self.go('load_env; load_model_choice; MODEL_OT=""; try_split 0')
        self.assertEqual(r.out, "42\n", r)

    def test_tries_one_layer_at_a_time_below_the_first_fit(self):
        self.installed()
        self.write("fits", "10")
        r = self.go("action_split auto")
        self.assertEqual(r.rc, 0, r)
        self.assertEqual((self.tmp / "trials").read_text().split(), "0 4 8 12 11 10 9 16 20".split())
        self.assertEqual(self.env()["N_CPU_MOE"], "10")

    def test_ctrl_c_ends_the_trial_server_and_starts_the_old_one(self):
        self.installed()
        self.write("hang")
        before = self.snapshot()
        start = time.time()
        r = self.go(f'''set -m
( action_split auto ) & job=$!
for _ in $(seq 200); do [[ -s "{self.tmp}/trial.pid" ]] && break; /bin/sleep 0.05; done; /bin/sleep 0.2
kill -INT -- -$job; wait $job || true''')
        self.assertLess(time.time() - start, 20)
        pid = int((self.tmp / "trial.pid").read_text())
        alive = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
        if alive and not alive.startswith("Z"):
            os.kill(pid, signal.SIGKILL)
            self.fail(f"trial server still runs\n{r}")
        self.assertEqual((self.tmp / "trials").read_text(), "0\n")
        self.assertEqual((self.tmp / "state").read_text(), "active\n", r)
        self.assertEqual(self.snapshot(), before)

    def test_ctrl_c_still_works_after_a_download_with_its_live_line(self):
        self.installed()
        self.repo({"Bar-Q4_K_M.gguf": "bar" * 50})
        self.write("hang")
        before = self.snapshot()
        start = time.time()
        r = self.go(LIVE + f'''set -m
( action_switch b/Bar-GGUF Bar-Q4_K_M.gguf ) & job=$!
for _ in $(seq 200); do [[ -s "{self.tmp}/trial.pid" ]] && break; /bin/sleep 0.05; done; /bin/sleep 0.2
kill -INT -- -$job; wait $job || true''')
        self.assertLess(time.time() - start, 20)
        self.assertRegex(r.out, r"\[ OK \] Downloading Bar-Q4_K_M.gguf \(0 MB\)")
        self.assertIn("previous model is running again", r.text)
        self.assertEqual((self.tmp / "trials").read_text(), "0\n")
        self.assertEqual((self.tmp / "state").read_text(), "active\n", r)
        self.assertEqual(self.snapshot(), before)


class Removing(Llama):
    def test_running_model_that_is_no_preset_any_more(self):
        self.installed(OFFICIAL, Q3, "qwen3.6-35b-a3b")
        r = self.go("list_presets sizes; list_presets")
        rows = [ln.split("|") for ln in r.out.splitlines()]
        self.assertEqual([x[2] for x in rows if "Q3" in x[1]], ["running", "running"], r)
        name = next(x[0] for x in rows if "Q3" in x[1])
        for n in (name, "qwen3.6-35b-a3b"):
            self.assertEqual(self.go(f"action_remove {n}").rc, 1)
        self.assertTrue((self.tmp / f"sec/models/qwen3.6-35b-a3b/{Q3}").exists())

    def test_refuses_the_loaded_model_when_the_settings_name_another(self):
        self.installed()
        self.write("etc/models", "foo|a/Foo-GGUF|Foo-Q4_K_M.gguf|Foo\nbar|b/Bar-GGUF|Bar-Q4_K_M.gguf|Bar\n")
        env = (self.tmp / "etc/env").read_text()
        self.write("etc/env", env.replace("a/Foo-GGUF", "b/Bar-GGUF").replace("MODEL_FILE='Foo", "MODEL_FILE='Bar"))
        self.assertEqual(self.go("action_remove foo").rc, 1)
        self.assertTrue((self.tmp / "sec/models/foo/Foo-Q4_K_M.gguf").exists())

    def test_refuses_the_model_a_running_switch_may_go_back_to(self):
        self.installed()
        shutil.copytree(self.tmp / "units", self.tmp / "undo")
        self.write("undo/pid", str(os.getpid()))
        self.installed("b/Bar-GGUF", "Bar-Q4_K_M.gguf", "bar")
        self.write("etc/models", "foo|a/Foo-GGUF|Foo-Q4_K_M.gguf|Foo\n")
        self.assertEqual(self.go("action_remove foo").rc, 1)
        self.write("undo/pid", "")  # that switch has ended
        self.assertEqual(self.go("action_remove foo").rc, 0)
        self.assertFalse((self.tmp / "sec/models/foo").exists())

    def test_refuses_the_model_a_running_switch_goes_to(self):
        self.installed()
        bar = self.model("bar", "Bar-Q4_K_M.gguf")
        self.write("etc/models", "bar|b/Bar-GGUF|q/Bar-Q4_K_M.gguf|Bar\n")
        # another run asks while this one tunes the model on disk
        r = self.go("step_tune() { ( ENV_FILE=${ENV_FILE%.new}; action_remove bar ); exit 1; }\naction_switch bar")
        self.assertIn("A switch is running", r.text)
        self.assertTrue(bar.exists())
        self.assertEqual(self.go("action_remove bar").rc, 0)

    def test_an_exact_name_goes_before_one_with_its_folder(self):
        self.write("etc/models", "foo|a/bar|Foo-Q4.gguf|One\nfoo-bar|c/Zed|foo-bar.gguf|Two\n")
        self.assertEqual(self.go("find_model foo-bar; find_model foo-zed; find_model foo-bar-zed").out,
                         "foo-bar|c/Zed|foo-bar.gguf|Two\n" * 2)

    def test_same_name_in_two_folders_removes_the_one_picked(self):
        self.installed()
        a = self.model("gemma-a", "gemma-9b-Q4_K_M.gguf")
        b = self.model("gemma-b", "gemma-9b-Q8_0.gguf")
        c = self.model("gemma-c", "gemma-9b-Q8_0.gguf")
        rows = [ln.split("|") for ln in self.go("list_presets sizes").out.splitlines() if "gemma" in ln]
        self.assertEqual(len(rows), 3)
        for col in (0, 1):
            self.assertEqual(len({x[col] for x in rows}), 3, rows)
        self.assertEqual(self.go(f"action_remove {rows[1][0]}").rc, 0)
        self.assertEqual((a.exists(), b.exists(), c.exists()), (True, False, True))
        # the name from the list read before that still means the same file
        self.assertEqual(self.go(f"action_remove {rows[2][0]}").rc, 0)
        self.assertEqual((a.exists(), c.exists()), (True, False))

    def test_second_quantisation_is_listed_and_keeps_the_vision_file(self):
        self.installed()
        self.write("etc/models", "bar|b/Bar-Uncensored-GGUF|Bar-Q5_K_M.gguf|Bar\n")
        for f in ("Bar-Q5_K_M.gguf", "Bar-Q4_K_M.gguf", "mmproj-F16.gguf"):
            self.model("bar-uncensored", f)
        rows = [ln.split("|") for ln in self.go("list_presets sizes").out.splitlines()]
        names = [x[0] for x in rows if x[0].startswith("bar")]
        self.assertEqual(names, ["bar", "bar-q4_k_m-uncensored"])
        self.assertEqual(self.go("action_remove bar").rc, 0)
        folder = self.tmp / "sec/models/bar-uncensored"
        self.assertEqual(sorted(p.name for p in folder.iterdir()), ["Bar-Q4_K_M.gguf", "mmproj-F16.gguf"])

    def test_removes_every_part_and_the_lines_about_it(self):
        self.installed()
        f = "q/Big-Q4-00001-of-00002.gguf"
        self.write("etc/models", f"big|b/Big-GGUF|{f}|Big\nx|c/X|X.gguf|X\n")
        self.write("etc/tuning", f"{f}:65536|3|9|0|off|\nX.gguf:65536|1|9|0|off|\n")
        self.write("etc/extra", f"{f}|-fa on\n")
        for n in ("Big-Q4-00001-of-00002.gguf", "Big-Q4-00002-of-00002.gguf", "mmproj-F16.gguf"):
            self.model("big", n)
        self.assertEqual(self.go("action_remove big").rc, 0)
        self.assertFalse((self.tmp / "sec/models/big").exists())
        self.assertEqual((self.tmp / "etc/models").read_text(), "x|c/X|X.gguf|X\n")
        self.assertEqual((self.tmp / "etc/tuning").read_text(), "X.gguf:65536|1|9|0|off|\n")
        self.assertEqual((self.tmp / "etc/extra").read_text(), "")

    def test_uninstall_deletes_only_the_model_it_names(self):
        self.installed()
        other = self.model("foo", "Foo-Q8_0.gguf")
        r = self.go("ask_yn() { [[ $1 != *'saved copy'* ]]; }; action_uninstall")
        self.assertEqual(r.rc, 0, r)
        self.assertFalse((self.tmp / "sec/models/foo/Foo-Q4_K_M.gguf").exists())
        self.assertTrue(other.exists())

    def test_folder_list_leaves_out_what_cannot_load(self):
        self.model("half", "Half-Q4-00001-of-00002.gguf")
        self.model("eye", "mmproj-F16.gguf")
        self.model("odd", "a b.gguf")
        self.model("part", "Part-Q4.gguf.part")
        self.assertEqual(self.go("list_presets sizes").out, "")


class Download(Llama):
    STEP = '''HF_REPO=a/Foo-GGUF; MODEL_FILE_NAME=Foo-Q4_K_M.gguf; mkdir -p "$MOUNT_POINT/models/foo"
MODEL_PATH="$MOUNT_POINT/models/foo/$MODEL_FILE_NAME"; step_model'''

    def setUp(self):
        super().setUp()
        self.dest = self.tmp / "sec/models/foo/Foo-Q4_K_M.gguf"

    def test_a_working_model_survives_a_new_upload(self):
        for old in ("y" * 90, "y" * 110):
            with self.subTest(len(old)):
                self.repo({"Foo-Q4_K_M.gguf": "x" * 100})
                self.model("foo", "Foo-Q4_K_M.gguf", old)
                self.installed()
                r = self.go(self.STEP)
                self.assertEqual((r.rc, self.dest.read_text()), (0, old), r)
                # not the loaded one, but it has a saved split
                self.write("units/llama.service", "")
                r = self.go(self.STEP)
                self.assertEqual((r.rc, self.dest.read_text()), (0, old), r)

    def test_an_interrupted_download_is_no_model_and_resumes(self):
        self.repo({"Foo-Q4_K_M.gguf": "0123456789" * 10})
        self.write("cut", "40")
        self.assertEqual(self.go(self.STEP).rc, 1)
        self.assertEqual(self.go("list_presets sizes").out, "")
        (self.tmp / "cut").unlink()
        self.write("hf/Foo-Q4_K_M.gguf", "?" * 40 + "0123456789" * 6)  # the first part is not asked for again
        r = self.go(self.STEP)
        self.assertEqual((r.rc, self.dest.read_text()), (0, "0123456789" * 10), r)
        self.assertEqual([p.name for p in self.dest.parent.iterdir()], [self.dest.name])

    def test_a_damaged_download_is_dropped(self):
        self.repo({"Foo-Q4_K_M.gguf": "x" * 100})
        self.write("hf/Foo-Q4_K_M.gguf", "y" * 100)
        self.assertEqual(self.go(self.STEP).rc, 1)
        self.assertEqual(list(self.dest.parent.iterdir()), [])

    def test_a_partial_file_from_an_older_version_is_replaced_whole(self):
        self.repo({"Foo-Q4_K_M.gguf": "x" * 100})
        self.model("foo", "Foo-Q4_K_M.gguf", "y" * 60)
        r = self.go(self.STEP)
        self.assertEqual((r.rc, self.dest.read_text()), (0, "x" * 100), r)

    def test_another_publishers_file_of_the_same_name_is_left_alone(self):
        self.installed()
        self.repo({"Foo-Q4_K_M.gguf": "z" * 170})
        before = self.snapshot()
        r = self.go("action_switch other/Foo-GGUF Foo-Q4_K_M.gguf")
        self.assertEqual(r.rc, 1, r)
        self.assertIn("A different Foo-Q4_K_M.gguf is on disk; remove that one first", r.text)
        self.assertEqual((self.dest.read_text(), self.snapshot()), ("x" * 100, before))
        self.assertEqual((self.tmp / "state").read_text(), "active\n")

    def test_free_space_is_checked_against_the_real_size(self):
        self.repo({"Foo-Q4_K_M.gguf": "x" * 100})
        df = {"df": 'case "$*" in *BG*) echo " 5G" ;; *) echo 5000000000 ;; esac'}
        code = "LLM_CALLER=hermes; restore_env() { :; }; set_env MODEL_REPO a/Foo-GGUF; set_env MODEL_FILE Foo-Q4_K_M.gguf; step_storage; "
        self.assertEqual(self.go(code + "step_model", stubs=df).rc, 0)
        self.dest.unlink()
        self.assertEqual(self.go(code + "step_model", stubs={"df": "echo 50"}).rc, 1)


class Settings(Llama):
    def test_repair_keeps_port_and_context(self):
        self.installed(PORT="9000", CTX="131072", TUNED_FOR="Foo-Q4_K_M.gguf:131072")
        r = self.go("action_install", env={"LLM_CALLER": "hermes"})
        self.assertEqual(r.rc, 0, r)
        self.assertEqual((self.env()["PORT"], self.env()["CTX"]), ("9000", "131072"))
        r = self.go("action_install", env={"LLM_CALLER": "hermes", "LLM_PORT": "9100"})
        self.assertEqual((self.env()["PORT"], self.env()["CTX"]), ("9100", "131072"), r)

    def test_changed_settings_restart_a_running_server(self):
        self.installed()
        self.assertEqual(self.go("action_install").rc, 0)  # writes the unit as this version does
        env = {**self.env(), "PATH": os.environ["PATH"]}
        path = env["MODEL_PATH"]
        server = subprocess.Popen(["bash", "-c", "read -r _", path], env=env, stdin=subprocess.PIPE)
        self.addCleanup(lambda: (server.kill(), server.wait(), server.stdin.close()))
        time.sleep(0.2)
        self.write("mainpid", f"{server.pid}\n")
        r = self.go("action_install")
        self.assertNotIn("systemctl restart llama", r.calls, r)
        r = self.go("action_install", env={"LLM_THINKING": "on"})
        self.assertEqual(self.env()["THINKING"], "on")
        self.assertIn("systemctl restart llama", r.calls, r)

    def test_a_given_quantisation_replaces_the_saved_official_one(self):
        self.installed(OFFICIAL, Q4, "qwen3.6-35b-a3b")
        self.model("qwen3.6-35b-a3b", Q3)
        self.assertEqual(self.go("action_install", env={"LLM_QUANT": "UD-Q3_K_XL"}).rc, 0)
        self.assertEqual(self.env()["MODEL_FILE"], Q3)
        self.assertIn(Q3, (self.tmp / "units/llama.service").read_text())

    def test_values_survive_the_env_file(self):
        r = self.go('''set_env A 'one two'; set_env A '{"x":false}'; set_env B b; unset_env B; load_env; echo "$A|${B:-none}"''')
        self.assertEqual(r.out, '{"x":false}|none\n', r)
        self.assertEqual((self.tmp / "etc/env").read_text(), "A='{\"x\":false}'\n")
        self.assertEqual((self.tmp / "etc/env").stat().st_mode & 0o777, 0o600)

    def test_extra_flags_read_back_whole(self):
        r = self.go('''MODEL_FILE_NAME=foo.gguf; e='-ot blk.(1|2).ffn=CPU'; extra_ok "$e"; extra_save "$e"; model_extra
extra_save ""; echo "[$(model_extra)]"''')
        self.assertEqual(r.out, "-ot blk.(1|2).ffn=CPU\n[]\n", r)

    def test_extra_flags_that_are_refused(self):
        bad = "--api-key x\n-ub $x\n-ub %h\n-ub *\n-ub 'x'\n-ub `id`\n-ub 512\n"
        r = self.go('while IFS= read -r e; do extra_ok "$e" && echo yes || echo no; done <<< "${E%$NL}"',
                    env={"E": bad, "NL": "\n"})
        self.assertEqual(r.out.split(), ["no"] * 6 + ["yes"], r)


class OnDemand(Llama):
    FLAG = "--sleep-idle-seconds 900\n"

    def unit(self):
        return (self.tmp / "units/llama.service").read_text()

    def test_it_stays_off_until_chosen(self):
        self.installed()
        self.assertEqual(self.go("action_install").rc, 0)
        self.assertNotIn("sleep-idle", self.unit())
        self.assertNotIn("ON_DEMAND", self.env())

    def test_on_and_off(self):
        self.installed(PORT="9000", VISION="cpu", MMPROJ_PATH="/m/mmproj.gguf")
        r = self.go("action_on_demand on")
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(self.env()["ON_DEMAND"], "on")
        self.assertIn(self.FLAG, self.unit())
        self.assertIn("--no-mmproj-offload ", self.unit())  # the rest of the command line stays
        self.assertFalse((self.tmp / "trials").exists(), "it was tuned again")
        r = self.go("action_on_demand off")
        self.assertEqual((r.rc, self.env()["ON_DEMAND"]), (0, "off"), r)
        self.assertNotIn("sleep-idle", self.unit())

    def test_every_later_change_keeps_it(self):
        self.installed(ON_DEMAND="on")
        self.repo({"Bar-Q4_K_M.gguf": "bar" * 50})
        for what in ("action_install", "action_split 3", "action_switch b/Bar-GGUF Bar-Q4_K_M.gguf", "action_extra -b 512"):
            with self.subTest(what):
                self.write("units/llama.service", self.unit().replace(self.FLAG.strip(), ""))
                r = self.go(what, env={"LLM_CALLER": "hermes"})
                self.assertEqual((r.rc, self.env()["ON_DEMAND"]), (0, "on"), r)
                self.assertIn(self.FLAG, self.unit())
        self.assertIn("/bar/Bar-Q4_K_M.gguf ", self.unit())

    def test_a_rebuilt_vm_gets_it_back(self):
        self.installed(ON_DEMAND="on")
        self.write("sec/apps/llama/env", (self.tmp / "etc/env").read_text())
        (self.tmp / "etc/env").unlink()
        (self.tmp / "units/llama.service").unlink()
        r = self.go("action_install", env={"LLM_CALLER": "hermes"})
        self.assertEqual(r.rc, 0, r)
        self.assertIn(self.FLAG, self.unit())

    def test_trial_servers_never_sleep(self):
        self.installed(ON_DEMAND="on")
        r = self.go('load_env; use_loaded_model; server_args 3 127.0.0.1 1 cpu')
        self.assertNotIn("sleep-idle", r.out, r)

    def test_a_failure_goes_back(self):
        self.installed()
        before = self.snapshot()
        self.write("bad", "sleep-idle")
        r = self.go("action_on_demand on")
        self.assertEqual(r.rc, 1, r)
        self.assertEqual(self.snapshot(), before)
        self.assertIn("the previous model is running", r.text)

    def test_an_old_build_is_updated_first(self):
        self.installed()
        self.write("oldbuild")
        r = self.go(Update.LATEST.replace("action_update", "action_on_demand on"))
        self.assertEqual(r.rc, 0, r)
        self.assertTrue(os.readlink(self.tmp / "opt/current").endswith("/b2"))
        self.assertIn(self.FLAG, self.unit())

    def test_an_old_build_still_runs_when_it_cannot_sleep(self):
        self.installed(ON_DEMAND="on")
        self.write("oldbuild")
        r = self.go("action_install")
        self.assertEqual(r.rc, 0, r)
        self.assertNotIn("sleep-idle", self.unit())
        self.assertIn("cannot load on demand", r.text)

    def test_status_says_where_the_model_is(self):
        for choice, asleep, want in (("off", "false", "always on the GPU"), ("on", "false", "after 15 idle minutes"),
                                     ("on", "true", "not on the GPU now")):
            with self.subTest(choice, asleep=asleep):
                self.installed(ON_DEMAND=choice)
                self.write("asleep", asleep)
                r = self.go("action_status_brief")
                self.assertIn(want, r.out, r)
                # a look must not load the model: only calls llama-server answers while it sleeps
                self.assertFalse([c for c in r.calls if c.startswith("curl ") and not c.endswith(("/props", "/health"))], r)
                self.assertNotIn("k" * 40, " ".join(r.calls))


class HuggingFaceNames(Llama):
    """A repo's file names are a stranger's text: none may run as a command, all of this runs as root."""

    def test_a_crafted_file_is_not_offered(self):
        mark = self.tmp / "pwned"
        self.repo({"ok/model-Q4_K_M.gguf": "x"})
        rows = json.loads((self.tmp / "tree.json").read_text())
        for path in (f"'$(touch$IFS{mark})'/model-Q4_K_M.gguf", "x'\nmodel-Q5.gguf", f"a.gguf|x[$(touch {mark})]"):
            rows.insert(0, {"type": "file", "path": path, "size": 5})
        self.write("tree.json", json.dumps(rows))
        r = self.go("fit_files a/b")
        self.assertEqual([ln.split("|")[0] for ln in r.out.splitlines()[1:]], ["ok/model-Q4_K_M.gguf"], r)
        self.assertEqual(self.go("hf_tree a/b | cut -d'|' -f1").out, "ok/model-Q4_K_M.gguf\n")
        self.go("hf_model_size a/b a.gguf")
        self.assertFalse(mark.exists())

    def test_a_crafted_vision_file_is_not_used(self):
        mark = self.tmp / "pwned"
        self.write("tree.json", json.dumps([{"type": "file", "path": p, "size": 5} for p in (
            f"mmproj-'$(touch {mark})'-F16.gguf", f"x[$(touch {mark})]|1\nmmproj-F16.gguf", "mmproj-BF16.gguf")]))
        self.assertEqual(set(self.go("hf_mmproj a/b").out.splitlines()), {"mmproj-BF16.gguf|5"})

    def test_a_crafted_file_cannot_be_switched_to(self):
        self.installed()
        mark = self.tmp / "pwned"
        before = self.snapshot()
        for args in (["a/b", f"'$(touch$IFS{mark})'/m-Q4.gguf"], ["a/b'c", "m-Q4.gguf"], ["a/b", "m q.gguf"], ["a/b", "m.bin"]):
            r = self.go('action_switch "$R" "$F"', env={"R": args[0], "F": args[1]})
            self.assertEqual(r.rc, 1, r)
        self.assertEqual(self.snapshot(), before)
        self.assertFalse(mark.exists())

    def test_an_unsafe_value_is_never_saved(self):
        for v in ("a'b", "a\nLD_PRELOAD=x"):
            self.assertEqual(self.go('set_env A "$V"', env={"V": v}).rc, 1)
        self.assertFalse((self.tmp / "etc/env").exists())


class Names(Llama):
    def lines(self, code):
        return self.go(code).out.splitlines()

    def test_parts(self):
        self.assertEqual(self.lines("model_parts d/X-00001-of-00003.gguf"),
                         [f"d/X-0000{n}-of-00003.gguf" for n in (1, 2, 3)])
        self.assertEqual(self.lines("model_parts X.gguf; model_parts X-00002-of-00003.gguf"),
                         ["X.gguf", "X-00002-of-00003.gguf"])

    def test_server_name(self):
        self.assertEqual(self.lines("""model_slug UD-Q4_K_XL/Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf
model_slug Foo_Q4_K_M.gguf; model_slug x-BF16.gguf
model_alias a/Foo-Uncensored-GGUF Foo-Q4_K_M.gguf; model_alias a/Foo-Uncensored Foo-Uncensored-Q4_K_M.gguf"""),
                         ["qwen4-35b-a3b", "foo", "x", "foo-uncensored", "foo-uncensored"])

    def test_folder(self):
        self.assertEqual(self.lines(f"model_subdir {OFFICIAL}; model_subdir local/Foo; model_subdir a/Bar-GGUF"),
                         ["qwen3.6-35b-a3b", "Foo", "bar"])

    def test_repo_from_a_link(self):
        self.assertEqual(self.lines("""for r in a/b a/b/ https://huggingface.co/a/b{,/tree/main,/blob/main/x.gguf}; do
repo_from_input $r; done"""), ["a/b"] * 5)


class ReportWhichllm(unittest.TestCase):
    def test_help_when_run_from_a_download(self):
        r = subprocess.run(["bash", "-c", 'bash <(cat "$0") -h', str(ROOT / "apps/report-whichllm.sh")],
                           capture_output=True, text=True, timeout=20)
        self.assertEqual(r.returncode, 0)
        for cmd in ("best", "coding", "fullgpu", "uncensored", "hardware", "uninstall"):
            self.assertIn(f"report-whichllm.sh {cmd} ", r.stdout)


if __name__ == "__main__":
    unittest.main()
