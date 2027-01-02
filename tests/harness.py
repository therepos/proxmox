#!/usr/bin/env python3
# Purpose: Run single functions of a script, or a whole script, against stub commands and temp paths
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests                 run every test
#   python3 -m unittest discover -s tests -p test_x.py    run one file
# =============================================================================

import fcntl
import importlib.machinery
import importlib.util
import os
import pty
import re
import select
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.dont_write_bytecode = True

_FUNC = re.compile(r"^(?:function\s+)?([A-Za-z_][\w-]*)\s*\(\)")
_VAR = re.compile(r"^(?:(?:declare|readonly|local|export)\s+(?:-\w+\s+)*)?([A-Za-z_]\w*)\+?=")


def _parses(text):
    return subprocess.run(["bash", "-n"], input=text, text=True, capture_output=True).returncode == 0


def _blocks(lines, pattern):
    """Top-level blocks that start with pattern: {name: [source, ...]}."""
    # One bash call for a whole script: every function ends at its first closing line. When bash refuses
    # that (a closing line inside a heredoc), or a function starts in another, each is looked at on its own.
    quick, i = {}, 0
    while i < len(lines):
        m = pattern.match(lines[i])
        end = m and next((j for j in range(i, len(lines))
                          if re.search(r"^[})]", lines[j]) or (j == i and re.search(r"\}\s*(#.*)?$", lines[j]))), None)
        if end is None:
            i += 1
            continue
        if any(pattern.match(line) for line in lines[i + 1:end + 1]):   # it ended earlier, on an indented line
            return _blocks_one_by_one(lines, pattern)
        quick.setdefault(m.group(1), []).append("\n".join(lines[i:end + 1]))
        i = end + 1
    found = [b for blocks in quick.values() for b in blocks]
    # Text in a heredoc can look like closing lines and functions that fit together: check those on their own
    if found and _parses("\n".join(found) + "\n") and all(_parses(b + "\n") for b in found if "<<" in b):
        return quick
    return _blocks_one_by_one(lines, pattern)


def _blocks_one_by_one(lines, pattern):
    """The same, each block cut where bash first accepts it as complete."""
    found, i = {}, 0
    while i < len(lines):
        m = pattern.match(lines[i])
        if not m:
            i += 1
            continue
        end = None
        for j in range(i, len(lines)):
            # a function ends on a line that closes it; only those lines are worth asking bash about
            if pattern is _FUNC and not re.search(r"^[})]|[})]\s*(#.*)?$", lines[j]):
                continue
            if _parses("\n".join(lines[i:j + 1]) + "\n"):
                end = j
                break
        if end is None:
            i += 1
            continue
        found.setdefault(m.group(1), []).append("\n".join(lines[i:end + 1]))
        i = end + 1
    return found


# question without a terminal's keys, for a test that puts something else in the place of /dev/tty: each answer is a
# line, "<" is Back and an Esc byte goes to the main menu (tests/test_question.py presses the real keys)
QUESTION = r"""question() {
  local _qo="" _qa=""
  while [[ "$1" == -* ]]; do _qo+="$1"; shift; done
  _BACK=0; printf -v "$1" '%s' ''; busy_done
  if (( _MENU_HOME )); then _BACK=1; return 1; fi
  { IFS= read -r _qa </dev/tty; } 2>/dev/null || [[ -n "$_qa" ]] || return 2
  [[ "$_qo" == *k* ]] || { _qa="${_qa#"${_qa%%[![:space:]]*}"}"; _qa="${_qa%"${_qa##*[![:space:]]}"}"; }
  if [[ "$_qa" == $'\033' ]] && _q_home; then question_home; fi
  if [[ "$_qa" == "<" || "$_qa" == $'\033' ]] || { [[ -z "$_qa" ]] && ! _q_enter "$2"; }; then _BACK=1; return 1; fi
  printf -v "$1" '%s' "$_qa"
}"""


class Result:
    def __init__(self, proc, calls):
        self.rc, self.out, self.err = proc.returncode, proc.stdout, proc.stderr
        self.text = proc.stdout + proc.stderr
        self.calls = calls          # one "name arg arg" line per stub command that ran

    def __repr__(self):
        return f"rc={self.rc}\n--- out\n{self.out}\n--- err\n{self.err}\n--- calls\n" + "\n".join(self.calls)


class Script:
    """A bash script whose functions can be run without running the script."""

    _cache = {}

    def __new__(cls, path):
        if path not in cls._cache:
            self = super().__new__(cls)
            self.path = ROOT / path
            self.text = self.path.read_text(encoding="utf-8")
            lines = self.text.split("\n")
            self.funcs = _blocks(lines, _FUNC)
            self._lines, self._vars = lines, None
            cls._cache[path] = self
        return cls._cache[path]

    def func(self, name):
        """Source of a function; the last definition wins, as in bash."""
        return self.funcs[name][-1]

    def var(self, name):
        """Source of a top-level assignment (the first one)."""
        for i, line in enumerate(self._lines):
            m = _VAR.match(line)
            if m and m.group(1) == name:
                for j in range(i, len(self._lines)):
                    text = "\n".join(self._lines[i:j + 1])
                    if _parses(text + "\n"):
                        return text
        raise KeyError(name)

    def block(self, name):
        """A shared block, e.g. admonition, with the variables its functions need."""
        return self.text.split(f"\n# >>> {name}\n", 1)[1].split(f"\n# <<< {name}\n", 1)[0]

    def run(self, code, vars=(), stubs=None, env=None, paths=None, stdin="", strict=True, timeout=60, keys=None):
        """Run code with every function of the script defined, and nothing else of it run.

        vars:  names of top-level assignments to define too
        stubs: {"qm": "echo running"}: commands put first on PATH; each call is logged in .calls
        paths: {"/etc/pve": tmp}: paths rewritten in the script's own code
        keys:  [("Port [8080]:", "81\\r"), ...]: run it on a terminal, and press these keys once their text shows
        """
        parts = ["set -euo pipefail"] if strict else []
        parts += [self.block(b) for b in ("admonition", "menu", "question", "steps") if f"\n# >>> {b}\n" in self.text]
        parts += [self.var(v) for v in vars]
        parts += [blocks[-1] for blocks in self.funcs.values()]
        if "question" in self.funcs and any("/dev/tty" in p for p in paths or {}):
            parts.append(QUESTION)
        return self._go(_swap("\n".join(parts), paths) + "\n" + code + "\n", [], stubs, env, stdin, timeout, keys)

    def main(self, *args, stubs=None, env=None, paths=None, stdin="", timeout=60, keys=None):
        """Run the whole script with arguments; no terminal without keys (see run)."""
        text = self.text
        if any("/dev/tty" in p for p in paths or {}):
            text = text.replace("\n# <<< question\n", f"\n{QUESTION}\n# <<< question\n", 1)
        return self._go(_swap(text, paths), list(args), stubs, env, stdin, timeout, keys)

    @staticmethod
    def _go(text, args, stubs, env, stdin, timeout, keys=None):
        # A stand-in command that outlives the script can still write its log line while the folder is removed
        with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as tmp:
            bin_, log = Path(tmp, "bin"), Path(tmp, "calls")
            bin_.mkdir()
            log.touch()
            # Nothing is ever installed, removed or restarted by a test, and logs stay in the temp folder
            never = {n: 'echo "not stubbed: ${0##*/}" >&2; exit 100' for n in ("apt", "apt-get", "reboot", "shutdown")}
            text = re.sub(r"(?<![\w./-])/var/log(?=/)", f"{tmp}/log", text)
            Path(tmp, "log").mkdir()
            for name, body in {**never, **(stubs or {})}.items():
                f = bin_ / name
                f.write_text(f'#!/bin/bash\nprintf "%s\\n" "{name}${{*:+ $*}}" >> "{log}"\n{body}\n')
                f.chmod(0o755)
            script = Path(tmp, "script.sh")
            script.write_text(text, encoding="utf-8")
            full = {"PATH": f"{bin_}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
                    "HOME": tmp, "LANG": "C.UTF-8", "TERM": "dumb", "TMPDIR": tmp, **(env or {})}
            if keys is not None:
                proc = _on_a_terminal(["bash", str(script), *args], full, tmp, timeout, keys)
                return Result(proc, log.read_text().splitlines())
            # its own session has no terminal, so /dev/tty reads fail as in an unattended run
            proc = subprocess.run(["bash", str(script), *args], input=stdin, text=True, capture_output=True,
                                  env=full, cwd=tmp, timeout=timeout, start_new_session=True)
            return Result(proc, log.read_text().splitlines())


def _on_a_terminal(command, env, cwd, timeout, keys):
    """Run command on a terminal of its own; what it printed is in stdout, without colours and cursor moves."""
    fd, child = pty.openpty()
    fcntl.ioctl(child, termios.TIOCSWINSZ, struct.pack("HHHH", 50, 120, 0, 0))
    proc = subprocess.Popen(command, stdin=child, stdout=child, stderr=child, env=env, cwd=cwd, start_new_session=True,
                            preexec_fn=lambda: fcntl.ioctl(0, termios.TIOCSCTTY, 0))
    os.close(child)
    out, seen, keys, end = "", 0, list(keys), time.monotonic() + timeout
    while True:
        ready = select.select([fd], [], [], 0.1)[0]
        try:
            data = os.read(fd, 65536) if ready else None
        except OSError:                 # it ended
            break
        if data:
            out += data.decode("utf-8", "replace")
            continue
        plain = re.sub(r"\x1b\[[\d;?]*[A-Za-z]", "", out)
        at = plain.find(keys[0][0], seen) if keys else -1
        if at >= 0:                     # quiet, and the text shows
            seen = len(plain)
            os.write(fd, keys.pop(0)[1].encode())
        elif time.monotonic() > end:
            os.killpg(proc.pid, signal.SIGKILL)
            out += f"\n--- still waiting, for {keys[0][0]!r}" if keys else "\n--- still waiting"
            break
    os.close(fd)
    out = re.sub(r"\x1b\[[\d;?]*[A-Za-z]", "", out).replace("\r", "")
    return subprocess.CompletedProcess(command, proc.wait(), out, "")


def _swap(text, paths):
    for old, new in (paths or {}).items():
        text = text.replace(old, str(new))
    return text


def load_py(path, name=None):
    """Import a Python helper from its file, without running its main."""
    name = name or re.sub(r"\W", "_", Path(path).stem)
    loader = importlib.machinery.SourceFileLoader(name, str(ROOT / path))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(name, loader))
    sys.modules[name] = module
    loader.exec_module(module)
    return module


class TempCase(unittest.TestCase):
    """A test case with a temp folder in self.tmp."""

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp, True)

    def write(self, name, text="", mode=None):
        f = self.tmp / name
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text(text, encoding="utf-8")
        if mode is not None:
            os.chmod(f, mode)
        return f
