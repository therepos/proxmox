#!/usr/bin/env python3
# Purpose: Check readmes against the shared format and fix the note style
# =============================================================================
# Usage:
#   python3 scripts/lint-readme.py README.md docs/*.md         report problems, change nothing
#   python3 scripts/lint-readme.py --fix README.md docs/*.md   also put notes on one line as "- **label** - text"
# =============================================================================

import re
import sys

NUMBERED = re.compile(r'(\d+\. +)\*\*(.+?):\*\* +(.*)$')
LABEL = re.compile(r'( *- )\*\*(.+?)\*\*(.*)$')
FENCE = re.compile(r' *```')
ITEM = re.compile(r' *(- |\d+\. )')
MAX = 180  # characters: a note is a reminder, not a guide
LAST = ['References', 'Resources']


def plain(label):
    """Bold is enough; a label with <name> or * needs a plain word instead, so it is left for a person."""
    return re.sub(r'`([^`<*]*)`', r'\1', label)


def fix(lines):
    out, fenced, note = [], False, False
    for line in lines:
        if FENCE.match(line):
            fenced, note = not fenced, False
        elif not fenced:
            m, b = NUMBERED.match(line), LABEL.match(line)
            if m:
                line = f'- **{plain(m[2])}** - {m[3]}'
            elif b:
                line = f'{b[1]}**{plain(b[2])}**{b[3]}'
            elif note and line.startswith(' ') and line.strip() and not ITEM.match(line):
                out[-1] = f'{out[-1].rstrip()} {line.strip()}'
                continue
            note = bool(m or b)
        out.append(line)
    return out


def check(lines):
    heads, fenced, usage, depth = [], False, 0, -1
    for n, line in enumerate(lines, 1):
        if FENCE.match(line):
            fenced = not fenced
            continue
        if fenced:
            if re.search(r'[├└]── .*?\S {2,}\S', line):
                yield n, 'tree line has a comment; put it in a note under the tree'
            continue
        if not line.strip():
            continue
        h = re.match(r'(#+) +(.*)', line)
        if h:
            section, depth = h[2], -1
            if h[1] != '##':
                yield n, f'"{line}": use ## headings only'
            if section in heads:
                yield n, f'section "{section}" appears twice'
            heads.append(section)
            continue
        if NUMBERED.match(line):
            yield n, 'numbered note; write "- **label** - text"'
        b = LABEL.match(line)
        if b and not b[3].startswith(' - '):
            yield n, f'note "{b[2]}": write "- **label** - text"'
        if re.match(r' *(- |\d+\. +)(`|\*\*[^*]*`)', line):
            yield n, 'starts with code; open with a plain word, e.g. "- **root** - `<id>.pw` is the password"'
        size = len(re.sub(r'\]\(\S+?\)', ']', line))
        if size > MAX:
            yield n, f'{size} characters; keep it to {MAX}, one line to jog the memory'
        if ITEM.match(line):
            level, odd = divmod(len(line) - len(line.lstrip()), 2)
            if odd or level > depth + 1:
                yield n, 'indent a sub-note 2 spaces under its parent'
            depth = level
            if b and re.fullmatch(r' - (`[^`]*`[,. ]*)+', b[3]):
                yield n, f'note "{b[2]}" is only code; say what it is for first'
        elif line.startswith(' '):
            yield n, 'note runs over a line; keep it to one'
        elif heads == ['Usage']:
            usage += 1
            if usage > 1:
                yield n, 'Usage is one line: what it does and where'
        elif heads and not line.startswith('!['):
            yield n, 'text outside a list; only Usage has a line of its own'
    first = next((s for s in lines if s.strip()), '')
    if first != '## Usage':
        yield 1, 'must start with "## Usage"'
    if len(heads) > 1 and heads[1] != 'Structure':
        yield 1, 'the section after Usage is "## Structure"'
    tail = [h for h in heads if h in LAST]
    if tail and heads[-len(tail):] != [h for h in LAST if h in tail]:
        yield 1, 'References, then Resources, come last'
    if fenced:
        yield len(lines), 'code block is not closed'


def main():
    args = sys.argv[1:]
    do_fix = '--fix' in args
    files = [a for a in args if a != '--fix']
    if not files or any(f.startswith('-') for f in files):
        sys.exit('Usage: lint-readme.py [--fix] <readme>...')
    bad = 0
    for f in files:
        with open(f, encoding='utf-8') as fh:
            text = fh.read()
        lines = text.split('\n')
        if do_fix:
            lines = fix(lines)
            new = '\n'.join(lines)
            if new != text:
                with open(f, 'w', encoding='utf-8') as fh:
                    fh.write(new)
                print(f'[FIX ] {f}: note style')
        for n, msg in check(lines):
            bad += 1
            print(f'[FAIL] {f}: line {n}: {msg}')
    sys.exit(1 if bad else 0)


main()
