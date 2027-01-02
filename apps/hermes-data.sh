#!/usr/bin/env bash
# Run by setup-hermes.sh, menu option "Settings" (also Install, Update and Reinstall). Not run directly.
# Name: Hermes Data
# Purpose: Hermes data in a host folder for setup-recovery: move, keep and permissions
# =============================================================================
# Usage:
#   hermes-data.sh move                move the data off the container's disk
#   hermes-data.sh delete-old          delete the copy a move left there
#   hermes-data.sh reinstall           before Reinstall: offer to move data off the container's disk
#   hermes-data.sh detect              before Install: keep the data in the host folder or start fresh
#   hermes-data.sh attach <ctid> [fresh]  new container: create the host folder and mount it (fresh: old data aside)
#   hermes-data.sh fix [<ctid>] [quiet]  fix permissions in the host folder and keep them fixed
# Note:
#   Needs HERMES_CTID and HERMES_HOST_DATA from setup-hermes.sh. Exits 20 on Back or a cancelled question.
#   reinstall exits 0 (data safe on the host) or 3 (declined); detect 10 (keep) or 11 (fresh).
# =============================================================================
SCRIPT_VERSION="2027.01.02.9"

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
# >>> autofix
AUTOFIX_CRON="${AUTOFIX_CRON:-/etc/cron.d/smb-share-autofix}"
AUTOFIX_DIR="${AUTOFIX_DIR:-/etc/smb-share-autofix.d}"
_autofix_sh() {
  printf '%s' "for f in ${AUTOFIX_DIR}/*.group ${AUTOFIX_DIR}/*.rule; do [ -f \"\$f\" ] || continue;" \
    " while read -r p u g; do [ -d \"\$p\" ] || continue; case \"\$f\" in" \
    " *.group) find \"\$p\" \\( ! -group \"\$u\" -exec chgrp -h \"\$u\" {} + \\) , \\( ! -perm -g=w -exec chmod g+rwX {} + \\)" \
    " , \\( -type d ! -perm -g=s -exec chmod g+s {} + \\) ;;" \
    " *) find \"\$p\" \\( ! -user \"\$u\" -o ! -group \"\$g\" \\) -exec chown -h \"\$u:\$g\" {} +" \
    " , \\( ! -type l \\( -perm /077 -o ! -perm -u=rw -o -type d ! -perm -u=x \\) -exec chmod go-rwx,u+rwX {} + \\) ;;" \
    " esac; done <\"\$f\"; done"
}
# shellcheck disable=SC2120  # [minutes] is optional
autofix_sync() {
  local _m="${1:-}" _old _p
  mkdir -p "$AUTOFIX_DIR"
  # An older pve-smb.sh wrote its folders into the cron line itself: keep them as a rule.
  if [[ -f "$AUTOFIX_CRON" && ! -f "$AUTOFIX_DIR/media.group" ]] && ! grep -qF "$AUTOFIX_DIR" "$AUTOFIX_CRON"; then
    _old="$(sed -n 's/.* ionice -c3 find \(.*\) \\( ! -group \([^ ]*\) -exec .*/\2 \1/p' "$AUTOFIX_CRON" | head -n 1 || true)"
    if [[ -n "$_old" ]]; then
      for _p in ${_old#* }; do printf '%s %s\n' "$_p" "${_old%% *}"; done > "$AUTOFIX_DIR/media.group"
    fi
  fi
  [[ -n "$_m" ]] || _m="$(sed -n 's|^\*/\([0-9]*\) .*|\1|p' "$AUTOFIX_CRON" 2>/dev/null | head -n 1 || true)"
  if compgen -G "$AUTOFIX_DIR/*.group" >/dev/null || compgen -G "$AUTOFIX_DIR/*.rule" >/dev/null; then
    { printf '# Managed by pve-smb.sh and setup-hermes.sh. Rules: %s/*.group (group, g+w, setgid)\n' "$AUTOFIX_DIR"
      printf '# and *.rule (owner, private). Only entries that are wrong change.\n'
      printf '*/%s * * * * root nice -n 19 ionice -c3 sh -c '\''%s'\'' >/dev/null 2>&1\n' "${_m:-5}" "$(_autofix_sh)"
    } > "$AUTOFIX_CRON"
    chmod 644 "$AUTOFIX_CRON"
  else
    rm -f "$AUTOFIX_CRON"
  fi
}
autofix_run() { sh -c "$(_autofix_sh)" >/dev/null 2>&1 || true; }
# <<< autofix

[[ $EUID -eq 0 ]] || fail "Run as root."

# --- Config ------------------------------------------------------------------
DATA_DIR="/opt/hermes"
# Same path on the host and in the LXC, so setup-recovery links Hermes' container to this app folder.
HOST_DATA="${HERMES_HOST_DATA:-${APPS_DIR:-/mnt/sec/apps}/hermes}"
HOST_DATA="${HOST_DATA%/}"
# Re-downloadable folders: a CACHEDIR.TAG makes setup-recovery (restic --exclude-caches) skip them.
CACHE_DIRS="cache .cache home/.cache .npm home/.npm lsp logs"
EXISTING_CTID="${HERMES_CTID:-}"

# --- Hermes helpers (same as setup-hermes.sh) --------------------------------
hermes_uid() {
    local uid
    uid=$(pct exec "$1" -- stat -L -c %u "${DATA_DIR}/data" 2>/dev/null || true)
    [[ "$uid" =~ ^[1-9][0-9]*$ ]] || uid=10000
    echo "$uid"
}

ensure_host_deps() {
    local missing=()
    command -v curl >/dev/null || missing+=(curl)
    command -v jq   >/dev/null || missing+=(jq)
    if (( ${#missing[@]} )); then
        working "Installing ${missing[*]}..."
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${missing[@]}" >/dev/null 2>&1 \
            || fail "Could not install: ${missing[*]}. Install them manually and re-run."
        ok "Installed ${missing[*]}"
    fi
}

# --- Where the data lives ----------------------------------------------------
# The LXC is unprivileged with the default map: its uid N is host uid 100000+N.
host_uid() { echo $(( 100000 + $(hermes_uid "$1") )); }
mb() { if [[ "${1:-}" =~ ^[0-9]+$ ]]; then echo $(( $1 / 1048576 )); else echo "?"; fi; }

on_host() { pct exec "$1" -- grep -qF -- "- ${HOST_DATA}:/opt/data" "${DATA_DIR}/docker-compose.yml" 2>/dev/null; }
old_copies() { pct exec "$1" -- sh -c "ls -d ${DATA_DIR}/data.pre-host-* 2>/dev/null" 2>/dev/null || true; }
data_mp() { pct config "$1" 2>/dev/null | sed -n "s|^\(mp[0-9]*\): ${HOST_DATA},.*|\1|p" | head -n 1 || true; }

# Owners only map one way when the container uses the default map; anything else is left to the owner.
idmap_ok() {
    local conf
    conf="$(pct config "$1" 2>/dev/null)" || return 1
    grep -q '^unprivileged: 1' <<<"$conf" && ! grep -q '^lxc\.idmap' <<<"$conf"
}

# host_prepare <host uid>: the folder exists, belongs to Hermes and is private.
host_prepare() {
    [[ -d "${HOST_DATA%/*}" ]] || { warn "Folder ${HOST_DATA%/*} not found. Mount the data drive first."; return 1; }
    mkdir -p "$HOST_DATA" && chown "$1:$1" "$HOST_DATA" && chmod 700 "$HOST_DATA"
}

# why <output>: the last lines of a failed command, under the message about it.
why() { [[ -z "$1" ]] || cont "$(tail -n 3 <<<"$1")"; }

# mp_add <ctid>: mounts the host folder at the same path (share_on's pattern in setup-hermes.sh).
mp_add() {
    local n=0
    [[ -n "$(data_mp "$1")" ]] && return 0
    while grep -q "^mp${n}:" <<<"$(pct config "$1")"; do n=$((n + 1)); done
    pct set "$1" "-mp${n}" "${HOST_DATA},mp=${HOST_DATA}" >/dev/null || return 1
    MP_NEW=1
}

# mp_drop <ctid>: takes off the mount this run added, when the data did not move after all.
MP_NEW=0
mp_drop() {
    local n
    (( MP_NEW )) || return 0
    n="$(data_mp "$1")"
    [[ -z "$n" ]] || pct set "$1" -delete "$n" >/dev/null 2>&1 || true
    MP_NEW=0
}

# mp_attached <ctid>: the folder is mounted in the running container; reboots it once when not.
mp_attached() {
    local i
    pct exec "$1" -- mountpoint -q "$HOST_DATA" 2>/dev/null && return 0
    working "Restarting the container to attach the folder..."
    pct reboot "$1" >/dev/null 2>&1 || { pct stop "$1" >/dev/null 2>&1; pct start "$1" >/dev/null 2>&1; }
    for i in $(seq 1 20); do
        sleep 3
        pct exec "$1" -- mountpoint -q "$HOST_DATA" 2>/dev/null && { ok "Container restarted"; return 0; }
    done
    return 1
}

# as_owner <command>...: runs in the folder as Hermes' own user. Hermes can put links there, and root would follow
# them to the host's files. No command may name the folder by its full path: that user may not enter its parents.
as_owner() {
    local o; o="$(stat -c '%u %g' "$HOST_DATA")"
    ( cd "$HOST_DATA" && setpriv --reuid "${o% *}" --regid "${o#* }" --clear-groups "$@" )
}

write_tags() {
    # shellcheck disable=SC2016  # expanded by the inner shell
    as_owner sh -c '
        umask 077; s="Signature: 8a477f597d28d172789f06886806bc55"
        for d in $1; do
            t="$d/CACHEDIR.TAG"
            [ -d "$d" ] && [ ! -L "$d" ] && [ ! -L "$t" ] || continue
            [ "$(head -c 43 "$t" 2>/dev/null)" != "$s" ] || continue
            printf "%s\n%s\n" "$s" "# Cache folder: setup-recovery skips it." > "$t"
        done' sh "$CACHE_DIRS" || warn "Could not mark the cache folders; backups may be larger."
}

# Files edited from Windows: text scripts get LF line ends, #! files in bin/ the owner's exec bit.
fix_scripts() {
    # shellcheck disable=SC2016  # expanded by the inner shell
    as_owner bash -c '
        cr="$(printf "\015")"
        find bin scripts -type f -print0 2>/dev/null | while IFS= read -r -d "" f; do
            grep -Iq . "$f" || continue
            if [[ "$(head -c 2 "$f")" == "#!" || "$f" == *.py || "$f" == *.sh ]]; then
                ! grep -q "$cr" "$f" || sed -i "s/$cr\$//" "$f"
                [[ "$f" != bin/* || "$(head -c 2 "$f")" != "#!" ]] || chmod u+x "$f"
            fi
        done' || warn "Could not check the scripts in bin and scripts."
}

# fix_perms <host uid> [quiet]: Hermes owns everything, nobody else can read it, scripts stay runnable.
fix_perms() {
    local u="$1" d="$HOST_DATA" err
    [[ -d "$d" ]] || { warn "No Hermes data in ${d}."; return 1; }
    err="$(chown -R -h "$u:$u" "$d" 2>&1)" || { warn "Could not change the owner in ${d}."; why "$err"; return 1; }
    if command -v setfacl >/dev/null; then setfacl -bR "$d" 2>/dev/null || true; fi
    err="$(chmod -R go-rwx,u+rwX "$d" 2>&1)" || { warn "Could not change the modes in ${d}."; why "$err"; return 1; }
    fix_scripts
    write_tags
    if [[ "$d" == *[[:space:]]* ]]; then
        warn "No auto-fix rule: the folder name has a space."
    else
        mkdir -p "$AUTOFIX_DIR" && printf '%s %s %s\n' "$d" "$u" "$u" > "$AUTOFIX_DIR/hermes.rule"
        autofix_sync
    fi
    [[ "${2:-}" == quiet ]] || ok "Permissions fixed in ${d}; auto-fix keeps them right"
}

# --- Move from the container's disk to the host ------------------------------
# move_undo <stage reached> <old copy>: puts everything back as it was before data_move.
move_undo() {
    local s="$1" old="${2:-}" id="$EXISTING_CTID"
    warn "Move failed; putting everything back."
    if (( s >= 6 )); then
        pct exec "$id" -- sed -i "s|- ${HOST_DATA}:/opt/data\$|- ${DATA_DIR}/data:/opt/data|" "${DATA_DIR}/docker-compose.yml" 2>/dev/null || true
        pct exec "$id" -- bash -c "cd ${DATA_DIR} && docker compose stop" >/dev/null 2>&1 || true
    fi
    if (( s >= 5 )); then
        pct exec "$id" -- sh -c "[ -L ${DATA_DIR}/data ] && rm -f ${DATA_DIR}/data; [ -d ${old} ] && mv ${old} ${DATA_DIR}/data" 2>/dev/null || true
    fi
    # The folder was empty before: only the copy made just now is removed.
    (( s >= 4 )) && { pct exec "$id" -- find "$HOST_DATA" -mindepth 1 -delete 2>/dev/null || true; }
    (( s >= 3 )) && { pct exec "$id" -- bash -c "cd ${DATA_DIR} && docker compose up -d" >/dev/null 2>&1 || true; }
    if pct exec "$id" -- sh -c "[ -d ${DATA_DIR}/data ] && [ ! -L ${DATA_DIR}/data ]" 2>/dev/null && ! on_host "$id"; then
        mp_drop "$id"
        warn "Hermes runs on its old data again; nothing was lost."
    else
        warn "Could not put everything back. Check CT $id: ${DATA_DIR}"
    fi
}

# Count and total size of everything under a folder in the container.
# printf: print s turns totals over 2 GB into 2.15254e+09, which breaks bash math and the compare.
tree_sum() {
    pct exec "$EXISTING_CTID" -- sh -c "cd '$1' && echo \$(find . | wc -l) \$(find . -type f -printf '%s\n' | awk '{s+=\$1} END {printf \"%.0f\\n\", s}')"
}

# data_move [noask]: 0 moved, 1 failed or refused (nothing changed), 2 cancelled.
data_move() {
    local id="$EXISTING_CTID" size avail c uid hu stamp old a b i err
    if on_host "$id"; then ok "Hermes data is already in ${HOST_DATA}."; return 0; fi
    [[ "$(pct status "$id" 2>/dev/null)" == "status: running" ]] \
        || { warn "Container $id is stopped. Start it: pct start $id"; return 1; }
    if ! idmap_ok "$id"; then
        warn "CT $id is privileged or has its own lxc.idmap: owners would not map."
        warn "Nothing changed. Move the data by hand."
        return 1
    fi
    [[ -d "${HOST_DATA%/*}" ]] || { warn "Folder ${HOST_DATA%/*} not found. Mount the data drive first."; return 1; }
    if [[ -n "$(ls -A "$HOST_DATA" 2>/dev/null)" ]]; then
        warn "${HOST_DATA} already holds files. Nothing changed."
        cont "Move them away first, or Reinstall to keep using them."
        return 1
    fi
    pct exec "$id" -- sh -c "[ -d ${DATA_DIR}/data ] && [ ! -L ${DATA_DIR}/data ]" 2>/dev/null \
        || { warn "No data folder in CT $id (${DATA_DIR}/data)."; return 1; }
    size="$(pct exec "$id" -- du -sb "${DATA_DIR}/data/" 2>/dev/null | awk '{print $1}' || true)"
    avail="$(df -B1 --output=avail "${HOST_DATA%/*}" 2>/dev/null | tail -n 1 | tr -d ' ' || true)"
    [[ "$size" =~ ^[0-9]+$ && "$avail" =~ ^[0-9]+$ ]] || { warn "Could not measure the data or the free space."; return 1; }
    (( avail > size + size / 10 )) || { warn "Not enough space: $(mb "$size") MB to move, $(mb "$avail") MB free."; return 1; }
    if [[ "${1:-}" != noask ]]; then
        info "Moves $(mb "$size") MB to ${HOST_DATA}; Hermes stops for a few minutes."
        question c "Move now? [Y/n]: " || c="n"
        [[ "$c" =~ ^[Nn] ]] && { cancelled; return 2; }
    fi

    uid="$(hermes_uid "$id")"; hu=$(( 100000 + uid ))
    stamp="$(date +%Y%m%d-%H%M)"; old="${DATA_DIR}/data.pre-host-${stamp}"
    host_prepare "$hu" || return 1
    mp_add "$id" || { warn "Could not add ${HOST_DATA} to CT ${id}."; return 1; }
    mp_attached "$id" || { mp_drop "$id"; warn "${HOST_DATA} is not mounted in CT ${id}. Nothing moved."; return 1; }

    working "Stopping Hermes..."
    pct exec "$id" -- bash -c "cd ${DATA_DIR} && docker compose stop" >/dev/null 2>&1 || { move_undo 3; return 1; }
    working "Copying $(mb "$size") MB..."
    # Copied inside the container, so owners map to the host by themselves.
    err="$(pct exec "$id" -- bash -c "command -v rsync >/dev/null || DEBIAN_FRONTEND=noninteractive apt-get install -y -qq rsync >/dev/null 2>&1
        if command -v rsync >/dev/null; then rsync -aH --numeric-ids ${DATA_DIR}/data/ ${HOST_DATA}/
        else cp -a ${DATA_DIR}/data/. ${HOST_DATA}/; fi" 2>&1)" || { warn "Copy failed."; why "$err"; move_undo 4; return 1; }
    a="$(tree_sum "${DATA_DIR}/data" || true)"; b="$(tree_sum "$HOST_DATA" || true)"
    if [[ -z "$a" || "$a" != "$b" ]]; then
        warn "Copy check failed: ${a:-?} vs ${b:-?} (items bytes)."
        move_undo 4; return 1
    fi
    ok "Copied and checked: ${a% *} items, $(mb "${a#* }") MB"
    pct exec "$id" -- sh -c "mv ${DATA_DIR}/data ${old} && ln -s ${HOST_DATA} ${DATA_DIR}/data" || { move_undo 5 "$old"; return 1; }
    pct exec "$id" -- sed -i "s|^\( *- \)${DATA_DIR}/data:/opt/data\$|\1${HOST_DATA}:/opt/data|" "${DATA_DIR}/docker-compose.yml" \
        && on_host "$id" || { warn "Could not switch docker-compose.yml."; move_undo 6 "$old"; return 1; }
    working "Starting Hermes on ${HOST_DATA}..."
    # A new container lacks the Google libraries: setup-hermes.sh puts them back when this file exists.
    [[ -z "${HERMES_RECREATED:-}" ]] || touch "$HERMES_RECREATED" || true
    pct exec "$id" -- bash -c "cd ${DATA_DIR} && docker compose up -d" >/dev/null 2>&1 || { move_undo 6 "$old"; return 1; }
    for i in $(seq 1 12); do
        if [[ "$(pct exec "$id" -- docker inspect -f '{{.State.Running}}' hermes 2>/dev/null)" == true ]] \
            && pct exec "$id" -- docker exec -u "$uid" hermes sh -c 'f=/opt/data/.move-test; touch $f && rm -f $f' 2>/dev/null; then
            fix_perms "$hu" quiet || true
            ok "Hermes data moved to ${HOST_DATA}; setup-recovery can back it up."
            [[ "${1:-}" == noask ]] && return 0
            info "Old copy kept in CT ${id}: ${old}"
            cont "Delete it once all is well: Settings > Delete old"
            return 0
        fi
        sleep 5
    done
    warn "Hermes did not start on the new folder."
    move_undo 6 "$old"; return 1
}

drop_old() {
    local id="$EXISTING_CTID" list c f
    list="$(old_copies "$id")"
    [[ -n "$list" ]] || { info "No old copy."; return 0; }
    on_host "$id" || { warn "Hermes does not run on ${HOST_DATA}: the old copy stays."; return 1; }
    for f in $list; do
        cont "$(pct exec "$id" -- du -sh "$f" 2>/dev/null | awk '{print $1}')  CT ${id}: ${f}"
    done
    question c "Delete permanently? Hermes keeps running on ${HOST_DATA}. [y/N]: " || c=""
    [[ "$c" =~ ^[Yy]$ ]] || { cancelled "Nothing deleted"; return 0; }
    for f in $list; do pct exec "$id" -- rm -rf -- "$f" 2>/dev/null || warn "Could not delete ${f}."; done
    menu_stay  # its row is gone
}

# --- Install and Reinstall ---------------------------------------------------
# Before Reinstall destroys the container: 0 data is safe on the host, 3 the owner declined the move,
# 20 went back.
before_reinstall() {
    local c
    # An install that stopped halfway has the mount but no compose file and no data of its own yet.
    if on_host "$EXISTING_CTID" || { [[ -n "$(data_mp "$EXISTING_CTID")" ]] \
            && pct exec "$EXISTING_CTID" -- sh -c "[ ! -d ${DATA_DIR}/data ] || [ -L ${DATA_DIR}/data ]" 2>/dev/null; }; then
        info "Hermes data stays in ${HOST_DATA}; next: keep it or start fresh."
        return 0
    fi
    warn "Hermes data is on the container's disk: Reinstall would delete it."
    question c "Move it to ${HOST_DATA} first? [Y/n]: " || { (( ! _BACK )) || { cancelled "Nothing reinstalled"; menu_leave; }; c="n"; }
    [[ "$c" =~ ^[Nn] ]] && return 3
    data_move noask || fail "Reinstall stopped. Nothing was deleted."
    info "The old copy goes with the container; the data is safe on the host."
}

newest() { find "$1" -type f -printf '%T@\n' 2>/dev/null | sort -n | tail -n 1 | cut -d. -f1; }

# Before a new container: 10 keeps the data in the host folder, 11 starts fresh (attach sets old data aside, once
# the install really starts). Any other exit (Back, Esc, 0 Exit, no terminal) stops the install.
detect() {
    local t sz
    [[ -n "$(ls -A "$HOST_DATA" 2>/dev/null)" ]] || return 11
    if [[ -f "$HOST_DATA/config.yaml" ]]; then
        t="$(newest "$HOST_DATA")"; t="$(date -d "@${t:-0}" '+%Y-%m-%d %H:%M')"
        sz="$(du -sh "$HOST_DATA" 2>/dev/null | cut -f1)"
        info "Hermes data found in ${HOST_DATA}"
        menu "Keep data|${sz}B, changed ${t}" "Start fresh" "Back"
        case "$CHOICE" in
            "Keep data")   ok "Keeping its memory, skills, settings and sign-ins."; return 10 ;;
            "Start fresh") ;;
            Back)          menu_leave ;;
            *)             fail "No choice made. Nothing changed." ;;
        esac
    else
        info "${HOST_DATA} has files but no Hermes settings."
    fi
    ! mountpoint -q "$HOST_DATA" || fail "${HOST_DATA} is a drive of its own. Empty it to start fresh."
    return 11
}

# set_aside: old data gives way to a fresh start; never deleted.
set_aside() {
    local aside err
    [[ -n "$(ls -A "$HOST_DATA" 2>/dev/null)" ]] || return 0
    # Dot name: setup-recovery skips it, so it does not stay in every backup.
    aside="${HOST_DATA%/*}/.${HOST_DATA##*/}-old-$(date +%Y%m%d-%H%M)"
    [[ ! -e "$aside" ]] || aside+="-$(date +%S)"
    err="$(mv -T "$HOST_DATA" "$aside" 2>&1)" || { warn "Could not move ${HOST_DATA} aside."; why "$err"; return 1; }
    ok "Old data moved to ${aside}; delete it by hand when sure."
}

# attach <ctid> [fresh]: new container (stopped) gets the host folder at the same path.
attach() {
    local u=110000
    [[ "${2:-}" != fresh ]] || set_aside || return 1
    if [[ -d "$HOST_DATA" ]]; then u="$(stat -c %u "$HOST_DATA")"; (( u >= 100000 )) || u=110000; fi
    host_prepare "$u" || return 1
    mp_add "$1" || { warn "Could not add ${HOST_DATA} to CT ${1}."; return 1; }
}

# --- Main --------------------------------------------------------------------
case "${1:-}" in
    attach) attach "${2:?ctid}" "${3:-}"; exit ;;
    detect) detect; exit ;;
    fix)    EXISTING_CTID="${2:-$EXISTING_CTID}" ;;
esac
[[ -n "$EXISTING_CTID" ]] || fail "Run setup-hermes.sh and choose Settings."
case "${1:-}" in
    # A cancelled question or a deleted copy: Settings shows again at once, unless there is a warning to read
    move)       data_move || true; (( ! _CANCELLED )) || menu_leave ;;
    delete-old) drop_old || true; (( ! _MENU_BACK )) || menu_leave ;;
    reinstall)  before_reinstall ;;
    fix)        fix_perms "$(host_uid "$EXISTING_CTID")" "${3:-}" ;;
    *)          fail "Use: hermes-data.sh <command>, listed at the top of the file" ;;
esac
