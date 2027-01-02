#!/usr/bin/env bash
# bash <(wget -qLO- https://github.com/therepos/proxmox/raw/main/apps/setup-immich.sh?$(date +%s))
# Name: Immich
# Purpose: Immich photo library that shares the GPU with the local model, on the Docker VM
# =============================================================================
# Usage:
#   setup-immich.sh            menu
#   setup-immich.sh install    install, or start an existing install again
#   setup-immich.sh status     run the checks
#   setup-immich.sh update     newest Immich, data and settings kept
#
# Config (env): IMMICH_DATA_DIR (default: /mnt/sec/apps/immich).
# =============================================================================
SCRIPT_VERSION="2027.01.02.7"

set -euo pipefail

SCRIPT_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-immich.sh"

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

# >>> shortcut
SHORTCUT_RC="${HOME:-/root}/.bashrc"
# Started again as root by the root block: the shortcut belongs in the shell of the user who ran it (not under
# sudo -i, whose shell is root's)
if [[ $EUID -eq 0 && "${SUDO_USER:-root}" != root && "${SUDO_COMMAND:-}" == *"bash -c src="* ]]; then
  _SH="$(getent passwd "$SUDO_USER" | cut -d: -f6 || true)"
  [[ -z "$_SH" || ! -d "$_SH" ]] || SHORTCUT_RC="$_SH/.bashrc"
fi
shortcut_name() { local n="${SCRIPT_URL##*/}"; printf '%s' "${n%.sh}"; }
shortcut_line() {
  # shellcheck disable=SC2016  # expanded when the shortcut runs
  printf '%s() { bash <(wget -qLO- %s?$(date +%%s)) "$@"; }' "$(shortcut_name)" "$SCRIPT_URL"
}
shortcut_on() { grep -qxF "$(shortcut_line)" "$SHORTCUT_RC" 2>/dev/null; }
shortcut_state() { if shortcut_on; then printf on; else printf off; fi; }
shortcut_add() {
  # A last line without a newline would run into the shortcut
  if [[ -s "$SHORTCUT_RC" && -n "$(tail -c1 "$SHORTCUT_RC")" ]]; then echo >> "$SHORTCUT_RC"; fi
  if [[ -e "$SHORTCUT_RC" ]]; then printf '%s\n' "$(shortcut_line)" >> "$SHORTCUT_RC"; return; fi
  printf '%s\n' "$(shortcut_line)" > "$SHORTCUT_RC"
  chown --reference="${SHORTCUT_RC%/*}" "$SHORTCUT_RC" 2>/dev/null || true
}
shortcut_info() { info "Shortcut: '$(shortcut_name)' in a new shell runs the latest version"; }
shortcut_toggle() {
  local was=0; shortcut_on && was=1
  [[ -f "$SHORTCUT_RC" ]] && sed -i "/^$(shortcut_name)() /d" "$SHORTCUT_RC"
  if (( was )); then ok "Shortcut removed."; return 0; fi
  shortcut_add
  ok "Shortcut added. In a new shell, type: $(shortcut_name)"
}
# A shortcut of the older bash -c form moves to the current one.
if [[ -f "$SHORTCUT_RC" ]] && grep -q "^$(shortcut_name)() { bash -c " "$SHORTCUT_RC" 2>/dev/null; then
  { sed -i "/^$(shortcut_name)() /d" "$SHORTCUT_RC" && shortcut_add; } || true
fi
# <<< shortcut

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

# >>> root
if [[ $EUID -ne 0 && ! "${1:-}" =~ ^(-h|--help)$ ]]; then
  [[ -n "${SCRIPT_URL:-}" ]] || fail "Run as root."
  command -v sudo >/dev/null 2>&1 || fail "Run as root (sudo is not installed)."
  # shellcheck disable=SC2016  # expanded by the root shell
  exec sudo bash -c 'src=$(wget -qLO- "$0?$(date +%s)") && [ -n "$src" ] || { echo "[FAIL] Could not download $0" >&2; exit 1; }; bash <(printf "%s" "$src") "$@"' "$SCRIPT_URL" "$@"
fi
# <<< root
need_vm Docker

# --- Settings ----------------------------------------------------------------
STACK_URL="https://github.com/therepos/immich-mod/raw/main/docker-compose.yml"
DOCKER_SETUP_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-docker.sh"
BACKUP_TOOL_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-recovery.sh"
DEF_DATA="${IMMICH_DATA_DIR:-/mnt/sec/apps/immich}"
DEF_PHOTOS="/mnt/sec/media/photos"
DEF_PORT=3402
DEF_STATUS_PORT=3403
DEF_BATCH=50
PAUSE_UNIT="llama.service"
PW_FILE="/etc/immich/admin.pw"
DB_LOCAL="/var/lib/immich/postgres"   # the database, when the data folder is on a shared drive (db_own)
LOG="/var/log/setup-immich.log"
GPU_WAIT="/etc/immich/gpu-wait"        # there while Immich runs without its GPU part, until the GPU works again
GPU_UNIT="/etc/systemd/system/immich-gpu.service"
CONTAINERS=(immich immich-mod immich-ml immich-ml-gpu immich-redis immich-db)
TOKEN=""; USER_ID=""

have_tty() { { true </dev/tty; } 2>/dev/null; }
has_docker() { command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; }

# The install's folders. A running install is found from its own containers, so a
# data folder chosen at install time is found again without IMMICH_DATA_DIR.
locate() {
    local f=""
    has_docker && f=$(docker inspect immich \
        --format '{{index .Config.Labels "com.docker.compose.project.config_files"}}' 2>/dev/null || true)
    if [[ "$f" == */compose/docker-compose.yml && -f "$f" ]]; then
        DATA_DIR="${f%/compose/docker-compose.yml}"
    else
        DATA_DIR="${DEF_DATA%/}"
    fi
    set_paths
}
set_paths() {
    COMPOSE_FILE="${DATA_DIR}/compose/docker-compose.yml"
    ENV_FILE="${DATA_DIR}/compose/.env"
    NO_PHOTOS="${DATA_DIR}/no-photos"   # empty folder mounted when no photo folder is chosen
}
installed() { [[ -f "$COMPOSE_FILE" && -f "$ENV_FILE" ]]; }
# While the GPU is out, its settings stay in the .env and are only overruled here.
dc() {
    local -a cmd=(docker compose -p immich --env-file "$ENV_FILE" -f "$COMPOSE_FILE" "$@")
    if [[ -e "$GPU_WAIT" ]]; then GPU_ENABLED=0 COMPOSE_PROFILES="" "${cmd[@]}"; else "${cmd[@]}"; fi
}

# Settings live in the compose .env (mode 600), one KEY='value' per line.
env_get() { sed -n "s/^$1='\(.*\)'\$/\1/p" "$ENV_FILE" 2>/dev/null | tail -n 1 || true; }
env_set() {  # env_set KEY VALUE; an empty value removes the key
    local tmp="${ENV_FILE}.new"
    mkdir -p "$(dirname "$ENV_FILE")"
    touch "$ENV_FILE" && chmod 600 "$ENV_FILE" || fail "Could not write ${ENV_FILE}."
    # Written beside the old file and moved over it only when complete, so a full disk can't empty it.
    if ( umask 077; rm -f "$tmp"; rc=0
         grep -v "^$1=" "$ENV_FILE" >"$tmp" || rc=$?
         (( rc < 2 )) || exit 1
         [[ -z "$2" ]] || printf "%s='%s'\n" "$1" "$2" >>"$tmp" ) && mv -f "$tmp" "$ENV_FILE"; then return 0; fi
    rm -f "$tmp"
    fail "Could not save the settings. Is the disk full?"
}

lan_ip() { local ip; ip=$(hostname -I 2>/dev/null | awk '{print $1}' || true); printf '%s' "${ip:-localhost}"; }
port()   { local p; p=$(env_get IMMICH_PORT); printf '%s' "${p:-$DEF_PORT}"; }
status_port() { local p; p=$(env_get STATUS_PORT); printf '%s' "${p:-$DEF_STATUS_PORT}"; }
web_url() { printf 'http://%s:%s' "$(lan_ip)" "$(port)"; }
status_url() { printf 'http://%s:%s' "$(lan_ip)" "$(status_port)"; }
batch()  { local b; b=$(env_get BATCH_SIZE); printf '%s' "${b:-$DEF_BATCH}"; }
host_tz() {
    local tz
    tz=$(timedatectl show -p Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null || true)
    printf '%s' "${tz:-Asia/Singapore}"
}
# The photo folder of an earlier install or of the backup, when it is on this VM.
old_photos() { local p; p=$(env_get PHOTOS_DIR); [[ "$p" == */no-photos || ! -d "$p" ]] || printf '%s' "$p"; }
photos() { local p; p=$(env_get PHOTOS_DIR); [[ "$p" == "$NO_PHOTOS" ]] && p=""; printf '%s' "$p"; }

ctr_running() { [[ "$(docker inspect --format '{{.State.Running}}' "$1" 2>/dev/null || true)" == "true" ]]; }
web_up() {
    local out
    out=$(curl -s --max-time 10 "http://127.0.0.1:$(port)/api/server/ping" 2>/dev/null || true)
    [[ "$out" == *pong* ]]
}

# A GPU Docker can use, and the local model that holds it.
has_gpu() {
    command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi >/dev/null 2>&1 || return 1
    grep -q nvidia < <(docker info --format '{{json .Runtimes}}' 2>/dev/null)
}
has_model() { systemctl cat "$PAUSE_UNIT" >/dev/null 2>&1; }
gpu_state() { if [[ "$(env_get GPU_ENABLED)" == "1" ]]; then printf on; else printf off; fi; }
gpu_line() {
    if [[ "$(gpu_state)" == "off" ]]; then printf 'GPU batches off: everything runs on the CPU'
    elif [[ -e "$GPU_WAIT" ]]; then printf 'GPU not available: photo analysis uses CPU'
    elif has_model; then printf 'GPU batches on, from %s photos (pauses the local model)' "$(batch)"
    else printf 'GPU batches on, from %s photos' "$(batch)"; fi
}

# --- GPU out of order --------------------------------------------------------
# An updated driver works only after a restart: until then the kernel holds the old one.
gpu_updated() { [[ "$(nvidia-smi 2>&1 || true)" == *"version mismatch"* ]]; }
gpu_fix() {
    if gpu_updated; then printf 'Restart VM (GPU driver was updated).'
    else printf 'Restart VM. If it stays, run setup-vm.sh > NVIDIA driver.'; fi
}
# Without the GPU, Immich starts on the CPU; a service brings the GPU part back after the restart.
gpu_wait_on() {
    mkdir -p "$(dirname "$GPU_WAIT")" && : >"$GPU_WAIT" || return 1
    docker rm -f immich-ml-gpu >/dev/null 2>&1 || true
    printf '%s\n' "[Unit]
Description=Immich uses the GPU again after a restart (setup-immich)
After=docker.service network-online.target nvidia-persistenced.service nvidia-cdi-refresh.service
Wants=network-online.target
RequiresMountsFor=$DATA_DIR
ConditionPathExists=$GPU_WAIT
StartLimitIntervalSec=30min
StartLimitBurst=10
[Service]
Type=oneshot
Environment=\"IMMICH_DATA_DIR=$DATA_DIR\"
Restart=on-failure
RestartSec=60
ExecStart=/bin/bash -c 'src=\$\$(wget -qLO- \"$SCRIPT_URL?\$\$(date +%%s)\") || exit 1; exec bash <(printf %%s \"\$\$src\") gpu'
[Install]
WantedBy=multi-user.target" >"$GPU_UNIT" || return 1
    systemctl daemon-reload >/dev/null 2>&1 && systemctl enable "$(basename "$GPU_UNIT")" >/dev/null 2>&1 || true
}
gpu_wait_off() {
    rm -f "$GPU_WAIT"
    [[ -e "$GPU_UNIT" ]] || return 0
    systemctl disable "$(basename "$GPU_UNIT")" >/dev/null 2>&1 || true
    rm -f "$GPU_UNIT"
    systemctl daemon-reload >/dev/null 2>&1 || true
}
gpu_out() { info "GPU not available. Photo analysis will use CPU."; }
gpu_check() {  # before a start: with the GPU, or without it for now
    if [[ "$(gpu_state)" == "off" ]]; then gpu_wait_off; return 0; fi
    if has_gpu; then
        # Containers ask for this service's socket, and it does not start again by itself.
        systemctl start nvidia-persistenced >/dev/null 2>&1 || true
        gpu_wait_off
    else gpu_out; gpu_wait_on || fail "Could not write ${GPU_WAIT}."; fi
}
# Starts Immich; a GPU part that fails for a reason not seen before never keeps the rest down.
up_stack() {
    dc up -d --remove-orphans && return 0
    [[ "$(gpu_state)" == "on" && ! -e "$GPU_WAIT" ]] || return 1
    gpu_wait_on || return 1
    dc up -d --remove-orphans && return 0
    gpu_wait_off
    return 1
}
gpu_todo() {  # what is left to do, as the last lines
    [[ -e "$GPU_WAIT" ]] || return 0
    echo ""
    cont "To fix:"
    cont "  1. $(gpu_fix)"
}
# Run by the service after a restart, tried again for a while.
action_gpu() {
    [[ -e "$GPU_WAIT" ]] || { info "Nothing to do"; return 0; }
    installed || { gpu_wait_off; return 0; }
    gpu_check
    [[ ! -e "$GPU_WAIT" ]] || return 1
    up_stack || fail "Could not start Immich. Check: docker logs immich"
    [[ ! -e "$GPU_WAIT" ]] || return 1
    ok "Immich uses the GPU again"
}

# --- JSON and Immich's API -----------------------------------------------------
# jget <key>: one value of the JSON object on stdin (empty when missing).
jget() {
    python3 -c '
import json, sys
try:
    v = json.load(sys.stdin).get(sys.argv[1], "")
except Exception:
    v = ""
print("" if v is None else str(v).lower() if isinstance(v, bool) else v)' "$1" 2>/dev/null || true
}
# api <METHOD> <path> [json body]: the token and the body never appear in a command line.
api() {
    local method="$1" path="$2" body="${3:-}" cfg="" args=()
    [[ -n "$TOKEN" ]] && cfg="header = \"Authorization: Bearer ${TOKEN}\""
    [[ -n "$body" ]] && args+=(--data-binary @-)
    curl -s --max-time 60 -X "$method" -H 'Content-Type: application/json' -H 'Accept: application/json' \
        -K /dev/fd/3 "${args[@]}" "http://127.0.0.1:$(port)/api${path}" 3<<<"$cfg" <<<"$body" 2>/dev/null || true
}
has_account() { [[ "$(api GET /server/config | jget isInitialized)" == "true" ]]; }
immich_version() {
    api GET /server/version | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin); print("%s.%s.%s" % (d["major"], d["minor"], d["patch"]))
except Exception:
    pass' 2>/dev/null || true
}
versions() { local v; v=$(immich_version); printf 'Immich %s' "${v:-unknown}"; }

# What immich-mod is doing: its status page as JSON (empty when it does not answer).
mod_status() { curl -s --max-time 5 "http://127.0.0.1:$(status_port)/status" 2>/dev/null || true; }
mod_line() {
    local s mode
    s=$(mod_status); mode=$(jget mode <<<"$s")
    case "$mode" in
        gpu)       info "A batch is running on the GPU" ;;
        pausing)   info "Freeing the GPU for a large batch" ;;
        releasing) info "Giving the GPU back" ;;
        cpu)       info "$(gpu_line)" ;;
        *)         warn "GPU sharing does not answer. Choose Update to start it." ;;
    esac
}

# --- Prechecks ---------------------------------------------------------------
ensure_docker() {
    if ! command -v docker >/dev/null 2>&1; then
        have_tty || fail "Docker is not installed. Run setup-docker.sh first."
        local c src
        question c "Docker is not installed. Install it now? [Y/n]: " || c=n
        (( ! _BACK )) || { cancelled "Nothing installed"; return 1; }
        [[ "$c" =~ ^[Nn] ]] && fail "Immich needs Docker."
        src=$(wget -qLO- "${DOCKER_SETUP_URL}?$(date +%s)") && [[ -n "$src" ]] || fail "Could not download setup-docker.sh."
        bash <(printf '%s' "$src") || fail "Docker install failed."
        command -v docker >/dev/null 2>&1 || fail "Docker is still not found."
    fi
    docker compose version >/dev/null 2>&1 || fail "Docker Compose is missing. Run setup-docker.sh to repair Docker."
    docker info >/dev/null 2>&1 || fail "Docker is installed but not running. Start it: systemctl start docker"
    command -v python3 >/dev/null 2>&1 || fail "python3 is missing. Install it: apt install python3"
    command -v curl >/dev/null 2>&1 || fail "curl is missing. Install it: apt install curl"
}

port_used() { grep -q ":${1}\$" < <(ss -ltn 2>/dev/null | awk '{print $4}'); }
precheck_install() {  # precheck_install <port> <status port>
    local c ctr proj share p
    for ctr in "${CONTAINERS[@]}"; do
        proj=$(docker inspect "$ctr" --format '{{index .Config.Labels "com.docker.compose.project"}}' 2>/dev/null || true)
        docker inspect "$ctr" >/dev/null 2>&1 || continue
        [[ "$proj" == "immich" ]] && continue
        fail "Another app already has a container named ${ctr}. Remove it first."
    done
    for p in "$1" "$2"; do
        ! port_used "$p" || fail "Another app already uses port ${p} on this VM. Choose another port."
    done
    share=$(awk -F/ '$2 == "mnt" && $3 != "" {print "/mnt/" $3}' <<<"$DATA_DIR")
    if [[ -n "$share" ]] && ! mountpoint -q "$share" 2>/dev/null; then
        warn "${share} is not mounted; Immich's data would go on this VM's own disk"
        cont "To use the host's drive: run setup-vm.sh and choose Mount VirtIO-FS share."
        have_tty || fail "${share} is not mounted."
        question c "Use this VM's disk anyway? [y/N]: " || c=n
        (( ! _BACK )) || { cancelled "Nothing installed"; return 0; }
        [[ "$c" =~ ^[Yy] ]] || fail "Stopped. Mount the share, then run this again and choose Install."
    fi
}

# An existing folder with a full path. Returns 1 with a warning when unusable.
# A row of the Install screen: can Install use this value (menu's MENU_EDIT check); none is no photo folder
install_ok() {  # install_ok <row> <value>
    case "$1" in
        "Photo folder") [[ "$2" == none ]] || check_photos "${2%/}" ;;
        "Data folder")  check_data "${2%/}" ;;
        Port) [[ "$2" =~ ^[0-9]+$ ]] && (( $2 > 0 && $2 < 65536 )) || { warn "The port is a number from 1 to 65535."; return 1; } ;;
    esac
}
check_photos() {  # check_photos <path>
    [[ "$1" == /* ]] || { warn "Use a full path, like ${DEF_PHOTOS}."; return 1; }
    [[ "$1" != *"'"* ]] || { warn "The folder name can't contain a ' character."; return 1; }
    [[ -d "$1" ]] || { warn "There is no folder ${1}."; return 1; }
    [[ "${1%/}/" != "${DATA_DIR%/}/"* ]] || { warn "Choose a folder outside Immich's data folder."; return 1; }
}

# The first thing in a folder that is not Immich's (empty when there is none).
other_files() {  # other_files <folder>
    if [[ ! -d "$1/library/upload" && ! -d "$1/library/thumbs" && ! -d "$1/library/backups" ]]; then
        find "$1/library/" -mindepth 1 -print -quit 2>/dev/null || true
    fi
    find "$1/" -mindepth 1 -maxdepth 1 ! -name library ! -name postgres ! -name 'postgres.*' ! -name compose \
        ! -name model-cache ! -name no-photos ! -name mod ! \( -name lost+found -empty \) -print -quit 2>/dev/null || true
}
# A data folder is Immich's own: new, empty, or from an earlier install.
check_data() {  # check_data <path>
    [[ "$1" == /?* && "$1" != *"'"* ]] || { warn "Use a full path, like ${DEF_DATA}."; return 1; }
    ! grep -q '^IMMICH_DATA=' "$1/compose/.env" 2>/dev/null || return 0
    [[ -z "$(other_files "$1")" ]] || { warn "${1} holds other files. Choose a new or empty folder."; return 1; }
}
# A restore makes the folder equal to the backup: what the backup does not have is deleted.
restore_ok() {
    local c
    if [[ -n "$(other_files "$DATA_DIR")" ]]; then
        warn "${DATA_DIR} holds other files; a restore would delete them"
        info "Move them away, or go Back and choose another data folder"
        return 1
    fi
    [[ -n "$(find "${DATA_DIR}/library/" -type f -print -quit 2>/dev/null || true)" ]] || return 0
    warn "This deletes photos in ${DATA_DIR} that the backup lacks"
    question c "Replace this folder with the backup? [y/N]: " || c=n
    [[ "$c" =~ ^[Yy] ]] || { cancelled "Not restored"; return 1; }
}

# --- Stack -------------------------------------------------------------------
fetch_compose() {
    local tmp
    tmp=$(mktemp)
    wget -qO "$tmp" "${STACK_URL}?$(date +%s)" && grep -q 'container_name: immich-mod$' "$tmp" \
        || { rm -f "$tmp"; echo "Could not download ${STACK_URL}"; return 1; }
    mkdir -p "$(dirname "$COMPOSE_FILE")"
    install -m 644 "$tmp" "$COMPOSE_FILE"; rm -f "$tmp"
}

web_wait() {
    local waited=0
    while ! web_up; do
        (( waited >= 600 )) && return 1
        sleep 5; waited=$((waited + 5))
    done
}

# Callers count this step in their steps total.
wait_web() {
    step "Wait for Immich" web_wait || { warn "Immich did not answer after 10 minutes. Check: docker logs immich"; return 1; }
    ok "Immich started at $(web_url)"
}

# setup-recovery.sh restore <app>: 0 restored, 3 no backup for that app, 20-22 Back, Esc and 0, else failed.
backup_restore() {
    local src rc=0
    src=$(wget -qLO- "${BACKUP_TOOL_URL}?$(date +%s)" 2>/dev/null) && [[ -n "$src" ]] || return 2
    # Without RESTORE_TO the copy would go to the folder it was backed up from.
    RESTORE_TO="$DATA_DIR" MENU_ROW="$_MENU_ROW" MENU_FROM="$_MENU_FROM" bash <(printf '%s' "$src") restore immich || rc=$?
    return "$rc"
}

# Immich's nightly database copies sit in library/backups, so app backups hold them.
db_copy() { ls -1t "${DATA_DIR}/library/backups"/*.sql.gz 2>/dev/null | head -n 1 || true; }
# Over TCP: while a new database is being set up, a temporary server answers on the socket only.
db_wait() {
    local i
    for i in $(seq 1 60); do
        docker exec immich-db pg_isready -h 127.0.0.1 -U postgres -d immich >/dev/null 2>&1 && return 0
        sleep 2
    done
    return 1
}
# db_load <file>: into a new, empty database, before Immich itself starts.
# Current copies hold the one database; older ones (every database) say which with \connect.
db_load() {
    local db=immich errs opts=(--single-transaction --set ON_ERROR_STOP=on)
    dc up -d immich-db && db_wait || return 1
    # Never over a database that already has accounts.
    [[ "$(docker exec immich-db psql -U postgres -d immich -tAc 'SELECT count(*) FROM "user"' 2>/dev/null || true)" =~ ^[1-9] ]] && return 0
    [[ "$(gunzip -c "$1" | grep -c '^\\connect ' || true)" == 0 ]] || { db=postgres; opts=(); }
    # One failed table fails the load. A copy of every database can't be one transaction, and has a few
    # harmless errors (the postgres role is there already), so its errors are read instead.
    errs=$(gunzip -c "$1" \
        | sed "s/SELECT pg_catalog.set_config('search_path', '', false);/SELECT pg_catalog.set_config('search_path', 'public, pg_catalog', true);/g" \
        | docker exec -i immich-db psql --dbname="$db" --username=postgres "${opts[@]}" 2>&1 >/dev/null) \
        || { printf '%s\n' "$errs"; return 1; }
    printf '%s\n' "$errs"
    errs=$(grep -E '(ERROR|FATAL|PANIC):' <<<"$errs" \
        | grep -vE 'role "[^"]*" already exists|cannot be dropped|unrecognized configuration parameter' || true)
    [[ -z "$errs" ]] || return 1
    [[ "$(docker exec immich-db psql -U postgres -d immich -tAc 'SELECT count(*) FROM "user"' 2>/dev/null || true)" =~ ^[1-9] ]]
}
# load_copy <file>: a failed load leaves no half-made database behind. A load that was cut off (Ctrl+C, a closed
# terminal) leaves its <database>.loading mark, so has_db does not count that database and it is loaded again.
load_copy() {
    local dbd
    dbd=$(db_dir)
    if [[ -e "${dbd}.loading" ]]; then db_aside "$dbd" unfinished || return 1; fi
    { mkdir -p "$(dirname "$dbd")" && : >"${dbd}.loading"; } || return 1
    docker stop immich >/dev/null 2>&1 || true   # a running Immich would write to the new database during the load
    step "Load database copy" db_load "$1" && { rm -f "${dbd}.loading"; return 0; }
    dc down >>"$LOG" 2>&1 || true
    rm -rf "${dbd:?}"; rm -f "${dbd}.loading"
    return 1
}
# db_aside <folder> <word>: keeps a database under another name, with its container stopped.
db_aside() {
    docker stop -t 60 immich-db >/dev/null 2>&1 || true
    docker rm immich-db >/dev/null 2>&1 || true
    ! ctr_running immich-db || return 1
    if [[ -d "$1" ]]; then
        mv -T "$1" "$1.$2-$(date +%Y%m%d-%H%M%S)" || return 1
        info "The database that was there is kept as $(basename "$1").$2-*"
    fi
    rm -f "$1.loading"
}

# Folders restic must skip (re-downloadable), and the empty stand-in for "no photo folder".
# The database image refuses shared and Windows drives (they corrupt a database).
db_dir() { local d; d=$(env_get DB_DATA); printf '%s' "${d:-${DATA_DIR}/postgres}"; }
moved_copy() { local d; d=$(env_get IMMICH_DATA); [[ -n "$d" && "${d%/}" != "$DATA_DIR" ]]; }
has_db() { local d; d=$(db_dir); [[ ! -e "${d}.loading" && -d "$d" && -n "$(ls -A "$d" 2>/dev/null)" ]]; }
# Each data folder has its own database on the VM's disk, named after the folder, so two never share one.
# Installs from before that have DB_LOCAL itself in their .env, and keep it.
db_own() { local n="${DATA_DIR#/}"; printf '%s-%s' "$DB_LOCAL" "${n//\//-}"; }
# db_part <restored>: an .env from a backup, or copied from another folder, may name a database on this VM that
# is not this folder's. That one stays as it is, and this folder gets its own from the database copy.
db_part() {
    local d
    d=$(db_dir)
    [[ "$d/" != "$DATA_DIR/"* ]] && has_db || return 0
    if ! { (( $1 )) && [[ -n "$(db_copy)" ]]; }; then
        moved_copy && grep -qxF "DB_DATA='${d}'" "$(env_get IMMICH_DATA)/compose/.env" 2>/dev/null || return 0
    fi
    [[ "$d" == "$(db_own)" ]] || info "The database already on this VM stays in ${d}"
    env_set DB_DATA ""
}
db_place() {
    local fs d
    [[ -z "$(env_get DB_DATA)" ]] || return 0
    fs=$(findmnt -no FSTYPE -T "$DATA_DIR" 2>/dev/null || true)
    case "$fs" in ext2|ext3|ext4|xfs|btrfs|zfs|f2fs) return 0 ;; esac
    case "$fs" in fuse*|virtiofs|nfs*|cifs|9p) ;; *) has_db && return 0 ;; esac
    d=$(db_own)
    # A database already there is from before this folder was emptied or restored. One cut off: load_copy moves it.
    if [[ ! -e "${d}.loading" && -n "$(ls -A "$d" 2>/dev/null || true)" ]]; then
        db_aside "$d" kept || fail "Could not move the old database ${d}."
    fi
    env_set DB_DATA "$d"
    info "Database goes on this VM's disk (the data folder is a shared drive)"
    rmdir "${DATA_DIR}/postgres" 2>/dev/null || true
}

prepare_folders() {
    mkdir -p "${DATA_DIR}/model-cache" "$NO_PHOTOS" "${DATA_DIR}/mod"
    db_place
    [[ -f "${DATA_DIR}/model-cache/CACHEDIR.TAG" ]] \
        || printf 'Signature: 8a477f597d28d172789f06886806bc55\n' >"${DATA_DIR}/model-cache/CACHEDIR.TAG"
}

# --- Account and photo folder --------------------------------------------------
# sign_in <email> <password>: sets TOKEN and USER_ID. Returns 1 when Immich says no.
sign_in() {
    local body resp
    body=$(EMAIL="$1" PASS="$2" python3 -c '
import json, os; print(json.dumps({"email": os.environ["EMAIL"], "password": os.environ["PASS"]}))')
    TOKEN=""
    resp=$(api POST /auth/login "$body")
    TOKEN=$(jget accessToken <<<"$resp"); USER_ID=$(jget userId <<<"$resp")
    [[ -n "$TOKEN" && -n "$USER_ID" ]]
}

# make_account <email> <password>: the first account, which is the owner.
make_account() {
    local body resp
    body=$(EMAIL="$1" PASS="$2" python3 -c '
import json, os
e = os.environ["EMAIL"]
print(json.dumps({"email": e, "password": os.environ["PASS"], "name": e.split("@")[0]}))')
    TOKEN=""
    resp=$(api POST /auth/admin-sign-up "$body")
    [[ -n "$(jget id <<<"$resp")" ]]
}

# Sign in as the owner: saved password first, else ask. Returns 1 when not signed in.
owner_sign_in() {
    local email pass=""
    email=$(env_get ADMIN_EMAIL)
    if [[ -n "$email" && -s "$PW_FILE" ]] && sign_in "$email" "$(cat "$PW_FILE")"; then return 0; fi
    have_tty || return 1
    if [[ -z "$email" ]]; then
        question email "Immich owner email: " || email=""
        [[ -n "$email" ]] || return 1
    fi
    question -s pass "Immich password for ${email}: " || pass=""
    echo ""
    [[ -n "$pass" ]] || return 1
    if sign_in "$email" "$pass"; then env_set ADMIN_EMAIL "$email"; return 0; fi
    warn "Immich did not accept that email and password."
    return 1
}

# The photo folder as a read-only library of the owner, then a scan. Needs TOKEN.
add_library() {
    local id body
    id=$(api GET /libraries | python3 -c '
import json, sys
try:
    for lib in json.load(sys.stdin):
        if "/mnt/photos" in lib.get("importPaths", []):
            print(lib["id"]); break
except Exception:
    pass' 2>/dev/null || true)
    if [[ -z "$id" ]]; then
        body=$(OWNER="$USER_ID" python3 -c '
import json, os
print(json.dumps({"ownerId": os.environ["OWNER"], "name": "Photos", "importPaths": ["/mnt/photos"]}))')
        id=$(api POST /libraries "$body" | jget id)
        [[ -n "$id" ]] || { warn "Could not add the photo folder to Immich."; return 1; }
    fi
    api POST "/libraries/${id}/scan" >/dev/null
    ok "Photo folder added: Immich is reading it now"
}

# First account from the answers of Install, or a hint to register in the browser.
setup_account() {  # setup_account <email> <password> <made: 1 when the password was generated>
    if has_account; then
        ok "Using the accounts already in Immich"
        [[ -n "$(photos)" ]] || return 0
        owner_sign_in && { add_library || true; }
        return 0
    fi
    if [[ -z "$1" ]]; then
        info "Open $(web_url) and register. The first account is the owner."
        [[ -z "$(photos)" ]] || info "Then choose Settings > Photo folder to add photos."
        return 0
    fi
    make_account "$1" "$2" || { warn "Could not make the account. Register at $(web_url) instead."; return 0; }
    env_set ADMIN_EMAIL "$1"
    ok "Account made: ${1}"
    if [[ "$3" == "1" ]]; then
        mkdir -p "$(dirname "$PW_FILE")"
        ( umask 077; printf '%s\n' "$2" >"$PW_FILE" )
        info "Password: ${2}"
        info "Saved in ${PW_FILE}"
    fi
    [[ -n "$(photos)" ]] || return 0
    sign_in "$1" "$2" && { add_library || true; }
    return 0
}

# --- Actions -----------------------------------------------------------------
# Back at a question of Install. install_left <1 after a restore>: what was restored stays, and Install goes on from it
install_left() {
    if (( $1 )); then info "Not installed yet. The restored data stays in ${DATA_DIR}"
    else cancelled "Nothing installed"; fi
}

action_install() {
    local ph port sport c rc email="" pass="" made=0 dbpw gpu=0 total=4 restored=0 dump="" cangpu=0 opts chosen=0
    ensure_docker || return 0
    locate
    if installed; then
        banner "Start Immich"
        has_db || dump=$(db_copy)
        [[ -n "$dump" ]] || rm -f "$(db_dir).loading"
        gpu_check
        steps $(( ${dump:+1} + 2 )) "$LOG"
        [[ -z "$dump" ]] || load_copy "$dump" || fail "Could not load the database copy. Check: ${LOG}"
        step "Start Immich" up_stack || fail "Could not start Immich. Check: ${LOG}"
        wait_web || return 1
        [[ -z "$dump" ]] || ok "Accounts and albums restored from the database copy"
        gpu_todo
        return 0
    fi

    ph=$(old_photos); [[ -n "$ph" || ! -d "$DEF_PHOTOS" ]] || ph="$DEF_PHOTOS"
    port="$DEF_PORT"; sport="$DEF_STATUS_PORT"
    if has_gpu || gpu_updated; then gpu=1; fi
    cangpu=$gpu
    if have_tty; then
        # One screen: each setting is changed where it stands, and Install goes on with them.
        while true; do
            banner "Install Immich"
            info "Enter installs. Choose a setting to change it"
            (( cangpu )) || info "No GPU found: everything runs on the CPU"
            opts=("Install" "Photo folder|${ph:-none}" "Data folder|${DATA_DIR}" "Port|${port}")
            if (( cangpu )) && has_model; then
                opts+=("GPU batches|[$( (( gpu )) && echo on || echo off )]  from ${DEF_BATCH} photos, pauses the local model")
            elif (( cangpu )); then
                opts+=("GPU batches|[$( (( gpu )) && echo on || echo off )]  from ${DEF_BATCH} photos in a row")
            fi
            MENU_DEFAULT=Install; MENU_EDIT=install_ok
            menu "${opts[@]}" "Back"
            case "$CHOICE" in
                Install) break ;;
                Back)    return 0 ;;
                "Photo folder")
                    if menu_value install_ok "$CHOICE" "${ph:-none}"; then
                        ph="${MENU_VALUE%/}"; [[ "$ph" != none ]] || ph=""; chosen=1
                    fi ;;
                "Data folder") menu_value install_ok "$CHOICE" "$DATA_DIR" && { DATA_DIR="${MENU_VALUE%/}"; set_paths; } ;;
                Port)          menu_value install_ok "$CHOICE" "$port" && port="$MENU_VALUE" ;;
                "GPU batches") gpu=$(( 1 - gpu )); menu_stay ;;
            esac
        done
        banner "Install"
    else
        banner "Install Immich"
        cont "Photo folder  ${ph:-none (photos come from the phone app)}"
        cont "Data folder   ${DATA_DIR}"
        cont "Port          ${port}"
        if (( gpu )) && has_model; then cont "GPU           from ${DEF_BATCH} photos in a row (pauses the local model)"
        elif (( gpu )); then            cont "GPU           from ${DEF_BATCH} photos in a row"
        else                            cont "GPU           none found: everything runs on the CPU"; fi
    fi
    [[ -z "$ph" ]] || check_photos "$ph" || fail "Choose another photo folder."
    # The status page takes the next free port by itself.
    while [[ "$sport" == "$port" ]] || port_used "$sport"; do sport=$((sport + 1)); done
    precheck_install "$port" "$sport"
    (( ! _CANCELLED )) || return 0

    db_part 0
    if has_db; then
        [[ -n "$(env_get DB_PASSWORD)" ]] \
            || fail "The data folder has a database but no compose/.env file."
        info "Using Immich's data in ${DATA_DIR}"
    elif dump=$(db_copy); [[ -n "$dump" ]]; then
        # Photos kept from an earlier install whose database is gone (it was on the old VM's disk).
        info "Using Immich's data in ${DATA_DIR}"
        info "Accounts and albums come from its copy of $(date -r "$dump" '+%F %H:%M')"
    elif have_tty; then
        info "No Immich data in ${DATA_DIR} yet"
        while true; do
            menu "Start fresh" "Restore from backup" "Back"
            case "$CHOICE" in
                Back)          return 0 ;;
                "Start fresh") break ;;
                "Restore from backup")
                    restore_ok || continue
                    rc=0; backup_restore || rc=$?
                    case "$rc" in
                        0) ok "Immich's data restored to ${DATA_DIR}"; restored=1; break ;;
                        3) info "No Immich backup found. Starting fresh."; break ;;
                        *) menu_sub "$rc" || fail "Restore failed. Restore immich in setup-recovery, then Install." ;;
                    esac ;;
            esac
        done
    fi

    # A restore brings the database as a raw folder (old installs) or as Immich's nightly copy.
    (( ! restored )) || db_part 1
    if (( restored )) && ! has_db; then
        dump=$(db_copy)
        [[ -n "$dump" ]] || warn "No database copy in the backup: accounts and albums start empty"
    fi
    if ! has_db && [[ -z "$dump" ]] && have_tty; then
        echo ""
        info "Immich signs in with an email. This makes the owner account."
        while true; do
            question email "Email: " || { (( _BACK )) || fail "No email given."; install_left "$restored"; return 0; }
            [[ "$email" == *@*.* && "$email" != *" "* ]] && break
            warn "That is not an email address."
        done
        question -s pass "Password (Enter makes one): " || { (( ! _BACK )) || { install_left "$restored"; return 0; }; pass=""; }
        echo ""
        if [[ -z "$pass" ]]; then
            pass="$(head -c 64 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-16)"
            [[ ${#pass} -eq 16 ]] || fail "Could not generate the password."
            made=1
        fi
    fi

    dbpw=$(env_get DB_PASSWORD)
    if [[ -z "$dbpw" ]]; then
        dbpw="$(head -c 128 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-32)"
        [[ ${#dbpw} -eq 32 ]] || fail "Could not generate the database password."
    fi
    # The .env of an earlier install or of the backup is kept: it holds the database's only password.
    env_set DB_PASSWORD "$dbpw"
    has_db || env_set DB_DATA ""
    c=$(old_photos)
    if (( ! chosen )) && [[ -n "$c" && "$c" != "$ph" ]]; then ph="$c"; info "Photo folder ${ph}, as before"; fi
    env_set IMMICH_DATA "$DATA_DIR"
    env_set PHOTOS_DIR "${ph:-$NO_PHOTOS}"
    env_set IMMICH_PORT "$port"
    env_set STATUS_PORT "$sport"
    env_set TZ "$(host_tz)"
    env_set BATCH_SIZE "$(batch)"
    env_set GPU_ENABLED "$gpu"
    if (( gpu )); then env_set COMPOSE_PROFILES gpu; else env_set COMPOSE_PROFILES ""; fi
    prepare_folders
    # The raw folder is not used when the database moved to this VM's disk.
    [[ -z "$dump" ]] && ! has_db && dump=$(db_copy)
    ! has_db || dump=""
    # Started fresh over a load that was cut off: not on that half-filled database.
    if [[ -z "$dump" && -e "$(db_dir).loading" ]]; then db_aside "$(db_dir)" unfinished || fail "Could not move $(db_dir)."; fi
    [[ -z "$dump" ]] || total=$((total + 1))

    gpu_check
    steps "$total" "$LOG"
    step "Download Immich stack" fetch_compose || fail "Download failed. Check this VM's internet, then Install again."
    step "Download Immich" dc pull -q || { rm -f "$COMPOSE_FILE"; fail "Download failed. Check this VM's internet, then Install again."; }
    if [[ -n "$dump" ]]; then
        load_copy "$dump" || { rm -f "$COMPOSE_FILE"; fail "Could not load the database copy. Check: ${LOG}"; }
    fi
    step "Start Immich" up_stack || fail "Could not start Immich. Check: ${LOG}"
    wait_web || return 1
    [[ -z "$dump" ]] || ok "Accounts and albums restored from the database copy"
    setup_account "$email" "$pass" "$made"
    [[ -e "$GPU_WAIT" ]] || info "$(gpu_line)"
    gpu_todo
    [[ -n "${FROM_MENU:-}" ]] && menu_pause
    return 0
}

action_status() {
    local pass=0 warns=0 fails=0 fixes=() i ph s wait unit
    banner "Status"
    good() { ok "$1"; pass=$((pass + 1)); }
    soso() { warn "$1"; warns=$((warns + 1)); fixes+=("$2"); }
    bad()  { _put "$_CE" FAIL "$1"; fails=$((fails + 1)); fixes+=("$2"); }

    if ! installed; then info "Immich is not installed. Choose Install."; return 0; fi
    if has_docker; then good "Docker is running"
    else bad "Docker is not running" "Start Docker: systemctl start docker"; fi
    if web_up; then good "Immich answers at $(web_url)"
    else bad "Immich does not answer at $(web_url)" "Choose Update to start it again."; fi
    if ctr_running immich-db; then good "Database is running"
    else bad "Database is not running" "Choose Update to start it again."; fi
    if ctr_running immich-redis; then good "Job queue is running"
    else bad "Job queue is not running" "Choose Update to start it again."; fi
    if ctr_running immich-ml; then good "Photo analysis (CPU) is running"
    else bad "Photo analysis (CPU) is not running" "Choose Update to start it again."; fi
    s=$(mod_status)
    if [[ -n "$(jget mode <<<"$s")" ]]; then good "GPU sharing answers at $(status_url)"
    else bad "GPU sharing does not answer" "Choose Update to start it again."; fi
    if [[ "$(gpu_state)" == "on" ]]; then
        if gpu_updated; then bad "NVIDIA driver: updated, but the old one is still loaded" "$(gpu_fix)"
        elif ! has_gpu; then bad "NVIDIA driver: not responding" "$(gpu_fix)"
        elif ctr_running immich-ml-gpu; then good "Photo analysis (GPU) is running"
        else bad "Photo analysis (GPU) is not running" "Choose Update to start it again."; fi
        wait=$(jget gpu_wait_seconds <<<"$s")
        if [[ "${wait:-0}" =~ ^[0-9]+$ ]] && (( ${wait:-0} > 0 )); then
            soso "The GPU had a problem: batches use the CPU for now" "Check: docker logs immich-ml-gpu"
        fi
        if has_model; then
            unit=$(systemctl is-active "$PAUSE_UNIT" 2>/dev/null || true)
            if [[ "$unit" == "active" ]]; then good "Local model is running"
            elif [[ "$(jget mode <<<"$s")" =~ ^(gpu|pausing|releasing)$ ]]; then good "Local model is paused for a batch"
            else soso "Local model is stopped, and not by Immich" "Start it: setup-llama.sh > Resume"; fi
        fi
    fi
    if web_up; then
        if has_account; then good "Immich has an owner account"
        else soso "No account yet" "Open $(web_url) and register."; fi
    fi
    ph=$(photos)
    if [[ -z "$ph" ]]; then :
    elif [[ -d "$ph" ]]; then good "Photo folder is there: ${ph}"
    else bad "Photo folder is missing: ${ph}" "Choose Settings > Photo folder."; fi
    info "$(gpu_line) · $(versions)"
    echo ""
    cont "${pass} passed, ${warns} warning$( ((warns == 1)) || echo s), ${fails} failed"
    if (( ${#fixes[@]} )); then
        echo ""
        cont "To fix:"
        for i in "${!fixes[@]}"; do cont "  $((i + 1)). ${fixes[$i]}"; done
    fi
    echo ""
}

action_update() {
    local before after dump="" dbd prof=()
    installed || fail "Immich is not installed. Choose Install."
    banner "Update Immich"
    before=$(versions)
    # A copy restored into this install's folder names the folder it was backed up from.
    if moved_copy; then
        dbd=$(db_dir)
        db_part 1
        [[ "$(db_dir)" == "$dbd" ]] || dc down >>"$LOG" 2>&1 || true
        has_db || env_set DB_DATA ""
        [[ "$(env_get PHOTOS_DIR)" != "$(env_get IMMICH_DATA)/no-photos" ]] || env_set PHOTOS_DIR "$NO_PHOTOS"
        env_set IMMICH_DATA "$DATA_DIR"
    fi
    prepare_folders
    # Data put back by the backup tool's own Restore: load its database copy before the start.
    has_db || dump=$(db_copy)
    [[ -n "$dump" ]] || rm -f "$(db_dir).loading"
    gpu_check
    [[ "$(gpu_state)" == "off" ]] || prof=(--profile gpu)   # the newest GPU part too while it waits
    steps $(( ${dump:+1} + 4 )) "$LOG"
    step "Download Immich stack" fetch_compose || warn "Could not download the newest stack; keeping this one."
    step "Download Immich" dc "${prof[@]}" pull -q || fail "Download failed. Check this VM's internet, then Update again."
    [[ -z "$dump" ]] || load_copy "$dump" || fail "Could not load the database copy. Check: ${LOG}"
    step "Restart Immich" up_stack || fail "Could not start Immich. Check: ${LOG}"
    docker image prune -f >/dev/null 2>&1 || true
    wait_web || return 1
    [[ -z "$dump" ]] || ok "Accounts and albums restored from the database copy"
    after=$(versions)
    if [[ "$before" == "$after" ]]; then ok "Completed: already the newest, ${after}"
    else ok "Completed: updated in $(steps_time)"; fi
    gpu_todo
}

action_guide() {
    local ph
    installed || { info "Immich is not installed. Choose Install."; return 0; }
    ph=$(photos)
    banner "Guide"
    echo ""
    echo "  Open        $(web_url)"
    echo "  Account     The first account is the owner. Add family under"
    echo "              Administration > Users: each person gets a private library."
    echo "  Phone       Install the Immich app, enter $(web_url) as the server,"
    echo "              sign in and turn on Backup."
    if [[ -n "$ph" ]]; then
        echo "  Photos      ${ph} is shown in Immich, read-only:"
        echo "              Immich never changes or deletes a file there."
    else
        echo "  Photos      Come from the phone app. An existing folder: Settings > Photo folder."
    fi
    echo "  GPU         A day's new photos and every search run on the CPU. From"
    echo "              $(batch) photos in a row, the batch runs on the GPU; the local model"
    echo "              is paused meanwhile and started again when the batch is done."
    echo "  Watch it    $(status_url)"
    echo "  Test        Search for a word like beach once the first scan is done."
    echo ""
    echo "  Data        ${DATA_DIR} (in the app backups"
    echo "              when it sits under /mnt/sec/apps)."
    echo "  Undo        Run this again and choose Uninstall."
    echo ""
}

action_uninstall() {
    local c dbd
    installed || { info "Immich is not installed. Nothing to do."; return 0; }
    banner "Uninstall Immich"
    warn "This stops Immich and removes its containers."
    question c "Uninstall Immich? [y/N]: " || c=n
    [[ "$c" =~ ^[Yy] ]] || { cancelled "Cancelled"; return 0; }
    dbd=$(db_dir)
    dc --profile gpu down >>"$LOG" 2>&1 || warn "Could not remove the containers cleanly."
    rm -f "$COMPOSE_FILE"
    gpu_wait_off
    ok "Immich removed. Its data is still in ${DATA_DIR}."
    echo ""
    warn "Deleting the data removes every account, upload and album."
    info "The photo folder is never deleted."
    question c "To delete it too, type DELETE (Enter keeps it): " || c=""
    if [[ "$c" == "DELETE" ]]; then
        # Only what Immich made: the folder may hold other files too.
        rm -rf "${DATA_DIR:?}"/{library,postgres,postgres.loading,model-cache,no-photos,mod} "$DATA_DIR"/postgres.unfinished-*
        rm -f "$ENV_FILE" "${ENV_FILE}.removed"
        rmdir "${DATA_DIR}/compose" "$DATA_DIR" 2>/dev/null || true
        # Older versions gave every data folder the same database: not when the default folder's Immich names it.
        if [[ "$dbd" == "$(db_own)" || "$dbd" == "$DB_LOCAL" ]] \
            && { [[ "$DATA_DIR" == "${DEF_DATA%/}" ]] || ! grep -qxF "DB_DATA='${dbd}'" "${DEF_DATA}/compose/.env" 2>/dev/null; }; then
            rm -rf "${dbd:?}" "${dbd}.loading" "$dbd".unfinished-*
        fi
        rm -f "$PW_FILE"
        ok "Data deleted."
        [[ ! -d "$dbd" ]] || info "Database kept, it may be another folder's: ${dbd}"
        [[ ! -d "$DATA_DIR" ]] || info "Other files in ${DATA_DIR} were kept"
    else
        info "Data kept. Install with the same data folder brings Immich back."
    fi
}

# --- Settings ----------------------------------------------------------------
toggle_gpu() {
    local c
    if [[ "$(gpu_state)" == "on" ]]; then
        question c "Run everything on the CPU? [y/N]: " || c=n
        [[ "$c" =~ ^[Yy] ]] || { cancelled "GPU batches still on"; return 0; }
        working "Turning GPU batches off..."
        env_set GPU_ENABLED 0; env_set COMPOSE_PROFILES ""
        gpu_wait_off
        dc up -d immich-mod >>"$LOG" 2>&1 || { warn "Could not restart GPU sharing. Check: ${LOG}"; return 0; }
        docker rm -f immich-ml-gpu >/dev/null 2>&1 || true
        return 0
    fi
    if gpu_updated; then warn "$(gpu_fix)"; return 0; fi
    if ! command -v nvidia-smi >/dev/null 2>&1 || ! nvidia-smi >/dev/null 2>&1; then
        warn "No NVIDIA GPU found on this VM."; return 0
    fi
    has_gpu || { warn "Docker can't use the GPU yet. Run setup-vm.sh > NVIDIA driver."; return 0; }
    steps 2 "$LOG"
    step "Download GPU photo analysis" dc --profile gpu pull -q immich-ml-gpu \
        || { warn "Download failed. Try again later."; return 0; }
    env_set GPU_ENABLED 1; env_set COMPOSE_PROFILES gpu
    step "Start GPU photo analysis" dc up -d immich-ml-gpu immich-mod || { warn "Could not start it. Check: ${LOG}"; return 0; }
}

set_batch() {
    local c
    question c "Photos in a row before a batch uses the GPU [$(batch)]: " || c=""
    [[ -n "$c" && "$c" != "$(batch)" ]] || { cancelled "Batch size unchanged"; return 0; }
    [[ "$c" =~ ^[0-9]+$ ]] && (( c >= 1 && c <= 100000 )) || { warn "Use a number from 1 up."; return 0; }
    env_set BATCH_SIZE "$c"
    working "Restarting GPU sharing..."
    dc up -d immich-mod >>"$LOG" 2>&1 || { warn "Could not restart GPU sharing. Check: ${LOG}"; return 0; }
}

set_photos() {
    local c ph changed=0
    ph=$(photos)
    question c "Photo folder [${ph:-none}]: " || { (( ! _BACK )) || { cancelled "Photo folder unchanged"; return 0; }; c=""; }
    c="${c%/}"
    if [[ -z "$c" || "$c" == "$ph" ]]; then
        # Same folder: still add it to Immich, for an account registered in the browser.
        [[ -n "$ph" ]] || { cancelled "Photo folder unchanged"; return 0; }
    else
        check_photos "$c" || return 0
        env_set PHOTOS_DIR "$c"; changed=1
        steps 2 "$LOG"
        step "Restart Immich" dc up -d immich || { warn "Could not restart Immich. Check: ${LOG}"; return 0; }
        wait_web || return 0
    fi
    if ! has_account; then info "Register at $(web_url), then choose Photo folder again."; return 0; fi
    owner_sign_in || { (( ! _BACK || changed )) || { cancelled "Photo folder unchanged"; return 0; }; warn "Not signed in. Choose Photo folder again to add it to Immich."; return 0; }
    # A new folder shows on the status line; the same one added again shows nowhere else, so that result stays.
    if add_library && (( changed )); then menu_stay; fi
}

settings_menu() {
    local ph
    while true; do
        banner "Settings"
        ph=$(photos)
        info "Photos: ${ph:-from the phone app only}"
        shortcut_info
        menu "GPU batches|[$(gpu_state)]" "Batch size|$(batch) photos" "Photo folder" "Shortcut|[$(shortcut_state)]" "Back"
        case "$CHOICE" in
            "GPU batches")  toggle_gpu; menu_stay ;;
            "Batch size")   set_batch; menu_stay ;;
            "Photo folder") set_photos ;;
            Shortcut)       shortcut_toggle; menu_stay ;;
            Back)           return 0 ;;
        esac
    done
}

# --- Main --------------------------------------------------------------------
locate
case "${1:-}" in
    install) action_install; exit 0 ;;
    status)  ensure_docker; action_status; exit 0 ;;
    update)  ensure_docker; action_update; exit 0 ;;
    gpu)     ensure_docker; action_gpu; exit ;;
    "")      ;;
    *)       fail "Unknown option '$1'. Use: install, status or update" ;;
esac

FROM_MENU=1
VERS=""  # version: read once, and again after Install, Update or Uninstall
while true; do
    banner "Immich"
    locate
    if ! installed; then
        info "Not installed"
        # Main menu
        menu "Install" "Guide"
    else
        if { ! has_db || moved_copy; } && [[ -n "$(db_copy)" ]]; then info "Restored from backup. Choose Update to start it."
        elif web_up; then [[ -n "$VERS" ]] || VERS="$(versions)"; ok "Running at $(web_url) · ${VERS}"
        else warn "Installed but not running. Choose Update to start it."; fi
        mod_line
        # Main menu
        menu "Status" "Update" "Settings" "Guide" "Uninstall"
    fi
    case "$CHOICE" in
        Install)   VERS=""; action_install || true ;;
        Status)    action_status ;;
        Update)    VERS=""; action_update || true ;;
        Settings)  settings_menu ;;
        Guide)     action_guide ;;
        Uninstall) VERS=""; action_uninstall ;;
    esac
done
