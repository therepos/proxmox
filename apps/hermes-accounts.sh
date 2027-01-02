#!/usr/bin/env bash
# Run by setup-hermes.sh, menu option "Connector" (Google, Outlook, GitHub; also Update). Not run directly.
# Name: Hermes Accounts
# Purpose: Google, Outlook and GitHub for Hermes Agent: sign-ins, tools, consent pages and repo rules
# =============================================================================
# Usage:
#   hermes-accounts.sh google          Google menu
#   hermes-accounts.sh outlook         Outlook menu
#   hermes-accounts.sh github          GitHub menu
#   hermes-accounts.sh google-update   refresh the Google tools (Update)
#   hermes-accounts.sh state           every account and its sign-in, for Status
# Note:
#   Needs HERMES_CTID (the Hermes container) and HERMES_LOG from setup-hermes.sh. Exits 20 on Back.
# =============================================================================
SCRIPT_VERSION="2027.01.02.11"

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

[[ $EUID -eq 0 ]] || fail "Run as root."

# --- Config ------------------------------------------------------------------
DATA_DIR="/opt/hermes"
EXISTING_CTID="${HERMES_CTID:-}"
LOG_FILE="${HERMES_LOG:-/var/log/hermes-install-$(date +%F).log}"
PAGES_PORT=8088
PAGES_DIR="/opt/hermes-pages"
LINK_CARDS_MARK="${DATA_DIR}/.chat-defaults-2"

# --- Hermes helpers (same as setup-hermes.sh) --------------------------------
HUID=""  # Hermes' uid in its container: read once per run (never inside a $( ), which cannot keep it)
hermes_uid() {
    local uid
    [[ -z "$HUID" ]] || { echo "$HUID"; return 0; }
    uid=$(pct exec "$1" -- stat -L -c %u "${DATA_DIR}/data" 2>/dev/null || true)
    [[ "$uid" =~ ^[1-9][0-9]*$ ]] || uid=10000
    echo "$uid"
}
hx() { local id="$1"; shift; pct exec "$id" -- docker exec -u "$(hermes_uid "$id")" hermes hermes "$@"; }
ct_ip() { pct exec "$1" -- ip route get 1.1.1.1 2>/dev/null | grep -oP 'src \K\S+' || true; }

# Telegram links stay clickable, without the preview card under the message.
link_cards_off() {
    hx "$1" config set platforms.telegram.extra.disable_link_previews true >/dev/null 2>&1 || true
    pct exec "$1" -- touch "$LINK_CARDS_MARK" 2>/dev/null || true
}

# --- Google (Gmail, Calendar) -------------------------------------------------
# Hermes' google-workspace skill signs in with OAuth. The browser lands on an
# unreachable http://localhost:1/?code=... page; the user pastes that address
# back and setup.py exchanges it for a token. Everything runs as the Hermes
# user so the token stays writable for the hourly refresh.
GSETUP="/opt/data/skills/productivity/google-workspace/scripts/setup.py"

gsetup() {  # gsetup <ctid> <setup.py args...>
    local id="$1"; shift
    pct exec "$id" -- docker exec -u "$(hermes_uid "$id")" hermes python "$GSETUP" "$@"
}

google_status() {  # one line: AUTHENTICATED... / NOT_AUTHENTICATED... / unavailable
    local o; o="$(gsetup "$1" --check 2>&1 || true)"
    grep -m1 -E '^(NOT_)?AUTHENTICATED' <<<"$o" || head -n 1 <<<"$o"
}

# Other people's Gmail (e.g. personal): apps/hermes-google.py in the container, one sign-in per name, same Google app.
# hermes-time (plain phrase -> exact times), hermes-tasks (Google Tasks, the /gt command) and hermes-help (the
# one help layout both commands build theirs with) come with it.
GO_HELPER="/opt/data/bin/hermes-google"
GO_HELPER_URL="https://github.com/therepos/proxmox/raw/main/apps/hermes-google.py"
GO_TOOLS="hermes-help hermes-time hermes-tasks hermes-google"  # helpers first: the installers load them
hgo() {  # hgo <ctid> <hermes-google args...>
    local id="$1"; shift
    pct exec "$id" -- docker exec -i -u "$(hermes_uid "$id")" -e HOME=/opt/data hermes python "$GO_HELPER" "$@"
}
google_others() { hgo "$1" accounts 2>/dev/null | awk '{print $1}' || true; }  # first word = name

# Installs the latest Google tools, their skills and the /gt, /gcal, /gc and /menu commands.
google_helper_ready() {
    local id="$1" src t
    local -a py=(pct exec "$id" -- docker exec -i -u "$(hermes_uid "$id")" -e HOME=/opt/data hermes python)
    for t in $GO_TOOLS; do
        src="$(wget -qLO- "${GO_HELPER_URL%/*}/${t}.py?$(date +%s)")" && [[ -n "$src" ]] || fail "Could not download ${t}.py."
        printf '%s\n' "$src" | pct exec "$id" -- docker exec -i -u "$(hermes_uid "$id")" hermes \
            sh -c "mkdir -p /opt/data/bin && umask 022 && cat > /opt/data/bin/$t && chmod 755 /opt/data/bin/$t" \
            || fail "Could not install $t in Hermes."
    done
    hgo "$id" install-skill >/dev/null || fail "Could not add the Google skills to Hermes."
    "${py[@]}" /opt/data/bin/hermes-tasks install >/dev/null || fail "Could not add the /gt command to Hermes."
    "${py[@]}" /opt/data/bin/hermes-help install >/dev/null || fail "Could not add the /menu command to Hermes."
}

# The Google app (OAuth client JSON) every sign-in shares: first time, or after it was deleted / its secret changed.
google_app_upload() {  # google_app_upload <ctid> first|replace; 0 when a new app file was saved
    local id="$1" why="$2" uid path out c f="${DATA_DIR}/data/google_client_secret.json" before after
    uid="$(hermes_uid "$id")"
    echo ""
    if [[ "$why" == replace ]]; then
        warn "Google app deleted or its secret changed; accounts can't sign in."
        cont "Hermes needs the app's new JSON file:"
    else
        cont "First, Hermes needs a Google OAuth client (a JSON file):"
    fi
    cont "  1. https://console.cloud.google.com/apis/credentials"
    cont "  2. Create credentials -> OAuth client ID -> Desktop app"
    cont "     (or open the existing Desktop client and add a new secret)"
    cont "  3. Download the JSON and copy it to this Proxmox host"
    cont "In the same project, enable these APIs (open each, press Enable):"
    cont "  https://console.cloud.google.com/apis/library/gmail.googleapis.com"
    cont "  https://console.cloud.google.com/apis/library/calendar-json.googleapis.com"
    cont "  https://console.cloud.google.com/apis/library/people.googleapis.com"
    echo ""
    question path "Path to the JSON on this host: " || path=""
    [[ -n "$path" ]] || { cancelled; return 1; }
    [[ -f "$path" ]] || { warn "File not found: $path"; return 1; }
    before="$(pct exec "$id" -- sh -c "md5sum < $f 2>/dev/null" || true)"
    pct exec "$id" -- sh -c "[ -f $f ] && cp -p $f $f.bak-\$(date +%Y%m%d%H%M)" >/dev/null 2>&1 || true
    pct push "$id" "$path" "${DATA_DIR}/data/.client_secret_upload.json" \
        --user "$uid" --group "$uid" --perms 600 2>>"$LOG_FILE" || { warn "Could not copy the file."; return 1; }
    G_FRESH=1
    out="$(gsetup "$id" --client-secret /opt/data/.client_secret_upload.json 2>&1 || true)"
    pct exec "$id" -- rm -f "${DATA_DIR}/data/.client_secret_upload.json"
    pct exec "$id" -- sh -c "chown $uid:$uid $f && chmod 600 $f" >/dev/null 2>&1 || true
    after="$(pct exec "$id" -- sh -c "md5sum < $f 2>/dev/null" || true)"
    if [[ -z "$after" || "$out" == *ERROR* ]]; then
        warn "Hermes did not accept that file. Check it is the Desktop app JSON."
        [[ -n "$out" ]] && cont "$(tail -n 1 <<<"$out")"
        return 1
    fi
    if [[ "$why" == replace && "$after" == "$before" ]]; then
        warn "That is the same app file Hermes already has."
        cont "Download the new JSON (new client, or new secret) and try again."
        return 1
    fi
    ok "Google app saved."
    steps 0 "$LOG_FILE.steps"
    step "Installing commands and Google skills" google_helper_ready "$id" >/dev/null && GO_FRESH=1
    hgo "$id" app-sync >/dev/null 2>&1 || true  # a new secret for the same app keeps your own sign-in working
    question c "Delete the JSON from this host? [y/N]: " || c=""
    if [[ "$c" =~ ^[Yy]$ ]]; then rm -f "$path" || warn "Could not delete $path"; fi
    (( ! _BACK )) || { cancelled "Google app saved"; return 1; }
    return 0
}

# Every sign-in and its state, one per line: "<name> CONNECTED|EXPIRED|APP_DEAD|NOT_CONNECTED|ERROR ...".
google_app_check() { hgo "$1" app-check 2>/dev/null || true; }

# Connect: New account first, then every account (yours is "you"), each with its state.
# Each account's state for this visit, from one read: CONNECTED, EXPIRED, APP_DEAD, NOT_CONNECTED, ERROR ...
# The owner's own sign-in is stored as "you" and shown as "owner", which is always in the list.
OWN="you"
G_NAMES=(); declare -A G_STATE=()
google_label() { case "$1" in "$OWN") echo owner ;; owner) echo "owner (other)" ;; *) echo "$1" ;; esac; }
google_name() { case "$1" in owner) echo "$OWN" ;; "owner (other)") echo owner ;; *) echo "$1" ;; esac; }

google_read() {  # google_read <ctid>; the owner's state from the skill, which Calendar, Tasks and Drive use too
    local own name st
    G_NAMES=("$OWN"); G_STATE=()
    own="${G_ST:-$(google_status "$1")}"; G_ST=""
    while read -r name st; do
        [[ -n "$name" ]] || continue
        G_STATE[$name]="$st"
        [[ "$name" == "$OWN" ]] || G_NAMES+=("$name")
    done < <(google_app_check "$1")
    if (( ${#G_NAMES[@]} == 1 )); then  # the check did not run: the names at least
        for name in $(google_others "$1"); do G_NAMES+=("$name"); G_STATE[$name]=CONNECTED; done
    fi
    if [[ "$own" == AUTHENTICATED* ]]; then : "${G_STATE[$OWN]:=CONNECTED}"
    elif [[ -z "${G_STATE[$OWN]:-}" ]]; then G_STATE[$OWN]=NOT_CONNECTED
    elif [[ "${G_STATE[$OWN]}" == CONNECTED* ]]; then G_STATE[$OWN]=EXPIRED; fi
}

# The list's rows into G_ROWS: the name, and beside it only what needs the user
google_rows() {
    local name note
    G_ROWS=()
    for name in "${G_NAMES[@]}"; do
        case "${G_STATE[$name]}" in
            CONNECTED*)     note="" ;;
            EXPIRED*)       note="sign-in expired" ;;
            APP_DEAD*)      note="sign-in needed" ;;
            NOT_CONNECTED*) note="not connected" ;;
            *)              note="not checked" ;;
        esac
        G_ROWS+=("$(google_label "$name")${note:+|$note}")
    done
}

# Before a sign-in: the latest tools, and a Google app that works. 1 when there is none.
google_prepare() {
    local id="$EXISTING_CTID"
    [[ "$(pct status "$id" 2>/dev/null)" == "status: running" ]] \
        || fail "Container $id is not running. Start it with: pct start $id"
    (( GO_FRESH )) || google_update_tools "$id" quiet || true
    if ! pct exec "$id" -- test -f "${DATA_DIR}/data/google_client_secret.json"; then
        google_app_upload "$id" first || return 1
    elif [[ "${G_STATE[*]}" == *APP_DEAD* ]]; then
        google_app_upload "$id" replace || return 1
    else return 0; fi
    busy "Checking Google..."; google_read "$id"; busy_done
}

google_sign_in() { if [[ "$1" == "$OWN" ]]; then action_google; else action_google_other "$1"; fi; }  # google_sign_in <name>

google_connect() {  # adds an account
    local name label
    google_prepare || return 0
    while true; do
        question name "Account name (e.g. personal): " || name=""
        name="$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
        [[ -n "$name" ]] || { cancelled; return 0; }
        case "$name" in owner|"$OWN"|me) name="$OWN" ;; esac
        label="$(google_label "$name")"
        if [[ ! "$name" =~ ^[a-z0-9_-]{1,32}$ ]]; then warn "Use lowercase letters, digits, - or _ (e.g. personal)."
        elif [[ "${G_STATE[$name]:-}" == CONNECTED* ]]; then warn "${label} is already connected"
        else break; fi
    done
    google_sign_in "$name"
}

google_again() {  # google_again <name>: signs in an account of the list
    local name="$1" label was="${G_STATE[$1]}" c
    label="$(google_label "$name")"
    if [[ "$was" == CONNECTED* ]]; then
        question c "${label} is connected. Sign in again? [y/N]: " || c=""
        [[ "$c" =~ ^[Yy]$ ]] || { cancelled; return 0; }
    fi
    google_prepare || return 0
    if [[ "$was" != CONNECTED* && "${G_STATE[$name]:-}" == CONNECTED* ]]; then ok "Connected ${label}"  # a new app file was enough
    else google_sign_in "$name"; fi
}

# Connect for someone else: same steps as the owner's sign-in, saved under their name.
action_google_other() {  # action_google_other <name>
    local id="$EXISTING_CTID" name="$1" url code out c
    [[ "$(pct status "$id" 2>/dev/null)" == "status: running" ]] \
        || fail "Container $id is not running. Start it with: pct start $id"
    pct exec "$id" -- test -f "${DATA_DIR}/data/google_client_secret.json" \
        || google_app_upload "$id" first || return 0
    (( GO_FRESH )) || google_helper_ready "$id"
    question c "Also let Hermes manage ${name}'s contacts? [y/N]: " || c=""
    (( ! _BACK )) || { cancelled; return 0; }
    local -a extra=(); [[ "$c" =~ ^[Yy]$ ]] && extra=(--contacts)
    url="$(hgo "$id" auth-url --account "$name" "${extra[@]}" 2>/dev/null | grep -oE 'https://accounts\.google\.com/[^ "]+' | head -n 1 || true)"
    [[ -n "$url" ]] || fail "Could not get a sign-in link from Hermes."
    echo ""
    cont "1. Open this link and sign in with the Google account for ${name}:"
    echo ""
    cont --whole "$url"
    echo ""
    cont "2. If Google warns the app is unverified: Advanced -> Go to ... (unsafe)."
    cont "3. Tick every box and Continue."
    cont "4. The browser ends on a 'site can't be reached' page at http://localhost:1"
    cont "   That is expected. Copy the WHOLE address from the address bar."
    echo ""
    question code "Paste the address here: " || code=""
    code="${code//[[:space:]]/}"
    [[ -n "$code" ]] || { cancelled; return 0; }
    out="$(printf '%s' "$code" | hgo "$id" exchange --account "$name" 2>&1 || true)"
    G_FRESH=1
    if [[ "$out" == CONNECTED* ]]; then
        ok "Connected ${name} (${out#CONNECTED })."
        cont "Ask Hermes, e.g. \"show who fills ${name}'s inbox\"."
        if (( ${#extra[@]} )); then  # contacts need the People API switched on in the Google project
            if out="$(hgo "$id" contacts --account "$name" --max 1 2>&1)"; then ok "Contacts for ${name} work."
            else warn "Contacts for ${name} don't work yet:"; cont "${out#ERROR }"; fi
        fi
    else
        warn "Google did not connect ${name}: ${out#ERROR }"
    fi
}

# The image's venv has no pip. Some Hermes versions pin exact Google library
# versions and install them with pip, so --check fails even when (newer)
# libraries are present, and anything installed is lost when the container is
# recreated (Install, Update). Give the venv pip, then let the skill install
# what it wants itself, as root because the venv belongs to root.
google_deps() {  # google_deps <ctid>
    local id="$1"
    pct exec "$id" -- docker exec hermes test -f "$GSETUP" 2>/dev/null || return 0
    pct exec "$id" -- docker exec -u 0 hermes sh -c 'P=$(command -v python)
        "$P" -m pip --version >/dev/null 2>&1 || "$P" -m ensurepip || {
            "$P" -c "import urllib.request as u; u.urlretrieve(\"https://bootstrap.pypa.io/get-pip.py\", \"/tmp/get-pip.py\")" \
            && "$P" /tmp/get-pip.py; }' >>"$LOG_FILE" 2>&1 || true
    if pct exec "$id" -- docker exec -u 0 hermes python "$GSETUP" --install-deps >>"$LOG_FILE" 2>&1; then
        ok "Google libraries are ready."
    else
        warn "Could not install the Google libraries. See $LOG_FILE"
        return 1
    fi
}

action_google() {
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed yet."
    [[ "$(pct status "$EXISTING_CTID" 2>/dev/null)" == "status: running" ]] \
        || fail "Container $EXISTING_CTID is stopped. Start it: pct start $EXISTING_CTID"
    local id="$EXISTING_CTID" st url code uid was out rc=0
    uid="$(hermes_uid "$id")"
    pct exec "$id" -- docker exec hermes test -f "$GSETUP" \
        || fail "The google-workspace skill is missing. Choose Update, then try again."
    google_deps "$id" || fail "Gmail and Calendar cannot work without them."

    was="$(google_status "$id")"

    if ! pct exec "$id" -- test -f "${DATA_DIR}/data/google_client_secret.json"; then
        google_app_upload "$id" first || return 0
    fi

    url="$(gsetup "$id" --auth-url 2>&1 | grep -oE 'https://accounts\.google\.com/[^ "]+' | head -n 1 || true)"
    [[ -n "$url" ]] || fail "Could not get a sign-in link from Hermes."

    echo ""
    cont "1. Open this link and sign in with the owner's Google account:"
    echo ""
    cont --whole "$url"
    echo ""
    cont "2. If Google warns the app is unverified: Advanced -> Go to ... (unsafe)."
    cont "3. Tick every box and Continue."
    cont "4. The browser ends on a 'site can't be reached' page at http://localhost:1"
    cont "   That is expected. Copy the WHOLE address from the address bar."
    echo ""
    question code "Paste the address here: " || code=""
    code="${code//[[:space:]]/}"
    [[ -n "$code" ]] || { cancelled; return 0; }
    [[ "$code" == *code=* || ${#code} -gt 20 ]] || fail "That does not look like the address. Run this option again."

    out="$(gsetup "$id" --auth-code "$code" 2>&1)" || rc=$?
    G_FRESH=1
    # Whatever ran setup before, the token must belong to Hermes and be private.
    pct exec "$id" -- sh -c "f=${DATA_DIR}/data/google_token.json; [ -f \$f ] && chown $uid:$uid \$f && chmod 600 \$f" || true

    st="$(google_status "$id")"
    if [[ "$st" == AUTHENTICATED* && "$was" == AUTHENTICATED* ]] && { (( rc )) || [[ "$out" == *ERROR* ]]; }; then
        out="$(grep -m1 ERROR <<<"$out" || true)"
        warn "The new sign-in failed; Hermes still uses the old one."
        [[ -z "$out" ]] || cont "${out#ERROR: }"
        cont "The address lasts minutes. Run this option again for a new link."
    elif [[ "$st" == AUTHENTICATED* ]]; then
        ok "Google connected. Gmail and Calendar jobs will work from the next run."
    else
        warn "Google did not connect: $st"
        fail "The address may have expired; it lasts minutes. Run this option again."
    fi
}

# --- Outlook (Microsoft mail) ------------------------------------------------
# Hermes' Outlook scripts sign in with Microsoft's device-code flow: the user
# opens microsoft.com/link on any device and types the code shown here, so
# nothing has to reach the container. One shared Azure app, one token per account.
OUTLOOK_PY="/opt/data/scripts/outlook_auth.py"

oauth() {  # oauth <ctid> <outlook_auth.py args...>
    local id="$1"; shift
    pct exec "$id" -- docker exec -u "$(hermes_uid "$id")" hermes python -u "$OUTLOOK_PY" "$@"
}

outlook_ready() { pct exec "$1" -- docker exec hermes test -f "$OUTLOOK_PY" 2>/dev/null; }

# Account names, one a line; a status such as NO_APP or ERROR is not a name
outlook_names() { awk '{gsub(",", " "); print $1}' | grep -xE '[a-z0-9_-]{1,32}' | sort -u || true; }
outlook_accounts() { oauth "$1" accounts 2>/dev/null | outlook_names || true; }

outlook_status() {  # outlook_status <ctid> <account>: CONNECTED... / NOT_CONNECTED... / NO_APP... / ERROR...
    oauth "$1" status --account "$2" 2>&1 | head -n 1 || true
}

outlook_check() {  # outlook_check <ctid>; 1 (and says why) when Hermes cannot sign anyone in
    if [[ "$(pct status "$1" 2>/dev/null)" != "status: running" ]]; then
        warn "Container $1 is stopped. Start it: pct start $1"; return 1
    fi
    outlook_ready "$1" || { warn "No Outlook in this Hermes yet. Ask Hermes to set it up"; return 1; }
}

outlook_app() {  # saves the Azure app's client ID once; every account shares it
    local id="$1" cid
    cont "First, Hermes needs a Microsoft app (free, one time):"
    cont "  1. https://portal.azure.com -> App registrations -> New registration"
    cont "  2. Name: Hermes Outlook. Account types: Personal accounts only."
    cont "     Register."
    cont "  3. Manage -> Authentication -> Allow public client flows: Yes -> Save"
    cont "If the portal says the account is not in a tenant, sign up for a free"
    cont "Azure account with the same address first."
    echo ""
    question cid "Application (client) ID from the app's Overview page: " || cid=""
    cid="${cid//[[:space:]]/}"
    [[ -n "$cid" ]] || { cancelled; return 1; }
    oauth "$id" setup "$cid" >/dev/null 2>&1 \
        || { warn "Hermes rejected that ID. Copy the Application (client) ID from Overview"; return 1; }
    ok "Microsoft app saved."
}

outlook_say() { cont "${1//$'\r'/}"; }  # the script's own words, never too wide

# Hermes' script prints the link and code in words of its own. With both found they show as steps; otherwise its
# lines show as they are, under the steps that go with them.
outlook_login() {  # outlook_login <ctid> <account>; the script's exit code
    local acct="$2" fd pid rc line all="" url code shown=0
    busy "Getting a sign-in code..."
    exec {fd}< <(oauth "$1" login --account "$acct" 2>&1)
    pid=$!
    while true; do
        rc=0; IFS= read -r -t 3 -u "$fd" line || rc=$?   # over 128: nothing new for 3 seconds; 1: the script ended
        if (( shown )); then
            if [[ -n "${line//[[:space:]]/}" && "${line,,}" != *waiting* ]]; then busy_done; outlook_say "$line"; fi
        else
            all+="$line"; (( rc )) || all+=$'\n'
            url="$(grep -oE 'https://([a-z0-9-]+\.)*microsoft(online)?\.com/[A-Za-z0-9/_-]+' <<<"$all" | head -n 1 || true)"
            code=""; [[ ! "$all" =~ [Cc][Oo][Dd][Ee][^A-Za-z0-9]+([A-Z0-9]{8,9})([^A-Za-z0-9]) ]] || code="${BASH_REMATCH[1]}"
            if [[ -n "$url" && -n "$code" ]]; then
                busy_done; shown=1
                echo ""
                cont "1. Open ${url} on any device."
                cont "2. Enter the code ${code}."
                cont "3. Sign in with the Outlook account for ${acct}, and accept."
                echo ""
            elif (( rc )) && [[ -n "${all//[[:space:]]/}" ]]; then
                busy_done; shown=1
                echo ""
                if (( rc > 128 )); then
                    cont "1. On any device, open the link below and enter the code."
                    cont "2. Sign in with the Outlook account for ${acct}, and accept."
                    echo ""
                fi
                outlook_say "${all%$'\n'}"
                echo ""
            fi
        fi
        (( rc == 0 || rc > 128 )) || break
        (( ! shown )) || [[ -n "$BUSY_PID" ]] || working "Waiting for the sign-in, up to 15 minutes..."
    done
    exec {fd}<&-
    busy_done
    rc=0; wait "$pid" || rc=$?
    return "$rc"
}

outlook_sign_in() {  # outlook_sign_in <account>: a new one, or one in the list again
    local id="$EXISTING_CTID" acct="$1" c st
    busy "Checking ${acct}..."
    st="$(outlook_status "$id" "$acct")"
    busy_done
    if [[ "$st" == NO_APP* ]]; then
        outlook_app "$id" || return 0
    elif [[ "$st" == CONNECTED* ]]; then
        question c "${acct} is connected. Sign in again? [y/N]: " || c=""
        [[ "$c" =~ ^[Yy]$ ]] || { cancelled; return 0; }
    fi
    O_FRESH=1
    if ! outlook_login "$id" "$acct"; then
        warn "Sign-in for ${acct} did not finish. Try again for a new code"
        return 0
    fi
    st="$(outlook_status "$id" "$acct")"
    if [[ "$st" == CONNECTED* ]]; then ok "Connected ${acct}"; menu_back  # the list shows it
    else warn "Outlook did not connect ${acct}: ${st:-no answer}"; fi
}

outlook_connect() {  # outlook_connect <account in the list>...: adds one
    local id="$EXISTING_CTID" acct st
    if (( ! $# )); then  # the Microsoft app comes before the first account
        busy "Checking Outlook..."
        st="$(outlook_status "$id" personal)"
        busy_done
        [[ "$st" != NO_APP* ]] || outlook_app "$id" || return 0
    fi
    while true; do
        question acct "Account name (e.g. personal): " || acct=""
        acct="$(printf '%s' "$acct" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
        [[ -n "$acct" ]] || { cancelled; return 0; }
        if [[ ! "$acct" =~ ^[a-z0-9_-]{1,32}$ ]]; then warn "Use lowercase letters, digits, - or _ (e.g. personal)."
        elif [[ " $* " == *" ${acct} "* ]]; then warn "${acct} is already connected"
        else break; fi
    done
    outlook_sign_in "$acct"
}

# Hermes wrote the script, and it has no command to remove an account. So the account's own sign-in file is looked
# for (Outlook in its path, no other word than the name, a sign-in inside), set aside, and deleted only when the
# script then lists every other account and not this one. Anything else puts it back.
outlook_remove() {  # outlook_remove <ctid> <account>: REMOVED, or KEPT with nothing changed
    pct exec "$1" -- docker exec -i -u "$(hermes_uid "$1")" hermes python - /opt/data "$OUTLOOK_PY" "$2" <<'PY_OUTLOOK'
import os, re, shutil, subprocess, sys, tempfile

root, script, name = sys.argv[1:4]
OUTLOOK = {"outlook", "microsoft", "msal", "ms", "graph", "hotmail", "m365"}
PLAIN = OUTLOOK | {"account", "accounts", "auth", "cache", "data", "oauth", "scripts", "secrets", "state", "token", "tokens"}

def run(*args):
    return subprocess.run([sys.executable, script, *args], stdin=subprocess.DEVNULL, capture_output=True,
                          text=True, timeout=60).stdout

def accounts():
    first = [line.replace(",", " ").split()[:1] for line in run("accounts").splitlines()]
    return {w[0] for w in first if w and re.fullmatch(r"[a-z0-9_-]{1,32}", w[0])}

def words(text):
    return [w for w in re.split(r"[^a-z0-9]+", text.lower()) if w]

def sign_ins():
    want = [w for w in words(name) if w not in PLAIN]
    for folder, dirs, files in os.walk(root):
        rel = os.path.relpath(folder, root)
        if rel.count(os.sep) >= 3:
            dirs[:] = []
        for f in files:
            path, stem = os.path.join(folder, f), f.lstrip(".").split(".")[0]
            found = words(f"{rel} {stem}")
            if not want or not OUTLOOK & set(found) or [w for w in found if w not in PLAIN] != want \
                    or f.endswith((".py", ".sh", ".md")) or os.path.islink(path) or not os.path.isfile(path):
                continue
            try:
                with open(path, "rb") as h:
                    if re.search(rb"refresh_?token", h.read(1 << 20), re.I):
                        yield path
            except OSError:
                pass

before, files, gone = accounts(), list(sign_ins()), False
if name in before and files:
    aside, moved = tempfile.mkdtemp(prefix=".outlook-", dir=root), []
    try:
        for n, path in enumerate(files):
            os.rename(path, os.path.join(aside, str(n)))
            moved.append((os.path.join(aside, str(n)), path))
        gone = accounts() == before - {name} and run("status", "--account", name).startswith("NOT_CONNECTED")
    finally:
        if not gone:
            for kept, path in moved:
                os.replace(kept, path)
        shutil.rmtree(aside)
print("REMOVED" if gone else "KEPT")
PY_OUTLOOK
}

outlook_disconnect() {  # outlook_disconnect <account>...
    local acct c out
    (( $# )) || { info "No account to disconnect"; return 0; }
    while true; do
        _MENU_TITLE="Outlook > Disconnect"
        choose_long "$(plural $# account)" "$@"
        [[ "$CHOICE" != Back ]] || return 0
        acct="$CHOICE"
        question c "Disconnect ${acct} from Hermes? [y/N]: " || c=""
        [[ ! "$c" =~ ^[Yy]$ ]] || break
        cancelled  # the list again
    done
    O_FRESH=1
    busy "Disconnecting ${acct}..."
    out="$(outlook_remove "$EXISTING_CTID" "$acct" 2>>"$LOG_FILE" || true)"
    busy_done
    if [[ "$out" == REMOVED ]]; then ok "Disconnected ${acct}"; menu_back  # the list shows it
    else warn "Still connected: ${acct}. Ask Hermes to remove this Outlook account"; menu_pause; fi
}

# --- GitHub (Hermes as a GitHub App) -----------------------------------------
# Hermes works on GitHub as its own app (<name>[bot]) so repo rules can block it
# from main while the owner bypasses them. The app is created from a manifest on
# the script page (GitHub only takes it from a form); the returned code is
# exchanged inside the container, so the private key never touches the host.
# Each account is an app of its own; Hermes works as the one that is on.
GH_APP_PAGE="https://therepos.github.io/proxmox/github-app.html"
GH_HELPER="/opt/data/bin/hermes-github"
GH_HELPER_URL="https://github.com/therepos/proxmox/raw/main/apps/hermes-github.py"

hgh() {  # hgh <ctid> <hermes-github args...>
    local id="$1"; shift
    pct exec "$id" -- docker exec -i -u "$(hermes_uid "$id")" -e HOME=/opt/data/home hermes \
        python "$GH_HELPER" "$@"
}

github_status() { hgh "$1" status "${@:2}" 2>&1 | head -n 1 || true; }  # github_status <ctid> [app]

GH_READY=0
github_ready() {  # running container with the current helper installed, once per run
    local id="$1" src
    (( ! GH_READY )) || return 0
    [[ "$(pct status "$id" 2>/dev/null)" == "status: running" ]] \
        || fail "Container $id is not running. Start it with: pct start $id"
    # The helper is its own file (apps/hermes-github.py) so this script stays under bash's argument size limit.
    src="$(wget -qLO- "${GH_HELPER_URL}?$(date +%s)")" && [[ -n "$src" ]] || fail "Could not download hermes-github.py."
    printf '%s\n' "$src" | pct exec "$id" -- docker exec -i -u "$(hermes_uid "$id")" hermes \
        sh -c "mkdir -p /opt/data/bin && umask 022 && cat > $GH_HELPER && chmod 755 $GH_HELPER" \
        || fail "Could not install the GitHub helper in Hermes."
    GH_READY=1
}

# The accounts, read once per visit; only an action that changes them reads again (sets GH_FRESH).
GH_FRESH=1; GH_ST=""
GH_APPS=(); GH_STATE=(); GH_OWNER=""  # <app>; "on|off ready|empty"; owner of the last one
GH_ON=""; GH_OPEN=""                  # the app that is on; one created but not installed on any repo yet
github_read() {
    local app on state owner out
    GH_APPS=(); GH_STATE=(); GH_OWNER=""; GH_ON=""; GH_OPEN=""
    # An older helper knows one account only: refreshed on the first visit
    out="$(hgh "$1" accounts 2>/dev/null)" || { github_ready "$1"; out="$(hgh "$1" accounts 2>>"$LOG_FILE")" || out=""; }
    while read -r app on state owner; do
        [[ -n "$app" ]] || continue
        GH_APPS+=("$app"); GH_STATE+=("$on $state")
        [[ "$owner" == "-" ]] || GH_OWNER="$owner"
        [[ "$on" != on ]] || GH_ON="$app"
        [[ "$state" != empty ]] || GH_OPEN="$app"
    done <<<"$out"
}

action_github_connect() {  # always another account; one left half done is offered first
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed yet."
    local id="$EXISTING_CTID" st owner code out name c slug=""
    github_ready "$id"
    github_read "$id"

    if [[ -n "$GH_OPEN" ]]; then
        question c "${GH_OPEN}[bot] has no repos yet. Finish it? [Y/n]: " || { cancelled; return 0; }
        [[ "$c" =~ ^[Nn] ]] || slug="$GH_OPEN"
    fi

    if [[ -z "$slug" ]]; then
        question owner "GitHub username of the owner${GH_OWNER:+ [$GH_OWNER]}: " || { cancelled; return 0; }
        owner="${owner:-$GH_OWNER}"; owner="${owner//[^A-Za-z0-9-]/}"
        [[ -n "$owner" ]] || { cancelled; return 0; }
        name="$(hgh "$id" new-name "$owner" 2>>"$LOG_FILE")" || name="${owner}-hermes"
        echo ""
        banner "1. Create the app"
        echo ""
        cont --whole "${GH_APP_PAGE}?owner=${owner}&name=${name}"
        echo ""
        cont "Open the link in a browser signed in to GitHub as ${owner}."
        cont "Click Create on GitHub, then Create GitHub App."
        cont "If the name is taken, change it on GitHub first."
        cont "The page then shows a code. Copy it."
        echo ""
        question code "Paste the code here: " || code=""
        code="${code//[^A-Za-z0-9]/}"
        [[ -n "$code" ]] || { cancelled; return 0; }
        out="$(hgh "$id" manifest "$code" 2>&1)" || { warn "${out##*$'\n'}"; return 0; }
        slug="${out%% *}"
        ok "App created: ${slug}"
    fi
    GH_FRESH=1
    st="$(github_status "$id" "$slug")"

    if [[ "$st" == NOT_INSTALLED* ]]; then
        echo ""
        banner "2. Choose its repositories"
        echo ""
        cont --whole "https://github.com/apps/${slug}/installations/new"
        echo ""
        cont "Pick Only select repositories and add the ones Hermes may work on."
        echo ""
        question c "Press Enter once it is installed: " \
            || { cancelled "${slug}[bot] has no repos yet. Connect finishes it later"; return 0; }
        st="$(github_status "$id" "$slug")"
        [[ "$st" != NOT_INSTALLED* ]] || { warn "${slug}[bot] has no repos yet. Connect finishes it later"; return 0; }
    fi

    [[ "$st" == CONNECTED* ]] || { warn "GitHub did not connect ${slug}[bot]: ${st#*: }"; return 0; }
    hgh "$id" install-gh >>"$LOG_FILE" 2>&1 || fail "Could not install the gh CLI in Hermes. See $LOG_FILE"
    # The first one that works is on at once. A later one stays off, so what Hermes is doing now goes on.
    github_read "$id"
    if [[ "$GH_ON" == "$slug" || " ${GH_STATE[*]} " != *" on ready "* ]]; then
        hgh "$id" use "$slug" >>"$LOG_FILE" 2>&1 || fail "Could not set up git in Hermes. See $LOG_FILE"
    fi
    ok "Connected: ${st#CONNECTED: }"
    menu_stay  # the list shows it
}

action_github_use() {  # action_github_use <app>: Hermes works as this account from now on
    local id="$EXISTING_CTID" out
    [[ "$1" != "$GH_ON" ]] || { cancelled "${1}[bot] is on already"; return 0; }
    github_ready "$id"
    busy "Switching to ${1}[bot]..."
    GH_FRESH=1
    if ! out="$(hgh "$id" use "$1" 2>&1)"; then
        out="${out##*$'\n'}"
        if [[ "$out" == NOT_INSTALLED* ]]; then warn "${1}[bot] has no repos yet. Connect finishes it"
        else warn "${GH_ON}[bot] stays on: ${out#*: }"; fi
    fi
    busy_done
    menu_stay
}

action_github_disconnect() {
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed yet."
    local id="$EXISTING_CTID" c out slug="" app rows=()
    (( ${#GH_APPS[@]} )) || { info "Nothing to disconnect: no account connected"; return 0; }
    for app in "${GH_APPS[@]}"; do
        if [[ "$app" == "$GH_ON" ]]; then rows+=("${app}[bot]|in use"); else rows+=("${app}[bot]"); fi
    done
    while [[ -z "$slug" ]]; do
        if (( ${#rows[@]} == 1 )); then slug="${GH_APPS[0]}"
        else
            banner "GitHub > Disconnect"
            choose_long "Choose the account to remove" "${rows[@]}"
            [[ "$CHOICE" != Back ]] || return 0
            slug="${CHOICE%"[bot]"}"
        fi
        question c "Disconnect ${slug}[bot] from its repos? [y/N]: " || c=""
        [[ "$c" =~ ^[Yy]$ ]] || { cancelled; slug=""; (( ${#rows[@]} > 1 )) || return 0; }
    done
    github_ready "$id"
    GH_FRESH=1
    working "Disconnecting ${slug}[bot]..."
    out="$(hgh "$id" disconnect "$slug" 2>>"$LOG_FILE")" || fail "Could not remove the GitHub App. See $LOG_FILE"
    ok "${slug}[bot] removed from Hermes"
    [[ "$out" != *STILL_INSTALLED* ]] || warn "GitHub did not uninstall it from the repos: delete the app there."
    [[ "$out" != *"NOW "* ]] || info "${out##*NOW }[bot] is on now"
    info "Delete the app itself: https://github.com/settings/apps/${slug}/advanced"
    menu_pause
}

action_github_repair() {  # the helper, gh and the git setup again, for the account that is on
    local id="$EXISTING_CTID"
    (( ${#GH_APPS[@]} )) || { info "Nothing to repair: no account connected"; return 0; }
    working "Reinstalling the GitHub tools..."
    GH_READY=0; github_ready "$id"
    hgh "$id" install-gh again >>"$LOG_FILE" 2>&1 || fail "Could not install the gh CLI in Hermes. See $LOG_FILE"
    hgh "$id" setup-git >>"$LOG_FILE" 2>&1 || fail "Could not set up git in Hermes. See $LOG_FILE"
    GH_FRESH=1
    ok "GitHub tools reinstalled"
}

# --- Consent pages -----------------------------------------------------------
action_consent_pages() {
    # Google requires an external OAuth app in "production" to publish a home
    # page, privacy policy and terms of service on a domain you own. These are
    # static pages; they contain no user data. Served from the Hermes LXC and
    # exposed through an existing Cloudflare Tunnel route.
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed yet. Choose Install."

    local host owner email law
    while true; do
        banner "OAuth consent pages"
        echo ""
        echo "  Publishing the Google Cloud OAuth app stops refresh tokens from"
        echo "  expiring every 7 days. Google requires three public pages first."
        echo "  This serves them from Hermes on port ${PAGES_PORT}."
        echo ""
        menu "Install" "Remove" "Back"
        case "$CHOICE" in
            Back)    return 0 ;;
            Install) ;;
            Remove)
                pct exec "$EXISTING_CTID" -- bash -c "
                    systemctl disable --now hermes-pages >/dev/null 2>&1 || true
                    rm -f /etc/systemd/system/hermes-pages.service
                    rm -rf ${PAGES_DIR}
                    systemctl daemon-reload >/dev/null 2>&1 || true" || true
                ok "Consent pages removed. Delete the Cloudflare route manually if unused."
                menu_pause  # on to the Google screen, which would clear this line
                return 0 ;;
        esac
        question host "Public hostname (e.g. hermes.example.com): " || host=""
        host="${host//[[:space:]]/}"
        [[ -n "$host" ]] || { cancelled; continue; }
        question owner "Owner name shown on the pages [the owner]: " || { cancelled; continue; }
        owner="${owner:-the owner}"
        question email "Contact email: " || email=""
        email="${email//[[:space:]]/}"
        [[ -n "$email" ]] || { cancelled; continue; }
        question law "Governing law / country [Singapore]: " || { cancelled; continue; }
        break
    done
    law="${law:-Singapore}"

    local today; today="$(date +'%-d %B %Y')"

    working "Writing pages into the container..."
    pct exec "$EXISTING_CTID" -- bash -s 2>>"$LOG_FILE" <<EOSH || fail "Could not write the consent pages. See $LOG_FILE"
set -e
command -v python3 >/dev/null 2>&1 || {
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq >/dev/null 2>&1
    apt-get install -y -qq python3 >/dev/null 2>&1
}
mkdir -p ${PAGES_DIR}

cat > ${PAGES_DIR}/index.html <<'HTML'
<!doctype html><meta charset=utf-8><title>Personal Assistant</title>
<meta name=viewport content="width=device-width,initial-scale=1">
<style>body{max-width:680px;margin:40px auto;padding:0 16px;font:16px/1.6 system-ui,sans-serif;color:#222}</style>
<h1>Personal Assistant</h1>
<p>A private, single-user automation tool operated by ${owner}. It connects only to its owner's own Google account &mdash; Gmail, Calendar and Drive &mdash; to organise mail, events and files.</p>
<p>There is no sign-up, no hosted service and no other user. The application runs on hardware controlled by its owner.</p>
<p>Use of information received from Google APIs adheres to the <a href="https://developers.google.com/terms/api-services-user-data-policy">Google API Services User Data Policy</a>, including the Limited Use requirements.</p>
<p>Contact: ${email}</p>
<p><a href="/privacy.html">Privacy Policy</a> &middot; <a href="/terms.html">Terms of Service</a></p>
HTML

cat > ${PAGES_DIR}/privacy.html <<'HTML'
<!doctype html><meta charset=utf-8><title>Privacy Policy</title>
<meta name=viewport content="width=device-width,initial-scale=1">
<style>body{max-width:680px;margin:40px auto;padding:0 16px;font:16px/1.6 system-ui,sans-serif;color:#222}</style>
<h1>Privacy Policy</h1>
<p>Last updated: ${today}</p>
<p>Personal Assistant is operated by ${owner} (${email}) and has exactly one user: its owner. It does not accept registrations.</p>
<h2>Data accessed</h2>
<p>With the owner's explicit Google authorisation, the application may access, in the owner's own account: Gmail messages, labels and settings; Calendar events and availability; Drive files it creates or the owner opens with it; and the account email address.</p>
<h2>How it is used</h2>
<p>Solely to carry out tasks the owner requests, when he requests them. Never for advertising, profiling or resale.</p>
<h2>Storage</h2>
<p>Data is processed in memory and retained only as needed to complete a task. OAuth tokens are stored on the owner's own machine, readable only by his system account. No copy of Google user data is held on any third-party server operated by this application.</p>
<h2>Sharing</h2>
<p>Google user data is never sold, rented or shared. Where an external API is used to process a request, only the minimum content required is sent, and such providers may not use it to train models.</p>
<h2>Limited Use</h2>
<p>This application's use and transfer of information received from Google APIs to any other app adheres to the <a href="https://developers.google.com/terms/api-services-user-data-policy">Google API Services User Data Policy</a>, including the Limited Use requirements.</p>
<h2>Security and revocation</h2>
<p>Access requires the owner's Google credentials and the application's own client secret. Authorisation can be revoked at any time at <a href="https://myaccount.google.com/permissions">myaccount.google.com/permissions</a>, which immediately ends all access.</p>
<h2>Deletion</h2>
<p>Revoking access, or deleting the local token file, removes any further ability to read data. Locally cached data is deleted by removing it from the owner's machine.</p>
<h2>Contact</h2>
<p>${email}</p>
<p><a href="/">Home</a> &middot; <a href="/terms.html">Terms of Service</a></p>
HTML

cat > ${PAGES_DIR}/terms.html <<'HTML'
<!doctype html><meta charset=utf-8><title>Terms of Service</title>
<meta name=viewport content="width=device-width,initial-scale=1">
<style>body{max-width:680px;margin:40px auto;padding:0 16px;font:16px/1.6 system-ui,sans-serif;color:#222}</style>
<h1>Terms of Service</h1>
<p>Last updated: ${today}</p>
<p>Personal Assistant is a private application operated by ${owner} for his own use. It is not a commercial product and is not offered to the public.</p>
<h2>Permitted use</h2>
<p>Only the owner may authorise or operate the application. Any other access is unauthorised.</p>
<h2>Google services</h2>
<p>The application accesses Google services using the owner's own authorisation and complies with the Google API Services User Data Policy. Data handling is described in the <a href="/privacy.html">Privacy Policy</a>.</p>
<h2>No warranty</h2>
<p>Provided "as is", without warranty of any kind. It may be modified or discontinued at any time.</p>
<h2>Liability</h2>
<p>To the maximum extent permitted by law, the operator is not liable for any loss or damage arising from use of the application.</p>
<h2>Termination</h2>
<p>Authorisation may be revoked at any time at <a href="https://myaccount.google.com/permissions">myaccount.google.com/permissions</a>.</p>
<h2>Governing law</h2>
<p>These terms are governed by the laws of ${law}.</p>
<h2>Contact</h2>
<p>${email}</p>
<p><a href="/">Home</a> &middot; <a href="/privacy.html">Privacy Policy</a></p>
HTML

cat > /etc/systemd/system/hermes-pages.service <<'UNIT'
[Unit]
Description=Hermes OAuth consent pages
After=network-online.target

[Service]
ExecStart=/usr/bin/python3 -m http.server ${PAGES_PORT} --bind 0.0.0.0 --directory ${PAGES_DIR}
Restart=always

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable --now hermes-pages >/dev/null 2>&1
EOSH

    sleep 2
    local ip; ip="$(ct_ip "$EXISTING_CTID")"
    if pct exec "$EXISTING_CTID" -- systemctl is-active --quiet hermes-pages; then
        ok "Pages are being served on port ${PAGES_PORT}."
    else
        warn "The page server did not start. Check:"
        cont --whole "pct exec $EXISTING_CTID -- journalctl -u hermes-pages -n 30"
    fi

    echo ""
    banner "Next steps (done in a browser)"
    echo ""
    echo "  1. Cloudflare Tunnel route  ->  http://${ip:-<container-ip>}:${PAGES_PORT}"
    echo "     published as:            https://${host}"
    echo ""
    echo "  2. Verify the domain in Google Search Console (DNS TXT record)."
    echo ""
    echo "  3. Google Cloud -> Google Auth Platform -> Branding:"
    echo "       Home page       https://${host}/"
    echo "       Privacy policy  https://${host}/privacy.html"
    echo "       Terms           https://${host}/terms.html"
    echo "       Authorised domain: the root domain of ${host}"
    echo ""
    echo "  4. Audience -> Publish app, then sign in again (Connector > Google > the account)."
    echo ""
    echo "  Note: the container uses DHCP, so if its IP changes,"
    echo "  update the Cloudflare route."
    echo ""
    menu_pause
}

# --- Menus -------------------------------------------------------------------
google_disconnect() {
    local name label c out
    local -a in=()
    for name in "${G_NAMES[@]}"; do [[ "${G_STATE[$name]}" == NOT_CONNECTED* ]] || in+=("$(google_label "$name")"); done
    (( ${#in[@]} )) || { info "No account to disconnect"; return 0; }
    while true; do
        _MENU_TITLE="Google > Disconnect"
        choose_long "$(plural "${#in[@]}" account)" "${in[@]}"
        [[ "$CHOICE" != Back ]] || return 0
        label="$CHOICE"; name="$(google_name "$label")"
        if [[ "$name" == "$OWN" ]]; then google_disconnect_own
        else
            question c "Disconnect ${label} from Hermes? [y/N]: " || c=""
            if [[ ! "$c" =~ ^[Yy]$ ]]; then cancelled
            elif out="$(hgo "$EXISTING_CTID" remove --account "$name" --yes 2>&1)"; then
                G_FRESH=1
                ok "Disconnected ${label}. Their mail is untouched."
                cont "${label} can also remove Hermes at myaccount.google.com/permissions."
            else
                G_FRESH=1
                warn "Could not disconnect ${label}. The sign-in may still be there."
                out="$(tail -n 1 <<<"$out")"; [[ -z "$out" ]] || cont "${out#ERROR }"
            fi
        fi
        (( _CANCELLED )) || { menu_pause; return 0; }  # a cancelled one shows the list again
    done
}

# The owner's own sign-in (google-workspace skill): revoked at Google when it answers, then the token deleted.
# The Google app and the sorting rules stay, so signing in again brings everything back.
google_disconnect_own() {
    local id="$EXISTING_CTID" c
    warn "Hermes loses the owner's Gmail sorting, Calendar, Tasks and Drive"
    question c "Disconnect owner? Type yes: " || c=""
    [[ "${c,,}" == yes ]] || { cancelled; return 0; }
    G_FRESH=1
    gsetup "$id" --revoke >/dev/null 2>&1 || true
    pct exec "$id" -- rm -f "${DATA_DIR}/data/google_token.json" 2>>"$LOG_FILE" \
        || fail "Could not delete google_token.json."
    if [[ "$(google_status "$id")" == AUTHENTICATED* ]]; then warn "Still signed in. Check Connector > Google > Status."
    else ok "Disconnected owner. Mail and sorting rules are untouched."; fi
    cont "Also remove Hermes at myaccount.google.com/permissions."
}

# What Google adds to Hermes: the chat commands (plugins) and the skills.
GO_CMDS="gc gcal gt menu"
GO_FRESH=0    # 1 once the Google tools were installed in this run
GO_RESTART="/run/hermes-google-restart"  # there while Hermes still has to load changed commands or skills
GO_SKILLS="gmail-accounts google-calendar google-contacts google-tasks-add"

# One line per installed item with a checksum of its files: "cmd /gc <sum>", "skill google-calendar <sum>".
google_installed() {  # google_installed <ctid>
    pct exec "$1" -- sh -c "d=${DATA_DIR}/data
        for c in $GO_CMDS; do [ -f \$d/plugins/\$c/__init__.py ] \
            && echo cmd /\$c \$(find \$d/plugins/\$c -maxdepth 1 -type f | sort | xargs cat | md5sum | cut -c1-32); done
        for k in $GO_SKILLS; do [ -f \$d/skills/productivity/\$k/SKILL.md ] \
            && echo skill \$k \$(find \$d/skills/productivity/\$k -type f | sort | xargs cat | md5sum | cut -c1-32); done
        true" 2>/dev/null || true
}

plural() { if (( $1 == 1 )); then echo "1 $2"; else echo "$1 ${2}s"; fi; }  # plural <n> <word>

# 0 when a part of the Google tools is missing: never installed, or deleted since.
google_tools_missing() {  # google_tools_missing <ctid>
    pct exec "$1" -- sh -c "d=${DATA_DIR}/data
        for t in $GO_TOOLS; do [ -f \$d/bin/\$t ] || exit 0; done
        for c in $GO_CMDS; do [ -f \$d/plugins/\$c/__init__.py ] || exit 0; done
        exit 1" 2>/dev/null
}

# Install the latest Google tools; restart Hermes when commands or skills changed, so it loads them.
google_update_tools() {  # google_update_tools <ctid> [quiet]; quiet: no line when nothing changed
    # In a longer job (Update) each step leaves its own line and nothing else shows.
    local id="$1" quiet="${2:-}" before after kind n lines=1 job="${STEPS_OF:-}"
    [[ -z "$job" ]] || lines=2
    local -a changed=()
    before="$(google_installed "$id")"
    steps 0 "$LOG_FILE.steps"
    STEP_QUIET=$lines step "Updating commands and skills" google_helper_ready "$id" || { G_FRESH=1; return 1; }
    GO_FRESH=1
    after="$(google_installed "$id")"
    for kind in cmd skill; do
        [[ "$(grep "^$kind " <<<"$after" || true)" != "$(grep "^$kind " <<<"$before" || true)" ]] || continue
        n="$(grep -c "^$kind " <<<"$after" || true)"
        if [[ "$kind" == cmd ]]; then changed+=("$(plural "$n" command)"); else changed+=("$(plural "$n" "Google skill")"); fi
    done
    if (( ${#changed[@]} )); then
        [[ -n "$job" ]] || ok "Updated: ${changed[0]}${changed[1]:+, ${changed[1]}}"
        touch "$GO_RESTART"; G_FRESH=1
    elif [[ ! -f "$GO_RESTART" ]]; then
        if [[ -n "$job" ]]; then step_skip "Restarting Hermes"
        elif [[ -z "$quiet" ]]; then ok "Up to date"; fi
        return 0
    fi
    if STEP_QUIET=$lines step "Restarting Hermes" hermes_restart "$id"; then
        rm -f "$GO_RESTART"
        [[ -n "$job" ]] || ok "Hermes restarted"
    else
        warn "Hermes did not restart. Update tries again"
    fi
}

# Opening Google: install the tools only when a part is missing; put back what a rebuilt container loses.
google_open() {  # google_open <ctid>
    local id="$1"
    if pct exec "$id" -- test -f "${DATA_DIR}/data/google_client_secret.json" 2>/dev/null; then
        if google_tools_missing "$id"; then google_update_tools "$id" quiet || true; fi
        # The commands' help links to the readme; older installs get link cards off once.
        pct exec "$id" -- test -f "$LINK_CARDS_MARK" 2>/dev/null || link_cards_off "$id"
    fi
    # A recreated container loses the pip-installed Google libraries; put them back before checking.
    busy "Checking Google..."; G_ST="$(google_status "$id")"; busy_done
    [[ "$G_ST" == *AUTHENTICATED* ]] || { google_deps "$id" >/dev/null 2>&1 || true; G_ST=""; }
}

# Status: a check for the commands, the skills and the accounts, each with its items under it.
google_status_screen() {  # google_status_screen <name>...
    local id="$EXISTING_CTID" items name line kind title want bad w=0 i=1 pass=0 failed=0
    local -a rows=() fix=()
    busy "Checking Google..."
    items="$(google_installed "$id")"
    for name in "$@"; do
        line="$(hgo "$id" status --account "$name" 2>/dev/null | head -n 1 || true)"
        # the skill that Calendar, Tasks and Drive use has the last word on the owner's sign-in
        [[ "$name" != "$OWN" || "$line" != CONNECTED* || "${G_STATE[$OWN]}" == CONNECTED* ]] || line="${G_STATE[$OWN]}"
        name="$(google_label "$name")"; (( ${#name} <= w )) || w=${#name}
        rows+=("${name}|${line}")
    done
    busy_done
    if [[ -z "$items" ]] && (( ! $# )); then info "Google is not set up. Connect does that"; return 0; fi
    for kind in cmd skill; do
        if [[ "$kind" == cmd ]]; then title="Commands"; want="$(printf '/%s ' $GO_CMDS)"; else title="Skills"; want="$GO_SKILLS"; fi
        bad=0
        for name in $want; do grep -q "^$kind $name " <<<"$items" || bad=1; done
        if (( bad )); then google_check FAIL "${title}:"; failed=$((failed + 1)); fix+=("${title}: choose Update on the main menu.")
        else google_check OK "${title}:"; pass=$((pass + 1)); fi
        for name in $want; do
            if grep -q "^$kind $name " <<<"$items"; then cont "  ${name}"; else cont "  $(printf '%-16s  missing' "$name")"; fi
        done
    done
    if (( ! $# )); then info "Accounts: none connected"
    else
        bad=0
        for line in "${rows[@]}"; do [[ "${line#*|}" == CONNECTED* ]] || bad=1; done
        if (( bad )); then google_check FAIL "Accounts:"; failed=$((failed + 1))
        else google_check OK "Accounts:"; pass=$((pass + 1)); fi
        for line in "${rows[@]}"; do
            name="${line%%|*}"; line="${line#*|}"
            case "$line" in
                CONNECTED*) line="${line#CONNECTED}"; line="${line# }" ;;
                *"could not reach Google"*) line="could not reach Google"; fix+=("${name}: try Status again later.") ;;
                EXPIRED*) line="sign-in expired"; fix+=("${name}: choose it on the Google screen to sign in again.") ;;
                APP_DEAD*) line="sign-in needed"; fix+=("${name}: choose it on the Google screen; the Google app changed.") ;;
                *) line="${line#ERROR }"; line="${line:-no answer}"; fix+=("${name}: choose it on the Google screen to sign in again.") ;;
            esac
            cont "  $(printf '%-*s  %s' "$w" "$name" "$line")"
        done
    fi
    line=""; (( ! pass )) || line="${pass} passed"
    (( ! failed )) || line+="${line:+, }${failed} failed"
    echo ""; cont "$line"
    (( ${#fix[@]} )) || return 0
    echo ""; cont "To fix:"
    for line in "${fix[@]}"; do cont "  $i. $line"; i=$((i + 1)); done
}
# A check's line, on the same side of the output as its items (warn and fail go to the other one)
google_check() { if [[ "$1" == OK ]]; then ok "$2"; else _put "$_CE" FAIL "$2"; fi; }

hermes_restart() {  # hermes_restart <ctid>; 0 once Hermes is up again
    pct exec "$1" -- docker restart hermes >/dev/null && sleep 15 \
        && pct exec "$1" -- docker ps --filter name=hermes --format '{{.Status}}' | grep '^Up' >/dev/null
}

# The screen reads Hermes and Google once per visit; only an action that changes them reads again (sets G_FRESH).
G_ST=""; G_FRESH=1
google_menu() {
    local first=1 items="" nc=0 ns=0 name n=0
    local -a saved=()
    A_PAGE=0
    while true; do
        banner "Google"
        if (( first )); then first=0; google_open "$EXISTING_CTID"; fi
        if (( G_FRESH )); then
            G_FRESH=0; saved=(); n=0
            busy "Checking Google..."
            items="$(google_installed "$EXISTING_CTID")"
            nc="$(grep -c '^cmd ' <<<"$items" || true)"; ns="$(grep -c '^skill ' <<<"$items" || true)"
            google_read "$EXISTING_CTID"
            for name in "${G_NAMES[@]}"; do
                [[ "${G_STATE[$name]}" == NOT_CONNECTED* ]] || saved+=("$name")
                [[ "${G_STATE[$name]}" != CONNECTED* ]] || n=$((n + 1))
            done
            busy_done
        fi
        if (( nc + ns )); then ok "Commands: ${nc}"; ok "Google skills: ${ns}"; fi
        if [[ "${G_STATE[*]}" == *APP_DEAD* ]]; then
            warn "Google app was deleted or its secret changed: choose an account"
        elif (( n )); then ok "Connected: $(plural "$n" account)"
        elif (( ${#saved[@]} )); then warn "No account is signed in"
        else info "Not connected. For the owner's Gmail and Calendar, and others' Gmail"; fi
        google_rows
        account_rows 6 "${G_ROWS[@]}"  # 4 options, and 2 lines more above them than other screens
        menu "Connect" "Disconnect" "Status" "Consent pages" "--|${A_HEAD}" "${A_ROWS[@]}" "Back"
        case "$CHOICE" in
            Connect)         google_connect ;;
            Disconnect)      google_disconnect ;;
            Status)          google_status_screen "${saved[@]}" ;;
            "Consent pages") action_consent_pages ;;
            More)            A_PAGE=$((A_PAGE + 1)); menu_back ;;
            Back)            account_back ;;
            *)               google_again "$(google_name "$CHOICE")" ;;
        esac
    done
}

# The accounts under a screen's fixed options, as letters: a page at a time when the window is too low for all.
A_ROWS=(); A_HEAD=""; A_PAGE=0
account_rows() {  # account_rows <number of fixed options> <row>...; fills A_HEAD and A_ROWS
    local per pages
    per=$(menu_per $(( $1 + 6 ))); shift  # More, Back and the heading take 6
    pages=$(( ($# + per - 1) / per )); (( A_PAGE < pages )) || A_PAGE=$(( pages ? pages - 1 : 0 ))
    if (( pages > 1 )); then
        A_HEAD="Accounts, page $((A_PAGE + 1)) of ${pages}"; A_ROWS=("${@:A_PAGE*per+1:per}")
        (( A_PAGE + 1 == pages )) || A_ROWS+=("More")
    else A_HEAD="Accounts"; A_ROWS=("$@"); fi
}
account_back() {  # the page before, or setup-hermes.sh's menu
    (( A_PAGE && ! _MENU_HOME )) || menu_leave
    A_PAGE=$((A_PAGE - 1))
}

# The screen reads the accounts once per visit, and again only after an action that can change them (O_FRESH).
O_FRESH=1
outlook_menu() {
    local ready=0
    local -a accts=()
    A_PAGE=0
    while true; do
        banner "Outlook"
        if (( O_FRESH )); then
            O_FRESH=0; ready=0; accts=()
            busy "Checking Outlook..."
            if outlook_ready "$EXISTING_CTID"; then ready=1; mapfile -t accts < <(outlook_accounts "$EXISTING_CTID"); fi
            busy_done
        fi
        if (( ! ready )); then info "Not set up in this Hermes"
        elif (( ${#accts[@]} )); then ok "Connected: $(plural "${#accts[@]}" account)"
        else info "Not connected. Hermes can read and send Outlook mail for anyone added"; fi
        account_rows 2 "${accts[@]}"
        menu "Connect" "Disconnect" "--|${A_HEAD}" "${A_ROWS[@]}" "Back"
        case "$CHOICE" in
            Connect)
                if (( ! ready )); then outlook_check "$EXISTING_CTID" || { O_FRESH=1; continue; }; fi
                outlook_connect "${accts[@]}" ;;
            Disconnect) outlook_disconnect "${accts[@]}" ;;
            More)       A_PAGE=$((A_PAGE + 1)); menu_back ;;
            Back)       account_back ;;
            *)          outlook_sign_in "$CHOICE" ;;
        esac
    done
}

github_menu() {
    local i rows=()
    while true; do
        banner "GitHub"
        if (( GH_FRESH )); then
            GH_FRESH=0; GH_ST=""; rows=()
            busy "Checking GitHub..."
            if [[ "$(pct status "$EXISTING_CTID" 2>/dev/null)" != "status: running" ]]; then GH_ST="STOPPED"
            elif pct exec "$EXISTING_CTID" -- docker exec hermes test -f "$GH_HELPER" 2>/dev/null; then
                github_read "$EXISTING_CTID"
                (( ! ${#GH_APPS[@]} )) || GH_ST="$(github_status "$EXISTING_CTID")"
            fi
            busy_done
            for i in "${!GH_APPS[@]}"; do
                rows+=("${GH_APPS[i]}[bot]|[${GH_STATE[i]% *}]")
                [[ "${GH_STATE[i]}" != *empty ]] || rows[i]+="  no repos yet"
            done
        fi
        case "$GH_ST" in
            CONNECTED*) ok "${GH_ST#CONNECTED: }" ;;
            "")         info "Not connected" ;;
            STOPPED)    warn "Hermes is not running" ;;
            ERROR*)     warn "${GH_ON}[bot]: ${GH_ST#*: }" ;;
            *)          info "${GH_ST#*: }" ;;
        esac
        menu "Connect" "Disconnect" "Repair" "--|Accounts" "${rows[@]}" "Back"
        case "$CHOICE" in
            Connect)    action_github_connect ;;
            Disconnect) action_github_disconnect ;;
            Repair)     action_github_repair ;;
            Back)       menu_leave ;;  # setup-hermes.sh shows its menu again
            *)          action_github_use "${CHOICE%"[bot]"}" ;;
        esac
    done
}

# --- State, for setup-hermes.sh > Status -------------------------------------
# hermes-accounts.sh state: "google|<name>|<state>", "outlook|<name>|<state>" and "github|<app>|<state>|<repos>", one
# line per account and none for a service without one (GitHub: only the account that is on), then "done".
# <state>: CONNECTED, EXPIRED, NOT_CONNECTED, APP_DEAD, NO_CLIENT, NO_APP, NOT_INSTALLED, REFUSED, or ERROR when it
# cannot be asked. Changes nothing, and never waits long for a service that does not answer.
accounts_state() {
    local id="$1" have dir
    pct() { timeout -k 5 45 pct "$@"; }
    have="$(pct exec "$id" -- sh -c "cd ${DATA_DIR}/data && ls google_token.json google_accounts/*.json \
        secrets/github_app.json secrets/github_app-*.json scripts/outlook_auth.py" 2>/dev/null || true)"
    dir="$(mktemp -d)"
    if grep -q '^google_' <<<"$have"; then google_state "$id" "$have" >"$dir/1" & fi
    if grep -q '^scripts/' <<<"$have"; then outlook_state "$id" >"$dir/2" & fi
    if grep -q '^secrets/' <<<"$have"; then github_state "$id" >"$dir/3" & fi
    wait
    cat "$dir"/[123] 2>/dev/null || true
    rm -rf "$dir"
    echo "done"
}

google_state() {  # google_state <ctid> <sign-in files>
    local out own name st
    out="$(google_app_check "$1" | while read -r name st _; do echo "google|$(google_label "$name")|${st}"; done)"
    if [[ -n "$out" ]]; then echo "$out"; return 0; fi
    # An install whose Google tools are older, or missing: only the owner's own sign-in can be asked about
    grep -qx google_token.json <<<"$2" || { echo "google||ERROR"; return 0; }
    own="$(google_status "$1")"
    case "$own" in
        AUTHENTICATED*) own=CONNECTED ;; NOT_AUTHENTICATED*) own=EXPIRED ;; *) own=ERROR ;;
    esac
    echo "google|$(google_label "$OWN")|${own}"
}

# One at a time: Hermes wrote the script, and two sign-ins renewed at once could overwrite a file they share.
outlook_state() {
    local out rc=0 a st
    out="$(oauth "$1" accounts 2>/dev/null)" || rc=$?
    if (( rc )) && [[ -z "$out" ]]; then echo "outlook||ERROR"; return 0; fi
    while read -r a; do
        st="$(outlook_status "$1" "$a" </dev/null)"
        case "$st" in
            CONNECTED*) st=CONNECTED ;; NOT_CONNECTED*) st=NOT_CONNECTED ;; NO_APP*) st=NO_APP ;; *) st=ERROR ;;
        esac
        echo "outlook|${a}|${st}"
    done < <(outlook_names <<<"$out")
}

github_state() {
    local st on="" n=""
    st="$(github_status "$1")"
    case "$st" in
        CONNECTED*)     n="${st##*, }"; st=CONNECTED ;;
        NOT_INSTALLED*) st=NOT_INSTALLED ;;
        NO_APP*)        return 0 ;;
        "ERROR: GitHub returned 401"|"ERROR: GitHub returned 404") st=REFUSED ;;  # key no longer valid, or app deleted
        *)              st=ERROR ;;
    esac
    # Its name only where there are others: an older helper knows one account and no "accounts"
    [[ "$st" == CONNECTED ]] || on="$(hgh "$1" accounts 2>/dev/null </dev/null | awk '$2 == "on" {a = $1} END {if (NR > 1) print a}' || true)"
    echo "github|${on}|${st}|${n}"
}

# --- Main --------------------------------------------------------------------
[[ -n "$EXISTING_CTID" ]] || fail "Run setup-hermes.sh and choose Connector."
HUID="$(pct exec "$EXISTING_CTID" -- stat -L -c %u "${DATA_DIR}/data" 2>/dev/null || true)"
[[ "$HUID" =~ ^[1-9][0-9]*$ ]] || HUID=""
case "${1:-}" in
    google)        google_menu ;;
    outlook)       outlook_menu ;;
    github)        github_menu ;;
    google-update) google_update_tools "$EXISTING_CTID" ;;
    state)         accounts_state "$EXISTING_CTID" ;;
    *)             fail "Usage: hermes-accounts.sh google|outlook|github|google-update|state" ;;
esac
