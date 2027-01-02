#!/usr/bin/env bash
# Run by setup-hermes.sh, menu option "Browser". Not run directly.
# Name: Hermes Sandbox
# Purpose: Sandbox VM for Hermes Agent: its browser runs there, cut off from the LAN
# =============================================================================
# Usage:
#   hermes-sandbox.sh            menu
#   hermes-sandbox.sh install    install, or repair an existing sandbox
#   hermes-sandbox.sh uninstall  delete the sandbox (asks first)
# Note:
#   Exits 20 on Back.
# =============================================================================
SCRIPT_VERSION="2027.01.02.8"

set -euo pipefail

# >>> admonition
if [[ -n "${FORCE_COLOR:-}" || -t 1 ]]; then
  _CK=$'\033[92m'; _CI=$'\033[37m'; _CW=$'\033[93m'; _CE=$'\033[91m'; _C0=$'\033[0m'
  _CB=$'\033[96m'; _CT=$'\033[1;96m'; _CH=$'\033[97m'; _CD=$'\033[90m'; _CA=$'\033[95m'
else
  _CK=''; _CI=''; _CW=''; _CE=''; _C0=''; _CB=''; _CT=''; _CH=''; _CD=''; _CA=''
fi
# The tag in front of every question and typed value; the question block puts it there
_ASK="${_CA}[ASK?]${_C0} "
# The times after done steps and waits line up: the text is padded to _TCOL, wide enough for a web address
# ("Firefly started at http://255.255.255.255:65535"); a longer text has its time one space after it.
_TCOL=50
ok() {
  local t="$_WORK_T0"
  busy_done
  if [[ -z "$t" ]]; then _put "$_CK" ' OK ' "$*"; return 0; fi
  t=$(( SECONDS - t ))
  printf '%s[ OK ]%s %-*s %s%d:%02d%s\n' "$_CK" "$_C0" "$_TCOL" "$*" "$_CD" $(( t / 60 )) $(( t % 60 )) "$_C0"
}
info() { busy_done; _put "$_CI" INFO "$*"; }
_WARNED=0  # 1 once warn ran since the last menu choice (menu_stay)
warn() { _WARNED=1; busy_done; _put "$_CW" WARN "$*" >&2; }
fail() { busy_done; _put "$_CE" FAIL "$*" >&2; exit 1; }
# Wrong machine: one FAIL line that says where to run it. need_host for a host-only script, need_vm "Docker" for a VM one.
is_pve_host() { [[ -f /etc/pve/.version ]] || command -v pveversion >/dev/null 2>&1; }
need_host() { is_pve_host || fail "Run this on the Proxmox host, not a VM or container."; }
need_vm() { ! is_pve_host || fail "Run this on the ${1:-Ubuntu} VM, not the Proxmox host."; }
# The live line, the same everywhere: "[ /  ] Checking X  0:05", redrawn in place. It goes to the terminal, or to
# the page of a Webmin button (LIVE_PIPE names that pipe, so output that is captured or saved never holds one).
_LIVE=""; _LIVE_GAP=0.25; _LIVE_COLS=80
live_on() {
  local at=''
  [[ -z "${_LIVE_OFF:-}" ]] || return 1   # inside a step, whose own line shows
  if [[ -n "${LIVE_PIPE:-}" ]]; then { at="$(readlink /proc/self/fd/9)"; } 9>&1; fi
  if [[ -n "$at" && "$at" == "$LIVE_PIPE" ]]; then _LIVE=/proc/self/fd/1; _LIVE_GAP=0.5; return 0; fi
  _LIVE=/dev/tty
  { [[ -t 1 || -n "${FORCE_COLOR:-}" ]] && { true >/dev/tty; } 2>/dev/null; } || return 1
  at="$( { stty size </dev/tty; } 2>/dev/null || true)"; at="${at#* }"
  if [[ "$at" =~ ^[0-9]+$ ]] && (( at >= 40 )); then _LIVE_COLS="$at"; fi
}
# live_line <frame> <seconds> <text>
live_line() {
  local f=$'|/-\\' text="$3"
  printf '\r\033[2K%s[ %s  ]%s %s  %s%d:%02d%s' "$_CB" "${f:$1 % 4:1}" "$_C0" "${text:0:_LIVE_COLS-16}" \
    "$_CD" $(( $2 / 60 )) $(( $2 % 60 )) "$_C0" >"$_LIVE"
}
# log_to <file>: from here on everything printed is also added to <file>, without colours and redraws. The output then
# goes through a pipe of its own, so LIVE_PIPE moves to that one.
log_to() {
  local live=0
  if [[ -n "${LIVE_PIPE:-}" ]] && live_on && [[ "$_LIVE" != /dev/tty ]]; then live=1; fi
  if [[ -t 1 ]]; then export FORCE_COLOR=1; fi
  exec > >(tee >(sed -u 's/\x1b\[[0-9;?]*[A-Za-z]//g; s/\r*$//; s/.*\r//' >>"$1")) 2>&1
  if (( live )); then { LIVE_PIPE="$(readlink /proc/self/fd/9)"; } 9>&1; export LIVE_PIPE; fi
}
live_clear() { { printf '\r\033[2K' >"$_LIVE"; } 2>/dev/null || true; }
# The live line while a quiet check runs: busy "Checking X..."; ...; busy_done. $2: the $SECONDS it counts from.
BUSY_PID=""; _BUSY_BY=""; _WORK_T0=""
busy() {
  busy_done
  live_on || return 0
  # /proc/<pid>/exe is gone once the script has ended, even while its caller still waits for this output to close
  local msg="${1%...}" parent=$BASHPID
  _BUSY_BY=$BASHPID
  ( i=0; t0="${2:-$SECONDS}"
    while [[ -e /proc/$parent/exe ]]; do
      live_line "$i" $(( SECONDS - t0 )) "$msg"; i=$(( i + 1 )); sleep "$_LIVE_GAP"
    done; live_clear ) 2>/dev/null &
  BUSY_PID=$!
}
# One wait that ends with a result: working "Restarting Hermes..."; <quiet commands>; ok "Hermes restarted". The next
# ok (which adds the time), info, warn, fail or menu ends the line. Without a live line it says so every 15 s.
working() {
  busy "$1"; _WORK_T0=$SECONDS
  [[ -z "$BUSY_PID" ]] || return 0
  info "${1%...}"; _WORK_T0=$SECONDS; _LIVE=""
  local parent=$BASHPID
  ( t0=$SECONDS; beat=15
    while [[ -e /proc/$parent/exe ]]; do
      sleep 1; (( SECONDS - t0 >= beat )) || continue
      printf '       still working  %d:%02d\n' $(( beat / 60 )) $(( beat % 60 )); beat=$(( beat + 15 ))
    done ) 2>/dev/null &
  BUSY_PID=$!
}
busy_done() {
  _WORK_T0=""
  [[ -n "$BUSY_PID" ]] || return 0
  # KILL: a script that ignores TERM (while it cleans up) passes that on to the line
  kill -KILL "$BUSY_PID" 2>/dev/null || true; wait "$BUSY_PID" 2>/dev/null || true; BUSY_PID=""
  # inside $( ) the output is captured, so the line is cleared later, by the shell that drew it
  [[ -z "$_LIVE" ]] || { [[ "$BASHPID" != "$_BUSY_BY" && "$_LIVE" != /dev/tty ]] && ! live_on; } || live_clear
}
# A screen is 79 wide, 7 for the tag and 72 for the text, or as wide as a narrower window. _screen measures it, at
# the start and for every title, and makes the rule of a title that wide.
_screen() {
  local at=''
  at="$( { stty size </dev/tty; } 2>/dev/null || true)"; at="${at#* }"
  _COLS=79
  if [[ "$at" =~ ^[0-9]+$ ]] && (( at >= 40 && at < 80 )); then _COLS=$(( at - 1 )); fi
  printf -v _RULE '%*s' "$_COLS" ''; _RULE="${_RULE// /=}"
}
_screen
# _put <colour> <tag> <text>: a message. Text wider than the screen goes on under itself, cut at a space.
_put() { printf '%s[%s]%s ' "$1" "$2" "$_C0"; _wrap "$3"; }
# _wrap <text>: text that starts under a message's text, 7 in. A line of its own in the text starts there too, and what
# a line goes on with sits under its text: past the spaces in front of it and the "1. " or "- " of a list.
_wrap() {
  local text w=$(( _COLS - 7 )) cut in gap='' item='^ *([0-9]+\. +|[-•] +)?'
  while IFS= read -r text; do
    printf '%s' "$gap"; gap='       '; in=''
    if (( ${#text} > w )) && [[ "$text" =~ $item ]] && (( ${#BASH_REMATCH[0]} < w / 2 )); then printf -v in '%*s' "${#BASH_REMATCH[0]}" ''; fi
    while (( ${#text} > w )); do
      cut="${text:0:w+1}"; cut="${cut% *}"
      if (( ${#cut} > w || ${#cut} <= ${#in} )); then cut="${text:0:w}"; fi
      printf '%s\n       ' "$cut"
      text="${text:${#cut}}"; text="$in${text# }"
    done
    printf '%s\n' "$text"
  done <<<"$1"
}
# A line that goes on from the message above it, under its text: ok "3 disks found"; cont "Largest: sda". A list under
# a message too (cont "  - sda"). --whole: never cut, for a command or address to copy. Without text it indents what
# is piped in: tail -n 5 "$log" | cont
# shellcheck disable=SC2120  # the text is optional
cont() {
  if (( $# == 0 )); then sed -u 's/^/       /'; return 0; fi
  busy_done
  if [[ "$1" == --whole ]]; then printf '       %s\n' "$2"; return 0; fi
  printf '       '; _wrap "$*"
}
# The main menu's title shows SCRIPT_VERSION: the title menu draws without Back (_MENU_MAIN), or before that the
# first title without " > " in a script not started from a menu
_banner() {
  local v=''
  [[ -n "${_MENU_MAIN:-}" || "$*" == *" > "* || -n "${MENU_FROM+x}" ]] || _MENU_MAIN="$*"
  [[ -z "${SCRIPT_VERSION:-}" || "$*" != "${_MENU_MAIN:-}" ]] || v="  ${_C0}${_CD}v$SCRIPT_VERSION"
  _screen
  printf '\n%s%s%s\n%s  %s%s%s\n%s%s%s\n' "$_CB" "$_RULE" "$_C0" "$_CT" "$*" "$v" "$_C0" "$_CB" "$_RULE" "$_C0"
}
# With the menu block, a banner after a result first waits for Back/Main menu/Exit, then starts a clean screen.
banner() { busy_done; if declare -F _menu_banner >/dev/null; then _menu_banner "$*"; else _banner "$*"; fi; }
# Status line: value red when missing/failed, yellow while starting, green when OK.
row() {
  local c=''
  case "${2,,}" in
    not|*"not "*|*not-*|*missing*|*fail*|*error*|*inactive*|*disconnected*) c="$_CE" ;;
    *activating*|*reconnecting*|*starting*) c="$_CW" ;;
    *installed*|*active*|*connected*|*"logged in"*|*running*|*enabled*|*mounted*|*loaded*) c="$_CK" ;;
  esac
  printf '  %-16s%s%s%s\n' "$1" "$c" "$2" "${c:+$_C0}"
}
# <<< admonition
# >>> menu
declare -gA _MENU_LAST=() _MENU_ANCHOR=()
_MENU_TITLE=""; _MENU_FROM=""; _MENU_PENDING=0; _MENU_BACK=0; _MENU_FIRST=0; _MENU_ROW=""; _ROW=""
_MENU_KEYS="123456789abcdefghijklmnopqrstuvwxyz"; _MENU_LINES=0; MENU_RANGE=(); _MENU_STTY=""; _MENU_INT=""; _MENU_RAW=0; _MENU_SIG=0; _MENU_ENT=0; _MENU_VIA=""
# _MENU_HOME: Esc was pressed, so every menu with Back picks Back at once until the main menu shows
_MENU_HOME=0; _MENU_HOPS=0; _MENU_CHILD=0
# A supporting script run right after a menu choice continues that screen: the caller passes MENU_ROW and
# MENU_FROM (its _MENU_ROW and _MENU_FROM), so the first banner here replaces the "Title > Choice" banner.
if [[ -n "${MENU_ROW:-}" ]]; then _MENU_PENDING=1; _MENU_FIRST=1; _MENU_ROW="$MENU_ROW"; _MENU_FROM="${MENU_FROM:-}"; fi
[[ -z "${MENU_FROM+x}" ]] || _MENU_CHILD=1
unset MENU_ROW MENU_FROM
# 0: leave the script, and the caller too when it started this one from a menu
_menu_quit() { if (( _MENU_CHILD )); then exit 22; fi; exit 0; }
# A supporting script's Back from its own first menu: 21 when Esc is on its way to the caller's main menu
menu_leave() { if (( _MENU_HOME )); then exit 21; fi; exit 20; }
# After a supporting script's Back (exit 20), return to the caller's menu as a Back choice would: no Menu/Exit stop.
menu_back() { _MENU_PENDING=0; _MENU_BACK=1; }
# After an on/off row flipped: the same menu again at once, its row shows the result; a warning keeps the stop.
menu_stay() { (( _WARNED )) || menu_back; }
# The user cancelled or kept the value: says so (seen when run without a menu) and shows the menu again at once.
_CANCELLED=0
# shellcheck disable=SC2120  # the text is optional
cancelled() { info "${1:-Nothing changed}"; _CANCELLED=1; menu_back; }
# menu_sub <exit code of a supporting script started from a menu>: 20 Back, 21 Esc (on to the main menu),
# 22 the 0 key (exit here too); returns 1 for any other code, which the caller handles.
menu_sub() {
  case "$1" in
    20) menu_back ;;
    21) menu_back; _MENU_HOME=1; _MENU_HOPS=0 ;;
    22) _menu_quit ;;
    *)  return 1 ;;
  esac
}
# menu_value <check> <row> <value now>: after a menu with MENU_EDIT, the row's new value in MENU_VALUE, taken by
# <check> <row> <value>. Asked for where the row was not edited in place. 1 when the value stays as it was.
# MENU_EDIT and menu_value need the question block too.
menu_value() {
  (( MENU_EDITED )) && return 0
  "question" MENU_VALUE "$2 [$3]: " || MENU_VALUE=""   # quoted: this block alone does not need the question block
  [[ -n "$MENU_VALUE" ]] || { menu_back; return 1; }
  "$1" "$2" "$MENU_VALUE" || return 1
  menu_back
}
# After an action's output, when the next screen has another title: Menu/Exit first, then a clean screen.
menu_pause() { (( _CANCELLED )) || _menu_footer; _MENU_PENDING=0; _MENU_BACK=1; }
if [[ -n "$_C0" ]]; then _MK=$'\033[30;107m'; _MX=$'\033[97;100m'; else _MK=''; _MX=''; fi
# Key block, 5 wide and centred so Esc fits the same column; _ML is the indent before it (none in colour)
_menu_key() { if [[ -n "$_MK" ]]; then printf '%s%s%s' "${2:-$_MK}" "$( ((${#1} > 1)) && printf ' %s ' "$1" || printf '  %s  ' "$1")" "$_C0"; else printf '[%s]' "$1"; fi; }
if [[ -n "$_MK" ]]; then _ML=''; else _ML='  '; fi
# On a terminal, also when the script tees its output to a log (FORCE_COLOR set); the short wait
# lets tee catch up before the screen is cleared or the cursor is read.
_menu_tty() { [[ -t 1 ]] && return 0; [[ -n "${FORCE_COLOR:-}" ]] && { true >/dev/tty; } 2>/dev/null; }
_menu_clear() { _menu_tty || return 0; [[ -t 1 ]] || sleep 0.2; printf '\033[H\033[2J' >/dev/tty; }
# Cursor row into _ROW (empty when the terminal does not answer)
_menu_row() {
  local _a _b; _ROW=""
  _menu_tty || return 0
  [[ -t 1 ]] || sleep 0.2
  printf '\033[6n' >/dev/tty
  # shellcheck disable=SC2034  # R is the delimiter of the terminal's answer, not a variable
  IFS='[;' read -rs -t 1 -d R _a _ROW _b </dev/tty || _ROW=""
  # Keys typed just before the answer: kept for the next menu
  _a="${_a%$'\033'}"; [[ ! "$_a" =~ ^[0-9a-z\ ]+$ ]] || _MENU_TYPED+="$_a"
}
# Echo stays off while a menu waits, so keys pressed during a redraw do not print (^[[B).
# Ctrl+C only sets a flag: read restores its own terminal state first, then _menu_echo_on exits.
_menu_echo_off() {
  (( _MENU_RAW )) && return 0
  _MENU_RAW=1; _MENU_SIG=0; _MENU_INT="$(trap -p INT)"; _MENU_STTY="$(stty -g </dev/tty 2>/dev/null || true)"
  if [[ -n "$_MENU_STTY" ]]; then stty -echo </dev/tty 2>/dev/null || true; fi
  trap '_MENU_SIG=1' INT
}
_menu_echo_on() {
  (( _MENU_RAW )) || return 0
  _MENU_RAW=0
  if _menu_tty; then printf '\033[?25h' >/dev/tty; fi
  if [[ -n "$_MENU_STTY" ]]; then stty "$_MENU_STTY" </dev/tty 2>/dev/null || true; fi
  if [[ -n "$_MENU_INT" ]]; then eval "$_MENU_INT"; else trap - INT; fi
  if (( _MENU_SIG )); then printf '\n'; exit 130; fi
  return 0
}
# One keypress into the named variable: "" for Enter, UP/DOWN/LEFT/RIGHT for the arrows, SUP/SDOWN with
# Shift, ESC for Esc alone, KEY for other escape keys (Home, F1, ...)
_menu_read() {
  local -n _k="$1"; local _r _s
  local _rc
  if [[ -n "$_MENU_TYPED" ]]; then _k="${_MENU_TYPED:0:1}"; _MENU_TYPED="${_MENU_TYPED:1}"; return 0; fi
  # A short timeout lets a Ctrl+C (flag set by the trap) end the menu: read itself carries on after a trap
  while true; do
    _k=""                     # the last key stays in it when the terminal is gone and nothing is read
    IFS= read -rsn1 -t 0.2 _k </dev/tty && break
    _rc=$?
    (( ! _MENU_SIG )) || _menu_echo_on
    [[ -z "$_k" ]] || break   # a key that came just as the timeout ran out
    (( _rc > 128 )) || { _menu_echo_on; exit 0; }
  done
  [[ "$_k" == $'\033' ]] || return 0
  _k=ESC
  IFS= read -rsn1 -t 0.05 _s </dev/tty || return 0
  [[ "$_s" == "[" || "$_s" == O ]] || return 0
  _k=KEY
  # Read to the sequence's final byte only, so a held arrow key moves once per repeat
  while IFS= read -rsn1 -t 0.05 _r </dev/tty; do _s+="$_r"; [[ "$_s" == O? || "$_r" == [@-~] ]] && break; done
  case "$_s" in "[A"|OA) _k=UP ;; "[B"|OB) _k=DOWN ;; "[C"|OC) _k=RIGHT ;; "[D"|OD) _k=LEFT ;;
    "[1;2A"|"[a") _k=SUP ;; "[1;2B"|"[b") _k=SDOWN ;; esac
}
# Key shown for row <i> (set by menu in _MENU_GL): < for Back and > for More (also picked by Left and Right); the
# other rows are keyed 1, 2, 3 ... skipping them
# _MENU_HD: the first row under a heading ("--|Models"), 0 without one; those rows are keyed a, b, c ...
_MENU_GL=(); _MENU_HASBACK=0; _MENU_HD=0; _MENU_HT=""; _MENU_AT=(); _MENU_RN=(); MENU_EDITED=0; MENU_VALUE=""
_menu_glyph() { printf '%s' "${_MENU_GL[$1]}"; }
# Drop an Enter typed out of habit so it does not reach the next prompt
# Rows that lead straight to another menu do not wait: that menu ignores an Enter until _MENU_T instead
_MENU_T=0; _MENU_TYPED=""
_menu_now() { local _n="${EPOCHREALTIME:-0}"; printf -v "$1" '%s' "${_n/[.,]/}"; }
_menu_late() { local t; [[ -z "$1" ]] && (( _MENU_T )) || return 1; _menu_now t; (( t < _MENU_T )); }
_menu_drain() { local _r; sleep 0.3; while IFS= read -rsn1 -t 0.01 _r </dev/tty; do :; done; return 0; }
_menu_footer() {
  local k
  (( ! _MENU_HOME )) || return 0
  _menu_echo_off
  _MENU_TYPED=""
  # Keys pressed while the result was coming would skip it
  while IFS= read -rsn1 -t 0.01 k </dev/tty; do :; done
  printf '%s%s%s\n' "$_CD" "${_RULE//=/-}" "$_C0"
  # The same rows as every result: Back (picked by Enter), Main menu, Exit
  if [[ -n "$_MK" ]]; then k=''; else k='> '; fi
  printf '%s%s %sBack%s\n' "$k" "$(_menu_key "<")" "$_CD" "$_C0"
  printf '%s %sMain menu%s\n' "$(_menu_key Esc "$_MX")" "$_CD" "$_C0"
  printf '%s%s %sExit%s\n\n' "$_ML" "$(_menu_key 0 "$_MX")" "$_CD" "$_C0"
  printf '  %sChoose 0 [<]:%s ' "$_CH" "$_C0"
  while true; do
    _menu_read k
    ! _menu_late "$k" || continue
    case "$k" in
      0) echo 0; _menu_echo_on; _menu_quit ;;
      1|""|LEFT|"<") echo "<"; _menu_now _MENU_T; _MENU_T=$((_MENU_T + 300000)); _menu_echo_on; return 0 ;;
      ESC) echo; _menu_echo_on; _MENU_HOME=1; _MENU_HOPS=0; return 0 ;;
    esac
  done
}
# Banner of a menu screen: after a choice's output, wait for Menu/Exit before the clean screen.
# An action's first banner replaces the "Title > Choice" banner when at most two lines (spacing)
# came after it, so a screen never shows two titles; later banners in an action are headings.
_menu_banner() {
  local printed=1 first="$_MENU_FIRST"
  _MENU_FIRST=0
  if (( _MENU_PENDING )); then
    _menu_row
    [[ -n "$_ROW" && "$_ROW" == "$_MENU_ROW" ]] && printed=0
    if [[ "$1" == "$_MENU_FROM" ]]; then
      (( printed )) && _menu_footer
      _MENU_PENDING=0; _menu_clear
    elif (( ! printed )) || { (( first )) && [[ -n "$_ROW" && -n "$_MENU_ROW" ]] && (( _ROW - _MENU_ROW <= 2 )); }; then
      printed=0; _menu_clear
    fi
  elif (( _MENU_BACK )); then
    _MENU_BACK=0; _menu_clear
  fi
  _banner "$1"
  _MENU_TITLE="$1"
  if (( _MENU_PENDING && ! printed )); then _menu_row; _MENU_ROW="$_ROW"; fi
  return 0
}
# The row Enter picks into _MENU_ENT: the highlighted row, or MENU_DEFAULT's when that is set and the
# highlight is on a checklist item ("name|[on]…") or nowhere. _menu_enter <highlighted> <default> <option>...
_menu_enter() {
  local c="$1" d="$2" o; shift 2
  _MENU_ENT=$c
  (( d )) || return 0
  if (( c )); then o="${!c}"; [[ "$o" == *"|[on]"* || "$o" == *"|[off]"* ]] || return 0; fi
  _MENU_ENT=$d
}
# Option rows down to the prompt: _menu_draw <highlighted row> <range anchor> <row Enter picks> <name width>
# <keys> <eol> <option>... (rows count from 1, 0 = none); the rows from anchor to highlight are highlighted.
# _MENU_LINES = screen lines of the options, so an arrow redraws them in place.
_menu_draw() {
  local cur="$1" anc="$2" p="$3" w="$4" range="$5" eol="$6" i=0 o name desc lead kc nc pk="" cols v lo hi gap=$_MENU_HD
  shift 6
  lo=$(( anc && anc < cur ? anc : cur )); hi=$(( anc > cur ? anc : cur ))
  (( p )) && pk=" [$(_menu_glyph "$p")]"
  cols="$(stty size </dev/tty 2>/dev/null || true)"; cols="${cols#* }"; [[ "$cols" =~ ^[0-9]+$ ]] || cols=0
  _MENU_LINES=0
  for o in "$@"; do
    i=$((i + 1)); name="${o%%|*}"; desc=""; [[ "$o" == *"|"* ]] && desc="${o#*|}"
    if (( _MENU_HD > 1 && i == _MENU_HD )); then   # the heading of the lettered rows, with a line under it
      printf '%s\n  %s%s%s%s\n%s%s%s%s\n' "$eol" "$_CT" "$_MENU_HT" "$_C0" "$eol" "$_CD" "${_RULE//=/-}" "$_C0" "$eol"
      _MENU_LINES=$((_MENU_LINES + 3))
    elif (( gap )) && [[ "$name" == Back || "$name" == More ]]; then   # a space, so they are not part of that list
      printf '%s\n' "$eol"; _MENU_LINES=$((_MENU_LINES + 1)); gap=0
    fi
    lead="$_ML"; kc="$_MX"; nc="$_CH"; [[ "$name" == Back || "$name" == More ]] && nc="$_CD"
    _MENU_AT[i]=$_MENU_LINES
    if (( cur && i >= lo && i <= hi )); then if [[ -n "$_MK" ]]; then kc="$_MK"; else lead="> "; fi; fi
    printf '%s%s %s' "$lead" "$(_menu_key "$(_menu_glyph "$i")" "$kc")" "$nc"
    if [[ -n "$desc" ]]; then                # a toggle's [on] in green, the rest dimmed
      if [[ "$desc" == "[on]"* ]]; then printf '%-*s%s  %s[on]%s%s' "$w" "$name" "$_C0" "$_CK" "$_CD" "${desc:4}"
      else printf '%-*s%s  %s%s' "$w" "$name" "$_C0" "$_CD" "$desc"; fi
    else printf '%s' "$name"; fi
    printf '%s%s\n' "$_C0" "$eol"
    v=$(( 6 + (${#desc} ? w + 2 + ${#desc} : ${#name}) ))   # visible width; a wider row wraps
    _MENU_LINES=$(( _MENU_LINES + (cols ? (v - 1) / cols + 1 : 1) ))
    _MENU_RN[i]=$(( _MENU_LINES - _MENU_AT[i] ))
  done
  if (( _MENU_HASBACK )); then           # its own row above Exit, counted so an arrow redraws it too
    printf '%s %sMain menu%s%s\n' "$(_menu_key Esc "$_MX")" "$_CD" "$_C0" "$eol"; _MENU_LINES=$((_MENU_LINES + 1))
  fi
  printf '%s%s %sExit%s' "$_ML" "$(_menu_key 0 "$_MX")" "$_CD" "$_C0"
  printf '%s\n%s\n' "$eol" "$eol"
  printf '  %sChoose %s%s:%s %s' "$_CH" "$range" "$pk" "$_C0" "$eol"
}
# Can this row be edited in place: it has a value that is not a switch
_menu_editable() { local d="${1#*|}"; [[ "$1" == *"|"* && -n "$d" && "$d" != "[on]"* && "$d" != "[off]"* && "${1%%|*}" != Back && "${1%%|*}" != More ]]; }
# _menu_edit <row> <name width> <name> <value> <check>: the row's value edited where it stands, the cursor starting on
# the prompt line and ending there. 0 with MENU_VALUE taken by <check>, 1 when left as it was.
_menu_edit() {
  local i="$1" w="$2" name="$3" val="$4" chk="$5" up g msg rc n j
  up=$(( _MENU_LINES + 2 - _MENU_AT[i] )); g="$(_menu_glyph "$i")"
  _QLEAD="${_ML}$(_menu_key "$g" "$_MK") ${_CH}$(printf '%-*s' "$w" "$name")${_C0}  "
  _QLW=$(( ${#_ML} + (${#_MK} ? 5 : ${#g} + 2) + 1 + w + 2 )); _QINIT="$val"
  # Keys typed from now on wait for the editor as they are: in line mode the terminal would eat a Backspace
  stty -icanon -echo min 1 time 0 </dev/tty 2>/dev/null || true
  while true; do
    printf '\r\033[K  %sEnter saves, Esc cancels%s\033[%dA\r' "$_CH" "$_C0" "$up" >/dev/tty
    # The lines a long value wrapped onto go blank while it is edited on one
    for (( j = 1; j < ${_MENU_RN[i]:-1}; j++ )); do printf '\033[B\r\033[K' >/dev/tty; done
    (( ${_MENU_RN[i]:-1} < 2 )) || printf '\033[%dA' $(( _MENU_RN[i] - 1 )) >/dev/tty
    rc=0; "question" -e MENU_VALUE "$name" || rc=$?
    printf '\033[%dB\r' "$up" >/dev/tty
    (( ! _MENU_SIG )) || _menu_echo_on     # Ctrl+C
    (( rc == 0 )) && [[ -n "$MENU_VALUE" ]] || { MENU_VALUE=""; _menu_echo_on; return 1; }
    rc=0; msg="$("$chk" "$name" "$MENU_VALUE" 2>&1)" || rc=$?
    (( rc )) || { _menu_echo_on; return 0; }
    # A wrong entry: its warning under the menu, and the row again with what was typed
    printf '\033[K\033[J\r\n\r\n%s\r\n' "${msg//$'\n'/$'\r\n'}" >/dev/tty
    n="${msg//[!$'\n']/}"; printf '\033[%dA' $(( ${#n} + 3 )) >/dev/tty
    _QINIT="$MENU_VALUE"
  done
}
# MENU_DEFAULT=<option> on the line before menu: Enter picks that option this once (Done in a checklist),
# while Space picks the highlighted row. MENU_MULTI=1 on the line before menu allows a Shift range.
# MENU_QUICK=1: on/off rows flip without the short wait, for a list of switches that ask nothing (a checklist has it).
# _MENU_VIA says how the row was picked (key, space or enter), for a list where a key opens and Space marks.
# MENU_EDIT=<check> on the line before menu: a row with a value ("Port|8080", not [on] or [off]) is edited where it
# stands when picked, and menu returns only once <check> <row> <value> takes the value: MENU_EDITED=1 and MENU_VALUE
# hold it, and the next banner draws the screen again with it. A value <check> refuses shows its warning under the
# menu and the row stays open; Esc, or Enter with nothing typed, leaves the value as it was. Where nothing can be
# edited in place (no terminal, output into a log) the row is picked as usual, MENU_EDITED=0, and the caller asks.
menu() {
  local o i=0 w=0 n m=0 k cur=0 anc=0 dflt=0 pick=0 rng=0 range multi="${MENU_MULTI:-}" quick="${MENU_QUICK:-}${MENU_MULTI:-}${MENU_DEFAULT:-}" t _mr=() _mm=() _mb=()
  local edit="${MENU_EDIT:-}"; MENU_EDIT=""; MENU_EDITED=0; MENU_VALUE=""
  busy_done
  # More and Back always come last, More above Back, whatever order the caller gives
  _MENU_HD=0
  for o in "$@"; do case "${o%%|*}" in More) _mm+=("$o") ;; Back) _mb+=("$o") ;;
    --) _MENU_HT="${o#*|}"; _MENU_HD=$((${#_mr[@]} + 1)) ;; *) _mr+=("$o") ;; esac; done
  (( _MENU_HD <= ${#_mr[@]} )) || _MENU_HD=0   # a heading with nothing under it
  set -- ${_mr[@]+"${_mr[@]}"} ${_mm[@]+"${_mm[@]}"} ${_mb[@]+"${_mb[@]}"}
  n=$#; _MENU_HASBACK=${#_mb[@]}
  (( _MENU_HASBACK )) || [[ -z "$_MENU_TITLE" ]] || _MENU_MAIN="$_MENU_TITLE"
  # On the way to the main menu after Esc: Back at once, without drawing (a loop that never ends stops it)
  if (( _MENU_HOME )); then
    if (( _MENU_HASBACK && _MENU_HOPS < 100 )); then
      _MENU_HOPS=$((_MENU_HOPS + 1)); MENU_DEFAULT=""; MENU_MULTI=""; MENU_QUICK=""; _MENU_PENDING=0; _MENU_BACK=1; CHOICE=Back; return 0
    fi
    _MENU_HOME=0; _MENU_HOPS=0
  fi
  _MENU_GL=()
  local title="$_MENU_TITLE" keys="$_MENU_KEYS" key="${_MENU_TITLE:-.}" last alast
  last="${_MENU_LAST[$key]:-}"; alast="${_MENU_ANCHOR[$key]:-}"
  { true </dev/tty; } 2>/dev/null || { warn "No terminal for the menu."; exit 0; }
  (( n <= ${#keys} && _MENU_HD <= 10 && (! _MENU_HD || ${#_mr[@]} - _MENU_HD < 26) )) || { warn "Too many options for one-key choice."; exit 1; }
  _MENU_PENDING=0; _MENU_BACK=0
  for o in "$@"; do
    i=$((i + 1)); o="${o%%|*}"; (( ${#o} > w )) && w=${#o}
    (( i != _MENU_HD )) || m=9   # letters from here
    case "$o" in Back) _MENU_GL[i]='<' ;; More) _MENU_GL[i]='>' ;; *) m=$((m + 1)); _MENU_GL[i]="${keys:m-1:1}" ;; esac
    [[ -n "$last" && "$o" == "$last" ]] && cur=$i
    [[ -n "$alast" && "$o" == "$alast" ]] && anc=$i
    [[ -n "${MENU_DEFAULT:-}" && "$o" == "$MENU_DEFAULT" ]] && dflt=$i
  done
  MENU_DEFAULT=""; MENU_MULTI=""; MENU_QUICK=""
  # A range picked last time stays highlighted when the caller shows the menu again
  [[ -n "$multi" ]] && (( cur && anc != cur )) || anc=0
  # A checklist starts on its first item, so Space works at once; Enter there is MENU_DEFAULT, never the highlight
  (( cur || ! dflt )) || cur=$(( _MENU_HD ? _MENU_HD : 1 ))
  # The range leaves out Back and More (shown as < and >)
  if (( _MENU_HD )); then
    range="0"; (( _MENU_HD == 1 )) || range="0-$((_MENU_HD - 1))"
    range+=" or a"; (( m == 10 )) || range+="-${keys:m-1:1}"
  elif (( m == 0 )); then range="0"
  elif (( m <= 9 )); then range="0-$m"
  elif (( m == 10 )); then range="0-9, a"
  else range="0-9, a-${keys:m-1:1}"; fi
  _menu_echo_off
  echo ""
  _menu_enter "$cur" "$dflt" "$@"
  _menu_draw "$cur" "$anc" "$_MENU_ENT" "$w" "$range" "" "$@"
  (( _MENU_T )) || _MENU_TYPED=""
  if (( _MENU_T )); then _menu_now t; (( t + 50000 < _MENU_T )) || _MENU_T=$((t + 50000)); fi  # one typed during the action
  while (( ! pick )); do
    _menu_read k
    ! _menu_late "$k" || continue
    # Without MENU_MULTI (or no highlight yet), Shift+arrow is a plain arrow
    [[ ( "$k" == SUP || "$k" == SDOWN ) && ( -z "$multi" || cur -eq 0 ) ]] && k="${k#S}"
    case "$k" in
      "")  _menu_enter "$cur" "$dflt" "$@"; pick=$_MENU_ENT; _MENU_VIA=enter; (( pick != cur || ! anc )) || rng=1 ;;
      " ") pick=$cur; _MENU_VIA=space; (( ! anc )) || rng=1 ;;
      0)   echo 0; _menu_echo_on; _menu_quit ;;
      LEFT|"<"|ESC|RIGHT|">")               # < picks Back, > More, Esc Back on the way to the main menu
        o=Back; [[ "$k" == RIGHT || "$k" == ">" ]] && o=More
        for (( i = 1; i <= n; i++ )); do [[ "${!i%%|*}" == "$o" ]] && { pick=$i; _MENU_VIA=key; break; }; done
        if [[ "$k" == ESC ]] && (( pick )); then _MENU_HOME=1; _MENU_HOPS=0; fi ;;
      KEY) ;;
      UP|DOWN|SUP|SDOWN)
        if [[ "$k" == *UP ]]; then i=$(( cur > 1 ? cur - 1 : (cur ? 1 : n) )); else i=$(( cur ? (cur < n ? cur + 1 : n) : 1 )); fi
        o=$anc
        if [[ "$k" == S* ]]; then (( anc || i == cur )) || anc=$cur; else anc=0; fi
        (( i != cur || anc != o )) || continue
        cur=$i; (( anc != cur )) || anc=0
        # In place on the terminal (not into a log); otherwise the rows again below
        _menu_enter "$cur" "$dflt" "$@"
        if _menu_tty; then
          # Cursor hidden while it moves up, or some terminals leave a block where it passed
          { printf '\033[?25l\r\033[%dA' $(( _MENU_LINES + 2 ))
            _menu_draw "$cur" "$anc" "$_MENU_ENT" "$w" "$range" $'\033[K' "$@"; printf '\033[?25h'; } >/dev/tty
        else echo ""; _menu_draw "$cur" "$anc" "$_MENU_ENT" "$w" "$range" "" "$@"; fi ;;
      *)
        k="${k,,}"
        [[ "$k" == [0-9a-z] ]] && for (( i = 1; i <= n; i++ )); do [[ "${_MENU_GL[i]}" == "$k" ]] && { pick=$i; _MENU_VIA=key; break; }; done ;;
    esac
    # A value edited in place: saved, or the rows as they were and the menu waits again
    if (( pick && ! rng )) && [[ -n "$edit" ]] && _menu_editable "${!pick}" && _menu_tty; then
      o="${!pick}"; cur=$pick
      if _menu_edit "$pick" "$w" "${o%%|*}" "${o#*|}" "$edit"; then
        _MENU_LAST[$key]="${o%%|*}"; CHOICE="${o%%|*}"; MENU_EDITED=1
        _WARNED=0; _CANCELLED=0; _menu_now _MENU_T; _MENU_T=$((_MENU_T + 300000))
        _MENU_PENDING=0; _MENU_BACK=1; return 0
      fi
      pick=0; _menu_echo_off
      _menu_enter "$cur" "$dflt" "$@"
      { printf '\033[?25l\r\033[%dA' $(( _MENU_LINES + 2 ))
        _menu_draw "$cur" "$anc" "$_MENU_ENT" "$w" "$range" $'\033[K' "$@"; printf '\033[J\033[?25h'; } >/dev/tty
    fi
  done
  if (( rng )); then                        # Space (or Enter) on a range: the caller gets its names
    echo ""; _menu_now _MENU_T; _MENU_T=$((_MENU_T + 300000)); _menu_echo_on
    MENU_RANGE=()
    for (( i = (anc < cur ? anc : cur); i <= (anc > cur ? anc : cur); i++ )); do o="${!i}"; MENU_RANGE+=("${o%%|*}"); done
    o="${!cur}"; _MENU_LAST[$key]="${o%%|*}"; o="${!anc}"; _MENU_ANCHOR[$key]="${o%%|*}"
    CHOICE="__RANGE__"; _MENU_BACK=1; return 0
  fi
  unset '_MENU_ANCHOR[$key]'
  _WARNED=0; _CANCELLED=0; _MENU_T=0
  _menu_glyph "$pick"; echo
  o="${!pick}"
  case "${o%%|*}|$_MENU_VIA" in
    "Back|"*|"More|"*|*"|space") quick=1 ;;
    *) [[ -n "$quick" && ( "$o" == *"|[on]"* || "$o" == *"|[off]"* ) ]] || quick="" ;;
  esac
  if [[ -n "$quick" ]]; then _menu_now _MENU_T; _MENU_T=$((_MENU_T + 300000)); else _menu_drain; fi
  _menu_echo_on
  CHOICE="${!pick}"; CHOICE="${CHOICE%%|*}"
  if [[ "$CHOICE" == Back ]]; then _MENU_BACK=1; return 0; fi
  _MENU_LAST[$key]="$CHOICE"
  _MENU_FROM="$title"; _MENU_PENDING=1; _MENU_FIRST=1
  _menu_clear
  _MENU_TITLE="${title:+$title > }$CHOICE"
  _banner "$_MENU_TITLE"
  _menu_row; _MENU_ROW="$_ROW"
  return 0
}
# menu_per <other options>: how many rows of a long list fit on one page beside that many other options, so the
# banner, status line and prompt stay on screen: 5 to 26 (one letter each), 26 without a terminal. A heading above
# the list counts as 4 options, a list of letters without one as 1 (the spaces and the line).
menu_per(){
  local s; s="$(stty size </dev/tty 2>/dev/null || true)"; s="${s%% *}"
  if [[ ! "$s" =~ ^[0-9]+$ ]] || (( s == 0 )); then echo 26; return 0; fi
  s=$(( s - 10 - ${1:-0} ))
  if (( s < 5 )); then s=5; elif (( s > 26 )); then s=26; fi
  echo "$s"
}
# choose_long <status> [<fixed option>... "--|<Heading>"] <option>...: like menu … "Back" for a list of any length,
# keyed a, b, c: a page fits the terminal (menu_per), More for the next, Back to the previous page; the status line
# shows the page. Fixed options come first, numbered, on every page.
choose_long(){
  local _cs="$1" _ct="$_MENU_TITLE" _cn _cp=0 _cq _co=() _cf=() _ca=() _o; shift
  for _o in "$@"; do if [[ "$_o" == "--|"* ]]; then _cf=("${_ca[@]}" "$_o"); _ca=(); else _ca+=("$_o"); fi; done
  if (( ${#_cf[@]} > 1 )); then _cn=$(menu_per $(( ${#_cf[@]} + 5 ))); else _cf=("--|"); _cn=$(menu_per 3); fi
  _cq=$(( (${#_ca[@]} + _cn - 1) / _cn ))
  while true; do
    _co=("${_ca[@]:_cp*_cn:_cn}"); if (( _cp + 1 < _cq )); then _co+=("More"); fi
    menu_back; banner "$_ct"
    if (( _cq > 1 )); then info "$_cs. Page $((_cp + 1)) of $_cq"; else info "$_cs"; fi
    menu "${_cf[@]}" "${_co[@]}" "Back"
    case "$CHOICE" in
      "More") _cp=$((_cp + 1)) ;;
      "Back") if (( _cp && ! _MENU_HOME )); then _cp=$((_cp - 1)); else return 0; fi ;;
      *)      return 0 ;;
    esac
  done
}
# <<< menu
# >>> question
_BACK=0; : "${_MENU_HOME:=0}"
if [[ -n "$_C0" ]]; then
  _QROWS=$'\033[97;100m'"  <  ${_C0} ${_CD}Back${_C0}"; _QHOME=$'\033[K\r\n\033[97;100m'" Esc ${_C0} ${_CD}Main menu${_C0}"
else _QROWS="  [<] Back"; _QHOME=$'\033[K\r\n'"  [Esc] Main menu"; fi
# Is there a main menu to go to: this question came from a menu, here or in the script that started this one
_q_home() { (( ${_MENU_CHILD:-0} )) || [[ -n "${_MENU_FROM:-}" || -n "${MENU_FROM+x}" ]]; }
# Esc: every menu with Back, and every question, now goes back until the main menu shows. From inside $( ) the script
# itself is told.
question_home() { if [[ "$BASHPID" == "$$" ]]; then _MENU_HOME=1; _MENU_HOPS=0; else kill -USR1 "$$"; fi; }
trap '_MENU_HOME=1; _MENU_HOPS=0' USR1
# Does Enter alone answer this question
_q_enter() { [[ "$1" =~ \[.*\]|default:\ |[\(,]\ ?Enter\ |Press\ Enter\  ]]; }
# Width of a text on the screen into _QW: letters such as Chinese ones take two columns
_q_width() { _QW=${#1}; [[ "$1" != *[!\ -~]* ]] || _QW="$(printf '%s' "$1" | LC_ALL=C.UTF-8 wc -L 2>/dev/null)" || _QW=${#1}; }
# The question, what is typed and the rows (_qrows), over what it drew before. _q_draw end: without rows, cursor below
_q_draw() {
  local s rows cols typed="$_qb" before="${_qb:0:_qc}" base=$(( 7 + ${#_qt} )) max all pos down _QW out lead="${_ASK}${_qt}"
  [[ "$_qo" != *e* ]] || { base=$_QLW; lead="$_QLEAD"; }
  s="$(stty size </dev/tty 2>/dev/null || true)"; rows="${s%% *}"; cols="${s##* }"
  [[ "$rows" =~ ^[1-9][0-9]*$ ]] || rows=24
  [[ "$cols" =~ ^[1-9][0-9]*$ ]] || cols=80
  [[ "$_qo" != *s* ]] || { typed=""; before=""; }
  # Longer than the window: the part that ends at the cursor
  max=$(( cols * (rows > 6 ? rows - 5 : 1) - base )); (( max >= 10 )) || max=10
  [[ "$_qo" != *e* ]] || max=$(( cols - base - 1 < 10 ? 10 : cols - base - 1 ))   # a row stays one line
  if (( ${#typed} > max )); then
    if (( ${#before} > max )); then before="${before: -max}"; typed="$before"; else typed="${typed:0:max}"; fi
  fi
  _q_width "$typed"; all=$(( base + _QW )); _q_width "$before"; pos=$(( base + _QW ))
  out=$'\033[?25l\r'; (( _qp < cols )) || out+=$'\033['"$(( _qp / cols ))A"
  out+="${lead}${typed}"
  # A full line: on to the next one, as the cursor waits behind the last letter
  (( all % cols )) || out+=$'\r\n'
  out+=$'\033[K'
  if [[ "${1:-}" == end && "$_qo" == *e* ]]; then printf '%s\r\033[?25h' "$out" >/dev/tty; _qp=0; return 0; fi
  if [[ "${1:-}" == end ]]; then
    (( all % cols == 0 )) || out+=$'\r\n'
    printf '%s\033[J\033[?25h' "$out" >/dev/tty; _qp=0; return 0
  fi
  down=$(( all / cols - pos / cols ))
  case "$_qrows" in
    0) [[ "$_qo" == *e* ]] || out+=$'\033[J' ;;   # a row being edited keeps the rows under it
    1) out+=$'\r\n\033[K\r\n'"$_QROWS"$'\033[K\033[J'; down=$(( down + 2 )) ;;
    2) out+=$'\r\n\033[K\r\n'"$_QROWS$_QHOME"$'\033[K\033[J'; down=$(( down + 3 )) ;;
  esac
  (( ! down )) || out+=$'\033['"${down}A"
  out+=$'\r'; (( pos % cols == 0 )) || out+=$'\033['"$(( pos % cols ))C"
  printf '%s\033[?25h' "$out" >/dev/tty
  _qp=$pos
}
# The next key into _qk; "" is Enter. Fails when <seconds> pass without one (1) or the terminal is gone (2)
_q_key() {
  local rc=0
  _qk=""; IFS= read -rsn1 -t "$1" -u "$_qf" _qk || rc=$?
  (( rc == 0 )) || [[ -n "$_qk" ]] || { (( rc > 128 )) || return 2; return 1; }
}
_q_add() { _qb="${_qb:0:_qc}$1${_qb:_qc}"; _qc=$(( _qc + ${#1} )); }
# Esc alone goes to the main menu; the rest of an arrow or another key follows at once
_q_escape() {
  local seq
  _q_key 0.1 || { _qe=esc; return 0; }
  [[ "$_qk" == "[" || "$_qk" == O ]] || { [[ "$_qk" != $'\033' ]] || _qe=esc; return 0; }
  seq="$_qk"
  while _q_key 0.1 && [[ -n "$_qk" ]]; do
    seq+="$_qk"; [[ "$seq" != O? && ( "$seq" == "[[" || "$_qk" != [@-~] ) ]] || break
  done
  case "$seq" in
    "[D"|OD) (( ! _qc )) || _qc=$(( _qc - 1 )) ;;
    "[C"|OC) (( _qc >= ${#_qb} )) || _qc=$(( _qc + 1 )) ;;
    "[H"|OH|"[1~"|"[7~") _qc=0 ;;
    "[F"|OF|"[4~"|"[8~") _qc=${#_qb} ;;
    "[3~") _qb="${_qb:0:_qc}${_qb:_qc+1}" ;;
  esac
}
question() {
  local _qo="" _qv _qt _qb="" _qc=0 _qp=0 _qk="" _qf="" _qs _qi _qstop=0 _qe="" _qn=0 _ql="" _qrc _qrows=1
  while [[ "$1" == -* ]]; do _qo+="$1"; shift; done
  _qv="$1"; _qt="$2"; _BACK=0
  printf -v "$_qv" '%s' ''
  busy_done
  if (( _MENU_HOME )); then _BACK=1; return 1; fi   # on the way to the main menu
  { exec {_qf}<>/dev/tty; } 2>/dev/null || return 2
  if [[ "$_qo" == *e* ]]; then _qrows=0; _qb="${_QINIT:-}"; _qc=${#_qb}
  elif [[ "$_qt" =~ \[(y/N|Y/n)\] ]]; then _qrows=0; elif _q_home; then _qrows=2; fi
  _qs="$(stty -g <&"$_qf" 2>/dev/null)" || { exec {_qf}>&-; return 2; }
  [[ -t 1 && -t 2 ]] || sleep 0.2   # what was printed before may still be on its way through a log
  # Ctrl+C only sets a flag here, so the terminal is put back before it ends the script
  _qi="$(trap -p INT)"; trap '_qstop=1' INT
  stty -icanon -echo min 1 time 0 <&"$_qf" 2>/dev/null || true
  _q_draw
  while [[ -z "$_qe" ]]; do
    if [[ -n "$_ql" ]]; then _qk="$_ql"; _ql=""
    else
      # Drawn once every key at hand is in: pasted text comes as many
      if (( _qn )) && ! read -r -t 0 -u "$_qf"; then _q_draw; _qn=0; fi
      _qrc=0; _q_key 0.2 || _qrc=$?
      if (( _qstop )); then _qe=stop; continue; fi
      if (( _qrc )); then (( _qrc == 1 )) || _qe=gone; continue; fi
    fi
    _qn=1
    case "$_qk" in
      "")      _qe=enter ;;
      $'\033') _q_escape ;;
      $'\004') [[ -n "$_qb" ]] || _qe=back ;;                             # Ctrl+D
      $'\177'|$'\b') (( ! _qc )) || { _qb="${_qb:0:_qc-1}${_qb:_qc}"; _qc=$(( _qc - 1 )); } ;;
      $'\025') _qb="${_qb:_qc}"; _qc=0 ;;                                 # Ctrl+U
      $'\027') [[ "${_qb:0:_qc}" =~ ^(.*[[:space:]])?[^[:space:]]+[[:space:]]*$ ]] || continue   # Ctrl+W
               _qb="${BASH_REMATCH[1]}${_qb:_qc}"; _qc=${#BASH_REMATCH[1]} ;;
      $'\001') _qc=0 ;;
      $'\005') _qc=${#_qb} ;;
      $'\t')   _q_add " " ;;
      "<")     # a key of its own, or the start of pasted text
               if [[ -n "$_qb" || "$_qo" == *e* ]]; then _q_add "<"
               elif _q_key 0.05 && [[ -n "$_qk" ]]; then _q_add "<"; _ql="$_qk"
               else _qe=back; fi ;;
      [[:cntrl:]]) ;;
      *)       _q_add "$_qk" ;;
    esac
  done
  [[ "$_qe" == gone ]] || _q_draw end
  stty "$_qs" <&"$_qf" 2>/dev/null || true
  exec {_qf}>&-
  if [[ -n "$_qi" ]]; then eval "$_qi"; else trap - INT; fi
  if [[ "$_qe" == stop ]]; then kill -INT "$BASHPID"; fi
  [[ "$_qe" != gone ]] || return 2
  if [[ "$_qo" != *k* ]]; then _qb="${_qb#"${_qb%%[![:space:]]*}"}"; _qb="${_qb%"${_qb##*[![:space:]]}"}"; fi
  if [[ "$_qe" == enter && -z "$_qb" && "$_qo" != *e* ]] && ! _q_enter "$_qt"; then _qe=back; fi
  if [[ "$_qe" != enter ]]; then
    _BACK=1
    if [[ "$_qe" == esc && "$_qo" != *e* ]] && _q_home; then question_home; fi
    # An Enter typed after < out of habit is not for the menu that shows next
    if declare -F _menu_now >/dev/null; then _menu_now _MENU_T; _MENU_T=$(( _MENU_T + 300000 )); fi
    return 1
  fi
  printf -v "$_qv" '%s' "$_qb"
}
# The question as text, for a Python part that asks: bash -c "$QUESTION"' question c "$1" ...'
question_code() {
  declare -p _ASK _QROWS _QHOME _BACK _MENU_HOME
  declare -f question question_home _q_escape _q_add _q_key _q_draw _q_width _q_enter
  if _q_home; then echo '_q_home() { true; }'; else echo '_q_home() { false; }'; fi
  echo 'busy_done() { :; }'
}
# <<< question
# >>> steps
STEP_N=0; STEP_TOTAL=0; STEP_LOG=/dev/null; STEP_T0=$SECONDS
_step_mmss() { printf '%d:%02d' $(( $1 / 60 )) $(( $1 % 60 )); }
# A new log path starts the log afresh; the same path again keeps adding to it.
steps() {
  local log="${2:-/var/log/steps.log}"
  STEP_TOTAL="${1:-0}"; STEP_N=0; STEP_T0=$SECONDS
  [[ -z "${STEPS_OF:-}" ]] || { STEP_TOTAL="$STEPS_OF"; STEP_N="${STEPS_DONE:-0}"; }
  [[ "$log" == "${_STEP_PATH:-}" ]] && return 0
  _STEP_PATH="$log"; STEP_LOG="$log"
  [[ -z "${STEPS_OF:-}" || ! -w "$log" ]] || return 0
  { mkdir -p "$(dirname "$log")" && : >"$log"; } 2>/dev/null || STEP_LOG="$(mktemp /tmp/steps.XXXXXX.log)"
}
steps_time() { _step_mmss $(( SECONDS - STEP_T0 )); }
step_skip() { busy_done; STEP_N=$(( STEP_N + 1 )); printf '%s[ OK ]%s %-*s %snot needed%s\n' "$_CK" "$_C0" "$_TCOL" "$1" "$_CD" "$_C0"; }
# "3 of 8  Label" while a step runs, the label alone when the total is unknown
_step_title() { if (( STEP_TOTAL > 0 )); then printf '%d of %d  %s' "$STEP_N" "$STEP_TOTAL" "$1"; else printf '%s' "$1"; fi; }
step() {
  busy_done
  local label="$1" pid rc=0 t0=$SECONDS fr=0 live=0 old t quiet="${STEP_QUIET:-0}" beat=15
  shift
  STEP_N=$(( STEP_N + 1 ))
  printf '\n=== %s (%s) ===\n' "$label" "$(date '+%F %T')" >>"$STEP_LOG"
  if live_on; then live=1; else info "$(_step_title "$label")"; fi
  if (( live || quiet )); then
    ( _LIVE_OFF=1; "$@" ) >>"$STEP_LOG" 2>&1 </dev/null &
  else
    ( set -o pipefail; { "$@"; } 2>&1 </dev/null | tee -a "$STEP_LOG" ) &
  fi
  pid=$!
  old="$(trap -p INT)"
  # shellcheck disable=SC2064  # pid is fixed now
  trap "kill $pid 2>/dev/null; printf '\n'; exit 130" INT
  while kill -0 "$pid" 2>/dev/null; do
    if (( live )); then live_line "$fr" $(( SECONDS - t0 )) "$(_step_title "$label")"
    elif (( SECONDS - t0 >= beat )); then
      printf '       still working  %s\n' "$(_step_mmss "$beat")"; beat=$(( beat + 15 ))
    fi
    fr=$(( fr + 1 )); sleep "$_LIVE_GAP"
  done
  wait "$pid" || rc=$?
  if [[ -n "$old" ]]; then eval "$old"; else trap - INT; fi
  t="$(_step_mmss $(( SECONDS - t0 )))"
  (( ! live )) || live_clear
  if (( rc == 0 )); then
    (( quiet == 1 )) || printf '%s[ OK ]%s %-*s %s%s%s\n' "$_CK" "$_C0" "$_TCOL" "$label" "$_CD" "$t" "$_C0"
    return 0
  fi
  printf '%s[FAIL]%s %-*s %s%s%s\n' "$_CE" "$_C0" "$_TCOL" "$label" "$_CD" "$t" "$_C0" >&2
  if (( live || quiet )); then
    awk -v l="=== $label (" 'index($0, l) == 1 { n = 0; c = 0; next } { a[n++ % 8] = $0; c = n }
      END { s = (c > 8) ? c - 8 : 0; for (i = s; i < c; i++) print "       " a[i % 8] }' "$STEP_LOG" >&2
    info "Full log: $STEP_LOG"
  fi
  return "$rc"
}
# <<< steps

[[ $EUID -eq 0 ]] || fail "Run as root."

LOG_FILE="/var/log/hermessb-$(date +%F).log"
: >>"$LOG_FILE"; chmod 0644 "$LOG_FILE"
log_to "$LOG_FILE"

# --- Config ------------------------------------------------------------------
VM_NAME="hermes-sb"
VMID_DEFAULT=220
VM_USER_DEFAULT="toor"
CORES_DEFAULT=2
MEMORY_GB_DEFAULT=4
DISK_GB_DEFAULT=32
BRIDGE="vmbr0"

HERMES_HOSTNAME="hermes"
HERMES_DATA="/opt/hermes/data"          # Hermes data dir in the LXC (/opt/data in its container)
HERMES_KEY="${HERMES_DATA}/.ssh/hermes_sb"
HERMES_KEY_IN="/opt/data/.ssh/hermes_sb"

CDP_PORT=9223
IMG_RELEASE="resolute"
IMG_URL="https://cloud-images.ubuntu.com/${IMG_RELEASE}/current/${IMG_RELEASE}-server-cloudimg-amd64.img"
IMG_FILE="/var/lib/vz/template/iso/hermessb-${IMG_RELEASE}.img"
SETUP_HERMES_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-hermes.sh"

# Filled by detect_*
HOST_IP=""; PREFIX=""; GW=""; DNS=""; NET_CIDR=""
CTID=""; HERMES_IP=""; HERMES_UID=""
VMID=""; SB_IP=""; VM_USER=""; CORES=""; MEMORY_GB=""; DISK_GB=""; STORAGE=""

# --- Helpers -----------------------------------------------------------------
has_tty() { { true </dev/tty; } 2>/dev/null; }
ask() { # ask "prompt" default -> answer on stdout; Enter, Back or no tty keeps the default
    local a=""
    has_tty && { question a "$1 [$2]: " || a=""; }
    printf '%s' "${a:-$2}"
}
yes_no() { # yes_no "question" -> true on Enter/y; false on n, Back (_BACK=1) or no tty
    local a=""; _BACK=0
    has_tty || return 1
    question a "$1 [Y/n]: " || return 1
    [[ ! "$a" =~ ^[Nn] ]]
}
no_yes() { # no_yes "question" -> true on y only; for what cannot be undone or can cut off access
    local a=""; _BACK=0
    has_tty || return 1
    question a "$1 [y/N]: " || return 1
    [[ "$a" =~ ^[Yy] ]]
}

ip2int() { local a b c d; IFS=. read -r a b c d <<<"$1"; echo $(( (a << 24) + (b << 16) + (c << 8) + d )); }
int2ip() { echo "$(( ($1 >> 24) & 255 )).$(( ($1 >> 16) & 255 )).$(( ($1 >> 8) & 255 )).$(( $1 & 255 ))"; }
valid_ip() { [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] && ! [[ "$1" =~ (^|\.)(25[6-9]|2[6-9][0-9]|[3-9][0-9]{2}) ]]; }
in_subnet() { # in_subnet ip -> true when ip is a usable host address in the LAN
    local n m i
    m=$(( (0xFFFFFFFF << (32 - PREFIX)) & 0xFFFFFFFF ))
    n=$(( $(ip2int "$HOST_IP") & m )); i=$(ip2int "$1")
    (( (i & m) == n && i != n && i != (n | (~m & 0xFFFFFFFF)) ))
}
is_private() {
    local i; i=$(ip2int "$1")
    (( (i >> 24) == 10 || (i >> 20) == 0xAC1 || (i >> 16) == 0xC0A8 || (i >> 22) == 0x191 ))
}

# Free = not the host, gateway or Hermes, not set on any guest, and no reply to ping or ARP.
ip_free() {
    local ip="$1"
    [[ "$ip" != "$HOST_IP" && "$ip" != "$GW" && "$ip" != "$HERMES_IP" ]] || return 1
    grep -qsE "ip=${ip//./\\.}/" /etc/pve/nodes/*/qemu-server/*.conf /etc/pve/nodes/*/lxc/*.conf && return 1
    ping -c1 -W1 "$ip" >/dev/null 2>&1 && return 1
    ip neigh show "$ip" 2>/dev/null | grep lladdr >/dev/null && return 1
    return 0
}

# Counts down from the top of the LAN, which most routers keep outside their DHCP range.
pick_ip() {
    local m n top i c
    m=$(( (0xFFFFFFFF << (32 - PREFIX)) & 0xFFFFFFFF ))
    n=$(( $(ip2int "$HOST_IP") & m ))
    top=$(( (n | (~m & 0xFFFFFFFF)) - 5 ))
    for (( i = 0; i < 60; i++ )); do
        c=$(int2ip $(( top - i )))
        in_subnet "$c" && ip_free "$c" && { echo "$c"; return 0; }
    done
    return 1
}

vmid_used() { compgen -G "/etc/pve/nodes/*/qemu-server/$1.conf" >/dev/null || compgen -G "/etc/pve/nodes/*/lxc/$1.conf" >/dev/null; }

# --- Detection ---------------------------------------------------------------
detect_host() {
    need_host
    local cidr
    cidr=$(ip -4 -o addr show dev "$BRIDGE" 2>/dev/null | awk '{print $4; exit}' || true)
    [[ -n "$cidr" ]] || fail "No IPv4 address on bridge $BRIDGE."
    HOST_IP="${cidr%/*}"; PREFIX="${cidr#*/}"
    (( PREFIX >= 8 && PREFIX <= 30 )) || fail "Unsupported network size /$PREFIX on $BRIDGE."
    GW=$(ip -4 route show default 2>/dev/null | awk '{print $3; exit}' || true)
    [[ -n "$GW" ]] || fail "No default gateway on this host."
    DNS=$(awk '/^nameserver/ {print $2; exit}' /etc/resolv.conf 2>/dev/null || true)
    # Only this host reaches its own resolvers: 127.* and Tailscale's 100.100.100.100
    valid_ip "${DNS:-x}" && [[ "$DNS" != 127.* && "$DNS" != 100.100.100.100 ]] || DNS="$GW"
    local m; m=$(( (0xFFFFFFFF << (32 - PREFIX)) & 0xFFFFFFFF ))
    NET_CIDR="$(int2ip $(( $(ip2int "$HOST_IP") & m )))/${PREFIX}"
}

find_ctid() {  # reads the config files: pct list and pct config take about a second per container
    local f
    for f in /etc/pve/lxc/*.conf; do
        [[ -f "$f" ]] || continue
        if awk -v h="$HERMES_HOSTNAME" '/^\[/ { exit } $1 == "hostname:" && $2 == h { found = 1; exit } END { exit !found }' "$f"; then
            basename "$f" .conf; return 0
        fi
    done
    return 1
}
# The VM's settings come from its config file: qm list and qm config take about a second each.
vm_conf() { awk '/^\[/ { exit } { print }' "/etc/pve/qemu-server/$1.conf" 2>/dev/null || true; }
find_vmid() {
    local f
    for f in /etc/pve/qemu-server/*.conf; do
        [[ -f "$f" ]] || continue
        if awk -v n="$VM_NAME" '/^\[/ { exit } $1 == "name:" && $2 == n { found = 1; exit } END { exit !found }' "$f"; then
            basename "$f" .conf; return 0
        fi
    done
    return 0
}
ct_ip() { pct exec "$1" -- ip -4 route get 1.1.1.1 2>/dev/null | grep -oP 'src \K\S+' || true; }
vm_ip() { vm_conf "$1" | sed -n 's/^ipconfig0:.*ip=\([0-9.]*\)\/.*/\1/p'; }
vm_user() { vm_conf "$1" | sed -n 's/^ciuser: //p'; }

hermes_uid() {
    local uid
    uid=$(pct exec "$CTID" -- stat -L -c %u "$HERMES_DATA" 2>/dev/null || true)
    [[ "$uid" =~ ^[1-9][0-9]*$ ]] || uid=10000
    echo "$uid"
}
hx() { pct exec "$CTID" -- docker exec -u "$HERMES_UID" -e HOME=/opt/data -e HERMES_HOME=/opt/data hermes hermes "$@"; }
hermes_running() { pct exec "$CTID" -- docker ps --filter name=^hermes$ --filter status=running -q 2>/dev/null | grep . >/dev/null; }

# Hermes must exist; offer its installer when it does not.
detect_hermes() {
    CTID="$(find_ctid || true)"
    if [[ -z "$CTID" ]]; then
        warn "Hermes Agent is not installed; the sandbox needs it first"
        if yes_no "Run the Hermes installer now?"; then
            local src
            src=$(wget -qLO- "${SETUP_HERMES_URL}?$(date +%s)") && [[ -n "$src" ]] || fail "Could not download setup-hermes.sh."
            bash <(printf '%s' "$src")
        fi
        (( ! _BACK || ! _MENU_CHILD )) || menu_leave
        exit 0
    fi
    [[ "$(pct status "$CTID" | awk '{print $2}')" == "running" ]] || pct start "$CTID" >/dev/null
    local t=0
    until hermes_running; do
        sleep 3; t=$((t + 3))
        (( t > 90 )) && fail "Hermes (CT $CTID) is not running. Check: setup-hermes.sh > Status"
    done
    HERMES_IP="$(ct_ip "$CTID")"
    [[ -n "$HERMES_IP" ]] || fail "Hermes (CT $CTID) has no IP address."
    HERMES_UID="$(hermes_uid)"
}

# Like detect_hermes, but never stops: Uninstall must work even when Hermes is gone.
detect_hermes_soft() {
    CTID="$(find_ctid || true)"
    [[ -n "$CTID" ]] && hermes_running || { CTID=""; return 0; }
    HERMES_IP="$(ct_ip "$CTID")"; HERMES_UID="$(hermes_uid)"
}

hermes_env() { [[ -n "$CTID" ]] && pct exec "$CTID" -- sed -n "s/^$1=//p" "${HERMES_DATA}/.env" 2>/dev/null | head -1; }

# Sandbox address: cloud-init's, else the one Hermes uses (a hand-built sandbox has no cloud-init).
sb_addr() {
    local ip; ip="$(vm_ip "$1")"
    [[ -n "$ip" ]] || ip="$(hermes_env TERMINAL_SSH_HOST || true)"
    if valid_ip "$ip"; then echo "$ip"; fi
}

# Fills settings from an existing sandbox; a hand-built one has no cloud-init, so fall back to Hermes' settings.
# Hermes can write those itself and this host's root logs in with them, so only a plain user on another LAN machine.
load_existing() {
    local ns
    VMID="$1"
    SB_IP="$(sb_addr "$VMID")"; VM_USER="$(vm_user "$VMID")"
    if [[ -n "$SB_IP" && -z "$(vm_ip "$VMID")" ]]; then
        in_subnet "$SB_IP" && [[ "$SB_IP" != "$HOST_IP" && "$SB_IP" != "$GW" && "$SB_IP" != "$HERMES_IP" ]] || SB_IP=""
    fi
    if [[ -z "$VM_USER" ]]; then
        VM_USER="$(hermes_env TERMINAL_SSH_USER || true)"
        [[ "$VM_USER" =~ ^[a-z][a-z0-9_-]{0,30}$ && "$VM_USER" != root ]] || VM_USER=""
    fi
    # The firewall must let through the DNS server the VM asks, not the one this host uses today.
    ns="$(vm_conf "$VMID" | awk '$1 == "nameserver:" {print $2; exit}')"
    if valid_ip "$ns" && [[ "$ns" != 100.100.100.100 ]]; then DNS="$ns"; fi
    [[ -n "$SB_IP" && -n "$VM_USER" ]]
}

pick_storage() {
    if pvesm status --content images 2>/dev/null | awk 'NR>1 {print $1}' | grep -x local-lvm >/dev/null; then
        echo local-lvm
    else
        pvesm status --content images 2>/dev/null | awk 'NR>1 && $3 == "active" {print $1; exit}'
    fi
}

# --- Steps -------------------------------------------------------------------
# A DHCP address can move, which would break the firewall rule and Hermes' link to
# the sandbox, so the Hermes LXC keeps the address it has now.
pin_hermes_ip() {
    local net0 new
    net0=$(pct config "$CTID" | sed -n 's/^net0: //p')
    [[ "$net0" == *"ip=dhcp"* ]] || { ok "Hermes keeps its fixed IP ${HERMES_IP}."; return 0; }
    if [[ "$net0" != *"bridge=${BRIDGE}"* || "$net0" == *"tag="* ]] || ! in_subnet "$HERMES_IP"; then
        warn "Hermes is off this host's LAN (${BRIDGE}, ${NET_CIDR}); IP left on DHCP"
        warn "Reserve ${HERMES_IP} in the router, or the sandbox loses Hermes"
        return 0
    fi
    new="${net0/ip=dhcp/ip=${HERMES_IP}/${PREFIX},gw=${GW}}"
    working "Fixing Hermes' IP at ${HERMES_IP} (Hermes restarts, about 30 seconds)..."
    pct set "$CTID" --net0 "$new" >/dev/null 2>&1 || true   # live apply can clash with the DHCP lease
    pct config "$CTID" | grep "^net0:.*ip=${HERMES_IP}/" >/dev/null || fail "Could not fix the IP of CT $CTID."
    pct reboot "$CTID" >/dev/null
    local t=0
    until hermes_running; do
        sleep 3; t=$((t + 3))
        (( t > 120 )) && fail "Hermes did not come back after the restart. Check CT $CTID."
    done
    [[ "$(ct_ip "$CTID")" == "$HERMES_IP" ]] || fail "Hermes came back on a different IP. Check CT $CTID."
    ok "Hermes IP fixed at ${HERMES_IP}."
}

ensure_hermes_key() {
    if ! pct exec "$CTID" -- test -f "$HERMES_KEY"; then
        pct exec "$CTID" -- sh -c 'command -v ssh-keygen >/dev/null || { apt-get update -qq && apt-get install -y -qq openssh-client; } >/dev/null 2>&1' \
            || fail "Could not install ssh-keygen in CT $CTID."
        pct exec "$CTID" -- sh -c "mkdir -p '${HERMES_DATA}/.ssh' && ssh-keygen -q -t ed25519 -N '' -C hermes-to-sb -f '$HERMES_KEY'" 2>>"$LOG_FILE" \
            || fail "Could not create the Hermes SSH key."
        ok "Hermes SSH key created."
    fi
    pct exec "$CTID" -- sh -c "chown -R ${HERMES_UID}:${HERMES_UID} '${HERMES_DATA}/.ssh' && chmod 700 '${HERMES_DATA}/.ssh' && chmod 600 '$HERMES_KEY'" 2>>"$LOG_FILE" \
        || fail "Could not set permissions on the Hermes SSH key."
}

host_pubkey() {
    local f
    for f in /root/.ssh/id_ed25519.pub /root/.ssh/id_rsa.pub; do [[ -f "$f" ]] && { echo "$f"; return; }; done
    ssh-keygen -q -t ed25519 -N '' -f /root/.ssh/id_ed25519
    echo /root/.ssh/id_ed25519.pub
}

fetch_image() {
    [[ ! -s "$IMG_FILE" ]] || return 0
    mkdir -p "$(dirname "$IMG_FILE")" || return 1
    curl -fL --retry 3 -sS -o "${IMG_FILE}.part" "$IMG_URL" || { rm -f "${IMG_FILE}.part"; fail "Download failed: $IMG_URL"; }
    mv "${IMG_FILE}.part" "$IMG_FILE"
}

write_keys() { # write_keys <file>: this host's key and Hermes' key
    cat "$(host_pubkey)" > "$1" && pct exec "$CTID" -- cat "${HERMES_KEY}.pub" >> "$1"
}

# A half-built VM would block both Install and Uninstall, so remove it on any failure.
create_vm() {
    local keys fmt=""
    keys=$(mktemp)
    undo() { rm -f "$keys"; qm destroy "$VMID" --purge >/dev/null 2>&1 || true; fail "$1"; }
    write_keys "$keys" || { rm -f "$keys"; fail "Could not read the SSH keys."; }
    [[ "$(pvesm status 2>/dev/null | awk -v s="$STORAGE" '$1 == s {print $2}' || true)" == dir ]] && fmt=",format=qcow2"
    qm create "$VMID" --name "$VM_NAME" --ostype l26 --cpu host --cores "$CORES" \
        --memory $(( MEMORY_GB * 1024 )) --balloon 0 --agent enabled=1 --onboot 1 \
        --scsihw virtio-scsi-single --net0 "virtio,bridge=${BRIDGE},firewall=1" \
        --serial0 socket --vga serial0 >/dev/null || { rm -f "$keys"; fail "qm create failed."; }
    qm set "$VMID" --scsi0 "${STORAGE}:0,import-from=${IMG_FILE},discard=on,iothread=1,ssd=1${fmt}" >/dev/null \
        || undo "Disk import failed."
    qm resize "$VMID" scsi0 "${DISK_GB}G" >/dev/null || undo "Disk resize failed."
    qm set "$VMID" --ide2 "${STORAGE}:cloudinit" --boot order=scsi0 \
        --ciuser "$VM_USER" --sshkeys "$keys" \
        --ipconfig0 "ip=${SB_IP}/${PREFIX},gw=${GW}" --nameserver "$DNS" >/dev/null \
        || undo "Cloud-init settings failed."
    rm -f "$keys"
}

# A hand-built VM may lack firewall=1 on its NIC, which makes its rules a no-op.
ensure_vm_firewall_nic() {
    local net0; net0=$(qm config "$VMID" | sed -n 's/^net0: //p')
    [[ -n "$net0" ]] || fail "VM $VMID has no network card."
    [[ "$net0" == *"firewall=1"* ]] && return 0
    qm set "$VMID" --net0 "${net0/firewall=0/},firewall=1" >/dev/null 2>>"$LOG_FILE" || fail "Could not turn on the firewall for VM $VMID's network card."
    ok "Firewall turned on for VM $VMID's network card."
}

# Hermes' key reaches the VM only through cloud-init at creation; add it again after a Hermes reinstall.
authorize_hermes_key() {
    local pub keys
    pub=$(pct exec "$CTID" -- cat "${HERMES_KEY}.pub" 2>>"$LOG_FILE") || fail "Could not read Hermes' SSH key."
    if ! sb_ssh "grep -qxF '$pub' ~/.ssh/authorized_keys" 2>/dev/null; then
        sb_ssh "mkdir -p ~/.ssh && chmod 700 ~/.ssh && echo '$pub' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys" 2>>"$LOG_FILE" \
            || fail "Could not add Hermes' key to the sandbox."
        ok "Hermes' current SSH key added to the sandbox."
    fi
    if qm config "$VMID" | grep '^ciuser:' >/dev/null; then
        keys=$(mktemp); write_keys "$keys" && qm set "$VMID" --sshkeys "$keys" >/dev/null; rm -f "$keys"
    fi
}

# Switching on a firewall that exists but is off would also activate the user's dormant rules.
firewall_precheck() {
    local cfw=/etc/pve/firewall/cluster.fw active pin
    if grep -qsx 'enable: 1' "$cfw"; then return 0; fi
    pin=$(sed -n 's/^policy_in: *//p' "$cfw" 2>/dev/null || true)
    active=$(grep -lx 'enable: 1' /etc/pve/firewall/*.fw /etc/pve/nodes/*/host.fw 2>/dev/null \
        | grep -vF "/firewall/${VMID}.fw" | tr '\n' ' ' || true)
    [[ -f "$cfw" || -n "$active" ]] || return 0
    warn "The Proxmox firewall is set up on this host but switched off."
    cont "The sandbox needs it on. That also activates the existing settings:"
    cont "incoming policy: ${pin:-ACCEPT (will be added)}"
    cont "files with rules switched on: ${active:-none}"
    [[ "${pin^^}" == DROP ]] && warn "Incoming DROP can cut off web UI access over Tailscale or VPN."
    no_yes "Switch the Proxmox firewall on?" && return 0
    (( IN_MENU || _BACK )) || fail "Cancelled. Nothing changed."
    cancelled; return 1
}

# Inbound: SSH from the LAN (keys only) and the browser port from Hermes only.
# Outbound: internet over IPv4 only; no LAN, private, link-local, multicast or IPv6.
write_firewall() {
    local cfw=/etc/pve/firewall/cluster.fw dns_rules="" new old changed=0
    mkdir -p /etc/pve/firewall
    if [[ ! -f "$cfw" ]]; then
        printf '[OPTIONS]\nenable: 1\npolicy_in: ACCEPT\npolicy_out: ACCEPT\n' > "$cfw"
        ok "Proxmox firewall on; only the existing rules and the sandbox's apply"; changed=1
    elif ! grep -qx 'enable: 1' "$cfw"; then
        # The datacenter default for incoming is DROP; keep the host open unless a policy is set.
        local tmp; tmp=$(mktemp)
        if ! grep -q '^\[OPTIONS\]' "$cfw"; then
            { printf '[OPTIONS]\n\n'; cat "$cfw"; } > "$tmp"
            cat "$tmp" > "$cfw"
        fi
        awk -v pin="$(grep -c '^policy_in:' "$cfw" || true)" -v pout="$(grep -c '^policy_out:' "$cfw" || true)" '
            /^enable:/ { next }
            /^\[OPTIONS\]/ { print; print "enable: 1"
                if (pin == 0) print "policy_in: ACCEPT"
                if (pout == 0) print "policy_out: ACCEPT"
                next }
            { print }' "$cfw" > "$tmp"
        cat "$tmp" > "$cfw"; rm -f "$tmp"   # /etc/pve takes plain writes, not sed -i renames
        ok "Proxmox firewall switched on."; changed=1
    fi
    if is_private "$DNS"; then
        dns_rules="OUT ACCEPT -dest ${DNS} -p udp -dport 53 # dns
OUT ACCEPT -dest ${DNS} -p tcp -dport 53 # dns
"
    fi
    # ipfilter stops the VM from using any other address, so it cannot pose as the gateway or Hermes.
    new="[OPTIONS]
enable: 1
ipfilter: 1
policy_in: DROP
policy_out: ACCEPT

[IPSET ipfilter-net0]
${SB_IP}

[RULES]
IN ACCEPT -source ${NET_CIDR} -p tcp -dport 22 # ssh from LAN (key only)
IN ACCEPT -source ${HERMES_IP} -p tcp -dport ${CDP_PORT} # browser, Hermes only
${dns_rules}OUT DROP -dest 10.0.0.0/8 # private
OUT DROP -dest 172.16.0.0/12 # private
OUT DROP -dest 192.168.0.0/16 # private
OUT DROP -dest ${NET_CIDR} # this LAN, even if public
OUT DROP -dest 100.64.0.0/10 # tailscale
OUT DROP -dest 169.254.0.0/16 # link-local
OUT DROP -dest 224.0.0.0/4 # multicast
OUT DROP -dest 255.255.255.255 # broadcast
OUT DROP -dest ::/0 # no IPv6: link-local would reach the LAN"
    old=$(cat "/etc/pve/firewall/${VMID}.fw" 2>/dev/null || true)
    if [[ "$new" != "$old" ]]; then printf '%s\n' "$new" > "/etc/pve/firewall/${VMID}.fw"; changed=1; fi
    if (( changed )) || ! pve-firewall status 2>/dev/null | grep 'enabled/running' >/dev/null; then
        pve-firewall restart >/dev/null 2>&1 || true
        sleep 3
    fi
    pve-firewall status 2>/dev/null | grep 'enabled/running' >/dev/null || fail "The Proxmox firewall did not start. Check: pve-firewall status"
    ok "Firewall rules for VM $VMID in place."
}

sb_ssh() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -- "${VM_USER}@${SB_IP}" "$@"
}

start_and_wait() {
    [[ "$(qm status "$VMID" | awk '{print $2}')" == "running" ]] || qm start "$VMID" >/dev/null \
        || fail "VM $VMID did not start."
    local t=0
    until sb_ssh true 2>/dev/null; do
        sleep 5; t=$((t + 5))
        (( t > 600 )) && fail "The sandbox did not answer SSH within 10 minutes."
    done
}

# Runs inside the VM as root. Safe to repeat.
provision() {
    sb_ssh "sudo bash -s -- '$VM_USER' '$SB_IP' '$CDP_PORT'" <<'REMOTE' || fail "Sandbox setup failed."
set -euo pipefail
U="$1"; IP="$2"; PORT="$3"
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a
cloud-init status --wait >/dev/null 2>&1 || true
APT="apt-get -o DPkg::Lock::Timeout=600"   # apt-daily holds the lock on a fresh VM
$APT update -qq >/dev/null
$APT install -y -qq qemu-guest-agent docker.io socat curl wget jq git unzip python3-venv >/dev/null
systemctl enable --now qemu-guest-agent docker >/dev/null 2>&1 || true
usermod -aG docker "$U"
if ! command -v google-chrome >/dev/null; then
  wget -q -O /tmp/chrome.deb https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb
  $APT install -y -qq /tmp/chrome.deb >/dev/null
  rm -f /tmp/chrome.deb
else
  $APT install -y -qq google-chrome-stable >/dev/null || echo "Chrome was not updated" >&2
fi

changed=0
put() { # put <file> <content>: write only when different
  if ! printf '%s\n' "$2" | cmp -s - "$1" 2>/dev/null; then printf '%s\n' "$2" > "$1"; changed=1; fi
}
# Ubuntu's own nightly updates take Chrome too, and a Chrome that still runs the replaced version restarts.
put /etc/apt/apt.conf.d/52hermes-chrome 'Unattended-Upgrade::Allowed-Origins { "Google LLC:stable"; };
DPkg::Post-Invoke { "if readlink /proc/$(systemctl show -p MainPID --value chrome-cdp)/exe | grep -q deleted; then systemctl restart chrome-cdp; fi || true"; };'
put /etc/systemd/system/chrome-cdp.service "[Unit]
Description=Headless Chrome for Hermes (CDP)
After=network-online.target
[Service]
User=$U
ExecStart=/usr/bin/google-chrome --headless=new --no-first-run --no-default-browser-check --disable-gpu --remote-debugging-port=9222 --user-data-dir=/home/$U/.chrome-agent --window-size=1366,900 about:blank
Restart=always
RestartSec=3
[Install]
WantedBy=multi-user.target"
put /etc/systemd/system/cdp-proxy.service "[Unit]
Description=Expose Chrome CDP to Hermes
After=chrome-cdp.service network-online.target
[Service]
User=$U
ExecStart=/usr/bin/socat TCP-LISTEN:$PORT,fork,reuseaddr,bind=$IP TCP:127.0.0.1:9222
Restart=always
RestartSec=3
[Install]
WantedBy=multi-user.target"
systemctl daemon-reload
systemctl enable --now chrome-cdp cdp-proxy >/dev/null 2>&1
(( changed )) && systemctl restart chrome-cdp cdp-proxy

ssh_changed=0
want=$'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin no'
if ! printf '%s\n' "$want" | cmp -s - /etc/ssh/sshd_config.d/01-hardening.conf 2>/dev/null; then
  printf '%s\n' "$want" > /etc/ssh/sshd_config.d/01-hardening.conf; ssh_changed=1
fi
sshd -t
# With socket activation each login reads the config anew, so a failed reload is harmless.
(( ssh_changed )) && { systemctl reload ssh 2>/dev/null || true; }

for _ in $(seq 1 20); do
  curl -fs "http://$IP:$PORT/json/version" | grep -q '"Browser"' && exit 0
  sleep 2
done
echo "Chrome did not start" >&2; exit 1
REMOTE
}

hermes_conf_md5() { pct exec "$CTID" -- sh -c "cat '${HERMES_DATA}/config.yaml' '${HERMES_DATA}/.env' 2>/dev/null | md5sum"; }

restart_hermes() {
    working "Restarting Hermes to apply..."
    pct exec "$CTID" -- docker restart hermes >/dev/null 2>>"$LOG_FILE" || fail "Could not restart Hermes (CT $CTID)."
    local t=0
    until hermes_running; do sleep 3; t=$((t + 3)); (( t > 90 )) && fail "Hermes did not restart."; done
    sleep 10
}

# Value of a key under terminal: in Hermes' config.yaml.
hermes_terminal() {
    pct exec "$CTID" -- awk -v k="$1" '/^terminal:/ {t=1; next} /^[^[:space:]]/ {t=0}
        t && $1 == k":" {print $2; exit}' "${HERMES_DATA}/config.yaml" 2>/dev/null | tr -d "'\"" || true
}
terminal_in_sandbox() {
    [[ "$(hermes_terminal backend)" == ssh ]] \
        && pct exec "$CTID" -- grep -q "^TERMINAL_SSH_HOST=${SB_IP}\$" "${HERMES_DATA}/.env" 2>/dev/null
}

# Point Hermes' browser at the sandbox. The terminal stays in Hermes' container: Google Workspace,
# scripts and the cron jobs that run them need Hermes' own files.
wire_hermes() {
    local before kh="${HERMES_DATA}/.ssh/known_hosts"
    # A rebuilt sandbox has a new host key; drop the old one so Hermes can connect.
    pct exec "$CTID" -- sh -c "[ -f '$kh' ] && ssh-keygen -q -R '$SB_IP' -f '$kh' >/dev/null 2>&1; rm -f '${kh}.old'; true"
    pct exec "$CTID" -- chown -R "${HERMES_UID}:${HERMES_UID}" "${HERMES_DATA}/.ssh"
    pct exec "$CTID" -- docker exec -u "$HERMES_UID" hermes ssh -i "$HERMES_KEY_IN" -o BatchMode=yes \
        -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/opt/data/.ssh/known_hosts "${VM_USER}@${SB_IP}" true >/dev/null 2>&1 \
        || fail "Hermes cannot log in to the sandbox. See $LOG_FILE"

    before=$(hermes_conf_md5)
    hx config set browser.cdp_url "http://${SB_IP}:${CDP_PORT}" >/dev/null 2>>"$LOG_FILE" \
        || fail "Could not change Hermes' settings. See $LOG_FILE"
    # An earlier version ran the terminal in the sandbox, which broke Google and scripts.
    if terminal_in_sandbox; then
        terminal_to_hermes_settings || fail "Could not move Hermes' terminal back to its container."
        ok "Hermes' terminal moved back to its own container."
    fi
    if [[ "$before" != "$(hermes_conf_md5)" ]]; then
        restart_hermes
        ok "Hermes now opens web pages in the sandbox."
    else
        ok "Hermes already uses the sandbox browser."
    fi
}

hermes_wired() {
    pct exec "$CTID" -- grep -qE "^[[:space:]]+cdp_url: .*${SB_IP}:${CDP_PORT}" "${HERMES_DATA}/config.yaml" 2>/dev/null
}

# Terminal back in Hermes' container; a cwd inside the sandbox would break every command there.
terminal_to_hermes_settings() {
    hx config set terminal.backend local >/dev/null 2>>"$LOG_FILE" || return 1
    [[ "$(hermes_terminal cwd)" == "/home/${VM_USER}" ]] && { hx config set terminal.cwd . >/dev/null 2>>"$LOG_FILE" || return 1; }
    pct exec "$CTID" -- sed -i 's/^TERMINAL_ENV=ssh$/TERMINAL_ENV=local/' "${HERMES_DATA}/.env"
}

# Returns the number of failed checks.
self_test() {
    local bad=0 code
    banner "Self-test"
    if sb_ssh true 2>/dev/null; then ok "Sandbox answers on SSH (${VM_USER}@${SB_IP})."
    else warn "Sandbox does not answer on SSH."; bad=$((bad + 1)); fi

    code=$(sb_ssh "curl -s -m 8 -o /dev/null -w '%{http_code}' https://www.google.com" 2>/dev/null || true)
    if [[ "$code" =~ ^[23] ]]; then ok "Sandbox reaches the internet."
    else warn "Sandbox cannot reach the internet (HTTP ${code:-none})."; bad=$((bad + 1)); fi

    if sb_ssh "curl -sk -m 5 -o /dev/null https://${HOST_IP}:8006" 2>/dev/null; then
        warn "Sandbox can reach the Proxmox host. The LAN block is not working."; bad=$((bad + 1))
    else ok "Sandbox is blocked from the LAN."; fi

    if pct exec "$CTID" -- docker exec -u "$HERMES_UID" hermes ssh -i "$HERMES_KEY_IN" -o BatchMode=yes \
         -o ConnectTimeout=8 -o UserKnownHostsFile=/opt/data/.ssh/known_hosts "${VM_USER}@${SB_IP}" true >/dev/null 2>&1; then ok "Hermes can log in to the sandbox."
    else warn "Hermes cannot log in to the sandbox (choose Install to fix)."; bad=$((bad + 1)); fi

    if pct exec "$CTID" -- docker exec hermes sh -c "P=/opt/hermes/.venv/bin/python; [ -x \$P ] || P=python3; \$P -c \
         \"import urllib.request,sys;sys.exit(b'Browser' not in urllib.request.urlopen('http://${SB_IP}:${CDP_PORT}/json/version',timeout=5).read())\"" \
         >/dev/null 2>&1; then ok "Hermes reaches the sandbox browser."
    else warn "Hermes cannot reach the sandbox browser."; bad=$((bad + 1)); fi

    if curl -s -m 5 -o /dev/null "http://${SB_IP}:${CDP_PORT}/json/version" 2>/dev/null; then
        warn "The sandbox browser is open to the LAN, not only to Hermes."; bad=$((bad + 1))
    else ok "The sandbox browser is closed to everything except Hermes."; fi

    local ll; ll=$(ip -6 -o addr show dev "$BRIDGE" scope link 2>/dev/null | awk '{print $4; exit}' || true); ll="${ll%/*}"
    if [[ -n "$ll" ]]; then
        if sb_ssh "curl -sk -m 5 -o /dev/null 'https://[${ll}%25eth0]:8006' || curl -sk -m 5 -o /dev/null 'https://[${ll}%25ens18]:8006'" 2>/dev/null; then
            warn "Sandbox can reach the Proxmox host over IPv6."; bad=$((bad + 1))
        else ok "Sandbox is blocked from the LAN over IPv6 too."; fi
    fi

    if hermes_wired; then ok "Hermes opens web pages in the sandbox."
    else warn "Hermes is not set to use the sandbox browser (choose Install to fix)."; bad=$((bad + 1)); fi
    if terminal_in_sandbox; then warn "Terminal in the sandbox breaks Google and scripts; Install fixes it"; bad=$((bad + 1)); fi
    return "$bad"
}

snapshot_clean() {
    qm listsnapshot "$VMID" 2>/dev/null | grep -w clean >/dev/null && qm delsnapshot "$VMID" clean >/dev/null 2>>"$LOG_FILE"
    qm snapshot "$VMID" clean --description "Fresh sandbox, made by hermes-sandbox" >/dev/null 2>>"$LOG_FILE" \
        && ok "Saved restore point 'clean' (used by Reset)." \
        || warn "No restore point saved, so Reset will not work. Can $STORAGE snapshot?"
}

snapshot_hermes() {
    # Proxmox cannot snapshot a container with a host folder in it; setup-recovery backs Hermes up.
    if pct config "$CTID" 2>/dev/null | grep -E '^mp[0-9]+: /' >/dev/null; then return 0; fi
    pct listsnapshot "$CTID" 2>/dev/null | grep -w pre-sandbox >/dev/null && return 0
    pct snapshot "$CTID" pre-sandbox --description "Hermes before the sandbox, made by hermes-sandbox" >/dev/null 2>&1 \
        && ok "Saved restore point 'pre-sandbox' for Hermes." \
        || warn "Could not snapshot Hermes; continuing."
}

summary() {
    banner "Sandbox ready"
    ok "Hermes now opens web pages in the sandbox; its terminal stays in its own"
    cont "container, so Gmail, Calendar, Contacts and scripts keep working."
    cont "Hermes   : CT $CTID at $HERMES_IP"
    cont "Sandbox  : VM $VMID ($VM_NAME) at $SB_IP, user $VM_USER"
    cont "Log      : $LOG_FILE"
    warn "Reserve $HERMES_IP and $SB_IP in the router for these two machines"
    info "To test it from Telegram, run this again and choose Guide."
}

# --- Actions -----------------------------------------------------------------
SETTINGS_BACK=0   # 1 when Back left the settings of Install
IN_MENU=0         # 1 when this script's own menu is open, so a cancelled Install shows it again
choose_settings() {
    SETTINGS_BACK=0
    VMID=$VMID_DEFAULT
    while vmid_used "$VMID"; do VMID=$((VMID + 1)); done
    working "Looking for a free IP address..."
    SB_IP="$(pick_ip || true)"
    [[ -n "$SB_IP" ]] || warn "No free IP found automatically; type one when asked."
    VM_USER=$VM_USER_DEFAULT; CORES=$CORES_DEFAULT; MEMORY_GB=$MEMORY_GB_DEFAULT; DISK_GB=$DISK_GB_DEFAULT
    STORAGE="$(pick_storage)"
    [[ -n "$STORAGE" ]] || fail "No storage for VM disks found."

    banner "Step 1 of 2 - Sandbox settings"
    cont "VM ID     : $VMID"
    cont "IP        : ${SB_IP:-(none found)}"
    cont "User      : $VM_USER"
    cont "CPU / RAM : $CORES cores / ${MEMORY_GB} GB"
    cont "Disk      : ${DISK_GB} GB on $STORAGE"
    echo ""
    if [[ -n "$SB_IP" ]]; then
        yes_no "Use these recommended settings?" && return 0
        if (( _BACK )); then cancelled; SETTINGS_BACK=1; return 0; fi
    fi

    # One setting at a time; a wrong entry warns and comes back here.
    local v
    while true; do
        banner "Sandbox settings"
        info "Choose a setting to change it. Enter continues"
        MENU_DEFAULT=Continue
        menu "Continue" "VM ID|${VMID}" "IP address|${SB_IP:-none}" "User name|${VM_USER}" \
            "CPU cores|${CORES}" "RAM in GB|${MEMORY_GB}" "Disk in GB|${DISK_GB}" "Back"
        case "$CHOICE" in
            Continue)
                [[ -n "$SB_IP" ]] && return 0
                warn "Choose IP address first: no free one was found." ;;
            Back) SETTINGS_BACK=1; return 0 ;;
            "VM ID")
                v=$(ask "VM ID" "$VMID")
                if [[ "$v" == "$VMID" ]]; then menu_back
                elif [[ "$v" =~ ^[0-9]+$ ]] && (( v >= 100 )) && ! vmid_used "$v"; then VMID=$v; menu_back
                else warn "VM ID must be a free number from 100 up."; fi ;;
            "IP address")
                v=$(ask "IP address" "${SB_IP:-}")
                if [[ "$v" == "$SB_IP" ]]; then menu_back
                elif valid_ip "$v" && in_subnet "$v" && ip_free "$v"; then SB_IP=$v; menu_back
                else warn "Use a free address in ${NET_CIDR}."; fi ;;
            "User name")
                v=$(ask "User name" "$VM_USER")
                if [[ "$v" =~ ^[a-z][a-z0-9_-]{0,30}$ && "$v" != root ]]; then VM_USER=$v; menu_back
                else warn "Lowercase letters, digits, - or _, starting with a letter."; fi ;;
            "CPU cores")
                v=$(ask "CPU cores" "$CORES")
                if [[ "$v" =~ ^[1-9][0-9]?$ ]]; then CORES=$v; menu_back; else warn "1 to 99."; fi ;;
            "RAM in GB")
                v=$(ask "RAM in GB" "$MEMORY_GB")
                if [[ "$v" =~ ^[1-9][0-9]?$ ]]; then MEMORY_GB=$v; menu_back; else warn "1 to 99."; fi ;;
            "Disk in GB")
                v=$(ask "Disk in GB" "$DISK_GB")
                if [[ "$v" =~ ^[0-9]+$ ]] && (( v >= 16 )); then DISK_GB=$v; menu_back; else warn "16 or more."; fi ;;
        esac
    done
}

action_install() {
    detect_host
    detect_hermes
    local existing; existing="$(find_vmid)"
    if [[ -n "$existing" ]]; then
        load_existing "$existing" || fail "Unknown IP or user of VM $existing ($VM_NAME). Uninstall, then Install."
        STORAGE="$(pick_storage)"
        banner "Repair sandbox"
        info "Sandbox at VM $VMID ($SB_IP). Each part is checked; nothing is deleted."
        has_tty && { yes_no "Check and repair it now?" || { cancelled; return 0; }; }
        firewall_precheck || return 0
    else
        has_tty || fail "Run this in a terminal: Install asks for confirmation."
        choose_settings
        (( SETTINGS_BACK )) && return 0
        local free_mb; free_mb=$(free -m | awk '/^Mem:/ {print $7}')
        (( free_mb < MEMORY_GB * 1024 )) && warn "Only ${free_mb} MB RAM free; the sandbox asks for ${MEMORY_GB} GB."
        banner "Step 2 of 2 - Review"
        cont "Create VM $VMID ($VM_NAME) at $SB_IP with Ubuntu, Docker and Chrome."
        cont "Firewall: the sandbox reaches the internet but not the LAN."
        cont "Hermes (CT $CTID) keeps IP $HERMES_IP permanently and restarts once."
        cont "Hermes' browser moves into the sandbox; its terminal stays (Gmail and scripts keep working)."
        cont "Takes 5-10 minutes. No more questions after this."
        echo ""
        firewall_precheck || return 0
        yes_no "Proceed?" || { cancelled; return 0; }
    fi

    pin_hermes_ip
    ensure_hermes_key
    if [[ -z "$existing" ]]; then
        steps 4 "${LOG_FILE%.log}-steps.log"
        step "Downloading Ubuntu (about 600 MB)" fetch_image || exit 1
        step "Creating VM $VMID ($VM_NAME)" create_vm || exit 1
    else
        steps 2 "${LOG_FILE%.log}-steps.log"
        ensure_vm_firewall_nic
    fi
    write_firewall
    step "Starting the sandbox (1-3 minutes)" start_and_wait || exit 1
    [[ -n "$existing" ]] && authorize_hermes_key
    step "Installing Docker and Chrome (3-6 min)" provision || exit 1
    snapshot_hermes
    wire_hermes
    local bad=0
    self_test || bad=$?
    if (( bad )); then
        fail "$bad check(s) failed. Fix the cause, then Install repairs in place"
    fi
    # A repaired sandbox keeps its restore point: it may already hold Hermes' work.
    if [[ -z "$existing" ]] || ! qm listsnapshot "$VMID" 2>/dev/null | grep -w clean >/dev/null; then
        snapshot_clean
    fi
    summary
}

need_sandbox() {
    detect_host
    detect_hermes
    local id; id="$(find_vmid)"
    [[ -n "$id" ]] || fail "No sandbox yet. Choose Install."
    load_existing "$id" || fail "Unknown IP or user of VM $id ($VM_NAME). Uninstall, then Install."
}

action_status() {
    need_sandbox
    banner "Status"
    info "Sandbox VM $VMID ($VM_NAME) at $SB_IP: $(qm status "$VMID" | awk '{print $2}')"
    info "Hermes CT $CTID at $HERMES_IP"
    local snap; snap=$(qm listsnapshot "$VMID" 2>/dev/null | grep -w clean | grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]+' | head -1 || true)
    info "Restore point 'clean': ${snap:-missing (choose Install to recreate)}"
    self_test || warn "Some checks failed. Install repairs it; Reset starts the sandbox fresh."
}

action_guide() {
    detect_host
    CTID="$(find_ctid || true)"
    [[ -n "$CTID" ]] && HERMES_IP="$(ct_ip "$CTID")"
    local id; id="$(find_vmid)"
    [[ -n "$id" ]] && { load_existing "$id" || true; }
    banner "Guide"
    info "Addresses"
    cont "Proxmox host : ${HOST_IP}"
    cont "Hermes       : ${CTID:+CT $CTID at }${HERMES_IP:-not installed}"
    cont "Sandbox      : ${id:+VM $id at }${SB_IP:-not installed}"
    cont "Reserve the Hermes and sandbox IPs in the router so they never change hands."
    echo ""
    info "Log in to the sandbox"
    cont "Proxmox web UI > the node > Shell, then:"
    cont --whole "  ssh ${VM_USER:-toor}@${SB_IP:-<sandbox-ip>}"
    cont "No password: it uses this host's key. The VM console has no password on purpose."
    echo ""
    info "Test from Telegram (send /new first)"
    cont "1. Use the browser tool to open https://www.whatismybrowser.com and"
    cont "   tell me the user agent."
    cont "   Expect: HeadlessChrome"
    cont "2. List my 3 latest unread emails."
    cont "   Expect: the emails"
    cont "   (Google works because the terminal stays with Hermes)"
    echo ""
    info "Why only the browser"
    cont "Web pages are where most attacks on agents come from, so they open in the sandbox." \
        "The terminal stays with Hermes: Google Workspace (Gmail, Calendar, Contacts), scripts" \
        "in its data folder and the cron jobs that run them need Hermes' own files."
    echo ""
    info "Reset"
    cont "Hermes can install or break anything in the sandbox. Choose Reset to roll it back" \
        "to the fresh state in about a minute. Hermes' memory and settings are not touched."
    echo ""
    info "User name"
    cont "The sandbox user is ${VM_USER:-toor}. Renaming it touches six places (sudo, home folder," \
        "browser service, browser profile, Hermes config, SSH key), so the clean way is" \
        "Uninstall, then Install and answer n to the recommended settings to pick a new name." \
        "It takes about 5 minutes; the sandbox holds nothing worth keeping."
    echo ""
    info "Hermes Webapp password"
    cont "Run setup-hermes.sh and choose Settings > Webapp login."
    echo ""
}

action_reset() {
    need_sandbox
    qm listsnapshot "$VMID" 2>/dev/null | grep -w clean >/dev/null || fail "No restore point 'clean'. Choose Install to recreate it."
    warn "This erases everything Hermes did in the sandbox since it was set up"
    no_yes "Reset the sandbox?" || { cancelled "Cancelled"; return 0; }
    qm rollback "$VMID" clean >/dev/null 2>>"$LOG_FILE" || fail "Rollback failed. See $LOG_FILE"
    start_and_wait
    ok "Sandbox reset."
    self_test || warn "Some checks failed. Choose Install to repair."
}

hermes_local() {
    if terminal_in_sandbox; then terminal_to_hermes_settings || return 1; fi
    pct exec "$CTID" -- sed -i -E '/^[[:space:]]+cdp_url:/d' "${HERMES_DATA}/config.yaml" || return 1
    restart_hermes
}

action_disconnect() {
    detect_host
    detect_hermes
    VMID="$(find_vmid)"; SB_IP=""; VM_USER=""
    if [[ -n "$VMID" ]]; then
        load_existing "$VMID" || fail "Unknown IP or user of VM $VMID ($VM_NAME). Uninstall, then Install."
    else  # the VM is gone, but Hermes may still point at it
        SB_IP="$(pct exec "$CTID" -- sed -nE "s|^[[:space:]]+cdp_url: .*//([0-9.]+):${CDP_PORT}.*|\1|p" "${HERMES_DATA}/config.yaml" 2>/dev/null | head -1 || true)"
        valid_ip "$SB_IP" || fail "No sandbox yet. Choose Install."
        VM_USER="$(hermes_env TERMINAL_SSH_USER || true)"  # only to know a terminal folder that was the VM's
    fi
    hermes_wired || terminal_in_sandbox || { info "Hermes is not using the sandbox. Nothing to do."; return 0; }
    warn "Hermes' browser goes back into its own container, without the LAN block."
    no_yes "Disconnect Hermes from the sandbox?" || { cancelled "Cancelled"; return 0; }
    hermes_local || fail "Could not switch Hermes back to its own container."
    ok "Hermes disconnected${VMID:+; the VM is kept, Install reconnects it}"
}

action_uninstall() {
    detect_host
    VMID="$(find_vmid)"
    [[ -n "$VMID" ]] || { info "No sandbox found. Nothing to do."; return 0; }
    detect_hermes_soft
    load_existing "$VMID" || true
    warn "This deletes VM $VMID ($VM_NAME), its firewall rules and restore point"
    cont "Hermes goes back to browsing in its own container."
    cont "Hermes' memory, skills and settings are kept."
    if [[ -n "$CTID" ]] && pct listsnapshot "$CTID" 2>/dev/null | grep -w pre-sandbox >/dev/null; then
        cont "Its 'pre-sandbox' restore point is removed."
    fi
    local c=""
    has_tty && { question c "Type 'yes' to confirm: " || c=""; }
    [[ "$c" == "yes" ]] || { cancelled "Cancelled"; return 0; }
    if [[ -z "$CTID" ]] && CTID="$(find_ctid)"; then
        # Hermes is there but stopped. Its settings must let go of the sandbox first, or it opens no page again.
        working "Starting Hermes to change its settings..."
        [[ "$(pct status "$CTID" | awk '{print $2}')" == "running" ]] || pct start "$CTID" >/dev/null 2>>"$LOG_FILE" \
            || fail "Could not start Hermes (CT $CTID); the sandbox is kept."
        pct exec "$CTID" -- true 2>>"$LOG_FILE" || fail "Could not reach Hermes (CT $CTID); the sandbox is kept."
        load_existing "$VMID" || true
        if hermes_wired || terminal_in_sandbox; then
            pct exec "$CTID" -- docker start hermes >/dev/null 2>&1 || true
            detect_hermes
        fi
        busy_done
    fi
    if [[ -n "$CTID" ]] && { hermes_wired || terminal_in_sandbox; }; then
        hermes_local || fail "Could not switch Hermes back to its own container; the sandbox is kept."
        ok "Hermes disconnected."
    fi
    qm stop "$VMID" >/dev/null 2>&1 || true
    qm destroy "$VMID" --purge >/dev/null 2>>"$LOG_FILE" || fail "Could not delete VM $VMID."
    rm -f "/etc/pve/firewall/${VMID}.fw"
    pve-firewall restart >/dev/null 2>&1 || true
    [[ -n "$SB_IP" ]] && { ssh-keygen -q -R "$SB_IP" -f /root/.ssh/known_hosts >/dev/null 2>&1 || true; }
    if [[ -n "$CTID" ]]; then
        pct exec "$CTID" -- sh -c "rm -f '$HERMES_KEY' '${HERMES_KEY}.pub'; [ -n '$SB_IP' ] && [ -f '${HERMES_DATA}/.ssh/known_hosts' ] && ssh-keygen -q -R '$SB_IP' -f '${HERMES_DATA}/.ssh/known_hosts' >/dev/null 2>&1; rm -f '${HERMES_DATA}/.ssh/known_hosts.old'; true"
        if pct listsnapshot "$CTID" 2>/dev/null | grep -w pre-sandbox >/dev/null; then pct delsnapshot "$CTID" pre-sandbox >/dev/null 2>&1 || true; fi
    fi
    rm -f "$IMG_FILE"
    ok "Sandbox removed. The Proxmox firewall stays on, restricting nothing."
}

# --- Main --------------------------------------------------------------------
# This was once a standalone installer with its own shortcut; drop the stale one.
[[ -f /root/.bashrc ]] && sed -i '/^setup-hermessb() /d' /root/.bashrc

case "${1:-}" in
    install)   action_install; exit 0 ;;
    uninstall) action_uninstall; exit 0 ;;
esac

detect_hermes_soft
IN_MENU=1; fresh=1; id=""; ip=""
while true; do
    banner "Hermes Sandbox"
    if (( fresh )); then fresh=0; ip=""; id="$(find_vmid)"; [[ -z "$id" ]] || ip="$(sb_addr "$id")"; fi
    if [[ -n "$id" ]]; then ok "Installed: VM ${id}${ip:+ at $ip}"
    else info "Not installed. Gives Hermes a browsing computer, cut off from the LAN"; fi
    menu "Install" "Status" "Guide" "Reset" "Disconnect" "Uninstall" "Back"
    case "$CHOICE" in
        Install)    fresh=1; action_install; (( SETTINGS_BACK || _CANCELLED )) || exit 0 ;;  # Back or n shows this menu
        Status)     action_status ;;
        Guide)      action_guide ;;
        Reset)      action_reset ;;
        Disconnect) action_disconnect ;;
        Uninstall)  fresh=1; action_uninstall ;;
        Back)       menu_leave ;;  # setup-hermes.sh shows its menu again
    esac
done
