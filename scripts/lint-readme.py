#!/usr/bin/env python3
# Purpose: Check readmes against the shared format and fix the note style
# =============================================================================
# Usage:
#   python3 scripts/lint-readme.py README.md docs/*.md         report problems, change nothing
#   python3 scripts/lint-readme.py --fix README.md docs/*.md   also turn notes into "- **label** - text"
# =============================================================================

import re
import sys

NUMBERED = re.compile(r'(\d+\. +)\*\*(.+?):\*\* +(.*)$')
LABEL = re.compile(r'( *- )\*\*(.+?)\*\*(.*)$')
FENCE = re.compile(r' *```')
LAST = ['References', 'Resources']


def plain(label):
    """Bold is enough; code marks stay only where markdown would eat the text (<name>, *)."""
    return re.sub(r'`([^`<*]*)`', r'\1', label)


def fix(lines):
    out, i, fenced = [], 0, False
    while i < len(lines):
        line = lines[i]
        i += 1
        if FENCE.match(line):
            fenced = not fenced
        m = None if fenced else NUMBERED.match(line)
        if not m:
            b = None if fenced else LABEL.match(line)
            out.append(f'{b[1]}**{plain(b[2])}**{b[3]}' if b else line)
            continue
        out.append(f'- **{plain(m[2])}** - {m[3]}')
        body = []
        while i < len(lines) and (lines[i].startswith(' ') or
                                  (not lines[i] and i + 1 < len(lines) and lines[i + 1].startswith(' '))):
            body.append(lines[i])
            i += 1
        cut = max(0, min((len(s) - len(s.lstrip()) for s in body if s), default=2) - 2)
        out += [s[cut:] for s in body]
    return out


def check(lines):
    heads, fenced, item, section = [], False, False, ''
    for n, line in enumerate(lines, 1):
        if FENCE.match(line):
            fenced, item = not fenced, item and line.startswith(' ')
            continue
        if fenced:
            if re.search(r'[├└]── .*?\S {2,}\S', line):
                yield n, 'tree line has a comment; put it in a note under the tree'
            continue
        if not line.strip():
            continue
        h = re.match(r'(#+) +(.*)', line)
        if h:
            item, section = False, h[2]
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
        if b and plain(b[2]) != b[2]:
            yield n, f'note "{b[2]}": no code marks in the label'
        if re.match(r' *(- |\d+\. )', line):
            item = True
        elif not (item and line.startswith(' ')) and section != 'Usage' and heads and not line.startswith('!['):
            yield n, 'text outside a list; only Usage has sentences of its own'
    first = next((s for s in lines if s.strip()), '')
    if first != '## Usage':
        yield 1, 'must start with "## Usage"'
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
