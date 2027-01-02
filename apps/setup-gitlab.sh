#!/usr/bin/env bash
# bash <(wget -qLO- https://github.com/therepos/proxmox/raw/main/apps/setup-gitlab.sh?$(date +%s))
# Name: GitLab
# Purpose: GitLab CE with a ready CI runner, Container Registry and Pages, on the Docker VM
# =============================================================================
# Usage:
#   setup-gitlab.sh             menu
#   setup-gitlab.sh install     install, or repair an existing install
#   setup-gitlab.sh status      run the checks
#   setup-gitlab.sh upgrade     upgrade to the next safe version
#
# Config (env): GITLAB_HOST (default: this VM's LAN IP), GITLAB_DATA_DIR (default: /mnt/sec/apps/gitlab).
# =============================================================================
SCRIPT_VERSION="2027.01.02.7"

set -euo pipefail

SCRIPT_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-gitlab.sh"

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
set_paths() {  # set_paths <data folder>
    DATA_DIR="$1"
    COMPOSE_FILE="${DATA_DIR}/compose/docker-compose.yml"
    RUNNER_CONF="${DATA_DIR}/runner/config/config.toml"
}
set_paths "${GITLAB_DATA_DIR:-/mnt/sec/apps/gitlab}"
PORT_WEB=3028; PORT_SSH=2224; PORT_REGISTRY=5050; PORT_PAGES=8090
DOCKER_SETUP_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-docker.sh"
HUB_TAGS="https://hub.docker.com/v2/repositories/gitlab/gitlab-ce/tags"

have_tty()  { { true </dev/tty; } 2>/dev/null; }
installed() { [[ -f "$COMPOSE_FILE" ]]; }
LOG=/var/log/setup-gitlab.log
ours()      { grep -qs '^# Written by setup-gitlab.sh' "$1"; }  # ours <compose file>
dc()        { docker compose -p gitlab -f "$COMPOSE_FILE" "$@"; }
random_str() { head -c 96 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-"$1"; }

# A data folder chosen at Install is found again from GitLab's own container.
locate() {
    local f
    f=$(docker inspect gitlab --format '{{index .Config.Labels "com.docker.compose.project.config_files"}}' 2>/dev/null || true)
    if [[ "$f" == */compose/docker-compose.yml ]] && ours "$f"; then set_paths "${f%/compose/docker-compose.yml}"; fi
}
[[ -n "${GITLAB_DATA_DIR:-}" ]] || installed || locate

# The quoted value of a "<setting> '<value>'" line in the compose file.
conf_val() { sed -n "s/^ *$1 '\([^']*\)'.*/\1/p" "$COMPOSE_FILE" 2>/dev/null | head -n 1 || true; }

# The home-network address GitLab was installed with, else this VM's LAN IP.
gitlab_host() {
    local h=""
    installed && h=$(conf_val registry_external_url | sed -E 's|^http://(.*):[0-9]+$|\1|' || true)
    [[ -n "$h" ]] || h="${GITLAB_HOST:-}"
    [[ -n "$h" ]] || h=$(hostname -I 2>/dev/null | awk '{print $1}' || true)
    printf '%s' "${h:-localhost}"
}
lan_url()    { printf 'http://%s:%s' "$(gitlab_host)" "$PORT_WEB"; }
web_url()    { local u=""; installed && u=$(conf_val external_url); printf '%s' "${u:-$(lan_url)}"; }
pages_url()  { local u=""; installed && u=$(conf_val pages_external_url); printf '%s' "${u:-http://$(gitlab_host):${PORT_PAGES}}"; }
has_domain() { [[ "$(web_url)" == https://* ]]; }
image_tag()  { sed -n 's|^ *image: gitlab/gitlab-ce:||p' "$COMPOSE_FILE" 2>/dev/null | head -n 1 || true; }

# 0 when GitLab's links to <host> can work: it is a name, or an address this VM has now.
host_ok() { [[ ! "$1" =~ ^[0-9.]+$ || " $(hostname -I 2>/dev/null || true) " == *" $1 "* ]]; }

ctr_running() { [[ "$(docker inspect --format '{{.State.Running}}' "$1" 2>/dev/null || true)" == "true" ]]; }
health()      { docker inspect --format '{{.State.Health.Status}}' gitlab 2>/dev/null || echo "missing"; }
version()     { docker exec gitlab cat /opt/gitlab/embedded/service/gitlab-rails/VERSION 2>/dev/null | tr -d '[:space:]' || true; }
runner_registered() { grep -qs '^\[\[runners\]\]' "$RUNNER_CONF"; }
registry_trusted()  { grep -qs "\"$(gitlab_host):${PORT_REGISTRY}\"" /etc/docker/daemon.json; }

# --- Compose file ------------------------------------------------------------
# With a domain, Cloudflare serves https and forwards plain http to this VM.
write_compose() {  # write_compose <image tag> <host> [web url] [pages url]
    local web="${3:-http://$2:${PORT_WEB}}" pages="${4:-http://$2:${PORT_PAGES}}" proto=http ssl=off
    [[ "$web" == https://* ]] && { proto=https; ssl=on; }
    mkdir -p "$(dirname "$COMPOSE_FILE")" "${DATA_DIR}"/{config,logs,data} "${DATA_DIR}/runner/config"
    sed -e "s|__TAG__|$1|g" -e "s|__HOST__|$2|g" -e "s|__DATA__|${DATA_DIR}|g" -e "s|__WEB__|${web}|g" \
        -e "s|__PAGES__|${pages}|g" -e "s|__PROTO__|${proto}|g" -e "s|__SSL__|${ssl}|g" > "$COMPOSE_FILE" <<'YML'
# Written by setup-gitlab.sh. Change settings through its menu, not here.
services:
  gitlab:
    image: gitlab/gitlab-ce:__TAG__
    container_name: gitlab
    restart: unless-stopped
    hostname: gitlab
    environment:
      GITLAB_OMNIBUS_CONFIG: |
        # External access
        external_url '__WEB__'
        nginx['listen_port'] = 80
        nginx['listen_https'] = false
        nginx['proxy_set_headers'] = { 'X-Forwarded-Proto' => '__PROTO__', 'X-Forwarded-Ssl' => '__SSL__' }

        # SSH (home network)
        gitlab_rails['gitlab_ssh_host'] = '__HOST__'
        gitlab_rails['gitlab_shell_ssh_port'] = 2224

        # Container Registry
        registry_external_url 'http://__HOST__:5050'
        registry_nginx['listen_port'] = 5050
        registry_nginx['listen_https'] = false

        # GitLab Pages: every site under one address (<address>/<user>/<project>), no wildcard DNS
        pages_external_url '__PAGES__'
        gitlab_pages['enable'] = true
        gitlab_pages['namespace_in_path'] = true
        gitlab_pages['listen_proxy'] = 'localhost:8190'
        gitlab_pages['internal_gitlab_server'] = 'http://localhost'
        pages_nginx['enable'] = true
        pages_nginx['listen_port'] = 8090
        pages_nginx['listen_https'] = false
        pages_nginx['proxy_set_headers'] = { 'X-Forwarded-Proto' => '__PROTO__', 'X-Forwarded-Ssl' => '__SSL__' }

        # Performance tuning (reduce memory for small instances)
        puma['workers'] = 2
        sidekiq['concurrency'] = 5
        prometheus_monitoring['enable'] = false
    ports:
      - '3028:80'
      - '2224:22'
      - '5050:5050'
      - '8090:8090'
    volumes:
      - __DATA__/config:/etc/gitlab
      - __DATA__/logs:/var/log/gitlab
      - __DATA__/data:/var/opt/gitlab
    shm_size: '256m'
    healthcheck:
      test: ["CMD", "curl", "-f", "http://localhost/-/health"]
      interval: 30s
      timeout: 10s
      retries: 20
      start_period: 300s
    networks:
      - gitlab-net

  gitlab-runner:
    image: gitlab/gitlab-runner:latest
    container_name: gitlab-runner
    restart: unless-stopped
    depends_on:
      gitlab:
        condition: service_healthy
    volumes:
      - __DATA__/runner/config:/etc/gitlab-runner
      - /var/run/docker.sock:/var/run/docker.sock
    networks:
      - gitlab-net

networks:
  gitlab-net:
YML
}

# --- Versions ----------------------------------------------------------------
# Newest release, or the newest patch of one minor ("19.5"); 1 when Docker Hub is unreachable or lists none.
hub_tag() {  # hub_tag [major.minor]
    local filter="-ce.0" q t
    [[ -n "${1:-}" ]] && filter="${1}."
    q=$(curl -fsS --max-time 20 "${HUB_TAGS}?page_size=100&ordering=last_updated&name=${filter}" 2>/dev/null) || return 1
    t=$(grep -oE '"name":"[0-9]+\.[0-9]+\.[0-9]+-ce\.0"' <<<"$q" | cut -d'"' -f4 \
        | { if [[ -n "${1:-}" ]]; then grep "^${1//./\\.}\." || true; else cat; fi; } | sort -V | tail -n 1 || true)
    [[ -n "$t" ]] || return 1
    printf '%s\n' "$t"
}

# GitLab must pass through each x.2, x.5, x.8 and x.11 release on the way up.
# Prints the tag to upgrade to next: the first such stop between <current> and <latest>, else <latest>.
# 1 when that stop cannot be looked up: skipping it could leave GitLab unable to start.
next_tag() {  # next_tag <current x.y.z> <latest tag>
    local cM cm lM lm M s tag
    IFS=. read -r cM cm _ <<<"$1"
    IFS=. read -r lM lm _ <<<"$2"
    for (( M = cM; M <= lM; M++ )); do
        for s in 2 5 8 11; do
            (( M == cM && s <= cm )) && continue
            (( M > lM || (M == lM && s >= lm) )) && continue
            tag=$(hub_tag "${M}.${s}") || return 1
            printf '%s' "$tag"; return 0
        done
    done
    printf '%s' "$2"
}

wait_healthy() {  # runs as a step
    local waited=0
    until [[ "$(health)" == "healthy" ]]; do
        (( waited < 1200 )) || { echo "GitLab is still starting after 20 minutes."; return 1; }
        sleep 5; waited=$((waited + 5))
    done
}
# Starts GitLab with its present settings and waits until it answers.
# Starts GitLab, then the runner. The runner waits for a healthy GitLab, so starting both at once would give up
# before wait_healthy does.
gl_start() {  # gl_start [what to add when GitLab does not become healthy]
    step "Starting GitLab" dc up -d gitlab || fail "Could not start GitLab. Check: docker logs gitlab"
    step "Waiting for GitLab (5 to 10 minutes)" wait_healthy || fail "GitLab did not start. Check: docker logs gitlab.${1:-}"
    dc up -d >/dev/null 2>&1 || warn "The CI runner did not start; choose Install again"
}


# --- Prechecks ---------------------------------------------------------------
ensure_docker() {
    if ! command -v docker >/dev/null 2>&1; then
        have_tty || fail "Docker is not installed. Run setup-docker.sh first."
        local c src
        question c "Docker is not installed. Install it now? [Y/n]: " || c=n
        (( ! _BACK )) || { cancelled "Nothing installed"; return 1; }
        [[ "$c" =~ ^[Nn] ]] && fail "GitLab needs Docker."
        src=$(wget -qLO- "${DOCKER_SETUP_URL}?$(date +%s)") && [[ -n "$src" ]] || fail "Could not download setup-docker.sh."
        bash <(printf '%s' "$src") || fail "Docker install failed."
        command -v docker >/dev/null 2>&1 || fail "Docker is still not found."
    fi
    docker compose version >/dev/null 2>&1 || fail "Docker Compose is missing. Run setup-docker.sh to repair Docker."
    docker info >/dev/null 2>&1 || fail "Docker is installed but not running. Start it: systemctl start docker"
}

precheck_install() {
    local c mem p busy="" share
    mem=$(awk '/^MemTotal:/ {print int($2 / 1048576 + 0.5)}' /proc/meminfo 2>/dev/null || echo 0)
    if (( mem < 4 )); then
        warn "This VM has ${mem} GB of memory; GitLab needs 4 GB (8 GB is better)"
        have_tty || fail "Not enough memory."
        question c "Install anyway? [y/N]: " || c=n
        (( ! _BACK )) || { cancelled "Nothing installed"; return 0; }
        [[ "$c" =~ ^[Yy] ]] || fail "Stopped. More memory: on the host, setup-vm.sh > Change VM memory"
    fi
    for p in "$PORT_WEB" "$PORT_SSH" "$PORT_REGISTRY" "$PORT_PAGES"; do
        ss -ltn 2>/dev/null | awk '{print $4}' | grep ":${p}\$" >/dev/null && busy+="${busy:+, }${p}"
    done
    [[ -z "$busy" ]] || fail "Another app already uses port ${busy} on this VM. Stop it first."
    share=$(awk -F/ '$2 == "mnt" && $3 != "" {print "/mnt/" $3}' <<<"$DATA_DIR")
    if [[ -n "$share" ]] && ! mountpoint -q "$share" 2>/dev/null; then
        warn "${share} is not mounted; GitLab's data would go on this VM's own disk"
        cont "To use the host's drive: run setup-vm.sh and choose Mount VirtIO-FS share."
        have_tty || fail "${share} is not mounted."
        question c "Use this VM's disk anyway? [y/N]: " || c=n
        (( ! _BACK )) || { cancelled "Nothing installed"; return 0; }
        [[ "$c" =~ ^[Yy] ]] || fail "Stopped. Mount the share, then run this again and choose Install."
    fi
}

# Docker only pulls from GitLab's registry (plain http on the LAN) when told to trust it.
trust_registry() {  # trust_registry <host>
    local rc=0
    command -v python3 >/dev/null 2>&1 || { warn "python3 not found: Docker was not told to trust GitLab's registry."; return 0; }
    python3 - "$1:${PORT_REGISTRY}" 2>/dev/null <<'PY' || rc=$?
import json, os, sys
path, reg = "/etc/docker/daemon.json", sys.argv[1]
conf = json.load(open(path)) if os.path.exists(path) and os.path.getsize(path) else {}
regs = conf.setdefault("insecure-registries", [])
if reg in regs:
    sys.exit(3)
regs.append(reg)
os.makedirs("/etc/docker", exist_ok=True)
json.dump(conf, open(path, "w"), indent=2)
PY
    case "$rc" in
        3) ok "Docker already trusts GitLab's registry." ;;
        0) working "Restarting Docker so it trusts GitLab's registry..."
           systemctl restart docker 2>/dev/null || fail "Docker did not restart. Check: systemctl status docker"
           ok "Docker restarted." ;;
        *) warn "/etc/docker/daemon.json not updated; registry needs $1:${PORT_REGISTRY}" ;;
    esac
}

# --- First-time settings inside GitLab ---------------------------------------
# Tokens and passwords go through stdin or the environment, never on a command line, where `ps` shows them.
api() { curl -fsS --max-time 60 -H @- "$@" <<<"PRIVATE-TOKEN: ${API_TOKEN}"; }

# Turns Auto DevOps off and registers the CI runner, through a one-day admin token that is revoked at the end.
API_TOKEN=""
revoke_token() {
    trap - EXIT
    busy_done
    api -X DELETE "http://127.0.0.1:${PORT_WEB}/api/v4/personal_access_tokens/self" >/dev/null 2>&1 || true
    API_TOKEN=""
}
configure_gitlab() {
    local base out rtoken
    runner_registered && { ok "CI runner already registered."; return 0; }
    working "Finishing setup inside GitLab (a minute or two)..."
    base="http://127.0.0.1:${PORT_WEB}/api/v4"
    API_TOKEN="$(random_str 40)"
    trap revoke_token EXIT  # also when stopped halfway
    SETUP_TOKEN="$API_TOKEN" docker exec -e SETUP_TOKEN gitlab gitlab-rails runner '
        user = User.find_by_username("root")
        token = user.personal_access_tokens.create(scopes: ["api"], name: "setup-gitlab", expires_at: 1.day.from_now)
        token.set_token(ENV["SETUP_TOKEN"])
        token.save!' >/dev/null 2>&1 \
        || { revoke_token; warn "Could not sign in to GitLab to finish setup; choose Install again"; return 1; }

    api -X PUT "${base}/application/settings?auto_devops_enabled=false" >/dev/null 2>&1 \
        || warn "Could not turn Auto DevOps off (Admin > Settings > CI/CD)."

    out=$(api -X POST "${base}/user/runners" --data "runner_type=instance_type" \
        --data "description=gitlab-runner" --data "run_untagged=true" 2>/dev/null || true)
    rtoken=$(grep -oE '"token":"[^"]+"' <<<"$out" | cut -d'"' -f4 || true)
    if [[ -n "$rtoken" ]] && CI_SERVER_TOKEN="$rtoken" docker exec -e CI_SERVER_TOKEN gitlab-runner \
            gitlab-runner register --non-interactive --url "$(lan_url)" --clone-url "$(lan_url)" --executor docker \
            --docker-image "docker:latest" --docker-privileged --docker-volumes "/var/run/docker.sock:/var/run/docker.sock" >/dev/null 2>&1; then
        docker restart gitlab-runner >/dev/null 2>&1 || true
        ok "CI runner registered: pipelines work out of the box."
    else
        warn "The CI runner was not registered; choose Install again to retry"
    fi
    revoke_token
}

# --- Data folder -------------------------------------------------------------
# use_folder <dir>: makes it the data folder and sets action_install's tag, host, web and pages. GitLab data already
# there keeps its version (Upgrade moves it up in safe steps), its domain, and its address when this VM still has it.
# 1 with a warning, and nothing changed, when the folder cannot be used.
# Can GitLab use this folder: new, empty or its own, with data of a known version. A warning and 1 when not.
folder_ok() {  # folder_ok <folder>
    local f="$1/compose/docker-compose.yml" v
    [[ "$1" == /?* ]] || { warn "Use a full path, like /mnt/sec/apps/gitlab."; return 1; }
    [[ -f "$f" ]] || f+=".removed"
    # A .removed file comes from Uninstall; one from an early version of this script lacks the first line `ours` reads
    if [[ -f "$f" ]]; then [[ "$f" == *.removed ]] || ours "$f"
    else [[ -e "$1/config/gitlab.rb" || -d "$1/data/postgresql" || -z "$(find "$1" ! -type d -print -quit 2>/dev/null)" ]]
    fi || { warn "$1 holds other files. Choose an empty folder."; return 1; }
    [[ -d "$1/data/postgresql" ]] || return 0
    v=$(cat "$1/data/gitlab-rails/VERSION" 2>/dev/null || true)
    [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]] || v=$(COMPOSE_FILE="$f" image_tag)
    [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]] || { warn "$1 holds GitLab data of an unknown version."; return 1; }
}
# A row of the Install screen: can Install use this value (menu's MENU_EDIT check)
install_ok() {  # install_ok <row> <value>
    case "$1" in
        Address) [[ "$2" =~ ^[A-Za-z0-9.-]+$ ]] || { warn "Use an IP address or a host name, without http:// or a port."; return 1; } ;;
        "Data folder") folder_ok "${2%/}" ;;
    esac
}
# What the Install screen says beside its settings
install_notes() {
    [[ -z "$web" ]] || cont "Domain  ${web}"
    cont "Version ${tag%-ce.0}"
    cont "The address is built into GitLab's links, so reserve ${host} for this VM in the router."
    grep -qs "\"${host}:${PORT_REGISTRY}\"" /etc/docker/daemon.json \
        || cont "Docker restarts once during the install (other apps on this VM restart with it)."
}
use_folder() {
    local f="$1/compose/docker-compose.yml" v h
    folder_ok "$1" || return 1
    [[ -f "$f" ]] || f+=".removed"

    v=$(cat "$1/data/gitlab-rails/VERSION" 2>/dev/null || true)
    [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]] || v=$(COMPOSE_FILE="$f" image_tag)
    if [[ ! -d "$1/data/postgresql" ]]; then v=""
    elif [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]]; then v="${BASH_REMATCH[0]}-ce.0"
    else warn "$1 holds GitLab data of an unknown version."; return 1; fi

    set_paths "$1"
    web=""; pages=""
    if [[ -f "$f" ]]; then
        h=$(COMPOSE_FILE="$f" gitlab_host)
        if [[ -z "${GITLAB_HOST:-}" ]] && host_ok "$h"; then host="$h"; fi
        if COMPOSE_FILE="$f" has_domain; then web=$(COMPOSE_FILE="$f" web_url); pages=$(COMPOSE_FILE="$f" pages_url); fi
    fi
    tag="$v"
    [[ -z "$tag" ]] || return 0
    busy "Looking up the newest GitLab version..."
    tag=$(hub_tag) || { busy_done; warn "Could not reach Docker Hub for the version list; using 'latest'."; tag="latest"; }
    busy_done
}

# --- Actions -----------------------------------------------------------------
action_install() {
    local host tag web pages c
    ensure_docker || return 0
    if installed; then
        banner "Repair GitLab"
        info "GitLab is already installed"
        steps 2 "$LOG"
        gl_start
        configure_gitlab || true
        action_guide
        return 0
    fi

    banner "Install GitLab"
    precheck_install
    (( ! _CANCELLED )) || return 0
    host=$(gitlab_host)
    use_folder "$DATA_DIR" || fail "Set GITLAB_DATA_DIR to another folder, then Install again."

    if have_tty; then
        # One screen: each setting is changed where it stands, and Install goes on with them. The title above
        # the checks is its first title.
        c=0
        while true; do
            (( ! c++ )) || banner "Install GitLab"
            info "Enter installs. Choose a setting to change it"
            install_notes
            MENU_DEFAULT=Install; MENU_EDIT=install_ok
            menu "Install" "Address|${host}" "Data folder|${DATA_DIR}" "Back"
            case "$CHOICE" in
                Install) break ;;
                Back)    return 0 ;;
                Address) menu_value install_ok "$CHOICE" "$host" && host="$MENU_VALUE" ;;
                "Data folder")
                    if menu_value install_ok "$CHOICE" "$DATA_DIR"; then use_folder "${MENU_VALUE%/}" || true; menu_stay; fi ;;
            esac
        done
        banner "Install"
    else
        echo ""
        cont "Address      http://${host}:${PORT_WEB}"
        cont "Data folder  ${DATA_DIR}"
        install_notes
    fi
    echo ""

    trust_registry "$host"
    # The old file stays until the download worked: it holds the address and domain
    if installed; then mv -f "$COMPOSE_FILE" "${COMPOSE_FILE}.removed"; fi
    write_compose "$tag" "$host" "$web" "$pages"
    steps 3 "$LOG"
    step "Downloading GitLab (about 1.5 GB)" dc pull -q || { rm -f "$COMPOSE_FILE"; fail "Download failed. Check this VM's internet, then Install again."; }
    rm -f "${COMPOSE_FILE}.removed"
    gl_start " Then Install again."
    configure_gitlab || true
    action_guide
}

action_status() {
    local pass=0 warns=0 fails=0 fixes=() st ver i code
    banner "Status"
    good() { ok "$1"; pass=$((pass + 1)); }
    soso() { warn "$1"; warns=$((warns + 1)); fixes+=("$2"); }
    bad()  { _put "$_CE" FAIL "$1"; fails=$((fails + 1)); fixes+=("$2"); }

    if ! installed; then
        info "GitLab is not installed. Choose Install."
        return 0
    fi
    if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then good "Docker is running"
    else bad "Docker is not running" "Start Docker: systemctl start docker"; fi

    st=$(health)
    case "$st" in
        healthy)  good "GitLab is running" ;;
        starting) soso "GitLab is still starting" "Wait a few minutes, then check Status again." ;;
        *)        bad "GitLab is not running" "Choose Install to start and repair it." ;;
    esac
    if [[ "$st" == "healthy" ]]; then
        if curl -fsS --max-time 15 -o /dev/null "http://127.0.0.1:${PORT_WEB}/users/sign_in" 2>/dev/null; then good "Web page answers at $(lan_url)"
        else bad "Web page does not answer at $(lan_url)" "Choose Install to repair it."; fi
    fi
    if [[ "$st" == "healthy" ]]; then
        if docker exec gitlab gitlab-ctl status sidekiq 2>/dev/null | grep '^run:' >/dev/null; then good "Background jobs are running"
        else bad "Background jobs are not running: pipelines and emails will not start" "Choose Install to repair it."; fi
    fi
    if has_domain; then
        if curl -fsS --max-time 20 -o /dev/null "$(web_url)/users/sign_in" 2>/dev/null; then good "$(web_url) answers"
        else soso "$(web_url) does not answer" "Choose Settings, Domain, Cloudflare settings and add the GitLab address to the tunnel."; fi
        code=$(curl -s --max-time 20 -o /dev/null -w '%{http_code}' "$(pages_url)/" 2>/dev/null || true)
        if [[ "$code" =~ ^[234] ]]; then good "$(pages_url) answers"
        else soso "$(pages_url) does not answer" "Choose Settings, Domain, Cloudflare settings and add the Pages address to the tunnel."; fi
    fi
    if ctr_running gitlab-runner; then good "CI runner is running"
    else bad "CI runner is not running" "Choose Install to start it."; fi
    if runner_registered; then good "CI runner is registered"
    else soso "CI runner is not registered: pipelines will stay pending" "Choose Install to register the runner."; fi
    if registry_trusted; then good "Docker trusts GitLab's registry"
    else soso "Docker does not trust GitLab's registry: image pushes will fail" \
        "Add \"$(gitlab_host):${PORT_REGISTRY}\" to insecure-registries in /etc/docker/daemon.json, then: systemctl restart docker"; fi
    if host_ok "$(gitlab_host)"; then good "This VM still has the address GitLab was installed with"
    else bad "This VM's address changed; GitLab's links point to $(gitlab_host)" \
        "Give this VM the address $(gitlab_host) again (reserve it in the router)."; fi

    ver=$(version)
    info "Version ${ver:-unknown} · data in ${DATA_DIR}"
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
    local host pw=""
    installed || { info "GitLab is not installed. Choose Install."; return 0; }
    host=$(gitlab_host)
    pw=$(docker exec gitlab sh -c "sed -n 's/^Password: //p' /etc/gitlab/initial_root_password" 2>/dev/null || true)
    banner "Guide"
    echo ""
    echo "  Open        $(web_url)"
    echo "  User        root"
    if [[ -n "$pw" ]]; then
        echo "  Password    ${pw}"
        echo "              Change it after the first sign-in: this one stops working after 24 hours."
    else
        echo "  Password    as set in GitLab."
        echo "              Forgot it? Choose Admin account, then Reset password."
    fi
    echo ""
    echo "  Test it     Sign in, choose New project > Create blank project, then add a file."
    echo "              Pipelines run on the built-in runner; nothing else to set up."
    echo "  Git (SSH)   ssh://git@${host}:${PORT_SSH}/<user>/<project>.git"
    echo "  Registry    docker login ${host}:${PORT_REGISTRY}"
    echo "  Pages       $(pages_url)/<user>/<project>"
    has_domain || echo "  Own domain  Choose Settings, then Domain (needs a Cloudflare Tunnel)."
    echo ""
    echo "  Data        ${DATA_DIR} (in the app backups"
    echo "              when it sits under /mnt/sec/apps)"
    echo "  Undo        Run this again and choose Uninstall."
    echo ""
}

action_upgrade() {
    local cur latest target pending backup c
    installed || fail "GitLab is not installed. Choose Install."
    banner "Upgrade GitLab"
    [[ "$(health)" == "healthy" ]] || fail "GitLab is not running. Choose Install to repair it first."
    cur=$(version)
    [[ "$cur" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]] || fail "Could not read the installed GitLab version."
    latest=$(hub_tag) || fail "Cannot reach Docker Hub for the version list; check the internet"
    if [[ "${latest%-ce.0}" == "$cur" ]]; then
        ok "GitLab ${cur} is the newest version. Nothing to do."
        return 0
    fi

    working "Checking that GitLab finished its last upgrade..."
    pending=$(docker exec gitlab gitlab-rails runner -e production \
        'puts Gitlab::Database::BackgroundMigration::BatchedMigration.queued.count' 2>/dev/null | tr -dc '0-9' || true)
    if [[ -z "$pending" ]]; then
        warn "Could not check whether GitLab finished its last upgrade"
        info "Try Upgrade again in a few minutes. Upgrading now could damage its data."
        return 0
    fi
    if [[ "$pending" != "0" ]]; then
        warn "GitLab still runs ${pending} background job(s) from the last upgrade"
        info "Try Upgrade again in an hour. Upgrading now could damage its data."
        return 0
    fi

    target=$(next_tag "$cur" "$latest") \
        || fail "Cannot reach Docker Hub for the version list; check the internet"
    busy_done
    echo ""
    cont "Installed   ${cur}"
    cont "Newest      ${latest%-ce.0}"
    cont "This step   ${target%-ce.0}"
    [[ "$target" == "$latest" ]] \
        || cont "            GitLab cannot jump straight to the newest version; it goes there in steps."
    echo ""
    if have_tty; then
        question c "Upgrade to ${target%-ce.0}? Offline about 10 minutes. [Y/n]: " || c=n
        [[ "$c" =~ ^[Nn] ]] && { cancelled "Cancelled"; return 0; }
    fi

    backup="${DATA_DIR}/backups/pre-upgrade-$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$backup" && chmod 700 "$backup"
    cp -a "${DATA_DIR}/config/gitlab-secrets.json" "${DATA_DIR}/config/gitlab.rb" "$backup/" 2>/dev/null \
        || warn "Could not copy GitLab's secrets to ${backup}."
    cp -a "$COMPOSE_FILE" "$backup/docker-compose.yml"
    ok "Settings and secrets saved in ${backup}."

    sed -i -E "s|^( *image: gitlab/gitlab-ce:).*|\1${target}|" "$COMPOSE_FILE"
    steps 3 "$LOG"
    if ! step "Downloading GitLab ${target%-ce.0}" dc pull -q; then
        cp -a "$backup/docker-compose.yml" "$COMPOSE_FILE"
        fail "Download failed. Nothing was changed; GitLab still runs ${cur}."
    fi
    gl_start
    ok "GitLab is now on $(version)."
    [[ "$target" == "$latest" ]] \
        || info "More steps remain: choose Upgrade tomorrow to reach ${latest%-ce.0}"
}

admin_menu() {
    local c email pw saved=""
    installed || { info "GitLab is not installed. Choose Install."; return 0; }
    [[ "$(health)" == "healthy" ]] || { warn "GitLab is not running. Choose Install to repair it first."; return 0; }
    while true; do
        banner "Admin account"
        if [[ -n "$saved" ]]; then ok "The admin user is 'root', email ${saved}"; else info "The admin user is 'root'."; fi
        menu "Change email" "Reset password" "Back"
        case "$CHOICE" in
            "Change email")
                question email "New email address: " || email=""
                [[ -n "$email" ]] || { cancelled "Email unchanged"; continue; }
                [[ "$email" =~ ^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$ ]] || { warn "That is not an email address."; continue; }
                working "Saving (about a minute)..."
                if docker exec -e NEW_EMAIL="$email" gitlab gitlab-rails runner '
                        user = User.find_by_username("root")
                        user.email = ENV["NEW_EMAIL"]
                        user.skip_reconfirmation!
                        user.save!' >/dev/null 2>&1; then saved="$email"; menu_stay
                else warn "GitLab did not accept that email."; fi ;;
            "Reset password")
                question c "Set a new random password for 'root'? [y/N]: " || c=n
                [[ "$c" =~ ^[Yy] ]] || { cancelled "Cancelled"; continue; }
                pw="$(random_str 20)"
                working "Saving (about a minute)..."
                if NEW_PW="$pw" docker exec -e NEW_PW gitlab gitlab-rails runner '
                        user = User.find_by_username("root")
                        user.password = ENV["NEW_PW"]
                        user.password_confirmation = ENV["NEW_PW"]
                        user.save!' >/dev/null 2>&1; then
                    ok "New password for 'root' (shown once; change it after signing in):"
                    cont "${pw}"
                else warn "GitLab did not accept the new password."; fi ;;
            Back) return 0 ;;
        esac
    done
}

action_uninstall() {
    local c left
    installed || { info "GitLab is not installed. Nothing to do."; return 0; }
    banner "Uninstall GitLab"
    if command -v docker >/dev/null 2>&1; then
        docker info >/dev/null 2>&1 || fail "Docker is installed but not running. Start it: systemctl start docker"
    fi
    warn "This stops GitLab and removes its containers."
    question c "Uninstall GitLab? [y/N]: " || c=n
    [[ "$c" =~ ^[Yy] ]] || { cancelled "Cancelled"; return 0; }
    working "Stopping GitLab..."
    if command -v docker >/dev/null 2>&1 && ! dc down >/dev/null 2>&1; then
        docker rm -f gitlab gitlab-runner >/dev/null 2>&1 || true
        left=$(docker ps -a --format '{{.Names}}' 2>/dev/null) && ! grep -qxE 'gitlab(-runner)?' <<<"$left" \
            || fail "Could not remove the containers. GitLab is still installed."
    fi
    mv -f "$COMPOSE_FILE" "${COMPOSE_FILE}.removed"  # Install reads the version, address and domain from it
    ok "GitLab removed. Its data is still in ${DATA_DIR}."
    echo ""
    warn "Deleting the data removes every repository, user and setting for good."
    question c "To delete it too, type DELETE (Enter keeps it): " || c=""
    if [[ "$c" == "DELETE" ]]; then
        working "Deleting the data..."
        # Only what GitLab and this script made: the folder may hold other apps too
        rm -rf "${DATA_DIR:?}"/{compose,config,logs,data,runner} "${DATA_DIR:?}"/backups/pre-upgrade-*
        rmdir "${DATA_DIR}/backups" "$DATA_DIR" 2>/dev/null || true
        ok "Data deleted."
        [[ -z "$(ls -A "$DATA_DIR" 2>/dev/null || true)" ]] || info "Other files in ${DATA_DIR} were left alone."
    else
        info "Data kept. Install with the same data folder brings GitLab back."
    fi
}

# --- Domain ------------------------------------------------------------------
tunnel_hint() {
    local host
    host=$(gitlab_host)
    echo ""
    cont "In Cloudflare, open the tunnel's Public hostnames and add these two:"
    cont --whole "  $(web_url | sed 's|^https://||')  ->  http://${host}:${PORT_WEB}"
    cont --whole "  $(pages_url | sed 's|^https://||')  ->  http://${host}:${PORT_PAGES}"
    echo ""
}

apply_address() {  # apply_address [web url] [pages url]; none = home network only
    local tag host
    tag=$(image_tag); host=$(gitlab_host)
    [[ -n "$tag" ]] || fail "Could not read GitLab's version from ${COMPOSE_FILE}."
    write_compose "$tag" "$host" "${1:-}" "${2:-}"
    steps 2 "$LOG"
    gl_start
}

# ask_name <label> <default>: a valid host name into NAME (the default on Enter); 1 on a wrong entry.
ask_name() {
    local v
    question v "$1 [$2]: " || v=""
    v=$(tr 'A-Z' 'a-z' <<<"${v:-$2}" | sed -E 's|^https?://||; s|/.*$||')
    [[ "$v" =~ ^([a-z0-9-]+\.)+[a-z]{2,}$ ]] || { warn "'$v' is not a name like gitlab.example.com."; return 1; }
    NAME="$v"
}

# The two addresses, one at a time, in WEB and PAGES; 1 on Back.
domain_names() {
    while true; do
        banner "Domain > Addresses"
        info "Choose an address to change it. Enter sets the domain"
        MENU_DEFAULT="Set domain"
        menu "Set domain" "GitLab address|${WEB}" "Pages address|${PAGES}" "Back"
        case "$CHOICE" in
            "Set domain")
                [[ "$WEB" != "$PAGES" ]] && return 0
                warn "GitLab and Pages need two different addresses." ;;
            Back) return 1 ;;
            "GitLab address") ask_name "GitLab address" "$WEB" && { WEB="$NAME"; menu_back; } ;;
            "Pages address")  ask_name "Pages address" "$PAGES" && { PAGES="$NAME"; menu_back; } ;;
        esac
    done
}

set_domain() {
    local d web pages c
    info "For a domain on Cloudflare, with a Cloudflare Tunnel (cloudflared)"
    question d "Domain, like example.com: " || d=""
    d=$(tr 'A-Z' 'a-z' <<<"$d" | sed -E 's|^https?://||; s|/.*$||')
    [[ -n "$d" ]] || { cancelled "Domain unchanged"; return 0; }
    [[ "$d" =~ ^([a-z0-9-]+\.)+[a-z]{2,}$ ]] || { warn "'$d' is not a domain like example.com."; return 0; }
    web="gitlab.${d}"; pages="pages.${d}"
    echo ""
    cont "GitLab  https://${web}"
    cont "Pages   https://${pages}"
    echo ""
    question c "Use these? [Y/n]: " || { (( ! _BACK )) || { cancelled "Domain unchanged"; return 0; }; c=y; }
    if [[ "$c" =~ ^[Nn] ]]; then
        WEB="$web"; PAGES="$pages"
        menu_back   # the Addresses screen replaces this one, which showed the same addresses
        domain_names || return 0
        web="$WEB"; pages="$PAGES"
    fi
    apply_address "https://${web}" "https://${pages}"
    ok "GitLab now uses https://${web}."
    tunnel_hint
    menu_pause
}

domain_menu() {
    local c
    installed || { info "GitLab is not installed. Choose Install."; return 0; }
    # Without a domain there is one thing to do here, so no menu for it.
    if ! has_domain; then set_domain; return 0; fi
    while has_domain; do
        banner "Domain"
        ok "GitLab uses $(web_url)."
        menu "Change domain" "Remove domain" "Cloudflare settings" "Back"
        case "$CHOICE" in
            "Change domain") set_domain ;;
            "Remove domain")
                question c "Put GitLab back on the home network only? [y/N]: " || c=n
                [[ "$c" =~ ^[Yy] ]] || { cancelled "Cancelled"; continue; }
                apply_address
                menu_stay   # Settings shows it
                (( ! _WARNED )) || menu_pause ;;
            "Cloudflare settings") tunnel_hint ;;
            Back) return 0 ;;
        esac
    done
}

domain_state() { if has_domain; then web_url | sed 's|^https://||'; else printf 'none'; fi; }

settings_menu() {
    while true; do
        banner "Settings"
        shortcut_info
        menu "Domain|$(domain_state)" "Shortcut|[$(shortcut_state)]" "Back"
        case "$CHOICE" in
            Domain)   domain_menu ;;
            Shortcut) shortcut_toggle; menu_stay ;;
            Back)     return 0 ;;
        esac
    done
}

# --- Main --------------------------------------------------------------------
case "${1:-}" in
    install) action_install; exit 0 ;;
    status)  action_status; exit 0 ;;
    upgrade) ensure_docker; action_upgrade; exit 0 ;;
    "")      ;;
    *)       fail "Unknown option '$1'. Use: install, status, upgrade (none: the menu)" ;;
esac

VERS=""; H=""  # version: read once, and again after Install, Upgrade or Uninstall
while true; do
    banner "GitLab"
    H=""; ! installed || H="$(health)"
    if ! installed; then info "Not installed."
    elif [[ "$H" == "healthy" ]]; then [[ -n "$VERS" ]] || VERS="$(version)"; ok "Running at $(web_url) (version ${VERS})."
    elif [[ "$H" == "starting" ]]; then info "Starting. Give it a few minutes."
    else info "Installed but not running. Choose Install to repair it."; fi
    # Main menu
    menu "Install" "Status" "Guide" "Upgrade" "Admin account" "Uninstall" "Settings"
    case "$CHOICE" in
        Install)         VERS=""; action_install ;;
        Status)          action_status ;;
        Guide)           action_guide ;;
        Upgrade)         VERS=""; if ensure_docker; then action_upgrade; fi ;;
        "Admin account") admin_menu ;;
        Uninstall)       VERS=""; action_uninstall ;;
        Settings)        settings_menu ;;
    esac
done
