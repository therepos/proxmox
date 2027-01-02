#!/usr/bin/env python3
# Run by setup-hermes.sh, menu option "Connector > Google". Not run directly.
# Name: Hermes Help
# Purpose: The one help layout every Hermes chat command shows, and the /menu command that lists ours.
# =============================================================================
# Usage:
#   usage("gt", "<action> <item>", ["add", "list", "done"])   help text: header, Usage, List, Reference
#   hermes-help install [--home DIR] [--no-enable]                write the /menu plugin and enable it
# =============================================================================

import inspect
import os
import shutil
import subprocess
import sys

README = "https://github.com/therepos/proxmox/blob/main/docs/setup-hermes.md#commands"
HEADER = "📖"  # the emoji of Hermes' own /help
OURS = "therepos/proxmox"  # in the plugin.yaml and SKILL.md author of everything this repo installs


def page(command, sections):
    """Help text for /<command>: the header, each (heading, lines) section, then the readme link."""
    out = [f"{HEADER} **Command /{command}**"]
    for heading, lines in sections:
        out += ["", f"**{heading}**:", *lines]
    return "\n".join(out + ["", "**Reference**:", f"Refer to [GitHub readme]({README}) for details."])


def usage(command, args, actions):
    """Help text for /<command>: its name, the words after it, and one line per action: the action word alone,
    as the values it takes are in the readme (lint checks)."""
    return page(command, [("Usage", [f"/{command} {args}"]), ("List", [f"/{command} {a}" for a in actions])])


# --- /menu plugin ------------------------------------------------------------
PLUGIN_YAML = f"""name: menu
version: 1.0.0
description: "/menu command: the commands and skills from {OURS}, and the skills Hermes made (no model)."
author: {OURS} (hermes-help install)
"""

PLUGIN_PY = '''"""menu: the /menu command, listing what this Hermes has beyond its built-ins, with no model in between.

Written by `hermes-help install` (apps/hermes-help.py in therepos/proxmox); local edits are overwritten.
    Commands       plugins whose plugin.yaml names therepos/proxmox, with the label of their description
    Skills         skills whose SKILL.md author names therepos/proxmox
    Made by Hermes every other skill, except Hermes' bundled ones (.bundled_manifest) and hub installs (.hub)
The lists are read on every /menu, so new commands and skills show without a reinstall. Private chats only.
"""
import json
import logging
import os

logger = logging.getLogger(__name__)

README = __README__
HEADER = __HEADER__
OURS = __OURS__
HOME = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
_PRIVATE = ("dm", "private", "direct")
GROUP_REPLY = "/menu works in a private chat with me."


__PAGE__

def _read(path, limit=None):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read(limit) if limit else f.read()
    except OSError:
        return ""


def _ours_plugins():
    d = os.path.join(HOME, "plugins")
    try:
        names = sorted(os.listdir(d))
    except OSError:
        return set()
    return {n for n in names if n != "menu" and OURS in _read(os.path.join(d, n, "plugin.yaml"))}


def _commands():
    ours = _ours_plugins()
    try:
        from hermes_cli.plugins import get_plugin_commands
        cmds = get_plugin_commands() or {}
    except Exception:
        return [f"/{n}" for n in sorted(ours)]  # outside Hermes: our plugin folders
    lines = []
    for name, meta in sorted(cmds.items()):
        if isinstance(meta, dict) and meta.get("plugin") in ours:
            label = str(meta.get("description") or "").split(":")[0].strip()
            lines.append(f"/{name}  {label}" if label else f"/{name}")
    return lines


def _front(path):
    """(name, author) from a SKILL.md front matter."""
    text, name, author = _read(path, 4000), "", ""
    if text.startswith("---"):
        for line in text.splitlines()[1:]:
            if line.strip() == "---":
                break
            key, _, val = line.partition(":")
            if key.strip() == "name":
                name = val.strip().strip("\\"'")
            elif key.strip() == "author":
                author = val.strip()
    return name, author


def _not_local():
    """Names of Hermes' bundled skills (also ones the curator pruned) and of hub installs."""
    d = os.path.join(HOME, "skills")
    names = {ln.split(":", 1)[0].strip() for ln in _read(os.path.join(d, ".bundled_manifest")).splitlines()}
    names |= {ln.strip() for ln in _read(os.path.join(d, ".curator_suppressed")).splitlines()
              if not ln.startswith("#")}
    try:
        names |= set((json.loads(_read(os.path.join(d, ".hub", "lock.json")) or "{}").get("installed") or {}))
    except (ValueError, AttributeError):
        pass
    return names - {""}


def _skills():
    root, skip = os.path.join(HOME, "skills"), _not_local()
    ours, made = set(), set()
    for here, dirs, files in os.walk(root):
        dirs[:] = [d for d in dirs if not d.startswith(".")]
        if "SKILL.md" not in files:
            continue
        name, author = _front(os.path.join(here, "SKILL.md"))
        name = name or os.path.basename(here)
        if OURS in author:
            ours.add(name)
        elif name not in skip and os.path.basename(here) not in skip:
            made.add(name)
    return sorted(ours), sorted(made)


def menu_text():
    ours, made = _skills()
    return page("menu", [("Commands", _commands() or ["none"]), ("Skills", ours or ["none"]),
                         ("Made by Hermes", made or ["none"])])


def _get(source, key, default=""):
    if isinstance(source, dict):
        return source.get(key, default)
    return getattr(source, key, default)


async def _menu(raw_args: str = "", source=None, platform: str = "", **_kw):
    if source is not None and str(_get(source, "chat_type", "dm") or "dm").lower() not in _PRIVATE:
        return GROUP_REPLY
    try:
        return menu_text()
    except Exception:
        logger.warning("/menu failed", exc_info=True)
        return "Couldn't read the commands and skills just now; try again."


def register(ctx):
    ctx.register_command("menu", _menu, description="Our commands and skills")
'''


def _write(path, text):
    try:
        with open(path, encoding="utf-8") as f:
            if f.read() == text:
                return
    except OSError:
        pass
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(tmp, path)
    print(f"WROTE {path}")


def cmd_install(args):
    home, enable = os.environ.get("HERMES_HOME") or "/opt/data", True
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
            print(f"hermes-help install: unknown option {a}.", file=sys.stderr)
            return 2
    home = os.path.abspath(home)
    plugin_py = (PLUGIN_PY.replace("__README__", repr(README)).replace("__HEADER__", repr(HEADER))
                 .replace("__OURS__", repr(OURS)).replace("__PAGE__", inspect.getsource(page), 1))
    plugin = os.path.join(home, "plugins", "menu")
    _write(os.path.join(plugin, "plugin.yaml"), PLUGIN_YAML)
    _write(os.path.join(plugin, "__init__.py"), plugin_py)
    hint = "To turn on /menu: hermes plugins enable menu, then restart the gateway."
    cli = next((c for c in (shutil.which("hermes"), "/opt/hermes/.venv/bin/hermes") if c and os.access(c, os.X_OK)),
               None) if enable else None
    if not cli:
        print(hint)
        return 0
    try:
        r = subprocess.run([cli, "plugins", "enable", "--no-allow-tool-override", "menu"],
                           env=dict(os.environ, HERMES_HOME=home), stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=120)
    except (OSError, subprocess.TimeoutExpired):
        print(hint)
        return 0
    print("Plugin menu enabled." if r.returncode == 0 else f"Couldn't enable the plugin. {hint}")
    return 0


if __name__ == "__main__":
    if sys.argv[1:2] == ["install"]:
        sys.exit(cmd_install(sys.argv[2:]))
    sys.exit("Usage: hermes-help install [--home DIR] [--no-enable]")
