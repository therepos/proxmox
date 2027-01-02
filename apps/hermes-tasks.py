#!/usr/bin/env python3
# Run by setup-hermes.sh, menu option "Connector > Google". Not run directly.
# Name: Hermes Tasks
# Purpose: The owner's default Google Tasks list for Hermes, plus the /gt command and its skill.
# =============================================================================
# Usage:
#   hermes-tasks add "<title>"                       add one task, title verbatim (skips an open task with that title)
#   hermes-tasks list                                open tasks, numbered
#   hermes-tasks done "<text>"                       mark one open task done (exact title, else one unique substring)
#   hermes-tasks preview                             items on stdin, one per line: what would be added, and a CODE
#   hermes-tasks add-many --yes CODE                 add exactly the items of the last preview
#   hermes-tasks install [--home DIR] [--no-enable]  write the /gt plugin and the google-tasks-add skill, enable it
# Exit codes:
#   0  done (including "Already on your list")
#   1  Google error
#   2  usage error (bad arguments, empty input)
#   3  done: no match or several matches; nothing changed
#   4  Google sign-in missing, expired or without Tasks permission
#   5  couldn't reach Google Tasks (network, or Google busy)
#   6  add-many: CODE is not the last preview's code; nothing added
# =============================================================================
import hashlib
import http.client
import json
import os
import re
import select
import shutil
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

HOME = os.environ.get("HERMES_HOME") or "/opt/data"
OWN_TOKEN = os.path.join(HOME, "google_token.json")
CLIENT = os.path.join(HOME, "google_client_secret.json")
STATE = os.path.join(HOME, "state", "hermes_tasks_preview.json")
TOKEN_URL = "https://oauth2.googleapis.com/token"
API = "https://tasks.googleapis.com/tasks/v1/lists/@default/tasks"
TASKS_SCOPES = ("https://www.googleapis.com/auth/tasks",)
TRIES, TIMEOUT = 2, 10  # the /gt plugin gives up after 25 s
NETWORK = (urllib.error.URLError, TimeoutError, ConnectionError, socket.timeout, http.client.HTTPException)

FIX = "on the Proxmox host run setup-hermes.sh > Connector > Google."
MSG_SIGNIN = f"Google sign-in needs renewing: {FIX}"
MSG_NOT_CONNECTED = f"Google isn't connected to Hermes: {FIX}"
MSG_SCOPE = f"Hermes' Google sign-in has no permission for Google Tasks: {FIX}"
MSG_NETWORK = "Couldn't reach Google Tasks; try again in a minute."


class Fail(Exception):
    def __init__(self, msg, code):
        super().__init__(msg)
        self.msg = msg
        self.code = code


# --- Google ------------------------------------------------------------------
def _http(method, url, data=None, headers=None, form=False, tries=TRIES):
    body, headers = None, dict(headers or {})
    if data is not None:
        if form:
            body = urllib.parse.urlencode(data).encode()
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        else:
            body = json.dumps(data).encode()
            headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=body, method=method, headers=headers)
    for attempt in range(tries):
        last = attempt == tries - 1
        try:
            with urllib.request.urlopen(req, timeout=TIMEOUT) as r:
                raw = r.read()
                return json.loads(raw) if raw else {}
        except urllib.error.HTTPError as e:
            try:
                err = json.loads(e.read() or b"{}")
            except (ValueError, *NETWORK):
                err = {}
            err = err if isinstance(err, dict) else {}
            if e.code in (429, 500, 502, 503, 504):
                if not last:
                    time.sleep(1)
                    continue
                raise Fail("Google Tasks is busy right now; try again in a minute.", 5)
            raise _http_fail(e.code, err)
        except NETWORK:
            if not last:
                time.sleep(1)
                continue
            raise Fail(MSG_NETWORK, 5)
    raise Fail(MSG_NETWORK, 5)


def _http_fail(status, err):
    kind = err.get("error") if isinstance(err.get("error"), str) else ""
    if kind in ("invalid_grant", "unauthorized_client") or status == 401:
        return Fail(MSG_SIGNIN, 4)
    if kind in ("invalid_client", "deleted_client"):
        return Fail(f"Hermes' Google app was deleted or its secret changed: {FIX}", 4)
    detail = err.get("error") if isinstance(err.get("error"), dict) else {}
    text = detail.get("message") or ""
    off = re.search(r"has not been used in project \S+ before or it is disabled.*?(https://\S+)", text)
    if off:
        return Fail("The Google Tasks API is switched off in your Google project. Turn it on here, wait a minute, "
                    f"then try again: {off.group(1)}", 1)
    if status == 403:
        if "insufficient" in text.lower() or "scope" in text.lower():
            return Fail(MSG_SCOPE, 4)
        return Fail("Google refused access to Google Tasks (permission denied).", 1)
    if status == 404:
        return Fail("That task no longer exists in Google Tasks.", 1)
    return Fail(f"Google Tasks returned an error (HTTP {status}).", 1)


def _access_token():
    """A fresh access token from the google-workspace sign-in (google_token.json, read only)."""
    try:
        with open(OWN_TOKEN) as f:
            tok = json.load(f)
    except FileNotFoundError:
        raise Fail(MSG_NOT_CONNECTED, 4)
    except (OSError, ValueError, UnicodeDecodeError):
        raise Fail(MSG_SIGNIN, 4)
    if not isinstance(tok, dict) or not tok.get("refresh_token"):
        raise Fail(MSG_NOT_CONNECTED, 4)
    scopes = tok.get("scopes") or tok.get("scope") or []
    scopes = scopes.split() if isinstance(scopes, str) else scopes
    if scopes and not any(s in scopes for s in TASKS_SCOPES):
        raise Fail(MSG_SCOPE, 4)
    cid, secret = tok.get("client_id"), tok.get("client_secret")
    if not cid or not secret:
        try:
            with open(CLIENT) as f:
                c = json.load(f)
            c = c.get("installed") or c.get("web") or c
            cid, secret = c["client_id"], c["client_secret"]
        except (OSError, ValueError, KeyError, AttributeError, TypeError):
            raise Fail(f"Hermes has no Google app yet: {FIX}", 4)
    r = _http("POST", TOKEN_URL, {"client_id": cid, "client_secret": secret, "refresh_token": tok["refresh_token"],
                                  "grant_type": "refresh_token"}, form=True)
    if not r.get("access_token"):
        raise Fail(MSG_NETWORK, 5)
    return r["access_token"]


class Tasks:
    def __init__(self):
        self.auth = {"Authorization": f"Bearer {_access_token()}"}

    def open_tasks(self):
        out, page = [], None
        while True:
            q = {"maxResults": 100, "showCompleted": "false", "showHidden": "false"}
            if page:
                q["pageToken"] = page
            r = _http("GET", API + "?" + urllib.parse.urlencode(q), headers=self.auth)
            out += [t for t in r.get("items", [])
                    if t.get("status") == "needsAction" and (t.get("title") or "").strip()]
            page = r.get("nextPageToken")
            if not page:
                break
        out.sort(key=lambda t: (t.get("parent") or "", t.get("position") or ""))  # Google's own order
        return out

    def insert(self, title):
        try:
            _http("POST", API, {"title": title}, headers=self.auth, tries=1)
        except Fail as f:
            if f.code != 5:
                raise
            time.sleep(1)  # Google may have saved it and only the answer got lost: look before sending it again
            if not any(_key(t["title"]) == _key(title) for t in self.open_tasks()):
                _http("POST", API, {"title": title}, headers=self.auth, tries=1)

    def complete(self, task_id):
        _http("PATCH", f"{API}/{urllib.parse.quote(task_id, safe='')}", {"status": "completed"}, headers=self.auth)


# --- helpers -----------------------------------------------------------------
_BULLET = re.compile(r"^(?:[-*•→]+|\d+[.)])\s+")


def _norm(s):
    return " ".join((s or "").split())


def _key(s):
    return _norm(s).casefold()


def _stdin_text():
    """stdin text, or "" when there is none (a terminal, /dev/null, or a pipe nobody writes to)."""
    try:
        if sys.stdin is None or sys.stdin.closed or sys.stdin.isatty():
            return ""
        ready, _, _ = select.select([sys.stdin], [], [], 0.5)
        return sys.stdin.read() if ready else ""
    except (OSError, ValueError):
        return ""


def _parse_items(data):
    items, seen = [], set()
    for line in data.splitlines():
        item = _norm(_BULLET.sub("", _norm(line)))
        if item and _key(item) not in seen:
            seen.add(_key(item))
            items.append(item)
    return items


def _code(items):
    return hashlib.sha256("\n".join(_key(i) for i in items).encode("utf-8")).hexdigest()[:6].upper()


def _save_preview(items):
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    tmp = STATE + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump({"code": _code(items), "items": items, "saved": int(time.time())}, fh)
    os.replace(tmp, STATE)


def _load_preview():
    try:
        with open(STATE, encoding="utf-8") as fh:
            data = json.load(fh)
        items = [_norm(i) for i in data.get("items", []) if _norm(i)]
        if items and data.get("code") == _code(items):
            return data["code"], items
    except (OSError, ValueError, AttributeError, TypeError):
        pass
    return None, None


def _clear_preview():
    try:
        os.remove(STATE)
    except OSError:
        pass


def _numbered(titles):
    return "\n".join(f"{i}. {t}" for i, t in enumerate(titles, 1))


def _plan(svc, items):
    existing = {_key(t["title"]) for t in svc.open_tasks()}
    return [i for i in items if _key(i) not in existing], [i for i in items if _key(i) in existing]


# --- commands ----------------------------------------------------------------
def cmd_add(args):
    title = " ".join(args).strip()
    if not title:
        raise Fail("Nothing to add: the title is empty.", 2)
    svc = Tasks()
    for t in svc.open_tasks():
        if _key(t["title"]) == _key(title):
            print(f"Already on your list: {t['title'].strip()}")
            return 0
    svc.insert(title)
    print(f"Added to Google Tasks: {title}")
    return 0


def cmd_list(args):
    if args:
        raise Fail("hermes-tasks list takes nothing after it.", 2)
    tasks = Tasks().open_tasks()
    if not tasks:
        print("Your Google Tasks list is empty.")
        return 0
    print(f"Open tasks ({len(tasks)}):")
    print(_numbered(t["title"].strip() for t in tasks))
    return 0


def cmd_done(args):
    text = _norm(" ".join(args))
    if not text:
        raise Fail("Say which task to mark done.", 2)
    svc = Tasks()
    tasks = svc.open_tasks()
    exact = [t for t in tasks if _key(t["title"]) == _key(text)]
    matches = exact[:1] if exact else [t for t in tasks if _key(text) in _key(t["title"])]
    if len(matches) == 1:
        svc.complete(matches[0]["id"])
        print(f"Marked done: {matches[0]['title'].strip()}")
        return 0
    if not matches:
        if not tasks:
            print(f'No open task matches "{text}": your Google Tasks list is empty. Nothing changed.')
        else:
            print(f'No open task matches "{text}". Nothing changed. Open tasks:')
            print(_numbered(t["title"].strip() for t in tasks))
        return 3
    print(f'Several open tasks match "{text}". Nothing changed. Which one?')
    print(_numbered(t["title"].strip() for t in matches))
    return 3


def cmd_preview(args):
    if args:
        raise Fail("hermes-tasks preview reads the items from stdin, one per line.", 2)
    items = _parse_items(_stdin_text())
    if not items:
        raise Fail("No items given: put one item per line on stdin.", 2)
    new, dupes = _plan(Tasks(), items)
    if not new:
        _clear_preview()
        print("Nothing new to add: every item is already on your list:")
        print(", ".join(dupes))
        return 0
    _save_preview(items)
    print(f"Will add {len(new)} item(s) to Google Tasks:")
    print(_numbered(new))
    if dupes:
        print("Already on your list (skipped): " + ", ".join(dupes))
    print(f"CODE {_code(items)}: reply ok to add these.")
    return 0


def cmd_add_many(args):
    if len(args) != 2 or args[0] != "--yes":
        raise Fail("hermes-tasks add-many needs --yes CODE (run hermes-tasks preview first).", 2)
    want = args[1].strip().upper()
    saved_code, saved = _load_preview()
    if saved and saved_code.upper() == want:
        items = saved  # exactly what the owner saw; stdin (if any) is ignored
    else:
        items = _parse_items(_stdin_text())
        if not items or _code(items) != want:
            raise Fail(f"Code {want or '(none)'} isn't the last preview's code. Nothing added; "
                       "run hermes-tasks preview again.", 6)
    svc = Tasks()
    new, dupes = _plan(svc, items)
    added = []
    try:
        for title in new:
            svc.insert(title)
            added.append(title)
    except Fail as f:
        missing = [t for t in new if t not in added]
        lines = [f"Added {len(added)} item(s): " + ", ".join(added)] if added else []
        lines.append(f"{f.msg} Not added: " + ", ".join(missing))
        raise Fail("\n".join(lines), f.code)
    _clear_preview()
    if added:
        print(f"Added {len(added)} item(s) to Google Tasks:")
        print(_numbered(added))
        if dupes:
            print("Already on your list (skipped): " + ", ".join(dupes))
    else:
        print("Nothing added: every item is already on your list.")
    return 0


# --- install -----------------------------------------------------------------
PLUGIN_YAML = """name: gt
version: 3.0.0
description: "/gt command: Google Tasks add, list, done through hermes-tasks (no model)."
author: therepos/proxmox (hermes-tasks install)
"""

PLUGIN_PY = '''"""gt: the /gt command for the owner's default Google Tasks list, answered by hermes-tasks with no model.

Written by `hermes-tasks install` (apps/hermes-tasks.py in therepos/proxmox); local edits are overwritten.
The reply is exactly what hermes-tasks printed, so nothing can be summarised, reworded or invented.
    /gt add <item>    -> hermes-tasks add "<item>"    (verbatim, commas and all)
    /gt list          -> hermes-tasks list            (trailing punctuation ignored: "/gt list." works)
    /gt done <item>   -> hermes-tasks done "<item>"   (trailing punctuation dropped)
    /gt, an unknown action, or add/done without an item -> the usage reply (nothing changes)
A pasted list (several lines) needs item extraction, so it goes to the agent as a normal message (google-tasks-add
skill). /gt works in private chats only; the gateway already decides who may talk to Hermes.
"""
from __future__ import annotations

import asyncio
import logging
import os
import sys

logger = logging.getLogger(__name__)

TOOL = __TOOL__
TIMEOUT_S = 25
_TRAIL = ".,!?;:~ \\t"
_PRIVATE = ("dm", "private", "direct")
USAGE = __USAGE__
LIST_HINT = ("That's several lines: paste the list as a normal message (without /gt) "
             "and I'll sort it into tasks.")
GROUP_REPLY = "/gt works in a private chat with me."


def _tool():
    home = os.path.join(os.environ.get("HERMES_HOME") or "/opt/data", "bin", "hermes-tasks")
    return TOOL if os.path.isfile(TOOL) else home


def _route(rest: str):
    """("run", args) or ("reply", text) for the text after /gt."""
    rest = (rest or "").strip()
    if not rest:
        return ("reply", USAGE)
    if "\\n" in rest:
        return ("reply", LIST_HINT)
    action, _, item = rest.partition(" ")
    action, item = action.rstrip(_TRAIL).lower(), item.strip()
    if action == "list" and not item.rstrip(_TRAIL):
        return ("run", ["list"])
    if action == "add" and item:
        return ("run", ["add", item])
    if action == "done" and item.rstrip(_TRAIL).strip():
        return ("run", ["done", item.rstrip(_TRAIL).strip()])
    if action == "add":
        return ("reply", 'Say what to add, e.g. "/gt add milk".')
    if action == "done":
        return ("reply", 'Say which task to mark done, e.g. "/gt done milk". Send "/gt list" to see your tasks.')
    return ("reply", f'Not sure what to do with "{rest}". Start with add, list or done:\\n' + USAGE)


def _get(source, key, default=""):
    if isinstance(source, dict):
        return source.get(key, default)
    return getattr(source, key, default)


def _private(source) -> bool:
    if source is None:
        return True  # CLI / desktop: the owner's own session
    return str(_get(source, "chat_type", "dm") or "dm").lower() in _PRIVATE


async def _task(raw_args: str = "", source=None, platform: str = "", **_kw):
    if not _private(source):
        return GROUP_REPLY
    kind, val = _route(raw_args)
    if kind == "reply":
        return val
    try:
        proc = await asyncio.create_subprocess_exec(
            sys.executable, _tool(), *val, stdin=asyncio.subprocess.DEVNULL,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT)
        try:
            out, _ = await asyncio.wait_for(proc.communicate(), timeout=TIMEOUT_S)
        except asyncio.TimeoutError:
            try:
                proc.kill()
            except ProcessLookupError:
                pass
            return "Google Tasks is slow right now; try again."
    except Exception:
        logger.warning("/gt failed", exc_info=True)
        return "Couldn't run Google Tasks just now; try again. If it keeps failing, tell me."
    reply = out.decode("utf-8", "replace").strip() or "Done."
    if proc.returncode == 3 and val[0] == "done":
        reply += '\\n\\nReply "/gt done <exact task name>" to pick one.'
    return reply


def register(ctx):
    ctx.register_command("gt", _task, description="Google Tasks: add, list, done",
                         args_hint="add <item> | list | done <item>")
'''

SKILL_TEXT = """---
name: google-tasks-add
description: "Use for Google Tasks requests or a pasted shopping list."
version: 5.0.0
author: therepos/proxmox (hermes-tasks install)
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: [Google, Tasks, Shopping]
    related_skills: [google-workspace]
---

# Google Tasks

The owner's default Google Tasks list. Always run `/opt/data/bin/hermes-tasks`. Never use the session todo tool, never `google_api.py tasks` (especially never `tasks delete`), never ask which list.

**Your whole reply = the tool's output pasted in full, every line, nothing added or removed. Never summarise it (not "33 open tasks", the actual list).**

The owner's shortcut is the `/gt <action> <item>` command (`/gt add milk`, `/gt list`, `/gt done milk`). The gt plugin answers it before any model sees it, so you only get tasks asked for in words, and pasted lists.

| The owner's message | Run |
|---|---|
| show / list my tasks | `/opt/data/bin/hermes-tasks list` |
| mark X done, X is done | `/opt/data/bin/hermes-tasks done "X"` |
| add a task X, remind me to X (one item) | `/opt/data/bin/hermes-tasks add "X"` with X as the owner wrote it |
| a pasted list or shopping list (several lines) | the list steps below |

Add rules: X exactly as the owner wrote the item, no reformatting. A single line with commas is ONE item: "add a task milk, eggs" → `/opt/data/bin/hermes-tasks add "milk, eggs"`. If X contains `"` or `$`, use single quotes instead: `/opt/data/bin/hermes-tasks add 'X'`.

`hermes-tasks done` exit code 3 means no single match; nothing changed. Show the owner the output and ask which one, then run `hermes-tasks done` with the answer.

## List steps (pasted list)

1. Extract product items only. Drop headers/categories, bullets, arrows, numbering, prices, pack-price asides like `(2 for $6.40)`, reasons, and everything under a "skip"/"avoid"/"never buy" heading.
2. Format each item: all lowercase; brand first as one word (two-word brand joined with a hyphen); one space; then the rest joined with hyphens. No verbs ("buy"), no punctuation. Keep a size like `1kg` only if it distinguishes the product.
   - "Everyday / with whey → Marigold HL Low Fat High Calcium" → `marigold hl-low-fat`
   - "Highest protein per cup → MEN Skyr 21g" → `men skyr`
   - "Cheapest bulk → Marigold Non Fat 1kg (2 for $6.40)" → `marigold non-fat-1kg`
   - "Farmers Union Greek Style 1kg" → `farmers-union greek-1kg`
   - "Chobani No Sugar Added" → `chobani no-sugar-added`
3. Run the preview, items one per line (`EOF` must be alone at the start of its line):

```bash
/opt/data/bin/hermes-tasks preview <<'EOF'
marigold hl-low-fat
men skyr
EOF
```

   Send the owner the output exactly. It ends with `CODE XXXXXX`. Nothing is added yet; hermes-tasks remembers these items.

4. Wait. Only when the owner replies "ok" (or "yes"/"go"), run with that code and NOTHING else (no item lines):

```bash
/opt/data/bin/hermes-tasks add-many --yes XXXXXX
```

   hermes-tasks adds exactly the items from the preview. If the owner asks for changes instead, change the items and go back to step 3 (the new preview gives a new code).

5. Send the output exactly. If it says the code isn't the last preview's code, go back to step 3.

## Errors

Every hermes-tasks output is already the message for the owner, including errors (sign-in, network). Send it as is. Do not retry, do not try other tools, do not re-authorize anything.

## Changing the tool

`hermes-tasks install` writes this skill and the gt plugin from apps/hermes-tasks.py in github.com/therepos/proxmox; local edits are overwritten. Change it by PR.
"""


def _write(path, text):
    """Write text to path unless it already holds it; print what happened."""
    try:
        with open(path, encoding="utf-8") as f:
            if f.read() == text:
                print(f"UNCHANGED {path}")
                return
    except OSError:
        pass
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(tmp, path)
    print(f"WROTE {path}")


def _hermes_cli():
    for c in (shutil.which("hermes"), "/opt/hermes/.venv/bin/hermes"):
        if c and os.access(c, os.X_OK):
            return c
    return None


def cmd_install(args):
    home, enable = HOME, True
    rest = list(args)
    while rest:
        a = rest.pop(0)
        if a == "--home" and rest:
            home = rest.pop(0)
        elif a.startswith("--home="):
            home = a.split("=", 1)[1]
        elif a == "--no-enable":
            enable = False
        else:
            raise Fail(f"hermes-tasks install: unknown option {a}.", 2)
    home = os.path.abspath(home)
    installed = os.path.join(home, "bin", "hermes-tasks")
    tool = installed if os.path.isfile(installed) else os.path.realpath(__file__)
    plugin_py = PLUGIN_PY.replace("__TOOL__", repr(tool)).replace("__USAGE__", repr(_help_usage()), 1)
    plugin = os.path.join(home, "plugins", "gt")
    _write(os.path.join(plugin, "plugin.yaml"), PLUGIN_YAML)
    _write(os.path.join(plugin, "__init__.py"), plugin_py)
    _write(os.path.join(home, "skills", "productivity", "google-tasks-add", "SKILL.md"), SKILL_TEXT)
    hint = "To turn on /gt: hermes plugins enable gt, then restart the gateway."
    cli = _hermes_cli() if enable else None
    env = dict(os.environ, HERMES_HOME=home)
    _drop_old_plugin(cli, home, env)
    if not cli:
        print(hint)
        return 0
    try:
        r = subprocess.run([cli, "plugins", "enable", "--no-allow-tool-override", "gt"], env=env,
                           stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                           text=True, timeout=120)
    except (OSError, subprocess.TimeoutExpired):
        print(hint)
        return 0
    if r.returncode == 0 and "already enabled" in r.stdout:
        print("Plugin gt already enabled.")
    elif r.returncode == 0:
        print("Plugin gt enabled; restart the gateway to load /gt.")
    else:
        print(f"Couldn't enable the plugin. {hint}")
    return 0


def _help_usage():
    """/gt's help text from hermes-help (next to this file, or /opt/data/bin): one layout for every command."""
    import importlib.machinery
    import importlib.util
    here = os.path.dirname(os.path.abspath(__file__))
    for path in (os.path.join(here, "hermes-help"), os.path.join(here, "hermes-help.py"), "/opt/data/bin/hermes-help"):
        if os.path.isfile(path):
            loader = importlib.machinery.SourceFileLoader("hermes_help", path)
            mod = importlib.util.module_from_spec(importlib.util.spec_from_loader("hermes_help", loader))
            loader.exec_module(mod)
            return mod.usage("gt", "<action> <item>", ["add", "list", "done"])
    raise Fail("hermes-help is missing; run setup-hermes > Connector > Google to reinstall.", 2)


def _drop_old_plugin(cli, home, env):
    """Turn off and delete the plugins of the old /task and /gtasks names, so they leave Telegram's menu."""
    for name in ("task", "gtasks"):
        old = os.path.join(home, "plugins", name)
        try:
            with open(os.path.join(old, "plugin.yaml")) as f:
                if "therepos/proxmox" not in f.read():
                    continue  # someone else's plugin of that name
        except OSError:
            continue
        if cli:
            try:
                subprocess.run([cli, "plugins", "disable", name], env=env, stdin=subprocess.DEVNULL,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
            except (OSError, subprocess.TimeoutExpired):
                pass
        shutil.rmtree(old, ignore_errors=True)
        print(f"Removed the old /{name} command.")


# --- main --------------------------------------------------------------------
def _help():
    lines, inside = [], False
    with open(os.path.realpath(__file__), encoding="utf-8") as f:
        for line in f:
            if line.startswith("# Usage:"):
                inside = True
            elif inside and line.startswith("# ==="):
                break
            if inside:
                lines.append(line[2:].rstrip())
    return "\n".join(lines)


COMMANDS = {"add": cmd_add, "list": cmd_list, "done": cmd_done, "preview": cmd_preview,
            "add-many": cmd_add_many, "install": cmd_install}


def main(argv):
    if not argv or argv[0] in ("-h", "--help", "help"):
        print(_help())
        return 0 if argv else 2
    func = COMMANDS.get(argv[0])
    if not func:
        raise Fail(f"hermes-tasks: say add, list, done, preview or add-many (not {argv[0]}). "
                   "Run 'hermes-tasks --help' for usage.", 2)
    return func(argv[1:])


if __name__ == "__main__":
    try:
        rc = main(sys.argv[1:])
    except Fail as f:
        print(f.msg)
        rc = f.code
    except KeyboardInterrupt:
        rc = 130
    except NETWORK:
        print(MSG_NETWORK)
        rc = 5
    except Exception as exc:  # never a traceback: agents and the plugin relay output to the owner
        print(f"Something went wrong talking to Google Tasks ({type(exc).__name__}).")
        rc = 1
    sys.exit(rc)
