#!/usr/bin/env python3
# Run by setup-llama.sh, command "remote on" (setup-hermes.sh > Models > Local model > Telegram switching). Not run directly.
# Name: Llama Remote
# Purpose: Small web service in the GPU VM that lets Hermes list the local models and switch between them.
# =============================================================================
# Usage:
#   GET  /health           ok (no key)
#   GET  /models           [{name, label, state}]: setup-llama.sh presets, state running, downloaded or ""
#   GET  /status           the switch in progress (busy, step, progress, rc, last) and the loaded model
#   POST /switch           {"model": "<name from /models>"}: runs setup-llama.sh switch <name> in the background
# Note:
#   Every call but /health needs "Authorization: Bearer <LLAMA_API_KEY>" from /etc/llama/env.
# =============================================================================

import hmac
import json
import os
import re
import subprocess
import time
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


def models():
    """setup-llama.sh presets, from the latest script: [{name, label, state}]."""
    with urllib.request.urlopen(f"{LLAMA_URL}?{int(time.time())}", timeout=30) as r:
        src = r.read()
    out = subprocess.run(["bash", "-s", "--", "presets"], input=src, capture_output=True, timeout=60).stdout
    rows = []
    for line in out.decode("utf-8", "replace").splitlines():
        parts = line.split("|")
        if len(parts) >= 2 and NAME_RE.match(parts[0]):
            rows.append({"name": parts[0], "label": parts[1], "state": parts[2] if len(parts) > 2 else ""})
    return rows


def start_switch(name):
    os.makedirs(STATE_DIR, exist_ok=True)
    with open(os.path.join(STATE_DIR, "run.sh"), "w", encoding="utf-8") as f:
        f.write(RUNNER)
    try:
        os.remove(os.path.join(STATE_DIR, "rc"))
    except OSError:
        pass
    open(LOG, "w").close()
    cmd = ["systemd-run", f"--unit={UNIT}", "--collect", "--quiet", "-E", "HOME=/root", "-E", "LLM_CALLER=hermes",
           "-E", f"LLM_ARGS=switch {name}"]
    user = subprocess.run(["id", "-nu", "1000"], capture_output=True, text=True).stdout.strip()
    if user:
        cmd += ["-E", f"SUDO_USER={user}"]  # the model service runs as the share's owner, as from the menu
    cmd += ["bash", os.path.join(STATE_DIR, "run.sh"), LLAMA_URL]
    return subprocess.run(cmd, capture_output=True, timeout=30).returncode == 0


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
    up = subprocess.run(["systemctl", "is-active", "-q", "llama"]).returncode == 0
    return {
        "busy": run, "step": step if run else "", "progress": (pct[-1] + "%") if run and pct else "",
        "rc": None if run else rc, "last": last[7:].strip() if last else "", "server": "running" if up else "stopped",
        "model": {k.lower(): e.get(k, "") for k in ("MODEL_ALIAS", "MODEL_LABEL", "CTX", "THINKING", "VISION")},
    }


class Handler(BaseHTTPRequestHandler):
    server_version = "llama-remote"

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
        except Exception as exc:  # report, never crash the service
            return self._send(502, {"error": type(exc).__name__})
        return self._send(404, {"error": "not found"})

    def do_POST(self):
        if not self._authorized():
            return self._send(401, {"error": "wrong key"})
        if self.path != "/switch":
            return self._send(404, {"error": "not found"})
        try:
            size = int(self.headers.get("Content-Length") or 0)
            name = str(json.loads(self.rfile.read(min(size, 4096)) or b"{}").get("model", ""))
        except (ValueError, AttributeError):
            return self._send(400, {"error": "bad request"})
        if busy():
            return self._send(409, {"error": "busy"})
        try:
            found = next((m for m in models() if m["name"] == name), None)
        except Exception as exc:
            return self._send(502, {"error": type(exc).__name__})
        if not found:
            return self._send(404, {"error": "unknown model"})
        if found["state"] == "running":
            return self._send(200, {"started": False, "running": True})
        if not start_switch(found["name"]):
            return self._send(500, {"error": "could not start"})
        return self._send(202, {"started": True, "downloaded": found["state"] == "downloaded"})


def main():
    port = int(os.environ.get("REMOTE_PORT") or int(env().get("PORT") or 8080) + 1)
    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()


if __name__ == "__main__":
    main()
