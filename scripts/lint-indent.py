#!/usr/bin/env python3
# Purpose: Check that text on a screen with messages starts under the message text, and fix the plain cases
# =============================================================================
# Usage:
#   scripts/lint-indent.py <script>...         one "<file>|<problem>" line per problem
#   scripts/lint-indent.py --fix <script>...   also turn plain echo lines into cont, and list the files changed
# =============================================================================
import re
import sys

BLOCK = re.compile(r"# >>> (\w+)\n.*?# <<< \1", re.S)
# Text printed with spaces typed in front of it, by echo or printf, or put there by sed
TYPED = re.compile(r"""\b(?:echo|printf)\s+(?:-[en]+\s+|--\s+)*(["'])(?:\\n)*(?P<gap> +)(?=[^\s"'])""")
PIPED = re.compile(r"""\bsed\s+(["'])s/\^/(?P<gap> +)/\1""")
# A heading at the left edge ("To fix:"), under the tags instead of the text
HEADING = re.compile(r"""^\s*(?:echo;\s*)?echo\s+"(?P<gap>)[A-Z][^"$]*:"\s*$""")
# echo with plain text, after whole quotes only: inside sh -c '...' there is no cont
PLAIN = re.compile(r"""^((?:[^'"]|"[^"]*"|'[^']*')*?)\becho (["']) *(?=\S)(.*)$""")
HEREDOC = re.compile(r"""<<-?\s*["']?(\w+)["']?""")
SCREEN = re.compile(r"""^\s*(?:function\s+)?[A-Za-z_]\w*\s*\(\)|^\}|(?:^|[\s;{&|])(?:_?banner|menu|choose_long)\s""")
HELP = re.compile(r"^\s*[^\s()]*(?:--help|\bhelp)[^()]*\)")
ENDS = re.compile(r"\b(?:return|exit|continue|break)\b")
TAGGED = {"ok", "info", "warn", "working", "step", "step_skip", "cont"}


def helpers(src):
    """The functions that print a message: the shared ones, and short ones of the script that pass theirs on."""
    found = set(TAGGED)
    for name, body in re.findall(r"^(\w+)\(\) *\{(.*?)(?:^\}|\}[^\n]*$)", src, re.S | re.M):
        if body.count("\n") < 8 and re.search(r'\b(?:ok|info|warn|_put\s.*)\s+"\$(?:1|\*|@)|(?:_ASK\}|\bquestion\s.*").*\$\{?[1*@]|\bquestion\s+(?:-\w+\s+)*\w+\s+"\$\{?[1*@]', body):
            found.add(name)
    return found


def screens(src):
    """Lists of (line number, line, kind) of the lines that print: M a message, T typed spaces. One per title."""
    src = BLOCK.sub(lambda m: "\n" * m.group(0).count("\n"), src)
    message = re.compile(r"(?:^|[\s;{(&|])(?:" + "|".join(helpers(src)) + r')\s+["$-]|\bquestion\s+(?:-\w+\s+)*\w+\s+"|_ASK\}')
    screen, until, text, usage = [], None, None, False
    for n, line in enumerate(src.split("\n"), 1):
        if until:
            if line.strip() == until:
                gaps = [len(t) - len(t.lstrip(" ")) for t in text or [] if t.strip()]
                if gaps and min(gaps) != 0:
                    screen.append((start, "cat", "T", min(gaps)))
                until = text = None
            elif text is not None:
                text.append(line)
            continue
        here = HEREDOC.search(line) if "<<<" not in line else None
        if here:
            until, start = here.group(1), n
            text = [] if re.match(r"\s*cat\s+<<-?\s*[\"']?\w+[\"']?\s*$", line) else None
        if line.lstrip().startswith("#"):
            continue
        # the usage text of --help is a page of its own
        usage = (usage or bool(HELP.match(line))) and ";;" not in line
        if usage:
            continue
        if SCREEN.search(line):
            yield screen
            screen = []
        # echo inside $( ) gives text to another command
        typed = next((m for m in TYPED.finditer(line) if line[:m.start()].count("$(") <= line[:m.start()].count(")")), None) or PIPED.search(line) or HEADING.search(line)
        if typed:
            screen.append((n, line, "T", len(typed.group("gap"))))
        elif message.search(line) and not ENDS.search(line):
            screen.append((n, line, "M", 0))
    yield screen


def problems(src):
    """(line number, line, spaces it starts with, spaces the text around it starts with)"""
    for screen in screens(src):
        if not any(kind == "M" for _, _, kind, _ in screen):
            continue    # a title and plain text, such as a guide: 2 spaces, under the title
        run = []
        for item in [*screen, (0, "", "M", 0)]:
            if item[2] == "T":
                run.append(item)
                continue
            base = min([gap for *_, gap in run if gap], default=0)
            for n, line, _, gap in run:
                yield n, line, gap, min(base, 7)
            run = []


def fixed(line, gap, base):
    """The line with cont instead of echo, or None where that takes a look."""
    m = PLAIN.match(line)
    if not m or PIPED.search(line) or re.search(m.group(2) + r"\s*(?:\|(?!\|)|\d?>)", m.group(3)) or re.search(r"\becho\s*;", line):
        return None
    return f"{m.group(1)}cont {m.group(2)}{' ' * max(gap - base, 0)}{m.group(3)}"


def main(args):
    fix = "--fix" in args
    for path in (a for a in args if a != "--fix"):
        with open(path, encoding="utf-8") as f:
            src = f.read()
        lines, changed = src.split("\n"), 0
        for n, line, gap, base in list(problems(src)):
            new = fixed(line, gap, base) if fix else None
            if new:
                lines[n - 1], changed = new, changed + 1
            else:
                print(f"{path}|line {n}: text beside messages starts under their text: cont \"...\", or <command> | cont")
        if changed:
            with open(path, "w", encoding="utf-8") as f:
                f.write("\n".join(lines))
            print(f"[FIX ] {path}: {changed} lines through cont")


if __name__ == "__main__":
    main(sys.argv[1:])
