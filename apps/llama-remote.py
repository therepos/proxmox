#!/usr/bin/env python3
# Run by setup-llama.sh, command "remote on" (setup-hermes.sh adds it with /local). Not run directly.
# Name: Llama Remote
# Purpose: Small web service in the GPU VM that lets Hermes list the local models, switch between them and turn them off.
# =============================================================================
# Usage:
#   GET  /health           ok (no key)
#   GET  /models           [{name, label, state}]: setup-llama.sh presets, state running, downloaded or ""
#   GET  /status           the switch in progress (busy, step, progress, rc, last) and the loaded model with its
#                          GPU/RAM split (n_cpu_moe of layers, pinned), speed (tokens_per_sec), context, on_demand
#                          and asleep (not on the GPU until the next request); state: on, loading, off (stopped on
#                          purpose) or failed (it stops while loading)
#   GET  /fits?repo=o/n    GGUF files of a Hugging Face repo that fit this VM (setup-llama.sh fits)
#   POST /switch           {"model": "<name from /models>"}: runs setup-llama.sh switch <name> in the background
#   POST /switch           {"repo": "o/n", "file": "<file from /fits>"}: adds that model (download, tune), then switches
#                          either may add "extra": "<llama-server flags>" (setup-llama.sh checks them), to try a fix
#                          a switch that starts turns the server on again (was_off in the answer)
#   POST /server           {"on": true|false}: starts or stops the model server; 409 "answering" while a reply may be
#                          running (sure: it is), unless "now": true
#   GET  /diag             what the last switch printed and what llama-server said, for a diagnosis
# Note:
#   Every call but /health needs "Authorization: Bearer <LLAMA_API_KEY>" from /etc/llama/env.
# =============================================================================

import hmac
import json
import os
import re
import subprocess
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ENV_FILE = "/etc/llama/env"
LLAMA_URL = "https://github.com/therepos/proxmox/raw/main/apps/setup-llama.sh"
# The same unit, runner and log setup-hermes.sh uses (hermes-llm.sh), so a menu switch and a chat switch never overlap.
UNIT = "hermes-llama"
STATE_DIR = "/var/lib/hermes-llama"
LOG = "/var/log/hermes-llama.log"
RUNNER = """#!/bin/bash
exec >>/var/log/hermes-llama.log 2>&1
rc=0
src=$(wget -qLO- "$1?$(date +%s)") && [ -n "$src" ] || { echo "[FAIL] Could not download setup-llama.sh. Is the VM online?"; rc=1; }
[ "$rc" = 0 ] && { bash <(printf "%s" "$src") ${LLM_ARGS:-install} -y || rc=$?; }
echo "$rc" > /var/lib/hermes-llama/rc
"""
NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,80}$")
REPO_RE = re.compile(r"^[A-Za-z0-9._-]{1,96}/[A-Za-z0-9._-]{1,96}$")
EXTRA_RE = re.compile(r"^[][A-Za-z0-9_.,:=+()|^ -]{1,300}$")
TUNE_LOG = "/var/log/llama-setup-tune.log"
FILE_RE = re.compile(r"^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*\.gguf$")
ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")


def env():
    vals = {}
    try:
        with open(ENV_FILE, encoding="utf-8") as f:
            for line in f:
                k, sep, v = line.strip().partition("=")
                if sep and re.match(r"^[A-Z_][A-Z0-9_]*$", k):
                    vals[k] = v.strip().strip("'\"")
    except OSError:
        pass
    return vals


def busy():
    return subprocess.run(["systemctl", "is-active", "-q", UNIT]).returncode == 0


_SRC = [b"", 0.0]  # setup-llama.sh and when it was downloaded: one /local action makes several calls


def llama(*args, timeout=60):
    """Runs the latest setup-llama.sh with args: (exit code, output)."""
    if not _SRC[0] or time.time() - _SRC[1] > 60:
        with urllib.request.urlopen(f"{LLAMA_URL}?{int(time.time())}", timeout=30) as r:
            _SRC[0], _SRC[1] = r.read(), time.time()
    src = _SRC[0]
    p = subprocess.run(["bash", "-s", "--", *args], input=src, capture_output=True, timeout=timeout)
    return p.returncode, p.stdout


_KEPT = {}  # answers one /local action asks for again within seconds: key -> (time, value)


def _kept(key, ttl, make):
    hit = _KEPT.get(key)
    if hit and time.time() - hit[0] < ttl:
        return hit[1]
    val = make()
    # Not kept: an empty answer (the next try may work) and a list read during a switch (out of date when it ends)
    if val and not busy():
        _KEPT[key] = (time.time(), val)
    return val


def fits(repo):
    """Files of a repo that fit, kept 10 minutes: the picker, the command and /switch all ask."""
    return _kept(("fits", repo), 600, lambda: _fits(repo))


def models():
    """The model list, kept 30 seconds and dropped when a switch starts."""
    return _kept("models", 30, _models)


def _fits(repo):
    """Files of a repo that fit: {"gpu", "ram", "files": [{file, gb, rec}]}; None for a bad or empty repo."""
    rc, out = llama("fits", repo, timeout=120)
    if rc not in (0, 2, 3):  # 2 no model files, 3 nothing fits
        raise RuntimeError("fits failed")
    lines = out.decode("utf-8", "replace").splitlines()
    head = lines[0].split() if lines and lines[0].startswith("@@fit") else []
    res = {"gpu": head[1] if len(head) > 2 else "", "ram": head[2] if len(head) > 2 else "", "files": []}
    for line in lines[1:]:
        parts = line.split("|")
        if len(parts) >= 2 and FILE_RE.match(parts[0]):
            res["files"].append({"file": parts[0], "gb": parts[1], "rec": len(parts) > 2 and parts[2] == "rec"})
    return None if rc == 2 else res


def _models():
    """setup-llama.sh presets, from the latest script: [{name, label, state}]."""
    rc, out = llama("presets")
    if rc:
        raise RuntimeError("presets failed")
    rows = []
    for line in out.decode("utf-8", "replace").splitlines():
        parts = line.split("|")
        if len(parts) >= 2 and NAME_RE.match(parts[0]):
            rows.append({"name": parts[0], "label": parts[1], "state": parts[2] if len(parts) > 2 else ""})
    return rows


_STARTING = threading.Lock()  # one request at a time checks busy() and starts, or a second one empties the log


def start_switch(args, extra=""):
    _KEPT.pop("models", None)
    os.makedirs(STATE_DIR, exist_ok=True)
    with open(os.path.join(STATE_DIR, "run.sh"), "w", encoding="utf-8") as f:
        f.write(RUNNER)
    try:
        os.remove(os.path.join(STATE_DIR, "rc"))
    except OSError:
        pass
    open(LOG, "w").close()
    cmd = ["systemd-run", f"--unit={UNIT}", "--collect", "--quiet", "-E", "HOME=/root", "-E", "LLM_CALLER=hermes",
           "-E", f"LLM_ARGS=switch {args}"]
    user = subprocess.run(["id", "-nu", "1000"], capture_output=True, text=True).stdout.strip()
    if user:
        cmd += ["-E", f"SUDO_USER={user}"]
    if extra:
        cmd += ["-E", f"LLM_EXTRA={extra}"]  # the model service runs as the share's owner, as from the menu
    cmd += ["bash", os.path.join(STATE_DIR, "run.sh"), LLAMA_URL]
    return subprocess.run(cmd, capture_output=True, timeout=30).returncode == 0


def _tail(path, lines):
    try:
        with open(path, "rb") as f:
            f.seek(0, 2)
            f.seek(max(0, f.tell() - 200000))
            text = ANSI.sub("", f.read().decode("utf-8", "replace"))
    except OSError:
        return ""
    rows = [ln.rsplit("\r", 1)[-1].rstrip() for ln in text.split("\n")]
    return "\n".join([r for r in rows if r.strip()][-lines:])


def diag():
    """The last switch's own output, llama-server's log of the last trial and this VM's hardware; no keys."""
    e = env()
    def run(*cmd):
        try:
            return subprocess.run(cmd, capture_output=True, text=True, timeout=20).stdout
        except (OSError, subprocess.TimeoutExpired):
            return ""
    gpu = run("nvidia-smi", "--query-gpu=name,memory.total,driver_version", "--format=csv,noheader").strip()
    ram = run("free", "-g").split("\n")[1:2]
    llama = os.path.realpath("/opt/llama/current")
    out = {"switch_log": _tail(LOG, 80), "server_log": _tail(TUNE_LOG, 120), "gpu": gpu,
           "ram": " ".join(ram).split()[1:2], "llama_cpp": os.path.basename(llama),
           "running": {k.lower(): e.get(k, "") for k in ("MODEL_LABEL", "N_CPU_MOE", "MODEL_OT", "CTX", "VISION")}}
    key = e.get("LLAMA_API_KEY", "")
    if key:
        out = json.loads(json.dumps(out).replace(key, "<key>"))
    return out


def _pinned(key):
    """True when the running model's split is pinned (setup-llama.sh's tuning file: key|n|tok/s|pinned|...)."""
    try:
        with open("/etc/llama/tuning", encoding="utf-8") as f:
            return any(ln.split("|")[0] == key and ln.split("|")[3:4] == ["1"] for ln in f)
    except OSError:
        return False


_LAYERS = {}


def _layers(path):
    """Number of layers (<arch>.block_count) in a GGUF file's header, or "" when it cannot be read."""
    import struct
    if not path:
        return ""
    try:
        key = (path, os.path.getmtime(path))
    except OSError:
        return ""
    if key in _LAYERS:
        return _LAYERS[key]
    size = {0: 1, 1: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 7: 1, 10: 8, 11: 8, 12: 8}
    found = ""
    try:
        with open(path, "rb") as f:
            def take(n):
                b = f.read(n)
                if len(b) != n:
                    raise ValueError("short read")
                return b

            def text():
                return take(struct.unpack("<Q", take(8))[0]).decode("utf-8", "replace")

            def skip(t):
                if t == 8:
                    f.seek(struct.unpack("<Q", take(8))[0], 1)
                elif t == 9:
                    et, n = struct.unpack("<IQ", take(12))
                    if et in size:
                        f.seek(size[et] * n, 1)
                    else:
                        for _ in range(n):
                            skip(et)
                elif t in size:
                    f.seek(size[t], 1)
                else:
                    raise ValueError("unknown type")

            if take(4) != b"GGUF":
                raise ValueError("not GGUF")
            _ver, _tensors, kvs = struct.unpack("<IQQ", take(20))
            for _ in range(min(kvs, 100000)):
                k = text()
                t = struct.unpack("<I", take(4))[0]
                if k.endswith(".block_count") and t in (4, 5, 10, 11):
                    found = str(struct.unpack({4: "<I", 5: "<i", 10: "<Q", 11: "<q"}[t], take(size[t]))[0])
                    break
                skip(t)
    except (OSError, ValueError, struct.error):
        found = ""
    _LAYERS[key] = found
    return found


SERVICE = "llama"  # the model server; its state is the switch, here and in the menus of setup-hermes and setup-llama


def _unit():
    """What systemd says of the model server: (state, times it was started again by itself)."""
    out = subprocess.run(["systemctl", "show", SERVICE, "-p", "ActiveState", "-p", "NRestarts"],
                         capture_output=True, text=True, timeout=20).stdout
    vals = dict(line.split("=", 1) for line in out.splitlines() if "=" in line)
    n = vals.get("NRestarts", "")
    return vals.get("ActiveState", ""), int(n) if n.isdigit() else 0


def server_state():
    """on, loading, off (stopped on purpose, or a VM without the service) or failed (it stops while loading)."""
    active, restarts = _unit()
    if active in ("inactive", "deactivating", ""):
        return "off"
    if active not in ("active", "reloading"):
        return "failed"  # failed, or waiting to be started again
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{env().get('PORT') or 8080}/health", timeout=3):
            return "on"
    except OSError:  # 503 while it loads, or not listening yet
        return "failed" if restarts else "loading"


def _get(e, path, timeout):
    return urllib.request.urlopen(urllib.request.Request(
        f"http://127.0.0.1:{e.get('PORT') or 8080}{path}",
        headers={"Authorization": f"Bearer {e.get('LLAMA_API_KEY', '')}"}), timeout=timeout)


def _answering():
    """"yes" while the server writes a reply, "maybe" when it does not say, else ""."""
    e = env()
    if e.get("ON_DEMAND") == "on" and _asleep(e):
        return ""  # /slots would load the model
    try:
        with _get(e, "/slots", 5) as r:
            return "yes" if any(s.get("is_processing") for s in json.loads(r.read() or b"[]")) else ""
    except urllib.error.HTTPError as exc:
        return "" if exc.code == 503 else "maybe"  # 503: the model is loading, so there is no reply to cut
    except urllib.error.URLError as exc:
        return "" if isinstance(exc.reason, ConnectionRefusedError) else "maybe"
    except (OSError, ValueError, AttributeError, TypeError):  # no answer in time: loading it for a request, or busy
        return "maybe"


def turn(on, now=False):
    """Starts or stops the model server: (HTTP code, answer)."""
    e = env()
    out = {"label": e.get("MODEL_LABEL") or e.get("MODEL_ALIAS") or ""}
    with _STARTING:  # no switch starts meanwhile, and a running one starts the server itself
        if busy():
            return 409, {"error": "busy"}
        active = _unit()[0]
        if on:
            changed = active not in ("active", "reloading")
            if changed:
                subprocess.run(["systemctl", "start", SERVICE], capture_output=True, timeout=60)
                if _unit()[0] not in ("active", "reloading"):
                    return 500, {"error": "did not start"}
            return 200, {**out, "on": True, "changed": changed, "state": "loading" if changed else server_state()}
        if active == "inactive":
            return 200, {**out, "on": False, "changed": False, "state": "off"}
        reply = "" if now or active not in ("active", "reloading") else _answering()
        if reply:
            return 409, {"error": "answering", "sure": reply == "yes"}
        subprocess.run(["systemctl", "stop", SERVICE], capture_output=True, timeout=110)  # back once it has ended
        active = _unit()[0]
        if active == "failed":  # it had to be killed: still off, and the menus read it so
            subprocess.run(["systemctl", "reset-failed", SERVICE], capture_output=True, timeout=20)
        elif active != "inactive":
            return 500, {"error": "did not stop"}
        return 200, {**out, "on": False, "changed": True, "state": "off"}


def _asleep(e):
    """True when the server runs but the model has left the GPU (setup-llama.sh on-demand); asking does not load it."""
    try:
        with _get(e, "/props", 3) as r:
            return json.loads(r.read() or b"{}").get("is_sleeping") is True
    except (OSError, ValueError, AttributeError):  # also while it loads: no answer until it has
        return False


def status():
    e = env()
    try:
        with open(LOG, "rb") as f:
            f.seek(0, 2)
            f.seek(max(0, f.tell() - 65536))
            text = ANSI.sub("", f.read().decode("utf-8", "replace"))
    except OSError:
        text = ""
    lines = [ln.rsplit("\r", 1)[-1].strip() for ln in text.split("\n")]
    step = next((m.group(1) for ln in reversed(lines) for m in [re.search(r"Step \d/\d\s+(.+)$", ln)] if m), "")
    # curl's progress bar redraws the unfinished last line with \r, as hermes-llm.sh reads it
    bar = [s for s in text.rsplit("\n", 1)[-1].split("\r") if s.strip()]
    pct = re.findall(r"(\d+(?:\.\d+)?)%", bar[-1]) if bar else []
    last = next((ln for ln in reversed(lines) if ln.startswith(("[ OK ]", "[FAIL]", "[WARN]"))), "")
    try:
        with open(os.path.join(STATE_DIR, "rc"), encoding="utf-8") as f:
            rc = int(f.read().strip() or "1")
    except (OSError, ValueError):
        rc = None
    run = busy()
    state = server_state()
    up = state in ("on", "loading")
    demand = e.get("ON_DEMAND") == "on"
    return {
        "busy": run, "step": step if run else "", "progress": (pct[-1] + "%") if run and pct else "",
        "rc": None if run else rc, "last": last[7:].strip() if last else "", "server": "running" if up else "stopped",
        "state": state,
        "model": {**{k.lower(): e.get(k, "") for k in ("MODEL_ALIAS", "MODEL_LABEL", "CTX", "THINKING", "VISION",
                                                       "N_CPU_MOE", "TOKENS_PER_SEC")},
                  "on_demand": demand, "asleep": demand and state == "on" and _asleep(e),
                  "pinned": _pinned(e.get("TUNED_FOR", "")), "layers": _layers(e.get("MODEL_PATH", ""))},
    }


class Handler(BaseHTTPRequestHandler):
    server_version = "llama-remote"
    timeout = 30  # seconds a silent connection is kept

    def log_message(self, *_a):
        pass  # requests are not logged: nothing secret, nothing useful

    def _send(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _authorized(self):
        key = env().get("LLAMA_API_KEY", "")
        got = self.headers.get("Authorization", "")
        return bool(key) and hmac.compare_digest(got.encode(), f"Bearer {key}".encode())

    def _start(self, args, extra, downloaded):
        with _STARTING:
            if busy():
                return self._send(409, {"error": "busy"})
            was_off = _unit()[0] == "inactive"
            started = start_switch(args, extra)
        if not started:
            return self._send(500, {"error": "could not start"})
        return self._send(202, {"started": True, "downloaded": downloaded, "was_off": was_off})

    def do_GET(self):
        if self.path == "/health":
            return self._send(200, {"ok": True})
        if not self._authorized():
            return self._send(401, {"error": "wrong key"})
        try:
            if self.path == "/models":
                return self._send(200, {"models": models(), "busy": busy()})
            if self.path == "/status":
                return self._send(200, status())
            if self.path == "/diag":
                return self._send(200, diag())
            url = urllib.parse.urlsplit(self.path)
            if url.path == "/fits":
                repo = (urllib.parse.parse_qs(url.query).get("repo") or [""])[0]
                if not REPO_RE.match(repo):
                    return self._send(400, {"error": "bad repo"})
                res = fits(repo)
                return self._send(200, res) if res is not None else self._send(404, {"error": "no gguf"})
        except Exception as exc:  # report, never crash the service
            return self._send(502, {"error": type(exc).__name__})
        return self._send(404, {"error": "not found"})

    def do_POST(self):
        if not self._authorized():
            return self._send(401, {"error": "wrong key"})
        if self.path not in ("/switch", "/server"):
            return self._send(404, {"error": "not found"})
        try:
            size = int(self.headers.get("Content-Length") or 0)
            body = json.loads(self.rfile.read(max(0, min(size, 4096))) or b"{}")
            if self.path == "/server":
                if not isinstance(body.get("on"), bool):
                    return self._send(400, {"error": "bad request"})
                return self._send(*turn(body["on"], body.get("now") is True))
            name, repo, file, extra = (str(body.get(k, "")) for k in ("model", "repo", "file", "extra"))
        except (ValueError, AttributeError):
            return self._send(400, {"error": "bad request"})
        except (OSError, subprocess.SubprocessError) as exc:
            return self._send(502, {"error": type(exc).__name__})
        if busy():
            return self._send(409, {"error": "busy"})
        if extra and not EXTRA_RE.match(extra):
            return self._send(400, {"error": "bad extra flags"})
        if repo or file:
            if not REPO_RE.match(repo) or not FILE_RE.match(file):
                return self._send(400, {"error": "bad repo or file"})
            try:
                res = fits(repo)
            except Exception as exc:
                return self._send(502, {"error": type(exc).__name__})
            if not res or not any(f["file"] == file for f in res["files"]):
                return self._send(404, {"error": "file does not fit or is not in the repo"})
            return self._start(f"{repo} {file}", extra, False)
        try:
            found = next((m for m in models() if m["name"] == name), None)
        except Exception as exc:
            return self._send(502, {"error": type(exc).__name__})
        if not found:
            return self._send(404, {"error": "unknown model"})
        if found["state"] == "running" and not extra:  # the one in use; it may be off
            code, out = turn(True)
            return self._send(code, {"started": False, "running": True, **out})
        return self._start(found["name"], extra, found["state"] == "downloaded")


def main():
    port = int(os.environ.get("REMOTE_PORT") or int(env().get("PORT") or 8080) + 1)
    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()


if __name__ == "__main__":
    main()
