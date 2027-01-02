#!/usr/bin/env bash
# Purpose: Check scripts against AGENTS.md and fix what is safe to fix
# =============================================================================
# Usage:
#   scripts/lint.sh                    check all scripts, change nothing
#   scripts/lint.sh --fix              also fix bootstrap, shared blocks, text indent, SCRIPT_VERSION, readme notes
#   scripts/lint.sh --changed <base>   only scripts changed since <base>
# =============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1

FIX=0
BASE=""
while (( $# )); do
    case "$1" in
        --fix)     FIX=1 ;;
        --changed) BASE="${2:?--changed needs a base, e.g. origin/main}"; shift ;;
        *)         echo "Unknown option '$1'"; exit 2 ;;
    esac
    shift
done

# Files that change the rules for every script: when one changes, check everything.
FULL_CHECK_TRIGGERS=(scripts/sync-codes.sh scripts/lint.sh .github/workflows/ci-lint.yml)

ALL_APPS=(apps/*.sh)
ALL_HELPERS=(scripts/*.sh)
ALL_PY=(scripts/*.py)

if [[ -n "$BASE" ]]; then
    git merge-base "$BASE" HEAD >/dev/null 2>&1 || { echo "[FAIL] No common commit with '$BASE': fetch it, or check the name"; exit 2; }
    mapfile -t CHANGED < <({ git diff --name-only --diff-filter=ACMR "$BASE"...HEAD
                             git diff --name-only --diff-filter=ACMR HEAD
                             git ls-files --others --exclude-standard; } 2>/dev/null | sort -u)
    full=0
    for t in "${FULL_CHECK_TRIGGERS[@]}"; do
        grep -qx "$t" <<<"$(printf '%s\n' "${CHANGED[@]}")" && { full=1; echo "[INFO] $t changed: checking every script"; }
    done
    if (( ! full )); then
        APPS=(); HELPERS=(); PY=()
        for f in "${CHANGED[@]}"; do
            [[ -f "$f" ]] || continue
            case "$f" in
                apps/*.sh)                            APPS+=("$f") ;;
                scripts/*.sh)                         HELPERS+=("$f") ;;
                scripts/*.py)                         PY+=("$f") ;;
            esac
            # a supporting script's change gives its setup-<app>.sh a new version too
            case "$f" in
                apps/setup-*|apps/report-*) ;;
                apps/*-*.sh|apps/*-*.py)
                    o="apps/setup-$(basename "$f" | cut -d- -f1).sh"
                    [[ -f "$o" ]] && APPS+=("$o") ;;
            esac
        done
        mapfile -t APPS < <(printf '%s\n' "${APPS[@]}" | sort -u | sed '/^$/d')
        echo "[INFO] Checking $(( ${#APPS[@]} + ${#HELPERS[@]} + ${#PY[@]} )) changed script(s) since $BASE"
    fi
fi
if [[ -z "$BASE" ]] || (( full )); then
    APPS=("${ALL_APPS[@]}"); HELPERS=("${ALL_HELPERS[@]}"); PY=("${ALL_PY[@]}")
fi

REPO_RAW="https://github.com/therepos/proxmox/raw/main"
oneliner() { printf '# bash <(wget -qLO- %s/%s?$(date +%%s))' "$REPO_RAW" "$1"; }
# line 2 holds a bootstrap, current or the older bash -c "$(wget ...)" form
is_bootstrap() { [[ "$1" == '# bash <(wget'* || "$1" == '# bash -c "$(wget'* ]]; }

# SCRIPT_VERSION: yyyy.mm.dd.n (UTC), a new one whenever a script changes since the base
VBASE="${BASE:-}"; [[ -n "$VBASE" ]] || { git rev-parse -q --verify origin/main >/dev/null && VBASE=origin/main; }
# where this branch left the base: a file the same as there did not change here, whatever main did since
MBASE=""; [[ -z "$VBASE" ]] || MBASE="$(git merge-base "$VBASE" HEAD 2>/dev/null)" || MBASE="$VBASE"
same_here() { [[ -n "$MBASE" ]] && git cat-file -e "$MBASE:$1" 2>/dev/null && git diff --quiet "$MBASE" -- "$1" 2>/dev/null; }
ver_of() { sed -n 's/^SCRIPT_VERSION="\([^"]*\)".*/\1/p' | head -1; }
# supp_changed <apps/setup-app.sh>: 0 when one of its supporting scripts (apps/<app>-*.sh|py) changed here and differs from the base
supp_changed() {
    local app s
    app="$(basename "$1" .sh)"; app="${app#setup-}"
    for s in apps/"$app"-*.sh apps/"$app"-*.py; do
        [[ -f "$s" ]] || continue
        ! same_here "$s" || continue
        git cat-file -e "$VBASE:$s" 2>/dev/null || return 0
        git diff --quiet "$VBASE" -- "$s" 2>/dev/null || return 0
    done
    return 1
}
# ver_stale <file>: 0 when the file needs a new version (none, malformed, or changed with the base's version);
# a setup script counts as changed when one of its supporting scripts did, so its banner shows a new copy
ver_stale() {
    local f="$1" cur old
    cur="$(ver_of < "$f")"
    [[ "$cur" =~ ^[0-9]{4}\.[0-9]{2}\.[0-9]{2}\.[0-9]+$ ]] || return 0
    [[ -n "$VBASE" ]] && git cat-file -e "$VBASE:$f" 2>/dev/null || return 1
    if same_here "$f"; then [[ "$f" == apps/setup-* ]] && supp_changed "$f" || return 1; fi
    local base; base="$(git show "$VBASE:$f"; echo x)"; base="${base%x}"
    # cmp stops at the first difference; 2>/dev/null hides the writers' "Broken pipe"
    if cmp -s <(printf '%s' "$base" 2>/dev/null | grep -v '^SCRIPT_VERSION=' 2>/dev/null) \
              <(grep -v '^SCRIPT_VERSION=' "$f" 2>/dev/null); then
        [[ "$f" == apps/setup-* ]] && supp_changed "$f" || return 1
    fi
    old="$(printf '%s' "$base" | ver_of)"
    [[ -n "$old" && "$(printf '%s\n%s\n' "$old" "$cur" | sort -V | tail -1)" == "$old" ]]
}
ver_next() {
    local f="$1" today old n=1
    today="$(date -u +%Y.%m.%d)"
    [[ -n "$VBASE" ]] && old="$(git show "$VBASE:$f" 2>/dev/null | ver_of)" || old=""
    [[ "$old" == "$today".* ]] && n=$(( ${old##*.} + 1 ))
    printf '%s.%s' "$today" "$n"
}

errors=0
bad() { printf '[FAIL] %s: %s\n' "$1" "$2"; errors=$((errors + 1)); }
note() { printf '[WARN] %s: %s\n' "$1" "$2"; }

# --- Safe fixes --------------------------------------------------------------
if (( FIX )); then
    for f in "${APPS[@]}"; do
        [[ -f "$f" ]] || continue
        l2="$(sed -n 2p "$f")"
        want="$(oneliner "$f")"
        # main scripts always carry the bootstrap; supporting scripts only if they already had one
        if [[ "$l2" != "$want" ]] && { [[ "$f" == apps/setup-* || "$f" == apps/report-* ]] || is_bootstrap "$l2"; }; then
            if is_bootstrap "$l2"; then
                awk -v w="$want" 'NR==2{print w; next} {print}' "$f" > "$f.tmp"
            else
                awk -v w="$want" 'NR==2{print w} {print}' "$f" > "$f.tmp"
            fi
            cat "$f.tmp" > "$f" && rm -f "$f.tmp"
            echo "[FIX ] $f: bootstrap"
        fi
    done
    for f in "${APPS[@]}"; do
        if grep -qE '^\s*menu "' "$f" && ! grep -qE '^# (>>>|<<<) menu$' "$f"; then
            awk '{print} /^# <<< admonition$/{print "# >>> menu"; print "# <<< menu"}' "$f" > "$f.tmp"
            cat "$f.tmp" > "$f" && rm -f "$f.tmp"
            echo "[FIX ] $f: added menu block"
        fi
        if grep -qE '^\s*step "' "$f" && ! grep -qE '^# (>>>|<<<) steps$' "$f"; then
            awk '{print} /^# <<< admonition$/{print "# >>> steps"; print "# <<< steps"}' "$f" > "$f.tmp"
            cat "$f.tmp" > "$f" && rm -f "$f.tmp"
            echo "[FIX ] $f: added steps block"
        fi
        if grep -qE '^[^#]*\bquestion (-\w+ )*\w+ "' "$f" && ! grep -qE '^# (>>>|<<<) question$' "$f"; then
            after=admonition; ! grep -qx '# <<< menu' "$f" || after=menu
            awk -v a="# <<< $after" '{print} $0 == a {print "# >>> question"; print "# <<< question"}' "$f" > "$f.tmp"
            cat "$f.tmp" > "$f" && rm -f "$f.tmp"
            echo "[FIX ] $f: added question block"
        fi
    done
    scripts/sync-codes.sh | sed -n 's/^updated: /[FIX ] shared blocks: /p'
    python3 scripts/lint-indent.py --fix "${APPS[@]}" | grep '^\[FIX \]'
    for f in "${APPS[@]}"; do
        [[ -f "$f" ]] && ver_stale "$f" || continue
        v="$(ver_next "$f")"
        if grep -q '^SCRIPT_VERSION=' "$f"; then
            sed -i "0,/^SCRIPT_VERSION=.*/s//SCRIPT_VERSION=\"$v\"/" "$f"
        else   # first line after the header
            n="$(awk 'NR>5 && !/^#/ {print NR; exit}' "$f")"
            sed -i "${n}i SCRIPT_VERSION=\"$v\"" "$f"
        fi
        echo "[FIX ] $f: SCRIPT_VERSION $v"
    done
fi

command -v shellcheck >/dev/null || { echo "[FAIL] shellcheck not installed (apt install shellcheck)"; exit 1; }

# --- Every bash file ---------------------------------------------------------
for f in "${APPS[@]}" "${HELPERS[@]}"; do
    [[ -f "$f" ]] || continue
    bash -n "$f" 2>/dev/null       || bad "$f" "bash syntax error (bash -n)"
    shellcheck -S warning "$f" >/dev/null || bad "$f" "shellcheck warnings (shellcheck -S warning $f)"
done

# --- Layout: scripts live in apps/ -------------------------------------------
shopt -s nullglob
for f in *.sh *.py *.ps1; do bad "$f" "scripts belong in apps/ (or scripts/ for repo helpers), not the root"; done
shopt -u nullglob

# --- Installers and tools ----------------------------------------------------
for f in "${APPS[@]}"; do
    [[ -f "$f" ]] || continue
    # main scripts: setup-<app>.sh, report-<subject>.sh; supporting scripts: <app>-<whatitdoes>.sh
    if [[ "$f" =~ ^apps/(setup|report)-[a-z0-9]+\.sh$ ]]; then
        [[ "$(sed -n 2p "$f")" == '# bash <(wget'* ]] || bad "$f" "line 2 must be the bootstrap (scripts/lint.sh --fix)"
    elif [[ "$f" =~ ^apps/([a-z0-9]+)-[a-z0-9]+\.sh$ ]]; then
        app="${BASH_REMATCH[1]}"
        [[ -f "apps/setup-$app.sh" ]] || bad "$f" "supporting script must be named <app>-<whatitdoes>.sh for an existing setup-<app>.sh"
        [[ "$(sed -n 2p "$f")" == "# Run by setup-$app.sh, menu option"* ]] \
            || bad "$f" "line 2 must be '# Run by setup-$app.sh, menu option \"...\". Not run directly.'"
    else
        bad "$f" "name must be setup-<app>.sh, report-<subject>.sh or <app>-<whatitdoes>.sh"
    fi
    # A soft limit: past it, move a feature to a supporting script.
    (( $(wc -c < "$f") <= 100000 )) || note "$f" "over 100000 bytes; move a feature to a supporting script"
    # bash -c "<script>" passes the whole script as one argument, which Linux caps at 131072 bytes.
    grep -qE '^[^#]*bash -c "\$\(wget' "$f" \
        && bad "$f" "runs a downloaded script as bash -c \"\$(wget ...)\": use src=\$(wget ...); bash <(printf '%s' \"\$src\")"
    grep -qF 'bash -c \"\$\$src\"' "$f" \
        && bad "$f" "a unit runs a downloaded script as bash -c \"\$\$src\": use bash <(printf %s \"\$\$src\")"
    grep -q 'set -euo pipefail' "$f"   || bad "$f" "missing 'set -euo pipefail'"
    grep -qx '# >>> admonition' "$f" || bad "$f" "missing admonition block"
    [[ "$(sed -n 3p "$f")" =~ ^#\ Name:\ [^\ ] ]] || bad "$f" "line 3 must be '# Name: <display name>'"
    [[ "$(sed -n 4p "$f")" == "# Purpose: "* ]] || bad "$f" "line 4 must be '# Purpose: ...'"
    awk '/^[[:space:]]*echo "=================+"$/ { if (NR - last <= 2) { found=1 } last=NR } END { exit !found }' "$f" \
        && bad "$f" "title between two ==== lines: use banner \"Title\""
    if grep -qx '# >>> root' "$f"; then
        awk -v u="SCRIPT_URL=\"https://github.com/therepos/proxmox/raw/main/$f\"" \
            '$0 == u { seen=1 } $0 == "# >>> root" { exit !seen }' "$f" \
            || bad "$f" "root block needs SCRIPT_URL=\"https://github.com/therepos/proxmox/raw/main/$f\" above it"
    fi
    if grep -qx '# >>> shortcut' "$f"; then
        grep -qx "SCRIPT_URL=\"https://github.com/therepos/proxmox/raw/main/$f\"" "$f" \
            || bad "$f" "shortcut block needs SCRIPT_URL=\"https://github.com/therepos/proxmox/raw/main/$f\""
    fi
    l2="$(sed -n 2p "$f")"
    if is_bootstrap "$l2" && [[ "$l2" != "$(oneliner "$f")" ]]; then
        bad "$f" "bootstrap (line 2) is wrong (scripts/lint.sh --fix)"
    fi
done

# --- Installers only ---------------------------------------------------------
for f in "${APPS[@]}"; do
    [[ "$f" == apps/setup-* ]] || continue
    grep -qx '# >>> root' "$f"              || bad "$f" "missing root block (# >>> root / # <<< root after SCRIPT_URL)"
done

# --- Menus: one keypress through the menu helper; long steps through step -----
for f in "${APPS[@]}"; do
    [[ "$f" == apps/report-* ]] || ! grep -qE '^\s*(echo "|hr\(\) *\{ *echo ")={5,}"' "$f" \
        || bad "$f" "hand-made title line (====): use banner, one title per screen"
    grep -qE '^\s*echo "\s*(0\) Exit|q\) Quit)' "$f" \
        && bad "$f" "hand-written menu: use the menu helper (one keypress, no Enter)"
    grep -qE '^\s*step "' "$f" && ! grep -qx '# >>> steps' "$f" \
        && bad "$f" "calls step but has no steps block (scripts/lint.sh --fix)"
    # the admonition block holds the one host test; a wrong machine is refused by need_host / need_vm
    (( $(grep -c '/etc/pve/\.version' "$f") <= 1 )) \
        || bad "$f" "own Proxmox host test: use is_pve_host, and need_host / need_vm \"Docker\" to refuse the wrong machine"
done

# read_found <exit code> <what ran>: a problem for each "<file>|<message>" line in $found, and one when the check itself crashed
read_found() {
    local f msg
    while IFS='|' read -r f msg; do [[ -z "$f" ]] || bad "$f" "$msg"; done <<<"$found"
    (( $1 == 0 )) || bad "scripts/lint.sh" "the $2 check stopped with an error (above)"
}

# --- Questions: through the question helper, which shows the way back, and with an answer to Back ---
found="$(python3 - "${APPS[@]}" <<'PY'
import re, sys
block = re.compile(r"# >>> (\w+)\n.*?# <<< \1", re.S)
call = re.compile(r'(?<![\w$"./-])question\s+(?:-\w+\s+)*[\w\[\]$]+\s+"((?:\$\([^()]*\)|[^"\\]|\\.)*)"([^\n]*)')
for f in sys.argv[1:]:
    whole = open(f, encoding="utf-8").read()
    src = block.sub(lambda m: "\n" * m.group(0).count("\n"), whole)
    src = re.sub(r"\\\n", "  ", src)            # a call that goes on over the next line
    used = False
    for n, line in enumerate(src.split("\n"), 1):
        if line.lstrip().startswith("#"):
            continue
        # a wait for any key (-n1) is no question; without </dev/tty it is the answer of a pipe
        if re.search(r"\bread\s[^|;]*</dev/tty", line) and not re.search(r"\bread\s+(?:-\w+\s+)*-\w*n\s?1", line) \
                or re.search(r"""open\(["']/dev/tty""", line) or re.search(r"\b(?:rm|cp|mv)\s+-\w*i\w*\s", line):
            print(f"{f}|'{line.strip()[:60]}': ask with question, which shows Esc Back under it")
        for m in call.finditer(line):
            used = True
            text, rest = m.groups()
            if not re.match(r"\s*(?:\|\||&&)", rest) and not re.search(r"(?:\b(?:if|while|until)|!)\s+$", line[:m.start()]):
                print(f"{f}|'{text[:60]}': say what Back does: question ... || {{ cancelled; return 0; }}")
            if "[Y/n]" in text and "_BACK" not in rest and re.match(r"""\s*\|\|\s*\w+=(?:["']?[Yy]|["']{2}|;|\s|$)""", rest):
                print(f"{f}|'{text[:60]}': Back would count as yes here: cancel when (( _BACK ))")
            if re.search(r"Enter (?:cancels|to cancel|to skip|goes back)", text):
                print(f"{f}|'{text[:60]}': leave out how to cancel; the rows under the question say it")
    if used and "\n# >>> question\n" not in whole:
        print(f"{f}|calls question but has no question block (scripts/lint.sh --fix)")
PY
)"; read_found $? question

# --- Messages and questions: one line of at most 72 characters, no lists of names ---
found="$(python3 - "${APPS[@]}" <<'PY'
import re, sys
pat = re.compile(r'\b(ok|info|warn|fail|working)\s+"((?:[^"\\]|\\.)*)"')
ask = re.compile(r'(?:\bread\s(?:-\w+\s+)*-\w*p|\b(?:ask_?yn|confirm)|(?<![$"\w])question\s(?:-\w+\s+)*\w+)\s+"((?:\$\([^()]*\)|[^"\\]|\\.)*)"')
names = re.compile(r'(?<![$"\w])question\s(?:-\w+\s+)*\w+\s+".*\[\*\]')
# A question starts with the [ASK?] tag, ${_ASK} of the admonition block. The helpers add it, so their callers pass none.
prompt = re.compile(r"""\bread\s(?:-\w+\s+)*-\w*p\s+(?!"\$\{_ASK\}[^ ])["']""")
passed = re.compile(r"""(?:\$\(|\b(?:if|while|then|&&|\|\|)\s+|^\s*)(?:ask\w*|confirm|yesno|yes_no|no_yes|prompt_yn)\s+["'](?:\s|\\n)|(?<![$"\w])question\s+(?:-\w+\s+)*\w+\s+["'](?:\s|\\n|\$\{_ASK)""")
for f in sys.argv[1:]:
    for n, line in enumerate(open(f, encoding="utf-8"), 1):
        for m in pat.finditer(line):
            if len(m.group(2)) > 72:
                print(f"{f}|line {n}: {m.group(1)} text is {len(m.group(2))} characters; keep it to 72, a summary")
        for m in ask.finditer(line):
            q = m.group(1).replace("${_ASK}", "").strip()
            if len(q) > 72:
                print(f"{f}|line {n}: question is {len(q)} characters; keep it to 72")
        if names.search(line):
            print(f"{f}|line {n}: question lists names; give a count")
        if not line.lstrip().startswith("#"):
            if prompt.search(line):
                print(f"{f}|line {n}: a question starts with the [ASK?] tag: question port \"Port [8080]: \"")
            if passed.search(line):
                print(f"{f}|line {n}: pass the question without leading spaces; the helper adds the [ASK?] tag")
PY
)"; read_found $? message

# --- Titles: the whole path from the main menu; a list as a result: through listed; the rows of the keys: the helpers' ---
found="$(python3 - "${APPS[@]}" <<'PY'
import re, sys
block = re.compile(r"# >>> (\w+)\n.*?# <<< \1", re.S)
title = re.compile(r'(?<![\w$"./-])(?:_?banner|check_list|_MENU_TITLE=|STEPS_AT=)\s*"((?:\$\([^()]*\)|[^"\\]|\\.)*)"')
result = re.compile(r'\b(?:st_)?(?:ok|info|warn)\s+"[A-Z/][^":]*: [^"]*\[\*\]')
for f in sys.argv[1:]:
    src = block.sub(lambda m: "\n" * m.group(0).count("\n"), open(f, encoding="utf-8").read())
    titles = False
    for n, line in enumerate(src.split("\n"), 1):
        if line.lstrip().startswith("#"):
            continue
        for m in title.finditer(line):
            titles = titles or "anner" in m.group(0)
            # $_TOP, or a variable that holds a path already ($at, $title, ${_MENU_TITLE:-...}), or empty
            if m.group(1) and not m.group(1).startswith("$"):
                print(f"{f}|line {n}: title '{m.group(1)[:50]}' is not the whole path: banner \"$_TOP > {m.group(1)[:20]}\"")
        if re.search(r'\bMENU_FROM="?\$\{?_MENU_FROM', line):
            print(f"{f}|line {n}: pass the path of the screen the choice opened: MENU_FROM=\"$_MENU_TITLE\"")
        if result.search(line):
            print(f"{f}|line {n}: a result that is a list: listed ok \"Commands:\" 9 \"${{names[@]}}\", one item a line")
        if re.search(r"""["'(]\s*(?:<\s+Back|Esc\s+(?:Back|Main menu))\b|\b(?:[Pp]ress|[Tt]ype|[Uu]se) (?:<|Esc)(?:\s|["'.])""", line):
            print(f"{f}|line {n}: leave out how to go back; the menu and the question show Esc Back")
    if titles and not re.search(r'^: "\$\{_TOP:=[^}"]+\}"$', src, re.M):
        print(f"{f}|has titles but no name for them: : \"${{_TOP:=Name}}\" under the admonition block")
PY
)"; read_found $? title

# --- Status messages: tags through ok/info/warn/fail, the live line through live_line ---
found="$(python3 - "${APPS[@]}" <<'PY'
import re, sys
block = re.compile(r"# >>> (\w+)\n.*?# <<< \1", re.S)
word = re.compile(r'\becho\s+(?:-e\s+)?"\s*(?:(?:Done|ERROR|Error|FAILED|Failed|WARNING|Warning|SUCCESS)[.:!"]|[A-Z][a-z]+ing [^"]*\.\.\.")')
draw = re.compile(r'(?:printf|echo -)\S*\s.*\\r(?!\\n)|(?:printf|echo)\s.*(?:\\xe2\\x9c|[\u2714\u2718\u2713\u2717])')
for f in sys.argv[1:]:
    src = block.sub(lambda m: "\n" * m.group(0).count("\n"), open(f, encoding="utf-8").read())
    for n, line in enumerate(src.split("\n"), 1):
        if line.lstrip().startswith("#"):
            continue
        if word.search(line):
            print(f"{f}|line {n}: status text without a tag: use ok, info, warn or fail")
        if re.search(r'\b(?:info|status_message "info") "[^"]*(?:\.\.\.|\u2026)"', line) and not re.search(r'\$\{\w+:0:\d+\}\.\.\."', line):
            print(f"{f}|line {n}: a wait shown by info has no live line: use step, or working \"X...\" and then ok")
        if re.search(r'\b(?:ok|status_message "success") "(?:(?:All )?[Dd]one\b|Finished|Update finished|Setup complete)|\bok "[^"]*\} of \$', line):
            print(f"{f}|line {n}: closing line: say \"Completed: 1 updated, 8 already up to date\", never Done or N of M")
        if re.search(r"exec\s+>+\s*>\(\s*tee", line):
            print(f"{f}|line {n}: own log pipe hides the live line in Webmin: use log_to <file>")
        if draw.search(line):
            print(f"{f}|line {n}: own live line or tick: use step, busy or live_line, and ok/fail")
PY
)"; read_found $? "status message"

# --- Text beside messages: under their text, through cont (shared block), never typed spaces ---
found="$(python3 scripts/lint-indent.py "${APPS[@]}")"; read_found $? "text indent"

# --- Text on screen: no "you" or "your" -----------------------------------------
found="$(python3 - "${APPS[@]}" <<'PY'
import re, sys
word = re.compile(r"\b(?:you|your|yours|yourself|yourselves)\b", re.I)
# The owner's Google account is named you: the word on its own, in quotes, compared with, or as a case branch
name = re.compile(r"""(["'])\s?you\s?\1|==\s*you\b|^\s*you\)""")
# Not shown on a screen of these scripts. Each is the start of one line; add one only for text that goes elsewhere.
ELSEWHERE = (
    'if hx "$id" send --to push "Test alert: your scheduled jobs will report here."',  # a message on the phone
    "- Files the owner gives you: ",                                                   # a note to the assistant
    "- Never delete, move or overwrite a file you did not create",                     # the same
)
def code(line):
    """The line without the comment behind it: a # after a space, outside quotes."""
    for m in re.finditer(r"\s#\s", line):
        before = re.sub(r"\\.", "", line[:m.start()])
        if before.count('"') % 2 == 0 and before.count("'") % 2 == 0:
            return line[:m.start()]
    return line
for f in sys.argv[1:]:
    for n, line in enumerate(open(f, encoding="utf-8"), 1):
        text = line.strip()
        if text.startswith("#") or text.startswith(ELSEWHERE):
            continue
        m = word.search(name.sub("", code(line)))
        if m:
            print(f"{f}|line {n}: text on screen says '{m.group(0)}': leave the word out (\"Email: \", \"in a browser\")")
PY
)"; read_found $? wording

# --- report-pve.sh counts its sections ("3 of 26"): the totals match the collect calls ---
[[ ! -f apps/report-pve.sh ]] || python3 - <<'PY' || bad "apps/report-pve.sh" "SECTIONS differs from the number of collect calls (host, or in guest_report)"
import re, sys
s = open("apps/report-pve.sh", encoding="utf-8").read()
host, guest = (int(n) for n in re.findall(r"\bSECTIONS=(\d+)", s))
sys.exit(host != len(re.findall(r"^collect ", s, re.M)) or guest != len(re.findall(r"^ +collect \"", s, re.M)))
PY

# --- Shared-block copies match the source (all scripts; fast) ----------------
scripts/sync-codes.sh --check | grep '^BROKEN: '
(( PIPESTATUS[0] == 0 )) || bad "scripts/sync-codes.sh" "shared blocks out of sync (scripts/lint.sh --fix)"

# --- Menu helper: every option has a case branch ------------------------------
MENUS=()
for f in "${APPS[@]}"; do
    grep -qE '^\s*menu "' "$f" || continue
    grep -qx '# >>> menu' "$f" || bad "$f" "calls menu but has no menu block (scripts/lint.sh --fix)"
    MENUS+=("$f")
done
# one python run for every script
found="$(python3 - "${MENUS[@]}" <<'PY'
import re, shlex, sys
for f in sys.argv[1:]:
    src = open(f).read().replace("\\\n", " ")
    lines = src.split("\n")
    for i, line in enumerate(lines):
        if not re.match(r'\s*menu "', line):
            continue
        names = [o.split("|")[0] for o in shlex.split(line.strip(), comments=True)[1:]]
        body = []
        for l in lines[i + 1:]:
            body.append(l)
            if re.match(r"\s*esac\b", l):
                break
        text = "\n".join(body)
        if 'case "$CHOICE" in' not in text:
            print(f"{f}|line {i+1}: menu is not followed by case \"$CHOICE\" in")
            continue
        for n in names:
            if n.startswith("$") or n == "--":  # dynamic list, handled by a *) branch, or a heading ("--|Models")
                continue
            pat = r'(^|[\s|(])("' + re.escape(n) + r'"|' + re.escape(n) + r')\s*[|)]'
            if not re.search(pat, text, re.M):
                print(f"{f}|line {i+1}: menu option '{n}' has no case branch")
        # Checklists name their bulk options "All" and "None"
        for n in names:
            if n in ("All on", "All off", "Add all", "Remove all", "Select all", "Clear all"):
                print(f"{f}|line {i+1}: menu option '{n}': use \"All\" / \"None\"")
        # Every screen but the main menu has Back (Esc is Back, one screen at a time); a list built
        # above the call counts when it adds Back
        if "Back" not in names and lines[i - 1].strip() != "# Main menu" \
                and not any('"Back"' in l for l in lines[max(0, i - 40):i]):
            print(f"{f}|line {i+1}: menu has no Back; only the main menu goes without ('# Main menu' on the line above)")
        if lines[i - 1].strip() == "# Main menu" and len(names) > 9:
            print(f"{f}|line {i+1}: main menu of {len(names)} options: at most 9, so every key is a number")
        # A list that grows (an array picked from by a *) branch) has letters: "--|Heading" before it, there or where
        # the array is filled
        own = next((j for j in range(i, 0, -1) if re.match(r"\w+ ?\(\) ?\{", lines[j])), 0)
        if '[@]}"' in line and "--" not in names and re.search(r"^\s*\*\)", text, re.M) \
                and not any('"--|' in l for l in lines[own:i]) and lines[i - 1].strip() != "# Fixed options" \
                and "choose_long" not in lines[own]:
            print(f"{f}|line {i+1}: a list that grows is keyed a, b, c: put \"--|Heading\" before it ('# Fixed options' above the menu if it cannot grow)")
        # An on/off row flips on the same screen: its branch, or a function it calls, ends with menu_stay
        flips = {n.split("|")[0] for n in shlex.split(line.strip(), comments=True)[1:] if re.search(r"\|\[(\$|on|off)", n)}
        # the same for rows put into an array above the call: opts+=("X|[$(...)]")
        if '[@]}"' in line:
            for l in lines[max(0, i - 40):i]:
                if re.search(r"=\(", l):
                    flips |= set(re.findall(r'"([A-Za-z][^"|$]*)\|\[(?:\$|on\]|off\])', l))
        for n in names:
            pair = {n, {"On": "Off", "Off": "On", "Enable": "Disable", "Disable": "Enable"}.get(n, "")}
            if re.match(r"Turn (on|off)\b|Turn .* (on|off)$", n) or pair <= set(names) and len(pair) == 2 and "" not in pair:
                print(f"{f}|line {i+1}: menu option '{n}': use an on/off row in the menu above (\"Name|[on]\")")
        for n in flips:
            m = re.search(r'(?:^|[\s|(])"?' + re.escape(n) + r'"?\s*\)(.*?);;', text, re.S)
            if not m or n.startswith("$"):
                continue
            code = m.group(1)
            own = re.sub(r"# >>> (\w+)\n.*?# <<< \1", "", src, flags=re.S)
            for fn in set(re.findall(r"\b[a-z]\w+\b", code)):
                d = re.search(r"^" + fn + r"\(\) ?\{.*?^\}", own, re.S | re.M)
                if d and re.search(r'^\s*menu "', d.group(0), re.M):
                    print(f"{f}|line {i+1}: on/off option '{n}' opens a menu of its own ({fn}): flip it, and put the rest in rows beside it")
            for fn in set(re.findall(r"\b[a-z]\w+\b", code)):
                d = re.search(r"^" + fn + r"\(\) ?\{.*?^\}", src, re.S | re.M)
                code += d.group(0) if d else ""
            if not re.search(r"\bmenu_(stay|back|sub)\b", code):
                print(f"{f}|line {i+1}: on/off option '{n}' stops on its own screen: end its branch with menu_stay")
        if names[0] == "Shortcut" and set(names) == {"Shortcut", "Back"}:
            print(f"{f}|line {i+1}: a Settings menu with only Shortcut: put Shortcut on the main menu")
    for i, line in enumerate(lines):
        if re.search(r'\binfo "(Cancelled|Nothing (changed|removed|deleted)|[A-Z][a-z]+ [a-z]+ unchanged)[^"]*"; *(return|continue)', line):
            print(f"{f}|line {i+1}: a cancelled question: use cancelled, so the menu shows again at once")
        if re.match(r'[^#]*\bexit 20\b', line) and not line.startswith("menu_leave()"):
            print(f"{f}|line {i+1}: exit 20: use menu_leave, the one way back to the caller's menu")
PY
)"; read_found $? menu

# --- Headers (AGENTS.md "Documentation") -------------------------------------
FENCE='# ============================================================================='
# header_ok <file> <first-fence-line>: fence on that line; any comment block right
# after it must end with a closing fence
header_ok() {
    local f="$1" n="$2" last=""
    [[ "$(sed -n "${n}p" "$f")" == "$FENCE" ]] || { bad "$f" "line $n must be the header fence"; return; }
    last="$(awk -v s=$((n + 1)) 'NR>=s { if ($0 ~ /^#/) l=$0; else exit } END { print l }' "$f")"
    [[ -z "$last" || "$last" == "$FENCE" ]] || bad "$f" "header comment block must end with a fence"
}
for f in "${APPS[@]}"; do
    [[ -f "$f" ]] || continue
    header_ok "$f" 5
    ! ver_stale "$f" || bad "$f" "SCRIPT_VERSION missing or not new since $VBASE (scripts/lint.sh --fix)"
done
for f in "${HELPERS[@]}" "${PY[@]}"; do
    [[ -f "$f" ]] || continue
    [[ "$(sed -n 2p "$f")" == "# Purpose: "* ]] || bad "$f" "line 2 must be '# Purpose: ...'"
    header_ok "$f" 3
    [[ "$(sed -n 4p "$f")" == "# Usage:" ]] || bad "$f" "line 4 must be '# Usage:'"
    # Usage entries are one line each: a continuation line (deep indent, no command) means wrapping
    awk 'NR>4 && /^# =/ {exit} NR>4 && /^#           *[^ ]/ {found=1} END {exit !found}' "$f" \
        && bad "$f" "Usage entries must be one line each (no wrapping)"
done

# --- Readmes (shared format; all of them; fast) ------------------------------
RFIX=(); (( FIX )) && RFIX=(--fix)
found="$(python3 scripts/lint-readme.py "${RFIX[@]}" README.md docs/*.md 2>&1)" || [[ "$found" == *"[FAIL] "* ]] \
    || bad "scripts/lint-readme.py" "the readme check stopped with an error (below)"
[[ -z "$found" ]] || while IFS= read -r l; do
    case "$l" in
        "[FAIL] "*) l="${l#\[FAIL\] }"; bad "${l%%: *}" "${l#*: }" ;;
        *)          echo "$l" ;;
    esac
done <<<"$found"

# --- Python ------------------------------------------------------------------
for f in "${PY[@]}"; do
    [[ -f "$f" ]] || continue
    python3 -m py_compile "$f" 2>/dev/null || bad "$f" "python syntax error"
done
find . -name __pycache__ -type d -prune -exec rm -rf {} + 2>/dev/null

# --- Hermes chat commands: the help lists action words, the readme their values (all of them; fast) ---
while IFS=$'\t' read -r f m; do bad "$f" "$m"; done < <(python3 - apps/hermes-*.py <<'PY'
import ast, re, sys
for path in sys.argv[1:]:
    try:
        tree = ast.parse(open(path, encoding="utf-8").read())
    except SyntaxError:
        continue  # reported above
    for n in ast.walk(tree):
        if isinstance(n, ast.Call) and isinstance(n.func, ast.Attribute) and n.func.attr == "usage" and len(n.args) == 3:
            for a in getattr(n.args[2], "elts", []):
                v = getattr(a, "value", None)
                if isinstance(v, str) and not re.fullmatch(r"[a-z]+|<[a-z]+>", v):
                    print(f"{path}\tline {a.lineno}: help lists the action word alone, not '{v}' (values go in the readme)")
PY
)

if (( errors )); then
    echo "$errors problem(s)."
    exit 1
fi
echo "[ OK ] All scripts pass."
