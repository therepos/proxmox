#!/usr/bin/env bash
# bash <(wget -qLO- https://github.com/therepos/proxmox/raw/main/apps/setup-webmin.sh?$(date +%s))
# Name: Webmin
# Purpose: Installs Webmin and adds its Custom Commands.
# =============================================================================
# Usage:
#   setup-webmin.sh                 menu (with no terminal: same as install)
#   setup-webmin.sh install [-y]    install or repair Webmin
#   setup-webmin.sh buttons         add every custom command this machine can run
#   setup-webmin.sh update          update the custom commands that are on
# =============================================================================
SCRIPT_VERSION="2027.01.02.7"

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

SCRIPT_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-webmin.sh"
# >>> root
if [[ $EUID -ne 0 && ! "${1:-}" =~ ^(-h|--help)$ ]]; then
  [[ -n "${SCRIPT_URL:-}" ]] || fail "Run as root."
  command -v sudo >/dev/null 2>&1 || fail "Run as root (sudo is not installed)."
  # shellcheck disable=SC2016  # expanded by the root shell
  exec sudo bash -c 'src=$(wget -qLO- "$0?$(date +%s)") && [ -n "$src" ] || { echo "[FAIL] Could not download $0" >&2; exit 1; }; bash <(printf "%s" "$src") "$@"' "$SCRIPT_URL" "$@"
fi
# <<< root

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

GITHUB_BASE="https://github.com/therepos/proxmox/raw/main/apps"
WEBMIN_CUSTOM="/etc/webmin/custom"
WEBMIN_TMP="/var/tmp/.webmin"
# Fixed IDs so re-runs update the same buttons; same order as BUTTONS.
BUTTONS=("Report System" "Report GPU" "Report Network" "Report Storage" "Disk Cleanup" "Update Commands"
         "Update Portainer" "Update Hermes" "Update ClaudeUbuntu" "llama.cpp Pause" "llama.cpp Resume" "USB Attach" "USB Detach")
# 1790300001 and 17901000xx: the IDs setup-portainer.sh and setup-llama.sh gave them, so those buttons stay the same
BUTTON_IDS=(1790200003 1790200001 1790200002 1790200004 1790200007 1790200010 1790300001 1790200008 1790200009 1790100001 1790100002
            1790200005 1790200006)
# Buttons no longer offered (the old Local LLM Status and Update); refresh_buttons deletes them.
RETIRED_IDS=(1790100003 1790100004)
LLAMA_UNIT="/etc/systemd/system/llama.service"
CLAUDE_UNIT="/etc/systemd/system/claude-desktop.service"

# dpkg -s also succeeds for a removed package whose settings are still there
is_installed() { [[ "$(dpkg-query -W -f='${Status}' webmin 2>/dev/null || true)" == *" installed" ]]; }
is_running() { systemctl is-active --quiet webmin 2>/dev/null; }
web_url() {
    local port ip
    port=$(awk -F= '/^port=/ { print $2; exit }' /etc/webmin/miniserv.conf 2>/dev/null || true)
    ip=$(hostname -I 2>/dev/null | awk '{ print $1 }' || true)
    printf 'https://%s:%s' "${ip:-<this-machine>}" "${port:-10000}"
}
# referer=<anything> switches Webmin's check for requests from other sites off; referers=<site> trusts one site
any_site() { grep -qE '^referer=.*[^0[:space:]]' /etc/webmin/config 2>/dev/null; }
tmp_on_ram() { [[ "$(findmnt -n -o FSTYPE /tmp 2>/dev/null || true)" == tmpfs ]]; }
tmp_moved() { grep -qx "tempdir=${WEBMIN_TMP}" /etc/webmin/config 2>/dev/null; }

# --- Install -----------------------------------------------------------------
add_repo() {
    local src
    src=$(curl -fsSL https://raw.githubusercontent.com/webmin/webmin/master/webmin-setup-repo.sh) && [[ -n "$src" ]] || return 1
    bash <(printf '%s' "$src") --force
}

do_install() {
    if is_installed; then
        ok "Webmin already installed."
    else
        export DEBIAN_FRONTEND=noninteractive
        steps 3 /var/log/setup-webmin.log
        step "Updating the package lists" apt-get update -qq || fail "Check the internet, then Install again."
        step "Adding the Webmin repository" add_repo || fail "Webmin repository not added. Check the internet, then Install again."
        step "Installing Webmin" apt-get install -y -qq webmin --install-recommends \
            || fail "Webmin install failed. Install again, or run: apt-get install webmin"
    fi

    # Webmin warns when its temp files sit on a RAM-backed /tmp (PVE 9 default)
    if tmp_moved; then
        ok "Webmin temp files already on disk."
    elif ! tmp_on_ram; then
        ok "/tmp is on disk; Webmin temp files left as they are."
    else
        working "Moving Webmin temp files to disk (restarts Webmin and its terminal)..."
        mkdir -p "$WEBMIN_TMP" && chmod 700 "$WEBMIN_TMP"
        if grep -q '^tempdir=' /etc/webmin/config; then
            sed -i "s|^tempdir=.*|tempdir=${WEBMIN_TMP}|" /etc/webmin/config
        else
            echo "tempdir=${WEBMIN_TMP}" >> /etc/webmin/config
        fi
        systemctl restart webmin 2>/dev/null || true   # checked below
        ok "Webmin temp files: ${WEBMIN_TMP}"
    fi

    is_running || { systemctl start webmin 2>/dev/null || true; }
    refresh_buttons
    is_running || fail "Webmin does not start. To see why: journalctl -u webmin"
    ok "Webmin ready: $(web_url) (log in as root)"
}

# --- Buttons -----------------------------------------------------------------
button_id() {
    local i
    for i in "${!BUTTONS[@]}"; do [[ "${BUTTONS[$i]}" == "$1" ]] && { printf '%s' "${BUTTON_IDS[$i]}"; return 0; }; done
    return 1
}
button_file() { printf '%s/%s.cmd' "$WEBMIN_CUSTOM" "$(button_id "$1")"; }
button_on() { [[ -f "$(button_file "$1")" ]]; }
button_state() { if button_on "$1"; then printf on; else printf off; fi; }
# An app's commands are offered only where that app is installed.
button_fits() {
    case "$1" in
        "Update Portainer") command -v docker &>/dev/null && docker inspect portainer &>/dev/null ;;
        "Update Hermes")    is_pve_host && grep -qsx 'hostname: hermes' /etc/pve/lxc/*.conf ;;
        "Update ClaudeUbuntu") [[ -f "$CLAUDE_UNIT" ]] ;;
        "llama.cpp "*)      [[ -f "$LLAMA_UNIT" ]] ;;
        "USB "*)            is_pve_host ;;
        *)                  return 0 ;;
    esac
}
# The commands to list: those this machine can run, and any already on (so they can be turned off).
shown_buttons() { local b; for b in "${BUTTONS[@]}"; do if button_on "$b" || button_fits "$b"; then printf '%s\n' "$b"; fi; done; }

# llama.cpp button: runs $1 where setup-llama.sh installed the model server, else says it is not here.
llm_cmd() { printf "if [ -f %s ]; then %s; else echo '[INFO] llama.cpp is not on this machine.'; fi" "$LLAMA_UNIT" "$1"; }

# A report button also saves its output, like report-pve.sh: report-<what>-<machine>-<yyyymmdd-hhmm>.txt in the shared
# folder, else /root, and the newest 5 stay. $b is the name without the date, $f the new file.
save_name() {
    # shellcheck disable=SC2016  # expanded when the button runs
    printf 'd=/mnt/sec/media/shared; [ -d "$d" ] && [ -w "$d" ] || d=/root; b="$d/report-%s-$(hostname -s | tr -cd "A-Za-z0-9._-")"; f="$b-$(date +%%Y%%m%%d-%%H%%M).txt"' "$1"
}
# $n is four digits as a pattern, so only this machine's own dated reports match.
save_prune() {
    # shellcheck disable=SC2016  # expanded when the button runs
    printf '%s' 'n="[0-9][0-9][0-9][0-9]"; ls -1dr "$b"-$n$n-$n.txt 2>/dev/null | tail -n +6 | while IFS= read -r x; do rm -f "$x"; done'
}
# Guests can write to that folder, so the saved file replaces what is there and never writes through a link.
save_cmd() {
    # shellcheck disable=SC2016  # expanded when the button runs
    printf '%s; t=$(mktemp); { %s; } 2>&1 | tee "$t"; chmod 644 "$t"; echo; if cp --remove-destination -T "$t" "$f"; then echo "[ OK ] Report complete: $f"; %s; else echo "[FAIL] Report not saved: $f"; fi; rm -f "$t"' "$(save_name "$1")" "$2" "$(save_prune)"
}

# The same for a script that writes the file itself (REPORT_FILE), so its live line shows.
save_own() {
    # shellcheck disable=SC2016  # expanded when the button runs
    printf '%s; export REPORT_FILE="$f"; %s; %s' "$(save_name "$1")" "$2" "$(save_prune)"
}

# The one-line sh command Webmin runs for a button. Machine facts (passthrough VM, network card) are
# filled in here; refresh_buttons rewrites them on every run.
button_cmd() {
    local ifc url args note gpu
    gpu="nvidia-smi --query-gpu=memory.used,memory.total --format=csv"
    case "$1" in
        "Report GPU")
            url="${GITHUB_BASE}/webmin-gpu.sh"
            # shellcheck disable=SC2016  # expanded when the button runs
            save_cmd gpu "$(printf "bash -c 'if src=\$(wget -qLO- \"\$0?\$(date +%%s)\"); then bash <(printf %%s \"\$src\"); else echo %s; fi' %s" \
                "\"[FAIL] Could not download webmin-gpu.sh: check the internet connection.\"" "$url")" ;;
        "Report Network")
            ifc=$(ip route show default 2>/dev/null | awk '{ print $5; exit }' || true)
            if [[ -n "$ifc" ]]; then args=" --interface=$ifc"; note="dev $ifc"; else args=""; note="scope global"; fi
            save_cmd network "$(printf "if command -v arp-scan >/dev/null 2>&1; then arp-scan --localnet%s --plain 2>/dev/null | sort -V | sed 's/^/       /'; else echo '[WARN] arp-scan is missing: run setup-webmin.sh and choose Install.'; fi; echo; echo '       This machine:'; ip -4 -br addr show %s | sed 's/^/       /'" \
                "$args" "$note")" ;;
        "Report System")
            url="${GITHUB_BASE}/report-pve.sh"; args=""; note=""
            if ! is_pve_host; then
                args=" guest"
                note="echo '[INFO] Reports only this machine. Click Report System on the Proxmox host to cover every guest.'; echo; "
            fi
            # shellcheck disable=SC2016  # expanded when the button runs
            printf "%sbash -c 'if src=\$(wget -qLO- \"\$0?\$(date +%%s)\"); then bash <(printf %%s \"\$src\")%s; else echo %s; fi' %s" \
                "$note" "$args" "\"[FAIL] Could not download report-pve.sh: check the internet connection.\"" "$url" ;;
        "Report Storage"|"Disk Cleanup")
            url="${GITHUB_BASE}/webmin-disk.sh"; args=" clean"
            [[ "$1" == "Disk Cleanup" ]] || args=" report"
            # shellcheck disable=SC2016  # expanded when the button runs
            note="$(printf "bash -c 'if src=\$(wget -qLO- \"\$0?\$(date +%%s)\"); then bash <(printf %%s \"\$src\")%s; else echo %s; fi' %s" \
                "$args" "\"[FAIL] Could not download webmin-disk.sh: check the internet connection.\"" "$url")"
            if [[ "$1" == "Disk Cleanup" ]]; then printf '%s' "$note"; else save_own storage "$note"; fi ;;
        "Update Commands")
            url="${GITHUB_BASE}/setup-webmin.sh"
            # shellcheck disable=SC2016  # expanded when the button runs
            printf "bash -c 'if src=\$(wget -qLO- \"\$0?\$(date +%%s)\"); then bash <(printf %%s \"\$src\") update; else echo %s; fi' %s" \
                "\"[FAIL] Could not download setup-webmin.sh: check the internet connection.\"" "$url" ;;
        "Update Portainer")
            url="${GITHUB_BASE}/setup-portainer.sh"
            # shellcheck disable=SC2016  # expanded when the button runs
            printf "if docker inspect portainer >/dev/null 2>&1; then bash -c 'if src=\$(wget -qLO- \"\$0?\$(date +%%s)\"); then bash <(printf %%s \"\$src\") update; else echo %s; fi' %s; else echo '[INFO] Portainer is not on this machine.'; fi" \
                "\"[FAIL] Could not download setup-portainer.sh: check the internet connection.\"" "$url" ;;
        "Update Hermes")
            url="${GITHUB_BASE}/setup-hermes.sh"
            # shellcheck disable=SC2016  # expanded when the button runs
            printf "if [ -d /etc/pve ]; then bash -c 'if src=\$(wget -qLO- \"\$0?\$(date +%%s)\"); then bash <(printf %%s \"\$src\") update; else echo %s; fi' %s; else echo '[FAIL] Update Hermes works on the Proxmox host only.'; fi" \
                "\"[FAIL] Could not download setup-hermes.sh: check the internet connection.\"" "$url" ;;
        "Update ClaudeUbuntu")
            url="${GITHUB_BASE}/setup-claudeubuntu.sh"
            # shellcheck disable=SC2016  # expanded when the button runs
            printf "if [ -f %s ]; then bash -c 'if src=\$(wget -qLO- \"\$0?\$(date +%%s)\"); then bash <(printf %%s \"\$src\") update; else echo %s; fi' %s; else echo '[INFO] Claude is not on this machine.'; fi" \
                "$CLAUDE_UNIT" "\"[FAIL] Could not download setup-claudeubuntu.sh: check the internet connection.\"" "$url" ;;
        "USB Attach"|"USB Detach")
            url="${GITHUB_BASE}/webmin-usb.sh"; args=" detach \"\$1\""
            [[ "$1" == "USB Detach" ]] || args=" attach \"\$1\" \"\$2\""
            # shellcheck disable=SC2016  # expanded when the button runs; Webmin fills in $drive and $vm
            printf "if [ -d /etc/pve ]; then bash -c 'if src=\$(wget -qLO- \"\$0?\$(date +%%s)\"); then bash <(printf %%s \"\$src\")%s; else echo %s; fi' %s \$drive%s; else echo '[FAIL] USB Attach and USB Detach work on the Proxmox host only.'; fi" \
                "$args" "\"[FAIL] Could not download webmin-usb.sh: check the internet connection.\"" "$url" "$([[ "$1" == "USB Detach" ]] || echo ' $vm')" ;;
        "llama.cpp Pause")
            llm_cmd "systemctl stop llama && echo '[ OK ] Paused. Resume or a VM reboot loads the model again.'; ${gpu} | sed 's/^/       /'" ;;
        "llama.cpp Resume")
            url="${GITHUB_BASE}/setup-llama.sh"
            # shellcheck disable=SC2016  # expanded when the button runs
            llm_cmd "$(printf "bash -c 'if src=\$(wget -qLO- \"\$0?\$(date +%%s)\"); then bash <(printf %%s \"\$src\") resume; else echo %s; fi' %s" \
                "\"[FAIL] Could not download setup-llama.sh: check the internet connection.\"" "$url")" ;;
    esac
}

# Dropdowns of a button, one "name:type:options:quote,must:label" line each. Type 9 is a menu whose options are
# the output of the command before the "|", one "<value> <label>" a line; Webmin splits these lines on ":", so
# the commands hold none. Webmin runs them each time Custom Commands opens.
button_params() {
    # shellcheck disable=SC2016  # expanded by Webmin's shell
    local drives='l=$(for d in /sys/bus/usb/devices/*; do cat $d/*/bInterfaceClass 2>/dev/null | grep -qx 08 || continue; v=$(cat $d/idVendor).$(cat $d/idProduct); m=$(grep -l "^usb[0-9]*. host=$v" /etc/pve/qemu-server/*.conf 2>/dev/null | sed "s|.*/||;s|[.]conf||" | head -1); [ -z "$m" ] || m=" (in VM $m)"; echo "${d##*/} $(cat $d/product 2>/dev/null || echo USB drive)$m"; done); [ -n "$l" ] || l="none No USB drive plugged in"; echo "$l" |'
    # shellcheck disable=SC2016  # expanded by Webmin's shell
    local vms='l=$(qm list 2>/dev/null | awk "NR>1 { print \$1, \$1, \$2 }"); [ -n "$l" ] || l="none No VMs on this host"; echo "$l" |'
    case "$1" in
        "USB Attach") printf '\ndrive:9:%s:1,1:Drive\nvm:9:%s:1,1:VM' "$drives" "$vms" ;;
        "USB Detach") printf '\ndrive:9:%s:1,1:Drive' "$drives" ;;
    esac
}

# Draws a button's output on its page as a terminal would: a line redrawn with \r (the live line of the steps and
# admonition blocks) stays one line, and the tags have their colours. The page can only grow, so each redraw is a
# new <s>, and CSS shows the last one only. The command's exit code comes between two NULs; text may follow it,
# as a script that logs through tee ends before its last lines are out.
live_filter() {
    cat <<'PERL'
use strict; use warnings; use Time::HiRes 'time';
$| = 1; binmode STDIN; binmode STDOUT;
my %color = (' OK ' => '#3fb950', INFO => '#9198a1', WARN => '#d29922', FAIL => '#f85149');
print '<pre class="live"><style>.live s{text-decoration:none}.live s:has(+ *){display:none}</style>';
sub html {
    my $t = shift;
    $t =~ s/\e\[[0-9;?]*[A-Za-z]//g; $t =~ s/\e.?[0-9;?]*$//;
    $t =~ s/&/&amp;/g; $t =~ s/</&lt;/g; $t =~ s/>/&gt;/g;
    $t =~ s{^\[( OK |INFO|WARN|FAIL)\]}{<b style="color:$color{$1}">[$1]</b>};
    return $t;
}
my ($line, $redraw, $shown, $at, $rc, $code) = ('', 0, '', 0, '', 0);
sub live {
    my $h = html($line);
    return if $h eq $shown;
    print "<s>$h</s>"; $shown = $h; $at = time;
}
while (1) {
    my $in = ''; vec($in, 0, 1) = 1;
    if (!select($in, undef, undef, 0.5)) { live(); next; }
    my $n = sysread(STDIN, my $buf, 65536);
    last if !$n;
    for my $part (split /([\r\n\0])/, $buf) {
        if ($part eq "\0") { $code = !$code; }
        elsif ($code) { $rc .= $part; }
        elsif ($part eq "\n") { print '<span>', html($line), "\n</span>"; $line = $shown = ''; $redraw = 0; }
        elsif ($part eq "\r") { $redraw = 1; }
        elsif ($part ne '') { $line = '' if $redraw; $redraw = 0; $line .= $part; }
    }
    live() if time - $at >= 0.3;
}
live();
print '</pre>';
exit($rc =~ /^\d+$/ ? $rc : 1);
PERL
}

# <id>.cmd: the command, the title, "user raw su order noshow usermin timeout clear format", then the dropdowns.
# raw 1: the output is HTML (live_filter escapes it); noshow 1: the page leaves out the long command line.
# Returns 0 when the file changed.
write_button() {
    local f new cmd live="$WEBMIN_CUSTOM/live.pl"
    f=$(button_file "$1")
    # shellcheck disable=SC2016  # expanded when the button runs
    printf -v cmd '{ ( exec 9>&1; LIVE_PIPE=$(readlink /proc/self/fd/9); export LIVE_PIPE; exec 9>&-; %s ) 2>&1; printf "\\000%%s\\000" "$?"; } | perl %s' \
        "$(button_cmd "$1")" "$live"
    new="$(printf '%s\n%s\nroot 1 0 0 1 0 0 0 -%s' "$cmd" "$1" "$(button_params "$1")")"
    mkdir -p "$WEBMIN_CUSTOM"
    [[ -f "$live" && "$(cat "$live")" == "$(live_filter)" ]] || { live_filter > "$live"; chmod 600 "$live"; }
    [[ -f "$f" && "$(cat "$f")" == "$new" ]] && return 1
    printf '%s\n' "$new" > "$f"; chmod 600 "$f"
}

ensure_arpscan() {
    command -v arp-scan &>/dev/null && return 0
    working "Installing arp-scan (Report Network uses it)..."
    export DEBIAN_FRONTEND=noninteractive
    apt-get install -y -qq arp-scan >/dev/null 2>&1 \
        || { apt-get update -qq >/dev/null 2>&1; apt-get install -y -qq arp-scan >/dev/null 2>&1; } \
        || { warn "arp-scan not installed; choose Install again later"; return 0; }
    ok "arp-scan installed."
}

# Keeps buttons that are on in step with this machine (and with this script's latest commands).
refresh_buttons() {
    local b
    N_ON=0; N_NEW=0
    [[ -d /etc/webmin ]] || return 0
    for b in "${RETIRED_IDS[@]}"; do rm_button_files "$WEBMIN_CUSTOM/$b.cmd"; done
    for b in "${BUTTONS[@]}"; do
        button_on "$b" || continue
        [[ "$b" == "Report Network" ]] && ensure_arpscan
        N_ON=$((N_ON + 1))
        if write_button "$b"; then N_NEW=$((N_NEW + 1)); fi
    done
}

# The Update Commands button: rewrites the commands that are on with this version's; those off stay off.
cmd_update() {
    is_installed || fail "Webmin is not installed. Run this again and choose Install."
    refresh_buttons
    local s=s same=$(( N_ON - N_NEW ))
    (( N_NEW != 1 )) || s=""
    if (( N_NEW == 0 )); then ok "Completed: all ${N_ON} commands already up to date"
    elif (( same )); then ok "Completed: ${N_NEW} command${s} updated, ${same} already up to date"
    else ok "Completed: ${N_NEW} command${s} updated"; fi
}

# The user's own buttons with the same title (made by hand before this script added them).
own_copies() {
    local f id title
    for f in "$WEBMIN_CUSTOM"/*.cmd; do
        [[ -f "$f" ]] || continue
        id="${f##*/}"; id="${id%.cmd}"
        [[ " ${BUTTON_IDS[*]} " == *" $id "* ]] && continue
        title=$(sed -n 2p "$f")
        [[ "${title,,}" == "${1,,}" ]] && printf '%s\n' "$f"
    done
    return 0
}

button_add() { # button_add <name> [quiet]; quiet: the caller reports
    local c f copies=()
    [[ "$1" == "Report Network" ]] && ensure_arpscan
    write_button "$1" || true
    button_on "$1" || { warn "$1 not added"; return 0; }
    mapfile -t copies < <(own_copies "$1")
    if (( ${#copies[@]} )); then
        c=n
        if { true </dev/tty; } 2>/dev/null; then
            _menu_drain
            question c "A '$1' command already exists. Replace it with this one? [Y/n]: " || c=n
            if (( _BACK )); then rm_button_files "$(button_file "$1")"; cancelled "$1 not added"; return 0; fi
        fi
        if [[ ! "$c" =~ ^[Nn]$ ]]; then
            for f in "${copies[@]}"; do rm -f "$f" "${f%.cmd}.html" "${f%.cmd}.hosts"; done
            ok "Removed the '$1' command made by hand."
        else
            info "Kept the '$1' command made by hand as well."
        fi
    fi
    [[ -n "${2:-}" ]] || ok "$1 added"
}

button_remove() {
    rm_button_files "$(button_file "$1")"
    ok "$1 removed"
}

add_all() { # add_all [place]; place: where they show, for a caller whose screen does not say
    local b n=0 s=s bad=0
    for b in "${BUTTONS[@]}"; do
        if button_on "$b" || ! button_fits "$b"; then continue; fi
        _BACK=0
        button_add "$b" quiet
        (( ! _BACK )) || break
        if button_on "$b"; then n=$((n + 1)); else bad=1; fi
    done
    (( n != 1 )) || s=""
    if (( n )); then ok "Completed: ${n} command${s} added${1:+: $1}"
    elif (( ! bad && ! _BACK )); then ok "All commands already on"; fi
}

rm_button_files() {
    local f b
    for f in "$@"; do rm -f "$f" "${f%.cmd}.html" "${f%.cmd}.hosts"; done
    for b in "${BUTTONS[@]}"; do if button_on "$b"; then return 0; fi; done
    rm -f "$WEBMIN_CUSTOM/live.pl"
}

# This script's buttons, then (separately confirmed, as they cannot be added back) buttons made by hand in Webmin.
remove_all() {
    local b c="" f id n s mine=() own=()
    for b in "${BUTTONS[@]}"; do if button_on "$b"; then mine+=("$(button_file "$b")"); fi; done
    for f in "$WEBMIN_CUSTOM"/*.cmd; do
        [[ -f "$f" ]] || continue
        id="${f##*/}"; id="${id%.cmd}"
        [[ " ${BUTTON_IDS[*]} " == *" $id "* ]] || own+=("$f")
    done
    if (( ${#mine[@]} == 0 && ${#own[@]} == 0 )); then info "No custom commands to remove."; return 0; fi

    n=${#mine[@]}; s=s; (( n != 1 )) || s=""
    if (( n )); then
        question c "Remove ${s:+all }${n} command${s}? [y/N]: " || c=""
        if (( _BACK )); then cancelled "Nothing removed"; return 0; fi
        if [[ "$c" =~ ^[Yy]$ ]]; then rm_button_files "${mine[@]}"; ok "Completed: ${n} command${s} removed"
        else info "Nothing removed"; fi
    fi
    n=${#own[@]}; s=s; (( n != 1 )) || s=""
    if (( n )); then
        question c "Also remove ${n} made by hand in Webmin? [y/N]: " || c=""
        if [[ "$c" =~ ^[Yy]$ ]]; then rm_button_files "${own[@]}"; ok "Completed: ${n} command${s} removed"
        else info "Kept the ${n} command${s} made by hand"; fi
    fi
    return 0
}

cmd_buttons() {
    is_installed || fail "Webmin is not installed. Run this again and choose Install."
    add_all "Webmin > Tools > Custom Commands"
    refresh_buttons
}

# --- Screens -----------------------------------------------------------------
action_status() {
    local pass=0 warns=0 fails=0 fixes=() i b on=0 all=0
    banner "Webmin > Status"
    good() { ok "$1"; pass=$((pass + 1)); }
    soso() { warn "$1"; warns=$((warns + 1)); fixes+=("$2"); }
    bad()  { printf '%s[FAIL]%s %s\n' "$_CE" "$_C0" "$1"; fails=$((fails + 1)); fixes+=("$2"); }

    if ! is_installed; then
        info "Webmin is not installed. Choose Install."
        return 0
    fi
    good "Webmin is installed"
    if is_running; then good "Webmin is running at $(web_url)"
    else bad "Webmin is not running" "Choose Install to start and repair it."; fi
    if tmp_moved || ! tmp_on_ram; then good "Webmin temp files are on disk"
    else soso "Webmin temp files are on a RAM disk: Webmin warns about it" "Choose Install to move them to disk."; fi
    if any_site; then
        soso "Webmin accepts requests from any website" "In /etc/webmin/config, change referer= to referers=."
    fi
    if button_on "Report Network" && ! command -v arp-scan &>/dev/null; then
        soso "Report Network is on but arp-scan is missing" "Choose Install to install arp-scan."
    fi

    while IFS= read -r b; do all=$((all + 1)); if button_on "$b"; then on=$((on + 1)); fi; done < <(shown_buttons)
    if (( on == 0 )); then info "Custom commands off"
    elif (( on == all )); then info "Custom commands on"
    else info "Custom commands on: ${on} of ${all}"; fi
    echo ""
    cont "${pass} passed, ${warns} warning$( ((warns == 1)) || echo s), ${fails} failed"
    if (( ${#fixes[@]} )); then
        echo ""
        cont "To fix:"
        for i in "${!fixes[@]}"; do cont "  $((i + 1)). ${fixes[$i]}"; done
    fi
    echo ""
}

action_guide() {
    is_installed || { info "Webmin is not installed. Choose Install."; return 0; }
    banner "Webmin > Guide"
    echo ""
    echo "  Open        $(web_url)"
    echo "  User        root, with this machine's root password"
    echo "              A self-signed certificate warning is expected."
    echo "  Commands    Tools > Custom Commands. Add or remove them under Custom Commands here."
    echo ""
    echo "  Behind a domain   add referers=<domain> to /etc/webmin/config"
    echo "  Terminal behind a proxy"
    echo "              add redirect_host=<domain> and redirect_port=443 to /etc/webmin/miniserv.conf,"
    echo "              then: systemctl restart webmin"
    echo ""
    echo "  Undo        apt-get purge webmin"
    echo ""
}

buttons_menu() {
    local b opts
    is_installed || { info "Webmin is not installed. Choose Install first."; return 0; }
    refresh_buttons
    while true; do
        banner "Webmin > Custom Commands"
        info "They appear in Webmin > Tools > Custom Commands."
        opts=()
        while IFS= read -r b; do opts+=("$b|[$(button_state "$b")]"); done < <(shown_buttons)
        MENU_QUICK=1
        menu "All" "None" "--|Commands" "${opts[@]}" "Back"
        case "$CHOICE" in
            "All")  add_all; menu_stay ;;
            "None") remove_all; menu_stay ;;
            Back)         return 0 ;;
            *)            if button_on "$CHOICE"; then button_remove "$CHOICE"; else button_add "$CHOICE"; fi; menu_stay ;;
        esac
    done
}

main_menu() {
    while true; do
        banner "Webmin"
        if ! is_installed; then info "Webmin is not installed."
        elif is_running; then ok "Webmin running  ·  $(web_url)"
        else warn "Webmin is installed but not running. Choose Install to repair it."; fi
        # Main menu
        menu "Install" "Status" "Custom Commands" "Guide" "Shortcut|[$(shortcut_state)]  $(shortcut_name)"
        case "$CHOICE" in
            Install)  do_install ;;
            Status)   action_status ;;
            "Custom Commands") buttons_menu ;;
            Guide)    action_guide ;;
            Shortcut) shortcut_toggle; menu_stay ;;
        esac
    done
}

# --- Main --------------------------------------------------------------------
case "${1:-}" in
    "")         if { true </dev/tty; } 2>/dev/null; then main_menu; else do_install; fi ;;
    install)    do_install ;;
    buttons)    cmd_buttons ;;
    update)     cmd_update ;;
    -h|--help)  sed -n '6,10p' "$0" 2>/dev/null | sed 's/^# \{0,1\}//' || true; exit 0 ;;
    *)          fail "Unknown command '$1'. Run with --help to see the commands." ;;
esac
