#!/usr/bin/env bash
# bash <(wget -qLO- https://github.com/therepos/proxmox/raw/main/apps/setup-firefly3.sh?$(date +%s))
# Name: Firefly III
# Purpose: Firefly III with automatic bank statement import, on the Docker VM
# =============================================================================
# Usage:
#   setup-firefly3.sh           menu
#   setup-firefly3.sh install   install, or start an existing install again
#   setup-firefly3.sh status    run the checks
#   setup-firefly3.sh update    newest Firefly and import, data and settings kept
#   setup-firefly3.sh import    import the statements folder now
#
# Config (env): FIREFLY_DATA_DIR (default: /mnt/sec/apps/firefly3).
# =============================================================================
SCRIPT_VERSION="2027.01.02.8"

set -euo pipefail

SCRIPT_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-firefly3.sh"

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
  # Ctrl+C is for the script alone: without tee it would end at its next word, with nothing said and no clean-up
  # (-i: the tee of Ubuntu 26 takes the signal back otherwise)
  exec > >(trap '' INT; tee -i >(sed -u 's/\x1b\[[0-9;?]*[A-Za-z]//g; s/\r*$//; s/.*\r//' >>"$1")) 2>&1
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
# A status line whose result is a list: listed <ok|info|warn|fail> "Skills:" 9 "${items[@]}". The first item stands
# beside the heading, the rest under it; 9 is the longest heading on the screen, so all items start in one column.
listed() {
  local tag=' OK ' c="$_CK" head in out
  case "$1" in info) tag=INFO; c="$_CI" ;; warn) tag=WARN; c="$_CW"; _WARNED=1 ;; fail) tag=FAIL; c="$_CE" ;; esac
  busy_done
  printf -v head '%-*s ' "$3" "$2"; printf -v in '%*s' "${#head}" ''
  out="$(_wrap "$in${4:-none}")"
  printf '%s[%s]%s %s%s\n' "$c" "$tag" "$_C0" "$head" "${out:${#in}}"
  shift $(( $# < 4 ? $# : 4 ))
  for out in "$@"; do cont "$in$out"; done
}
# _TOP: where the titles of this script start. Its own name, set under the blocks (: "${_TOP:=Hermes}"), or the path of
# the screen it was started from (MENU_FROM). Every title is the whole path: banner "$_TOP > Settings". The title that
# is the name alone is the main menu's, and shows SCRIPT_VERSION.
_TOP="${MENU_FROM:-}"
_banner() {
  local v='' t="$*" first rest
  [[ -z "${SCRIPT_VERSION:-}" || "$t" != "$_TOP" || "$t" == *" > "* ]] || v="  ${_C0}${_CD}v$SCRIPT_VERSION"
  _screen
  # Too long for the screen: the steps after the first go, then the end
  first="${t%% > *}"; rest="${t#* > }"
  while (( ${#t} > _COLS - 2 )) && [[ "$rest" == *" > "* ]]; do rest="${rest#* > }"; t="$first > ... > $rest"; done
  (( ${#t} <= _COLS - 2 )) || t="${t:0:_COLS-5}..."
  printf '\n%s%s%s\n%s  %s%s%s\n%s%s%s\n' "$_CB" "$_RULE" "$_C0" "$_CT" "$t" "$v" "$_C0" "$_CB" "$_RULE" "$_C0"
}
# With the menu block, a banner after a result first waits for Back/Exit, then starts a clean screen.
# Without it, the title of the menu choice that started this script is on the screen already, and not drawn again.
_SHOWN="${MENU_FROM:-}"
banner() {
  busy_done
  if declare -F _menu_banner >/dev/null; then _menu_banner "$*"; return; fi
  [[ "$*" == "$_SHOWN" ]] || _banner "$*"
  _SHOWN="$*"
}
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
: "${_TOP:=Firefly III}"

# >>> menu
declare -gA _MENU_LAST=() _MENU_ANCHOR=()
_MENU_TITLE=""; _MENU_FROM=""; _MENU_PENDING=0; _MENU_BACK=0; _MENU_FIRST=0; _MENU_ROW=""; _ROW=""
_MENU_KEYS="123456789abcdefghijklmnopqrstuvwxyz"; _MENU_LINES=0; MENU_RANGE=(); _MENU_STTY=""; _MENU_INT=""; _MENU_RAW=0; _MENU_SIG=0; _MENU_ENT=0; _MENU_VIA=""
_MENU_CHILD=0
# A script run right after a menu choice continues that screen: the caller passes MENU_ROW="$_MENU_ROW" and
# MENU_FROM="$_MENU_TITLE", so the first banner here replaces the "Title > Choice" banner.
if [[ -n "${MENU_ROW:-}" ]]; then _MENU_PENDING=1; _MENU_FIRST=1; _MENU_ROW="$MENU_ROW"; _MENU_FROM="${MENU_FROM:-}"; _MENU_FROM="${_MENU_FROM% > *}"; fi
if [[ -n "${MENU_FROM+x}" ]]; then _MENU_CHILD=1; _MENU_TITLE="$MENU_FROM"; fi
unset MENU_ROW MENU_FROM
# 0: leave the script, and the caller too when it started this one from a menu
_menu_quit() { if (( _MENU_CHILD )); then exit 22; fi; exit 0; }
# A supporting script's Back from its own first menu
menu_leave() { exit 20; }
# After a supporting script's Back (exit 20), return to the caller's menu as a Back choice would: no stop first.
menu_back() { _MENU_PENDING=0; _MENU_BACK=1; }
# After an on/off row flipped: the same menu again at once, its row shows the result; a warning keeps the stop.
menu_stay() { (( _WARNED )) || menu_back; }
# The user cancelled or kept the value: says so (seen when run without a menu) and shows the menu again at once.
_CANCELLED=0
# shellcheck disable=SC2120  # the text is optional
cancelled() { info "${1:-Nothing changed}"; _CANCELLED=1; menu_back; }
# menu_sub <exit code of a supporting script started from a menu>: 20 Back, 22 the 0 key and 130 Ctrl+C (exit here
# too); returns 1 for any other code, which the caller handles.
menu_sub() {
  case "$1" in
    20) menu_back ;;
    22) _menu_quit ;;
    130) exit 130 ;;          # Ctrl+C there ends this script too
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
# After an action's output, when the next screen has another title: Back/Exit first, then a clean screen.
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
  local _rc _bad=0
  if [[ -n "$_MENU_TYPED" ]]; then _k="${_MENU_TYPED:0:1}"; _MENU_TYPED="${_MENU_TYPED:1}"; return 0; fi
  # A short timeout lets a Ctrl+C (flag set by the trap) end the menu: read itself carries on after a trap.
  # A read that fails is tried again, for 2 seconds; then the terminal is gone.
  while true; do
    _k=""                     # the last key stays in it when the terminal is gone and nothing is read
    { IFS= read -rsn1 -t 0.2 _k </dev/tty; } 2>/dev/null && break
    _rc=$?
    (( ! _MENU_SIG )) || _menu_echo_on
    [[ -z "$_k" ]] || break   # a key that came just as the timeout ran out
    if (( _rc > 128 )); then _bad=0; continue; fi
    _bad=$((_bad + 1)); (( _bad < 20 )) || { _menu_echo_on; exit 0; }
    sleep 0.1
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
# Key shown for row <i> (set by menu in _MENU_GL): Esc for Back and > for More (also picked by Left and Right); the
# other rows are keyed 1, 2, 3 ... skipping them
# _MENU_HD: the first row under a heading ("--|Models"), 0 without one; those rows are keyed a, b, c ...
_MENU_GL=(); _MENU_HD=0; _MENU_HT=""; _MENU_AT=(); _MENU_RN=(); MENU_EDITED=0; MENU_VALUE=""
_menu_glyph() { printf '%s' "${_MENU_GL[$1]}"; }
# Drop an Enter typed out of habit so it does not reach the next prompt
# Rows that lead straight to another menu do not wait: that menu ignores an Enter until _MENU_T instead
_MENU_T=0; _MENU_TYPED=""
_menu_now() { local _n="${EPOCHREALTIME:-0}"; printf -v "$1" '%s' "${_n/[.,]/}"; }
_menu_late() { local t; [[ -z "$1" ]] && (( _MENU_T )) || return 1; _menu_now t; (( t < _MENU_T )); }
_menu_drain() { local _r; sleep 0.3; while IFS= read -rsn1 -t 0.01 _r </dev/tty; do :; done; return 0; }
_menu_footer() {
  local k
  _menu_echo_off
  _MENU_TYPED=""
  # Keys pressed while the result was coming would skip it
  while IFS= read -rsn1 -t 0.01 k </dev/tty; do :; done
  printf '%s%s%s\n' "$_CD" "${_RULE//=/-}" "$_C0"
  # The same rows as every result: Back (picked by Enter), Exit
  if [[ -n "$_MK" ]]; then k=''; else k='> '; fi
  printf '%s%s %sBack%s\n' "$k" "$(_menu_key Esc)" "$_CD" "$_C0"
  printf '%s%s %sExit%s\n\n' "$_ML" "$(_menu_key 0 "$_MX")" "$_CD" "$_C0"
  printf '  %sChoose 0 [Esc]:%s ' "$_CH" "$_C0"
  while true; do
    _menu_read k
    ! _menu_late "$k" || continue
    case "$k" in
      0) echo 0; _menu_echo_on; _menu_quit ;;
      1|""|ESC|LEFT|"<") echo Esc; _menu_now _MENU_T; _MENU_T=$((_MENU_T + 300000)); _menu_echo_on; return 0 ;;
    esac
  done
}
# Banner of a menu screen: after a choice's output, wait for Back/Exit before the clean screen.
# An action's first banner replaces the "Title > Choice" banner when at most two lines (spacing)
# came after it, so a screen never shows two titles; later banners in an action are headings.
_menu_banner() {
  local printed=1 first="$_MENU_FIRST" old="$_MENU_TITLE"
  _MENU_FIRST=0
  if (( _MENU_PENDING )); then
    _menu_row
    [[ -n "$_ROW" && "$_ROW" == "$_MENU_ROW" ]] && printed=0
    if [[ "$1" == "$_MENU_FROM" ]]; then
      (( printed )) && _menu_footer
      _MENU_PENDING=0; old=""; _menu_clear
    elif (( ! printed )) || { (( first )) && [[ -n "$_ROW" && -n "$_MENU_ROW" ]] && (( _ROW - _MENU_ROW <= 2 )); }; then
      printed=0; old=""; _menu_clear
    fi
  elif (( _MENU_BACK )); then
    _MENU_BACK=0; old=""; _menu_clear
  fi
  # The same title again with lines under it that stay (a check before it): one is enough
  [[ -n "$old" && "$1" == "$old" ]] || _banner "$1"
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
    elif (( gap )) && [[ "$name" == Back || "$name" == More ]]; then   # a line, so they are not part of that list
      printf '%s%s%s%s\n' "$_CD" "${_RULE//=/-}" "$_C0" "$eol"; _MENU_LINES=$((_MENU_LINES + 1)); gap=0
    fi
    lead="$_ML"; kc="$_MX"; nc="$_CH"; [[ "$name" == Back || "$name" == More ]] && nc="$_CD"
    _MENU_AT[i]=$_MENU_LINES
    [[ "$name" != Back || -n "$_MK" ]] || lead=''   # [Esc] is as wide as the others with their indent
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
  n=$#
  _MENU_GL=()
  local title="$_MENU_TITLE" keys="$_MENU_KEYS" key="${_MENU_TITLE:-.}" last alast
  last="${_MENU_LAST[$key]:-}"; alast="${_MENU_ANCHOR[$key]:-}"
  { true </dev/tty; } 2>/dev/null || { warn "No terminal for the menu."; exit 0; }
  (( n <= ${#keys} && _MENU_HD <= 10 && (! _MENU_HD || ${#_mr[@]} - _MENU_HD < 26) )) || { warn "Too many options for one-key choice."; exit 1; }
  _MENU_PENDING=0; _MENU_BACK=0
  for o in "$@"; do
    i=$((i + 1)); o="${o%%|*}"; (( ${#o} > w )) && w=${#o}
    (( i != _MENU_HD )) || m=9   # letters from here
    case "$o" in Back) _MENU_GL[i]=Esc ;; More) _MENU_GL[i]='>' ;; *) m=$((m + 1)); _MENU_GL[i]="${keys:m-1:1}" ;; esac
    [[ -n "$last" && "$o" == "$last" ]] && cur=$i
    [[ -n "$alast" && "$o" == "$alast" ]] && anc=$i
    [[ -n "${MENU_DEFAULT:-}" && "$o" == "$MENU_DEFAULT" ]] && dflt=$i
  done
  MENU_DEFAULT=""; MENU_MULTI=""; MENU_QUICK=""
  # A range picked last time stays highlighted when the caller shows the menu again
  [[ -n "$multi" ]] && (( cur && anc != cur )) || anc=0
  # A checklist starts on its first item, so Space works at once; Enter there is MENU_DEFAULT, never the highlight
  (( cur || ! dflt )) || cur=$(( _MENU_HD ? _MENU_HD : 1 ))
  # The range leaves out Back and More (shown as Esc and >)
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
      LEFT|"<"|ESC|RIGHT|">")               # Esc, Left and < pick Back, Right and > More
        o=Back; [[ "$k" == RIGHT || "$k" == ">" ]] && o=More
        for (( i = 1; i <= n; i++ )); do [[ "${!i%%|*}" == "$o" ]] && { pick=$i; _MENU_VIA=key; break; }; done ;;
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
# the list counts as 4 options, a list of letters without one as 1 (the space and the lines).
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
      "Back") if (( _cp )); then _cp=$((_cp - 1)); else return 0; fi ;;
      *)      return 0 ;;
    esac
  done
}
# <<< menu
# >>> question
_BACK=0
if [[ -n "$_C0" ]]; then _QROW=$'\033[97;100m'" Esc ${_C0} ${_CD}Back${_C0}"; else _QROW="[Esc] Back"; fi
# Does Enter alone answer this question
_q_enter() { [[ "$1" =~ \[.*\]|default:\ |[\(,]\ ?Enter\ |Press\ Enter\  ]]; }
# Width of a text on the screen into _QW: letters such as Chinese ones take two columns
_q_width() { _QW=${#1}; [[ "$1" != *[!\ -~]* ]] || _QW="$(printf '%s' "$1" | LC_ALL=C.UTF-8 wc -L 2>/dev/null)" || _QW=${#1}; }
# The question, what is typed and the row under it, over what it drew before. _q_draw end: without the row, cursor below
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
  if [[ "$_qo" == *e* ]]; then down=$(( all / cols - pos / cols ))   # a row being edited: nothing drawn under it
  else
    down=$(( all / cols - pos / cols + 2 ))
    out+=$'\r\n\033[K\r\n'"$_QROW"$'\033[K\033[J'
  fi
  (( ! down )) || out+=$'\033['"${down}A"
  out+=$'\r'; (( pos % cols == 0 )) || out+=$'\033['"$(( pos % cols ))C"
  printf '%s\033[?25h' "$out" >/dev/tty
  _qp=$pos
}
# The next key into _qk; "" is Enter. Fails when <seconds> pass without one (1) or the terminal is gone (2): a read that
# fails is tried again for 2 seconds first
_q_key() {
  local rc=0 bad=0
  while true; do
    rc=0; _qk=""; { IFS= read -rsn1 -t "$1" -u "$_qf" _qk; } 2>/dev/null || rc=$?
    (( rc )) && [[ -z "$_qk" ]] || return 0
    (( rc <= 128 )) || return 1
    bad=$(( bad + 1 )); (( bad < 20 )) || return 2
    sleep 0.1
  done
}
_q_add() { _qb="${_qb:0:_qc}$1${_qb:_qc}"; _qc=$(( _qc + ${#1} )); }
# Esc alone goes back; the rest of an arrow or another key follows at once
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
  local _qo="" _qv _qt _qb="" _qc=0 _qp=0 _qk="" _qf="" _qs _qi _qstop=0 _qe="" _qn=0 _qrc
  while [[ "$1" == -* ]]; do _qo+="$1"; shift; done
  _qv="$1"; _qt="$2"; _BACK=0
  printf -v "$_qv" '%s' ''
  busy_done
  { exec {_qf}<>/dev/tty; } 2>/dev/null || return 2
  if [[ "$_qo" == *e* ]]; then _qb="${_QINIT:-}"; _qc=${#_qb}; fi
  _qs="$(stty -g <&"$_qf" 2>/dev/null)" || { exec {_qf}>&-; return 2; }
  [[ -t 1 && -t 2 ]] || sleep 0.2   # what was printed before may still be on its way through a log
  # Ctrl+C only sets a flag here, so the terminal is put back before it ends the script
  _qi="$(trap -p INT)"; trap '_qstop=1' INT
  (( ! ${_MENU_SIG:-0} )) || _qstop=1   # a Ctrl+C that came while the menu before it still had the terminal
  stty -icanon -echo min 1 time 0 <&"$_qf" 2>/dev/null || true
  _q_draw
  while [[ -z "$_qe" ]]; do
    # Drawn once every key at hand is in: pasted text comes as many
    if (( _qn )) && ! read -r -t 0 -u "$_qf"; then _q_draw; _qn=0; fi
    _qrc=0; _q_key 0.2 || _qrc=$?
    if (( _qstop )); then _qe=stop; continue; fi
    if (( _qrc )); then (( _qrc == 1 )) || _qe=gone; continue; fi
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
    # An Enter typed after Esc out of habit is not for the menu that shows next
    if declare -F _menu_now >/dev/null; then _menu_now _MENU_T; _MENU_T=$(( _MENU_T + 300000 )); fi
    return 1
  fi
  printf -v "$_qv" '%s' "$_qb"
}
# The question as text, for a Python part that asks: bash -c "$QUESTION"' question c "$1" ...'
question_code() {
  declare -p _ASK _QROW _BACK
  declare -f question _q_escape _q_add _q_key _q_draw _q_width _q_enter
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
STACK_URL="https://github.com/therepos/firefly3-mod/raw/main/docker-compose.yml"
DOCKER_SETUP_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-docker.sh"
BACKUP_TOOL_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-recovery.sh"
DEF_DATA="${FIREFLY_DATA_DIR:-/mnt/sec/apps/firefly3}"
DEF_STATEMENTS="/mnt/sec/media/shared/@apphub/firefly3/statements"
DEF_PORT=3600
LOG="/var/log/setup-firefly3.log"
CONTAINERS=(firefly3 firefly3-db firefly3-cron firefly3-init firefly3-token firefly3-import-bankstatement)
IMPORT=firefly3-import-bankstatement
IMPORT_SVC=import-bankstatement   # its service name in the compose file

have_tty() { { true </dev/tty; } 2>/dev/null; }
has_docker() { command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; }

# The install's folders. A running install is found from its own containers, so a
# data folder chosen at install time is found again without FIREFLY_DATA_DIR.
locate() {
    local f=""
    has_docker && f=$(docker inspect firefly3 \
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
    TOKEN_FILE="${DATA_DIR}/import-bankstatement/firefly-token"
}
installed() { [[ -f "$COMPOSE_FILE" && -f "$ENV_FILE" ]]; }
dc() { docker compose -p firefly3 --env-file "$ENV_FILE" -f "$COMPOSE_FILE" "$@"; }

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
port()   { local p; p=$(env_get FIREFLY_PORT); printf '%s' "${p:-$DEF_PORT}"; }
web_url() { printf 'http://%s:%s' "$(lan_ip)" "$(port)"; }
host_tz() {
    local tz
    tz=$(timedatectl show -p Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null || true)
    printf '%s' "${tz:-Asia/Singapore}"
}

ctr_running() { [[ "$(docker inspect --format '{{.State.Running}}' "$1" 2>/dev/null || true)" == "true" ]]; }
web_up() {
    local code
    code=$(curl -s --max-time 10 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$(port)/" 2>/dev/null || true)
    [[ "$code" =~ ^(200|302)$ ]]
}
connected() { [[ -s "$TOKEN_FILE" && ! -e "${TOKEN_FILE}.rejected" ]]; }

# Firefly III's version from its image label; the import's from its package.
ff_version() {
    docker inspect firefly3 --format '{{index .Config.Labels "org.opencontainers.image.version"}}' 2>/dev/null || true
}
imp_version() {
    docker exec -w /app "$IMPORT" python -c 'import import_bankstatement as m; print(m.__version__)' 2>/dev/null || true
}
versions() {
    local v iv
    v=$(ff_version); iv=$(imp_version)
    printf 'Firefly III %s, import-bankstatement %s' "${v:-unknown}" "${iv:-unknown}"
}

# Newest statement the import has done: "<date time>|<file name>|<lines added>", or empty.
last_import() {
    docker exec "$IMPORT" python -c '
import json
try:
    files = json.load(open("/data/state.json")).get("files", {})
except Exception:
    files = {}
if files:
    f = max(files.values(), key=lambda x: x.get("at", ""))
    print("%s|%s|%s" % (f.get("at", "")[:16].replace("T", " "), f.get("name", ""), f.get("added", 0)))
' 2>/dev/null || true
}
last_line() {
    local li at name added
    li=$(last_import)
    if [[ -z "$li" ]]; then info "Last import: none yet"; return 0; fi
    IFS='|' read -r at name added <<<"$li"
    (( ${#name} > 28 )) && name="${name:0:25}..."
    ok "Last import: ${at}, ${name}, ${added} added"
}

# The statements folder of an earlier install or of the backup, when it is on this VM.
old_statements() { local p; p=$(env_get STATEMENTS_DIR); [[ ! -d "$p" ]] || printf '%s' "$p"; }
short_path() { local p="${1%/}"; printf '%s' "${p#/mnt/sec/media/shared/}"; }
# A folder as typed on a row: a short path like short_path shows is inside the shared folder
full_path() { local p="${1%/}"; [[ "$p" == /* ]] && printf '%s' "$p" || printf '/mnt/sec/media/shared/%s' "$p"; }

# --- Prechecks ---------------------------------------------------------------
ensure_docker() {
    if ! command -v docker >/dev/null 2>&1; then
        have_tty || fail "Docker is not installed. Run setup-docker.sh first."
        local c src
        question c "Docker is not installed. Install it now? [Y/n]: " || c=n
        (( ! _BACK )) || { cancelled "Nothing installed"; return 1; }
        [[ "$c" =~ ^[Nn] ]] && fail "Firefly needs Docker."
        src=$(wget -qLO- "${DOCKER_SETUP_URL}?$(date +%s)") && [[ -n "$src" ]] || fail "Could not download setup-docker.sh."
        bash <(printf '%s' "$src") || fail "Docker install failed."
        command -v docker >/dev/null 2>&1 || fail "Docker is still not found."
    fi
    docker compose version >/dev/null 2>&1 || fail "Docker Compose is missing. Run setup-docker.sh to repair Docker."
    docker info >/dev/null 2>&1 || fail "Docker is installed but not running. Start it: systemctl start docker"
}

# A container is this install's when its compose file is the one this script wrote. An older Firefly III
# run as a Portainer stack may use the same names and project (firefly3): it is never taken over.
ours() {  # ours <container>
    local f
    f=$(docker inspect "$1" --format '{{index .Config.Labels "com.docker.compose.project.config_files"}}' 2>/dev/null || true)
    [[ -n "$f" && "$f" == "$COMPOSE_FILE" ]]
}
precheck_install() {  # precheck_install <port>
    local c ctr share
    for ctr in "${CONTAINERS[@]}" $(docker ps -aq --filter label=com.docker.compose.project=firefly3 2>/dev/null || true); do
        docker inspect "$ctr" >/dev/null 2>&1 || continue
        ours "$ctr" && continue
        if [[ "$ctr" == firefly3* ]]; then fail "Another app already has a container named ${ctr}. Remove it first."; fi
        fail "Another Firefly III stack (firefly3) is on this VM. Remove it first."
    done
    if ss -ltn 2>/dev/null | awk '{print $4}' | grep ":${1}\$" >/dev/null; then
        fail "Another app already uses port ${1} on this VM. Choose another port."
    fi
    share=$(awk -F/ '$2 == "mnt" && $3 != "" {print "/mnt/" $3}' <<<"$DATA_DIR")
    if [[ -n "$share" ]] && ! mountpoint -q "$share" 2>/dev/null; then
        warn "${share} is not mounted; Firefly's data would go on this VM's own disk"
        cont "To use the host's drive: run setup-vm.sh and choose Mount VirtIO-FS share."
        have_tty || fail "${share} is not mounted."
        question c "Use this VM's disk anyway? [y/N]: " || c=n
        (( ! _BACK )) || { cancelled "Nothing installed"; return 0; }
        [[ "$c" =~ ^[Yy] ]] || fail "Stopped. Mount the share, then run this again and choose Install."
    fi
}

# The first thing in a folder that is not Firefly's (empty when there is none).
other_files() {  # other_files <folder>
    find "$1/" -mindepth 1 -maxdepth 1 ! -name db ! -name secrets ! -name upload ! -name import-bankstatement \
        ! -name compose ! \( -name lost+found -empty \) -print -quit 2>/dev/null || true
}
# A data folder is Firefly's own: new, empty, or from an earlier install.
check_data() {  # check_data <path>
    [[ "$1" == /?* && "$1" != *"'"* ]] || { warn "Use a full path, like ${DEF_DATA}."; return 1; }
    [[ ! -s "$1/secrets/app_key" ]] || return 0
    [[ -z "$(other_files "$1")" ]] || { warn "${1} holds other files. Choose a new or empty folder."; return 1; }
    not_foreign "$1"
}
# A database with no secrets of this stack is another Firefly III's, such as an older Portainer stack's:
# never started on, restored over or deleted.
not_foreign() {  # not_foreign <path>
    [[ -s "$1/secrets/app_key" || -z "$(find "$1/db/" -mindepth 1 -print -quit 2>/dev/null || true)" ]] \
        || { warn "${1} holds another Firefly III's database. Choose another folder."; return 1; }
}
# A restore makes the folder equal to the backup: what the backup does not have is deleted.
restore_ok() {
    local c
    if [[ -n "$(other_files "$DATA_DIR")" ]]; then
        warn "${DATA_DIR} holds other files; a restore would delete them"
        info "Move them away, or go Back and choose another data folder"
        return 1
    fi
    [[ -n "$(find "$DATA_DIR"/{db,secrets,upload,import-bankstatement}/ -type f -print -quit 2>/dev/null || true)" ]] || return 0
    warn "This deletes files in ${DATA_DIR} that the backup lacks"
    question c "Replace this folder with the backup? [y/N]: " || c=n
    [[ "$c" =~ ^[Yy] ]] || { cancelled "Not restored"; return 1; }
}

# A statements folder that can be used, without making it: a warning and 1 when not.
statements_ok() {  # statements_ok <path>
    [[ "$1" == /* ]] || { warn "Use a full path, like ${DEF_STATEMENTS}."; return 1; }
    [[ "$1" != *"'"* ]] || { warn "The folder name can't contain a ' character."; return 1; }
    # An older install may have it there already; that one keeps working.
    [[ "${1%/}/" != "${DATA_DIR%/}/"* || "$1" == "$(env_get STATEMENTS_DIR)" ]] \
        || { warn "Choose a folder outside Firefly's data folder."; return 1; }
}
# A row of the Install screen: can Install use this value (menu's MENU_EDIT check)
install_ok() {  # install_ok <row> <value>
    case "$1" in
        "Statements folder") statements_ok "$(full_path "$2")" ;;
        "Data folder")       check_data "${2%/}" ;;
        Port) [[ "$2" =~ ^[0-9]+$ ]] && (( $2 > 0 && $2 < 65536 )) || { warn "The port is a number from 1 to 65535."; return 1; } ;;
    esac
}
# A full path, made if missing. Prints nothing; returns 1 with a warning when unusable.
check_folder() {  # check_folder <path>
    statements_ok "$1" || return 1
    [[ -d "$1" ]] && return 0
    mkdir -p "$1" 2>/dev/null || { warn "Could not make ${1}."; return 1; }
    info "Made ${1}"
}

# --- Telegram ----------------------------------------------------------------
tg_send() {  # tg_send <bot token> <chat id> <text>; the token never appears in a command line
    [[ "$1" != *[\"\\]* ]] || return 1
    curl -fsS --max-time 20 -o /dev/null -K - --data-urlencode "chat_id=${2}" --data-urlencode "text=${3}" \
        <<<"url = \"https://api.telegram.org/bot${1}/sendMessage\"" 2>/dev/null
}
tg_state() { if [[ -n "$(env_get TELEGRAM_BOT_TOKEN)" ]]; then printf on; else printf off; fi; }

# Asks for the bot token and chat ID and sends a test message. Sets TG_TOKEN and TG_CHAT. 2 when the user went back.
tg_ask() {
    local tries=0
    TG_TOKEN=""; TG_CHAT=""
    while (( tries < 3 )); do
        tries=$((tries + 1))
        question -s TG_TOKEN "Bot token: " || TG_TOKEN=""
        [[ -n "$TG_TOKEN" ]] || { info "No Telegram messages."; return 2; }
        question TG_CHAT "Chat ID: " || TG_CHAT=""
        [[ -n "$TG_CHAT" ]] || { info "No Telegram messages."; TG_TOKEN=""; return 2; }
        if [[ "$TG_TOKEN$TG_CHAT" == *"'"* ]]; then
            warn "That doesn't look like a bot token and chat ID. Try again."
            continue
        fi
        if tg_send "$TG_TOKEN" "$TG_CHAT" "Firefly on $(hostname) will send import messages here."; then
            ok "Telegram: test message sent"
            return 0
        fi
        warn "Telegram refused the test message. Check the token and chat ID."
    done
    TG_TOKEN=""; TG_CHAT=""
    info "No Telegram messages. Settings > Telegram adds them later."
    return 1
}

# --- Stack -------------------------------------------------------------------
fetch_compose() {
    local tmp
    tmp=$(mktemp)
    wget -qO "$tmp" "${STACK_URL}?$(date +%s)" && grep -q 'container_name: firefly3$' "$tmp" \
        || { rm -f "$tmp"; echo "Could not download ${STACK_URL}"; return 1; }
    mkdir -p "$(dirname "$COMPOSE_FILE")"
    install -m 644 "$tmp" "$COMPOSE_FILE"; rm -f "$tmp"
}

wait_web() {
    local waited=0
    while ! web_up; do
        (( waited >= 300 )) && { warn "Firefly did not answer after 5 minutes. Check: docker logs firefly3"; return 1; }
        (( waited == 0 )) && working "Waiting for Firefly to start..."
        sleep 5; waited=$((waited + 5))
    done
    ok "Firefly started at $(web_url)"
}

# After the first sign-up, the firefly3-token container gives the import its token within a minute.
wait_account() {
    local i k
    connected && { ok "Import connected to Firefly"; return 0; }
    info "Open that address and register. The first account is the owner."
    have_tty || return 0
    working "Waiting for the first account (Enter to skip)..."
    for (( i = 0; i < 360; i++ )); do
        connected && { ok "Import connected to Firefly"; return 0; }
        if read -rsn1 -t 5 k </dev/tty; then
            info "Skipped. The import connects by itself once an account is registered."
            return 0
        fi
    done
    info "No account yet. The import connects by itself once one is registered."
}

# setup-recovery.sh restore <app>: 0 restored, 3 no backup for that app, 20 Back, 22 the 0 key, else failed.
backup_restore() {
    local src rc=0
    src=$(wget -qLO- "${BACKUP_TOOL_URL}?$(date +%s)" 2>/dev/null) && [[ -n "$src" ]] || return 2
    # Without RESTORE_TO the copy would go to the folder it was backed up from.
    RESTORE_TO="$DATA_DIR" MENU_ROW="$_MENU_ROW" MENU_FROM="$_TOP > Install" bash <(printf '%s' "$src") restore firefly3 || rc=$?
    return "$rc"
}

# --- Actions -----------------------------------------------------------------
action_install() {
    local st port c rc chosen=0 new=""
    ensure_docker || return 0
    locate
    if installed; then
        banner "$_TOP > Install"
        working "Firefly is already installed. Starting it..."
        dc up -d >>"$LOG" 2>&1 || fail "Could not start Firefly. Check: ${LOG}"
        wait_web || return 1
        wait_account
        return 0
    fi

    st=$(old_statements); st="${st:-$DEF_STATEMENTS}"; port="$DEF_PORT"
    if have_tty; then
        # One screen: each setting is changed where it stands, and Install goes on with them.
        while true; do
            banner "$_TOP > Install"
            info "Enter installs. Choose a setting to change it"
            MENU_DEFAULT=Install; MENU_EDIT=install_ok
            menu "Install" "Statements folder|$(short_path "$st")" "Data folder|${DATA_DIR}" "Port|${port}" "Back"
            case "$CHOICE" in
                Install) break ;;
                Back)    return 0 ;;
                "Statements folder") menu_value install_ok "$CHOICE" "$(short_path "$st")" && { st="$(full_path "$MENU_VALUE")"; chosen=1; } ;;
                "Data folder")       menu_value install_ok "$CHOICE" "$DATA_DIR" && { DATA_DIR="${MENU_VALUE%/}"; set_paths; } ;;
                Port)                menu_value install_ok "$CHOICE" "$port" && port="$MENU_VALUE" ;;
            esac
        done
        banner "$_TOP > Install"   # in place of "Install > Install": the screens after it go on from here
    else
        banner "$_TOP > Install"
        cont "Statements folder  $(short_path "$st")"
        cont "Data folder        ${DATA_DIR}"
        cont "Port               ${port}"
    fi
    [[ -d "$st" ]] || new="$st"
    check_folder "$st" || fail "Choose another statements folder."
    not_foreign "$DATA_DIR" || fail "Install again and choose another data folder."
    precheck_install "$port"
    if (( _CANCELLED )); then [[ -z "$new" ]] || rmdir "$new" 2>/dev/null || true; return 0; fi

    if [[ -s "${DATA_DIR}/secrets/app_key" ]]; then
        info "Using Firefly's data in ${DATA_DIR}"
    elif have_tty && [[ ! -d "${DATA_DIR}/db" ]]; then
        info "No Firefly data in ${DATA_DIR} yet"
        while true; do
            menu "Start fresh" "Restore from backup" "Back"
            case "$CHOICE" in
                Back)          return 0 ;;
                "Start fresh") break ;;
                "Restore from backup")
                    restore_ok || continue
                    rc=0; backup_restore || rc=$?
                    case "$rc" in
                        0) [[ -s "${DATA_DIR}/secrets/app_key" ]] || {
                               warn "The backup is of another Firefly III, without this stack's keys"
                               fail "Move ${DATA_DIR} away, then Install and choose Start fresh."; }
                           ok "Firefly's data restored to ${DATA_DIR}"; break ;;
                        3) info "No Firefly backup found. Starting fresh."; break ;;
                        *) menu_sub "$rc" || fail "Restore failed. Restore firefly3 in setup-recovery, then Install." ;;
                    esac ;;
            esac
        done
    fi

    # The .env of an earlier install or of the backup is kept, with its Telegram and other settings.
    c=$(old_statements)
    if (( ! chosen )) && [[ -n "$c" ]]; then st="$c"; fi
    env_set FIREFLY_DATA "$DATA_DIR"
    env_set STATEMENTS_DIR "$st"
    env_set FIREFLY_PORT "$port"
    env_set TZ "$(host_tz)"

    steps 3 "$LOG"
    step "Download Firefly stack" fetch_compose || fail "Download failed. Check this VM's internet, then Install again."
    step "Download Firefly" dc pull -q || { rm -f "$COMPOSE_FILE"; fail "Download failed. Check this VM's internet, then Install again."; }
    step "Start Firefly" dc up -d || fail "Could not start Firefly. Check: ${LOG}"
    wait_web || return 1
    wait_account
    ok "Watching $(short_path "$st") for new statements"
    [[ -n "${FROM_MENU:-}" ]] && menu_pause
    return 0
}

action_status() {
    local pass=0 warns=0 fails=0 fixes=() i st tg
    banner "$_TOP > Status"
    good() { ok "$1"; pass=$((pass + 1)); }
    soso() { warn "$1"; warns=$((warns + 1)); fixes+=("$2"); }
    bad()  { _put "$_CE" FAIL "$1"; fails=$((fails + 1)); fixes+=("$2"); }

    if ! installed; then info "Firefly is not installed. Choose Install."; return 0; fi
    if has_docker; then good "Docker is running"
    else bad "Docker is not running" "Start Docker: systemctl start docker"; fi
    if web_up; then good "Firefly answers at $(web_url)"
    else bad "Firefly does not answer at $(web_url)" "Choose Update to start it again."; fi
    if ctr_running firefly3-db; then good "Database is running"
    else bad "Database is not running" "Choose Update to start it again."; fi
    if ctr_running firefly3-cron; then good "Daily jobs are running"
    else soso "Daily jobs are not running: bills and recurring entries wait" "Choose Update to start them again."; fi
    if ctr_running "$IMPORT"; then good "Import is running"
    else bad "Import is not running" "Choose Update to start it again."; fi
    if connected; then good "Import is connected to Firefly"
    elif ctr_running firefly3-token; then soso "Import is not connected to Firefly yet" "Open $(web_url) and register; it connects within a minute."
    else bad "Import is not connected to Firefly" "Choose Update to start it again."; fi
    st=$(env_get STATEMENTS_DIR)
    if [[ -d "$st" ]]; then good "Statements folder is there: $(short_path "$st")"
    else bad "Statements folder is missing: ${st}" "Make the folder, or choose Settings > Statements folder."; fi
    tg=$(tg_state)
    info "Telegram ${tg} · $(versions)"
    echo ""
    cont "${pass} passed, ${warns} warning$( ((warns == 1)) || echo s), ${fails} failed"
    if (( ${#fixes[@]} )); then
        echo ""
        cont "To fix:"
        for i in "${!fixes[@]}"; do cont "  $((i + 1)). ${fixes[$i]}"; done
    fi
    echo ""
}

action_import() {
    local out rc=0 first line
    installed || { info "Firefly is not installed. Choose Install."; return 0; }
    banner "$_TOP > Import now"
    ctr_running "$IMPORT" || { warn "The import is not running. Choose Update to start it."; return 1; }
    connected || { warn "Not connected to Firefly yet. Register at $(web_url) first."; return 1; }
    info "Reading $(short_path "$(env_get STATEMENTS_DIR)")..."
    out=$(docker exec "$IMPORT" import-bankstatement run 2>&1) || rc=$?
    first=$(head -n 1 <<<"$out")
    if (( rc == 0 )); then ok "$first"; else warn "$first"; fi
    tail -n +2 <<<"$out" | while IFS= read -r line; do [[ -n "$line" ]] && cont "$line"; done
    return 0
}

action_update() {
    local before after
    installed || fail "Firefly is not installed. Choose Install."
    banner "$_TOP > Update"
    before=$(versions)
    steps 3 "$LOG"
    step "Download Firefly stack" fetch_compose || warn "Could not download the newest stack; keeping this one."
    step "Download Firefly" dc pull -q || fail "Download failed. Check this VM's internet, then Update again."
    step "Restart Firefly" dc up -d --remove-orphans || fail "Could not start Firefly. Check: ${LOG}"
    docker image prune -f >/dev/null 2>&1 || true
    wait_web || return 1
    after=$(versions)
    if [[ "$before" == "$after" ]]; then ok "Already the newest: ${after}"
    else ok "Updated: ${after}"; fi
}

action_guide() {
    local st
    installed || { info "Firefly is not installed. Choose Install."; return 0; }
    st=$(env_get STATEMENTS_DIR)
    banner "$_TOP > Guide"
    echo ""
    echo "  Open        $(web_url)"
    echo "  Account     The first account registered is the owner."
    echo "  Statements  Drop bank statements into ${st}"
    echo "              They go into Firefly within the hour, or at once with Import now."
    echo "  Review      Lines it can't place get the tag needs-review in Firefly."
    echo "  Telegram    A message after each import: Settings > Telegram."
    echo ""
    echo "  Data        ${DATA_DIR} (in the app backups"
    echo "              when it sits under /mnt/sec/apps). Its secrets folder holds the"
    echo "              keys to the database: without it the data can't be opened."
    echo "  Undo        Run this again and choose Uninstall."
    echo ""
}

action_uninstall() {
    local c d st
    installed || { info "Firefly is not installed. Nothing to do."; return 0; }
    banner "$_TOP > Uninstall"
    warn "This stops Firefly and removes its containers."
    question c "Uninstall Firefly? [y/N]: " || c=n
    [[ "$c" =~ ^[Yy] ]] || { cancelled "Cancelled"; return 0; }
    dc down >>"$LOG" 2>&1 || warn "Could not remove the containers cleanly."
    rm -f "$COMPOSE_FILE"
    ok "Firefly removed. Its data is still in ${DATA_DIR}."
    echo ""
    warn "Deleting the data removes every account, transaction and setting."
    question c "To delete it too, type DELETE (Enter keeps it): " || c=""
    if [[ "$c" == "DELETE" ]]; then
        # Only what Firefly made: the folder may hold other files too, such as the statements.
        st=$(env_get STATEMENTS_DIR)
        for d in db secrets upload import-bankstatement; do
            [[ -n "$st" && "${st%/}/" == "${DATA_DIR}/${d}/"* ]] || rm -rf "${DATA_DIR:?}/${d}"
        done
        rm -f "$ENV_FILE"
        rmdir "${DATA_DIR}/compose" "$DATA_DIR" 2>/dev/null || true
        ok "Data deleted."
        [[ ! -d "$DATA_DIR" ]] || info "Other files in ${DATA_DIR} were kept"
    else
        info "Data kept. Install with the same data folder brings Firefly back."
    fi
}

# --- Settings ----------------------------------------------------------------
settings_ok() { statements_ok "$(full_path "$2")"; }   # settings_ok <row> <value>: the Statements folder row (MENU_EDIT)
set_statements() {
    local c st
    st=$(env_get STATEMENTS_DIR)
    menu_value settings_ok "Statements folder" "$(short_path "$st")" || return 0
    c="$(full_path "$MENU_VALUE")"
    [[ "$c" != "$st" ]] || { cancelled "Statements folder unchanged"; return 0; }
    check_folder "$c" || return 0
    env_set STATEMENTS_DIR "$c"
    working "Restarting the import..."
    dc up -d "$IMPORT_SVC" >>"$LOG" 2>&1 || { warn "Could not restart the import. Check: ${LOG}"; return 0; }
}

toggle_telegram() {
    local c rc=0
    if [[ "$(tg_state)" == "on" ]]; then
        question c "Stop Telegram messages? [y/N]: " || c=n
        [[ "$c" =~ ^[Yy] ]] || { cancelled "Telegram still on"; return 0; }
        env_set TELEGRAM_BOT_TOKEN ""; env_set TELEGRAM_CHAT_ID ""
        working "Restarting the import..."
        dc up -d "$IMPORT_SVC" >>"$LOG" 2>&1 || true
        return 0
    fi
    tg_ask || rc=$?
    if (( rc == 2 )); then cancelled "Telegram still off"; fi
    (( rc == 0 )) || return 0
    env_set TELEGRAM_BOT_TOKEN "$TG_TOKEN"; env_set TELEGRAM_CHAT_ID "$TG_CHAT"
    working "Restarting the import..."
    dc up -d "$IMPORT_SVC" >>"$LOG" 2>&1 || { warn "Could not restart the import. Check: ${LOG}"; return 0; }
}

settings_menu() {
    local st
    while true; do
        banner "$_TOP > Settings"
        info "Changes apply at once"
        MENU_EDIT=settings_ok
        st="$(short_path "$(env_get STATEMENTS_DIR)")"
        menu "Statements folder|${st}" "Telegram|[$(tg_state)]" "Shortcut|[$(shortcut_state)]" "Back"
        case "$CHOICE" in
            "Statements folder") set_statements; menu_stay ;;
            Telegram)            toggle_telegram; menu_stay ;;
            Shortcut)            shortcut_toggle; menu_stay ;;
            Back)                return 0 ;;
        esac
    done
}

# --- Main --------------------------------------------------------------------
locate
case "${1:-}" in
    install) action_install; exit 0 ;;
    status)  ensure_docker; action_status; exit 0 ;;
    update)  ensure_docker; action_update; exit 0 ;;
    import)  ensure_docker; action_import; exit 0 ;;
    "")      ;;
    *)       fail "Unknown option '$1'. Use: install, status, update or import" ;;
esac

FROM_MENU=1
VERS=""  # versions line: read once, and again after Install, Update or Uninstall
while true; do
    banner "$_TOP"
    locate
    if ! installed; then
        info "Not installed"
        # Main menu
        menu "Install" "Guide"
    else
        if web_up; then ok "Running at $(web_url)"
        else warn "Installed but not running. Choose Update to start it."; fi
        [[ -n "$VERS" ]] || VERS="$(versions)"
        info "$VERS"
        if connected; then last_line
        else warn "Not connected yet: register at $(web_url)"; fi
        # Main menu
        menu "Status" "Import now" "Update" "Settings" "Guide" "Uninstall"
    fi
    case "$CHOICE" in
        Install)      VERS=""; action_install || true ;;
        Status)       action_status ;;
        "Import now") action_import || true ;;
        Update)       VERS=""; action_update || true ;;
        Settings)     settings_menu ;;
        Guide)        action_guide ;;
        Uninstall)    VERS=""; action_uninstall ;;
    esac
done
