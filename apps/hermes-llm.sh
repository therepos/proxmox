#!/usr/bin/env bash
# Run by setup-hermes.sh, menu option "Local model". Not run directly.
# Name: Hermes LLM
# Purpose: Main, local and fallback models for Hermes Agent: install, switch or repair llama.cpp in the GPU VM, then connect Hermes
# =============================================================================
# Usage:
#   hermes-llm.sh                menu (installs first when there is no local model yet)
#   hermes-llm.sh state          "<vm>|<server>|<model>|<on demand>|<thinking>|</local>|<address>" or nothing, read live
#   hermes-llm.sh tools [later]  adds or refreshes the uncensored rules, and /local when Telegram is or was connected;
#                                later: the caller restarts Hermes
#   hermes-llm.sh guard          on, waiting (Hermes has not loaded the rules) or off
#   hermes-llm.sh summary        "<running model>\t<models downloaded>", or nothing
#   hermes-llm.sh main           Models > Main: the local model or a cloud provider
#   hermes-llm.sh fallback       Fallback model menu (provider, key, model)
# Note:
#   Needs HERMES_CTID (the Hermes container) from setup-hermes.sh. Exits 20 on Back.
# =============================================================================
SCRIPT_VERSION="2027.01.02.12"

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

# --- Config ------------------------------------------------------------------
DATA_DIR="/opt/hermes"
LLAMA_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-llama.sh"
# Uncensored rules and /local: hermes-models in Hermes, llama-remote in the VM (setup-llama.sh remote).
CHAT_TOOLS="hermes-help hermes-models"  # hermes-help first: hermes-models builds its help with it
CHAT_PLUGINS="${DATA_DIR}/data/plugins"
# Host copy of the VM's llama settings; used only when the VM's guest agent does not answer.
LLM_ENV="${LLM_ENV:-/mnt/sec/apps/llama/env}"
LLM_HAIKU="claude-haiku-5-5"
LLM_SONNET="claude-sonnet-5-6"
LLM_OPUS="claude-opus-5-6"
GEMINI_MODEL="gemini-3.6-flash"
OPENAI_MODEL="gpt-6.1-sol"
OPENAI_STRONG="gpt-6-astra"
BACKUP_MODEL="anthropic/claude-sonnet-5.5"
BACKUP_STRONG="anthropic/claude-opus-5.5"
VENICE_URL="https://api.venice.ai/api/v1"
VENICE_MODEL="deepseek-v4-1-flash-1214"
VENICE_FREE="deepseek-v4-1-flash-1214-unrestricted"  # hermes-models' uncensored rules go by this name
OLD_SHORTCUT="deepseek openrouter deepseek/deepseek-v4.1-flash"  # written for a day, before Venice
TG_TOKEN=""
TG_USERID=""
EXISTING_CTID="${HERMES_CTID:-}"

# --- Hermes helpers (same as setup-hermes.sh) --------------------------------
hermes_uid() {
    local uid
    uid=$(pct exec "$1" -- stat -L -c %u "${DATA_DIR}/data" 2>/dev/null || true)
    [[ "$uid" =~ ^[1-9][0-9]*$ ]] || uid=10000
    echo "$uid"
}

hx() { local id="$1"; shift; pct exec "$id" -- docker exec -u "$(hermes_uid "$id")" hermes hermes "$@"; }

# Restarts Hermes and returns once its Telegram gateway runs again (at most 90 seconds), not after a fixed wait.
hermes_restart() {
    local id="$1" i
    pct exec "$id" -- docker restart hermes >/dev/null 2>&1 || { busy_done; warn "Could not restart Hermes."; return 0; }
    if ! pct exec "$id" -- grep -q '^TELEGRAM_BOT_TOKEN=.' "${DATA_DIR}/data/.env" 2>/dev/null; then
        sleep 5; return 0
    fi
    for (( i = 0; i < 45; i++ )); do
        sleep 2
        [[ "$(hx "$id" gateway status 2>&1 || true)" == *"ateway is running"* ]] && return 0
    done
    busy_done; warn "Hermes is slow to start; Status shows when it runs"
}
# The same as a step: its warning fails the step, so it shows under the progress line.
hermes_restart_step() {
    local out
    out="$(hermes_restart "$1" 2>&1)"
    [[ -z "$out" ]] || { printf '%s\n' "$out"; return 1; }
}
STEPS_LOG="/var/log/hermes-llm.log"

ensure_host_deps() {
    local missing=()
    command -v curl >/dev/null || missing+=(curl)
    command -v jq   >/dev/null || missing+=(jq)
    if (( ${#missing[@]} )); then
        info "Installing host prerequisites: ${missing[*]}"
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${missing[@]}" >/dev/null 2>&1 \
            || fail "Could not install: ${missing[*]}. Install them manually and re-run."
    fi
}

provider_name() {
    case "${1,,}" in
        anthropic) echo "Anthropic" ;; openrouter) echo "OpenRouter" ;; openai|openai-api) echo "OpenAI" ;;
        nous) echo "Nous" ;; gemini|google) echo "Google" ;; xai) echo "xAI" ;;
        venice) echo "Venice" ;; local) echo "Local" ;; *) echo "$1" ;;
    esac
}

# Main model as "provider|model|base URL"; an empty field stays empty (a tab would be skipped by read).
cfg_model() {
    pct exec "$1" -- awk '
        /^[^[:space:]#]/ { t = $1; s = "" }
        t == "model:" && $1 == "provider:" { p = $2 }
        t == "model:" && $1 == "default:"  { d = $2 }
        t == "model:" && $1 == "base_url:" { b = $2 }
        t == "providers:" && /^  [^[:space:]#]/ { s = $1; sub(/:$/, "", s) }
        t == "providers:" && s != "" && $1 == "base_url:" { pb[s] = $2 }
        END { gsub(/["\047]/, "", p); gsub(/["\047]/, "", d)
              if (b == "" && (p in pb)) b = pb[p]
              gsub(/["\047]/, "", b); print p "|" d "|" b }' \
        "${DATA_DIR}/data/config.yaml" 2>/dev/null || true
}

backup_model_get() {
    pct exec "$1" -- awk '
        /^fallback_(providers|model):/ { f = 1; next }
        f && /^[^[:space:]-]/ { exit }
        f && /provider:/ { sub(/.*provider:[[:space:]]*/, ""); gsub(/["\047]/, ""); p = $0 }
        f && /model:/    { sub(/.*model:[[:space:]]*/, "");    gsub(/["\047]/, ""); print $0 " (" p ")"; exit }' \
        "${DATA_DIR}/data/config.yaml" 2>/dev/null || true
}

backup_model_clear() {
    pct exec "$1" -- sed -i -E \
        -e '/^fallback_providers:/,/^[^[:space:]-]/{/^fallback_providers:/d;/^[[:space:]-]/d}' \
        -e '/^fallback_model:/,/^[^[:space:]-]/{/^fallback_model:/d;/^[[:space:]-]/d}' \
        "${DATA_DIR}/data/config.yaml"
}

backup_model_set() {
    local ctid="$1" provider="$2" model="$3"
    backup_model_clear "$ctid" || return 1
    pct exec "$ctid" -- bash -c "f='${DATA_DIR}/data/config.yaml'
[ -n \"\$(tail -c1 \"\$f\")\" ] && echo >> \"\$f\"
printf 'fallback_providers:\n  - provider: %s\n    model: %s\n' '${provider}' '${model}' >> \"\$f\""
}

smoke_test() {
    local ctid="$1" out=""
    say working "Testing the AI connection (makes one real API call)..."
    [[ "${LLM_QUIET:-}" != 1 ]] || busy "Testing Hermes..."
    # Hermes prints the question too, so the question must not hold the answer
    out=$(hx "$ctid" chat -q "Write these two words as one word, nothing else: hermes ready" 2>&1 || true)
    if grep -qiE "hermes[-_]?ready" <<<"$out"; then
        ok "AI provider is working."
    else
        warn "The test reply did not come back as expected:"
        echo "$out" | tail -12 | cont
        warn "Fix the provider: run this again and choose Models > Main, or:"
        cont --whole "  pct exec ${ctid} -- docker exec -it -u $(hermes_uid "$ctid") hermes hermes setup model"
        return 1
    fi

    if [[ -n "$TG_TOKEN" && -n "$TG_USERID" ]]; then
        if hx "$ctid" send --to telegram \
             "Hermes is online and ready." >/dev/null 2>&1; then
            ok "Test message sent to Telegram."
        else
            warn "Telegram test message failed. Run this again and choose Logs."
        fi
    fi
}

# --- Local LLM ---------------------------------------------------------------
llm_val() { { grep "^$1=" <<<"$LLM_DATA" || true; } | cut -d= -f2- | tr -d "'"; }

# Runs a command in VM $1 through the QEMU guest agent: prints its output, returns its
# exit code (125 when the agent does not answer).
vm_exec() {
    local id="$1" j; shift
    j=$(qm guest exec "$id" --timeout 120 -- "$@" 2>/dev/null) || return 125
    jq -j '."out-data" // ""' <<<"$j"
    return "$(jq -r '.exitcode // 1' <<<"$j")"
}
vm_name() { qm config "$1" 2>/dev/null | awk '/^name:/ {print $2}'; }
vm_agent_up() { qm guest cmd "$1" ping >/dev/null 2>&1; }

llm_wait_agent() { # llm_wait_agent vmid seconds
    local id="$1" t=0
    working "Waiting for VM $id to answer..."
    until vm_agent_up "$id"; do
        sleep 5; t=$((t + 5))
        (( t >= $2 )) && return 1
    done
    ok "VM $id is up."
}

# Sets LLM_VM to the VM with a GPU passed through (asks when there are several).
llm_pick_vm() {
    local id vms=() opts=()
    while read -r id; do
        [[ -n "$id" ]] && qm config "$id" 2>/dev/null | grep '^hostpci' >/dev/null && vms+=("$id")
    done < <(qm list 2>/dev/null | awk 'NR>1 {print $1}')
    if (( ${#vms[@]} == 0 )); then
        warn "No VM has a GPU passed through, so there is nowhere to run a local LLM."
        cont "Create one with setup-vm.sh (choose Create VM), install Ubuntu in it, then run this again and choose Models > Local."
        return 1
    fi
    if (( ${#vms[@]} == 1 )); then LLM_VM="${vms[0]}"; return 0; fi
    for id in "${vms[@]}"; do opts+=("VM $id|$(vm_name "$id")"); done
    info "Which VM runs the local LLM?"
    menu "--|VMs" "${opts[@]}" "Back"
    case "$CHOICE" in
        Back) cancelled; return 1 ;;
        *)    LLM_VM="${CHOICE#VM }" ;;
    esac
}

# Starts VM $1 if needed and makes sure this host can run commands in it.
llm_vm_ready() {
    local id="$1" c
    if ! qm config "$id" 2>/dev/null | grep -E '^agent:.*(^|[ ,:])(1|enabled=1)' >/dev/null; then
        warn "VM $id has the QEMU guest agent off, so this host cannot reach it"
        question c "Turn it on? VM $id restarts. [Y/n]: " || c="n"
        [[ "$c" =~ ^[Nn] ]] && { cancelled; return 1; }
        qm set "$id" --agent enabled=1 >/dev/null 2>&1 || { warn "Could not turn on the guest agent."; return 1; }
        if qm status "$id" 2>/dev/null | grep running >/dev/null; then
            qm reboot "$id" --timeout 300 >/dev/null 2>&1 || { warn "Could not restart VM $id. Restart it, then run this again."; return 1; }
        fi
    fi
    if ! qm status "$id" 2>/dev/null | grep running >/dev/null; then
        question c "VM $id ($(vm_name "$id")) is stopped. Start it? [Y/n]: " || c="n"
        [[ "$c" =~ ^[Nn] ]] && { cancelled "VM $id not started"; return 1; }
        qm start "$id" >/dev/null 2>&1 || { warn "VM $id did not start. Check it in the Proxmox UI."; return 1; }
    fi
    vm_agent_up "$id" && return 0
    if ! llm_wait_agent "$id" 180; then
        warn "VM $id does not answer: its guest agent is not installed or running"
        cont "In the Proxmox UI open VM $id > Console, log in and run:"
        cont --whole "  sudo apt install -y qemu-guest-agent && sudo systemctl start qemu-guest-agent"
        cont "Then run this again and choose Models > Local."
        return 3
    fi
}

# Runs setup-llama.sh install -y inside the VM as a systemd unit, so it survives this
# shell; a run already in progress is followed instead of started again.
# shellcheck disable=SC2016  # expanded inside the VM
LLM_RUNNER='#!/bin/bash
exec >>/var/log/hermes-llama.log 2>&1
rc=0
src=$(wget -qLO- "$1?$(date +%s)") && [ -n "$src" ] || { echo "[FAIL] Could not download setup-llama.sh. Is the VM online?"; rc=1; }
[ "$rc" = 0 ] && { bash <(printf "%s" "$src") ${LLM_ARGS:-install} -y || rc=$?; }
echo "$rc" > /var/lib/hermes-llama/rc'
# shellcheck disable=SC2016
LLM_LAUNCH='if systemctl is-active -q hermes-llama; then  # the same job is followed, another one is 3
    p=$(systemctl show -p MainPID --value hermes-llama)
    tr "\0" "\n" < "/proc/$p/environ" | grep -qxF "LLM_ARGS=$5" && exit 0
    exit 3
fi
mkdir -p /var/lib/hermes-llama && printf "%s\n" "$1" > /var/lib/hermes-llama/run.sh || exit 1
rm -f /var/lib/hermes-llama/rc; : > /var/log/hermes-llama.log
u=$(id -nu 1000 2>/dev/null || true)
systemd-run --unit=hermes-llama --collect --quiet -E HOME=/root -E LLM_CALLER=hermes \
    ${3:+-E FORCE_COLOR=1} ${4:+-E LLM_PRESET=$4} ${5:+-E "LLM_ARGS=$5"} ${u:+-E SUDO_USER=$u} bash /var/lib/hermes-llama/run.sh "$2"'
# Prints the log lines after line $1, then "@@hermes <lines> <download %> <rc> <state>".
# shellcheck disable=SC2016
LLM_POLL='L=/var/log/hermes-llama.log
t=$(wc -l < "$L" 2>/dev/null || echo 0)
[ "$t" -gt "$1" ] && sed -n "$(($1 + 1)),${t}p" "$L" | sed "s/.*\r//"
p=""; [ -n "$(tail -c1 "$L" 2>/dev/null)" ] && p=$(tail -c 200 "$L" | tr "\r" "\n" | tail -n1 | grep -o "[0-9.]*%" | tail -n1)
rc=$(cat /var/lib/hermes-llama/rc 2>/dev/null || true)
echo "@@hermes $t ${p:--} ${rc:--} $(systemctl is-active hermes-llama 2>/dev/null || true)"'

# Shows the install log as it grows; sets LLM_RC to setup-llama.sh's exit code.
llm_follow() {
    local id="$1" n=0 out line meta t p rc st last="" lastt=0 miss=0 final=0 t0=$SECONDS
    LLM_RC=1
    while true; do
        if ! out=$(vm_exec "$id" bash -c "$LLM_POLL" _ "$n"); then
            miss=$((miss + 1))
            (( miss > 60 )) && { busy_done; warn "Lost contact with VM $id. To follow the install: Models > Local"; return 1; }
            sleep 5; continue
        fi
        miss=0; meta=""
        while IFS= read -r line; do
            if [[ "$line" == "@@hermes "* ]]; then meta="$line"
            elif [[ "$line" != *"still working  "* ]] || ! live_on; then busy_done; t0=$SECONDS; printf '%s\n' "$line"; fi
        done <<<"$out"
        [[ -n "$BUSY_PID" ]] || busy "Working in VM ${id}..." "$t0"
        [[ -z "$meta" ]] && { sleep 5; continue; }
        read -r _ t p rc st <<<"$meta"
        [[ "$t" =~ ^[0-9]+$ ]] && n="$t"
        if [[ "$p" != "-" && -n "$p" && -n "$BUSY_PID" ]]; then busy "Downloading the model  $p" "$t0"
        elif [[ "$p" != "-" && -n "$p" && "$p" != "$last" ]] && { [[ -z "$last" ]] || (( SECONDS - lastt >= 30 )); }; then
            info "Downloading the model: $p"; last="$p"; lastt=$SECONDS
        fi
        if [[ -n "$rc" && "$rc" != "-" ]]; then
            (( final )) && { busy_done; LLM_RC="$rc"; return 0; }
            final=1; continue
        fi
        if [[ "$st" != "active" && "$st" != "activating" ]]; then
            (( final )) && { busy_done; warn "The install in VM $id stopped early. To retry: Models > Local"; return 1; }
            final=1; continue
        fi
        sleep 5
    done
}

llm_install() { llm_run "$1" install && ok "Local model installed in VM $1."; }

# Runs a setup-llama.sh command in the VM in the background and follows it; restarts the VM when it asks.
# Returns 2 when the VM is busy with another command: this one did not run.
llm_run() {
    local id="$1" args="$2" boots=0 rc
    while true; do
        rc=0
        vm_exec "$id" bash -c "$LLM_LAUNCH" _ "$LLM_RUNNER" "$LLAMA_URL" "${FORCE_COLOR:-}" "${LLM_PRESET:-}" "$args" >/dev/null || rc=$?
        case "$rc" in
            0) ;;
            3) warn "VM $id is busy with another model change; try again after it"; return 2 ;;
            *) warn "Could not start setup-llama.sh in VM $id."; return 1 ;;
        esac
        llm_follow "$id" || return 1
        case "$LLM_RC" in
            0)  return 0 ;;
            10) boots=$((boots + 1))
                (( boots > 2 )) && { warn "VM $id still needs a reboot after two restarts; check its NVIDIA driver"; return 1; }
                working "Restarting VM $id to load the NVIDIA driver..."
                qm reboot "$id" --timeout 300 >/dev/null 2>&1 \
                    || { warn "Could not restart VM $id. Restart it, then: Models > Local"; return 1; }
                sleep 10
                llm_wait_agent "$id" 300 || { warn "VM $id did not come back. Check it in the Proxmox UI."; return 1; } ;;
            *)  warn "The local LLM install stopped (exit $LLM_RC); see the messages above"
                cont "Run this again and choose Models > Local; finished steps are skipped."
                return 1 ;;
        esac
    done
}

# Sets LLM_DATA from the GPU VM, installing the local LLM there first when it is missing.
# Reads the local LLM settings from the VM, installing it first if needed.
# Returns 3 when the VM cannot be reached, 1 when stopped. $1 and $2: a VM already picked and llm_vm_ready's answer.
llm_from_vm() {
    local id="${1:-}" c rc="${2:-0}"
    if [[ -n "$S_VM" ]]; then  # this run has read the VM already
        LLM_VM="$S_VM"
        LLM_DATA="$(vm_exec "$S_VM" cat /etc/llama/env)" && return 0
        llm_cache_drop  # it stopped answering: check it afresh
    fi
    if [[ -n "$id" ]]; then LLM_VM="$id"
    else
        llm_pick_vm || return 1
        id="$LLM_VM"
        llm_vm_ready "$id" || rc=$?
    fi
    (( rc )) && return "$rc"
    if ! vm_exec "$id" test -f /etc/llama/env -a -f /etc/systemd/system/llama.service; then
        if ! vm_exec "$id" systemctl is-active -q hermes-llama; then
            info "No local LLM in VM $id ($(vm_name "$id")) yet."
            cont "It runs on the VM's GPU: 20-40 min, about 22 GB download."
            question c "Install it now? [Y/n]: " || c="n"
            [[ "$c" =~ ^[Nn] ]] && { cancelled "Nothing installed"; return 1; }
            llm_choose_model || return 1
        fi
        llm_install "$id" || return 1
    fi
    LLM_DATA="$(vm_exec "$id" cat /etc/llama/env)" || { warn "Could not read the local LLM settings from VM $id."; return 3; }
}

# Asks which model to install; sets LLM_PRESET. The list comes from setup-llama.sh.
llm_choose_model() {
    local src list name label rec reclabel opts=() c
    LLM_PRESET=""
    src="$(curl -fsSL --max-time 30 "${LLAMA_URL}?$(date +%s)" 2>/dev/null)" || return 0
    # Built-in models only (no models folder): the install in the VM knows no others
    list="$(MOUNT_POINT=/nonexistent bash <(printf '%s' "$src") presets 2>/dev/null || true)"
    [[ -n "$list" ]] || return 0
    IFS='|' read -r rec reclabel _ <<<"$(head -n 1 <<<"$list")"
    question c "Recommended model: ${reclabel}. Use it? [Y/n]: " \
        || { (( ! _BACK )) || { cancelled "Nothing installed"; return 1; }; c="y"; }
    if [[ ! "$c" =~ ^[Nn] ]]; then LLM_PRESET="$rec"; return 0; fi
    while IFS='|' read -r name label _; do [[ -n "$name" ]] && opts+=("${name}|${label}"); done <<<"$list"
    info "Models that run well on this setup:"
    cont "Others (any GGUF file): after the install, run setup-llama.sh in the VM and choose Model."
    menu "--|Models" "${opts[@]}" "Back"
    case "$CHOICE" in
        Back) cancelled "Nothing installed"; return 1 ;;
        *)    LLM_PRESET="$CHOICE" ;;
    esac
    if [[ "$LLM_PRESET" == Uncensored ]]; then
        warn "Uncensored is a community build: refuses less, less reliable with tools"
        cont "Hermes can run commands, so text it reads (web pages, email) has more sway over it."
    fi
    ok "Model: ${LLM_PRESET}."
}


# Deletes the named keys from the top-level model: block of config.yaml.
cfg_model_unset() {
    local ctid="$1" f="${DATA_DIR}/data/config.yaml" out; shift
    out="$(pct exec "$ctid" -- awk -v keys="$*" '
        BEGIN { n = split(keys, k, " "); for (i = 1; i <= n; i++) del[k[i] ":"] = 1 }
        /^[^[:space:]#]/ { m = ($1 == "model:") }
        m && ($1 in del) { next }
        { print }' "$f" 2>/dev/null)" || return 0
    [[ -n "$out" ]] || return 0
    printf '%s\n' "$out" | pct exec "$ctid" -- bash -c 'cat > "$1"' _ "$f"
}

# True when config.yaml has providers.<id> with a base_url.
cfg_has_provider() {
    pct exec "$1" -- awk -v id="$2" '
        /^[^[:space:]#]/ { t = $1; s = "" }
        t == "providers:" && /^  [^[:space:]#]/ { s = $1; sub(/:$/, "", s) }
        t == "providers:" && s == id && $1 == "base_url:" && $2 != "" { found = 1 }
        END { exit !found }' "${DATA_DIR}/data/config.yaml" 2>/dev/null
}

# Cloud routes Hermes has a key for, as "provider|Label|model", best fallback first.
saved_cloud_routes() {
    local names
    names="$(pct exec "$1" -- sed -nE 's/^([A-Z_]+)=.+/\1/p' "${DATA_DIR}/data/.env" 2>/dev/null || true)"
    if grep -qx ANTHROPIC_API_KEY <<<"$names"; then echo "anthropic|Anthropic|${LLM_SONNET}"; fi
    if grep -qx OPENAI_API_KEY <<<"$names"; then echo "openai-api|OpenAI|${OPENAI_MODEL}"; fi
    if grep -qx OPENROUTER_API_KEY <<<"$names"; then echo "openrouter|OpenRouter|${BACKUP_MODEL}"; fi
    if grep -qxE 'GEMINI_API_KEY|GOOGLE_API_KEY' <<<"$names"; then echo "gemini|Google|${GEMINI_MODEL}"; fi
    return 0
}

# Offers a fallback for the local model: Claude Sonnet, else the cloud model used before, else another saved key.
local_fallback() {
    local ctid="$1" pid="$2" pp pm pb routes route="" p label m c
    [[ -n "$(backup_model_get "$ctid")" ]] && return 0
    IFS='|' read -r pp pm pb <<<"$3"
    routes="$(saved_cloud_routes "$ctid")"
    route="$(grep '^anthropic|' <<<"$routes" || true)"
    # The model Hermes ran before this step, if it was a cloud provider (no base_url).
    if [[ -z "$route" && -n "$pp" && -n "$pm" && -z "$pb" && "$pp" != "$pid" && "$pp" != custom ]]; then
        route="${pp}|$(provider_name "$pp")|${pm}"
    fi
    [[ -n "$route" ]] || route="$(head -n 1 <<<"$routes")"
    if [[ -z "$route" ]]; then
        warn "No safety net if the VM is down; add one: Models > Fallback"
        return 0
    fi
    IFS='|' read -r p label m <<<"$route"
    question c "If the local model is down, answer with ${m} (${label})? [Y/n]: " \
        || { c="y"; (( ! _BACK )) || c="n"; }   # the model is installed already, so Back only skips this
    if [[ "$c" =~ ^[Nn] ]]; then
        info "No fallback set. Add one later: choose Models > Fallback."
        return 0
    fi
    backup_model_set "$ctid" "$p" "$m" || { warn "Could not set the fallback model."; return 0; }
    ok "Safety net: ${m} (${label}) answers when the VM is down"
}

# Deletes <top>.<key> (a two-space-indented block) from config.yaml.
cfg_drop_entry() {
    local ctid="$1" f="${DATA_DIR}/data/config.yaml" out
    # A section left empty is removed too, so it never becomes null.
    out="$(pct exec "$ctid" -- awk -v top="$2:" -v key="$3:" '
        /^[^[:space:]#]/ { if (hold != "") hold = ""; t = $1; d = 0; if (t == top) { hold = $0; next } }
        t == top && /^  [^[:space:]#]/ { d = ($1 == key) }
        d { next }
        t == top && hold != "" && /^[[:space:]]/ { print hold; hold = "" }
        { print }' "$f" 2>/dev/null)" || return 0
    [[ -n "$out" ]] || return 0
    printf '%s\n' "$out" | pct exec "$ctid" -- bash -c 'cat > "$1"' _ "$f"
}

# Reasoning effort Hermes sends to <model>, its global setting, and whether this Hermes has per-model
# settings: "<effort>|<global>|<1|0>"; "none" is thinking off, empty is nothing sent. Fails when unreadable.
hermes_effort() {
    local out
    # shellcheck disable=SC2016
    out="$(pct exec "$1" -- docker exec -i -u "$(hermes_uid "$1")" hermes sh -c \
        'p=/opt/hermes/.venv/bin/python; [ -x "$p" ] || p=python3; exec "$p" - "$0"' "$2" 2>/dev/null <<'PY'
import sys
from hermes_cli.config import load_config
from hermes_constants import parse_reasoning_effort
cfg = load_config()
g = parse_reasoning_effort((cfg.get("agent") or {}).get("reasoning_effort", ""))
try:
    from hermes_constants import resolve_reasoning_config
    r, per = resolve_reasoning_config(cfg, sys.argv[1]), 1
except ImportError:
    r, per = g, 0
name = lambda v: "" if v is None else "none" if v.get("enabled") is False else (v.get("effort") or "")
print("%s|%s|%d" % (name(r), name(g), per))
PY
)" || return 1
    out="$(tail -n 1 <<<"$out")"
    [[ "$out" == *\|*\|[01] ]] || return 1
    printf '%s\n' "$out"
}

# True when the local server takes reasoning effort $4 (one-token request, sent the way Hermes sends it). On demand,
# that request may have to load the model first.
effort_ok() {
    jq -n --arg m "$3" --arg e "$4" \
        '{model: $m, max_tokens: 1, reasoning_effort: $e, messages: [{role: "user", content: "Hi"}]}' \
        | curl -fsS --max-time 400 -o /dev/null -H "Authorization: Bearer $2" \
            -H "Content-Type: application/json" "$1/chat/completions" -d @- 2>/dev/null
}

# Hermes sends its reasoning effort to the local model. Some models refuse some levels (Qwen4 takes
# low and high, not medium), and then every reply fails. Picks the first level the model takes, for
# this model only: none when thinking is off, else Hermes's own level, then low, then high.
llm_effort() {
    local ctid="$1" base="$2" key="$3" model="$4" think="$5" cur glob per e out tries=()
    if ! out="$(hermes_effort "$ctid" "$model")"; then
        warn "Could not read Hermes's reasoning effort; the test shows if it works"
        return 0
    fi
    IFS='|' read -r cur glob per <<<"$out"
    [[ "$think" == off && "$per" == 1 ]] && tries+=(none)
    if [[ "$cur" == none && "$think" != off ]]; then tries+=("$glob"); else tries+=("$cur"); fi
    tries+=(low high)
    for e in "${tries[@]}"; do
        [[ -z "$e" ]] && { [[ "$cur" == "" ]] && return 0; continue; }
        effort_ok "$base" "$key" "$model" "$e" && break
        e=""
    done
    [[ "$e" == "$cur" ]] && return 0
    if [[ -z "$e" ]]; then
        warn "${model} refuses Hermes's reasoning effort (${cur}); replies may fail"
    elif [[ "$per" == 1 ]]; then
        # Hermes matches dots and dashes alike, and a dot in the key would split it.
        hx "$ctid" config set "agent.reasoning_overrides.${model//./-}" "$e" >/dev/null 2>&1 \
            && say ok "Reasoning effort for ${model}: ${e/none/off (thinking off)}" \
            || warn "Could not set the reasoning effort for ${model}."
    else
        hx "$ctid" config set agent.reasoning_effort "$e" >/dev/null 2>&1 \
            && ok "Reasoning effort: ${e} (${model} refuses ${cur}); applies to every model" \
            || warn "Could not set the reasoning effort."
    fi
}

# Runs a quick setup-llama.sh command in the VM and prints its output; keeps its exit code.
llm_vm_cmd() {
    local id="$1"; shift
    # shellcheck disable=SC2016
    vm_exec "$id" bash -c 'src=$(wget -qLO- "$1?$(date +%s)") && [ -n "$src" ] || exit 99; shift; bash <(printf "%s" "$src") "$@"' \
        _ "$LLAMA_URL" "$@"
}

# Where the model of VM $1 is now: free (off the GPU until the next request), loaded, silent (the server is busy
# loading, or does not answer), stopped, or down (the VM does not answer). /props neither loads it nor counts as use.
llm_gpu() {
    local s
    # shellcheck disable=SC2016
    s="$(vm_exec "$1" bash -c 'systemctl is-active -q llama || { echo stopped; exit 0; }
        . /etc/llama/env
        p=$(printf "header = \"Authorization: Bearer %s\"\n" "$LLAMA_API_KEY" \
            | curl -fsS --max-time 3 -K - "http://127.0.0.1:${PORT:-8080}/props" 2>/dev/null) \
            && s=$(jq -r ".is_sleeping // false" <<<"$p" 2>/dev/null) && [ -n "$s" ] || { echo silent; exit 0; }
        if [ "$s" = true ]; then echo free; else echo loaded; fi')" || true
    echo "${s:-down}"
}

local_model_menu() {
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed yet."
    ensure_host_deps
    local id rc=0
    llm_summary
    if [[ -n "$S_VM" ]]; then id="$S_VM"  # this run has read the VM already
    else
        llm_pick_vm || return 0
        id="$LLM_VM"
        llm_vm_ready "$id" || rc=$?
        (( rc == 1 )) && return 0
        if (( rc )) || ! llm_scan "$id"; then llm_cache_drop; action_local_llm "$id" "$rc" || (( _CANCELLED )) || return 1; return 0; fi
        llm_cache_save
    fi
    local name mlabel state gb opts=() ROWS=() page=0 pages per gpu=""
    while true; do
        banner "Models > Local"
        # a failed read after an action leaves no model to list: the next visit checks the VM afresh
        [[ -n "$S_VM" ]] || { llm_cache_drop; warn "VM ${id} is not answering"; return 0; }  # the caller stops for it
        opts=()
        while IFS='|' read -r name mlabel state gb; do
            [[ -n "$name" ]] || continue
            if [[ "$state" == running ]]; then opts+=("${mlabel}|[on]   ${gb} GB")
            else opts+=("${mlabel}|[off]  ${gb} GB"); fi
        done <<<"$S_LIST"
        # The models come under the fixed options as letters, a page at a time when the window is too low for all
        per=$(menu_per 11)
        pages=$(( (${#opts[@]} + per - 1) / per )); (( page < pages )) || page=$(( pages ? pages - 1 : 0 ))
        if (( pages > 1 )); then
            opts=("--|Models, page $((page + 1)) of ${pages}" "${opts[@]:page*per:per}")
            (( page + 1 == pages )) || opts+=("More")
        else opts=("--|Models" "${opts[@]}"); fi
        # asked each time the screen shows, as the model leaves the GPU by itself; not for another page of the list
        if [[ -z "$gpu" ]]; then
            busy "Checking VM ${id}..."
            gpu="$(llm_gpu "$id")"
            busy_done
            case "$gpu" in down) ;; stopped) S_ACTIVE=0 ;; *) S_ACTIVE=1 ;; esac
            llm_cache_save
        fi
        [[ "$gpu" != silent || "$S_DEMAND" == on ]] || gpu=loaded  # without Load on demand it never leaves the GPU
        case "$gpu" in
            free)    ok "GPU free: Local model loads at the next message" ;;
            loaded)  ok "On the GPU: Local model on llama.cpp in VM ${id}" ;;
            silent)  info "Not answering yet: Local model on llama.cpp in VM ${id}" ;;
            stopped) warn "Stopped: ${S_LABEL} in VM ${id}. Configure llama.cpp > Server starts it" ;;
            *)       warn "VM ${id} is not answering" ;;
        esac
        ROWS=(); switch_rows
        menu "Download a model" "Remove a model" "${ROWS[@]}" "Configure llama.cpp" "${opts[@]}" "Back"
        [[ "$CHOICE" == More || "$CHOICE" == Back ]] || gpu=""
        case "$CHOICE" in
            "Download a model")    llm_download "$id" || true ;;
            "Remove a model")      llm_remove "$id" ;;
            "Load on demand")      llm_demand_toggle "$id"; menu_stay ;;
            "Thinking mode")       llm_thinking "$id"; menu_stay ;;
            "Configure llama.cpp") llm_server "$id" ;;
            More)                  page=$((page + 1)); menu_back ;;
            Back)
                (( page && ! _MENU_HOME )) || menu_leave  # setup-hermes.sh shows Models again
                page=$((page - 1)) ;;
            *)
                while IFS='|' read -r name mlabel state gb; do [[ "$mlabel" == "$CHOICE" ]] && break; done <<<"$S_LIST"
                if [[ "$state" == running ]]; then menu_back; continue; fi  # already on
                llm_name_taken "$S_LIST" "$mlabel" && continue
                llm_switch_to "$id" "switch ${name}" "$mlabel" || true ;;
        esac
    done
}

# The GPU VM is read once per setup-hermes run (HERMES_LLM_CACHE, removed when it exits). No screen reads it again:
# an action updates what it changed (llm_refresh after a switch, the one value after a toggle or a removal).
# S_SERVER (Configure llama.cpp's line) and S_PRESETS (Download's list) are read the first time their screen shows.
LLM_CACHE="${HERMES_LLM_CACHE:-}"
S_VM=""; S_LABEL=""; S_N=0; S_LIST=""; S_ACTIVE=0; S_SERVER=""; S_PRESETS=""; S_THINK=off; S_DEMAND=off
llm_cache_drop() { S_VM=""; [[ -z "$LLM_CACHE" ]] || rm -f "$LLM_CACHE"; }
llm_cache_save() {
    [[ -n "$LLM_CACHE" ]] || return 0
    printf 'S_VM=%q\nS_LABEL=%q\nS_N=%q\nS_LIST=%q\nS_ACTIVE=%q\nS_SERVER=%q\nS_PRESETS=%q\nS_THINK=%q\nS_DEMAND=%q\n' \
        "$S_VM" "$S_LABEL" "$S_N" "$S_LIST" "$S_ACTIVE" "$S_SERVER" "$S_PRESETS" "$S_THINK" "$S_DEMAND" > "$LLM_CACHE" 2>/dev/null || true
}
# After an action changed the VM's model or server: reads VM $1 again and keeps the result.
llm_refresh() {
    busy "Reading VM ${1}..."
    llm_scan "$1" || true
    llm_cache_save
    busy_done
}

# Reads VM $1's running model, its two switches, server state and downloaded models into S_*; returns 1 when it has no
# local model.
llm_scan() {
    S_VM=""; S_LIST=""; S_N=0; S_ACTIVE=0; S_SERVER=""; S_PRESETS=""
    S_LABEL="$(vm_exec "$1" bash -c '[ -f /etc/llama/env ] && [ -f /etc/systemd/system/llama.service ] || exit 1
        . /etc/llama/env; echo "${MODEL_LABEL:-$MODEL_ALIAS}|${THINKING:-off}|${ON_DEMAND:-off}"')" || { S_LABEL=""; return 1; }
    IFS='|' read -r S_LABEL S_THINK S_DEMAND <<<"$S_LABEL"
    # The menus find a model by its label, so a label that repeats gets a number
    S_LIST="$(llm_vm_cmd "$1" downloaded 2>/dev/null | awk -F'|' -v OFS='|' '{ r[NR] = $0; n[$2]++ }
        END { for (i = 1; i <= NR; i++) { $0 = r[i]; if (n[$2] > 1) $2 = $2 " (" ++k[$2] ")"; print } }' || true)"
    S_N="$(grep -c '|' <<<"$S_LIST" || true)"
    vm_exec "$1" systemctl is-active -q llama && S_ACTIVE=1
    S_VM="$1"
}

# True, with a warning, when an earlier model in list $1 has the name of the one labelled $2: the VM finds a model
# by name and would take that one.
llm_name_taken() {
    awk -F'|' -v l="$2" '$2 == l { f = tolower($1) in s; exit } { s[tolower($1)] = 1 } END { exit !f }' <<<"$1" || return 1
    warn "Another model has the same name; rename a file in /mnt/sec/models"
}

# The first running GPU VM with a local model, from the cache when this run has read it already.
# hermes-llm.sh summary prints "<running model>\t<models downloaded>" for the Models screen.
llm_summary() {
    local id
    if [[ -n "$LLM_CACHE" && -s "$LLM_CACHE" ]]; then
        # shellcheck disable=SC1090
        . "$LLM_CACHE"; return 0
    fi
    S_VM=""; S_LABEL=""; S_N=0; S_LIST=""; S_ACTIVE=0; S_SERVER=""; S_PRESETS=""
    while read -r id; do
        [[ -n "$id" ]] && qm config "$id" 2>/dev/null | grep '^hostpci' >/dev/null || continue
        qm status "$id" 2>/dev/null | grep running >/dev/null && vm_agent_up "$id" || continue
        llm_scan "$id" && break
    done < <(qm list 2>/dev/null | awk 'NR>1 {print $1}')
    llm_cache_save
}

# Remove a model: the downloaded models that are not running; a key removes one, Remove all every one, each after a [y/N].
llm_remove() {
    local id="$1" list="$S_LIST" name mlabel state gb c n total opts=() pick=() fail=0 l
    local -A gone=()
    while true; do
        opts=(); total=0; n=0
        while IFS='|' read -r name mlabel state gb; do
            [[ -n "$name" && -z "${gone[$mlabel]:-}" ]] || continue
            if [[ "$state" == running ]]; then opts+=("${mlabel}|$(printf '%4s' "$gb") GB  running"); continue; fi
            opts+=("${mlabel}|$(printf '%4s' "$gb") GB"); total=$((total + gb)); n=$((n + 1))
        done <<<"$list"
        if (( ! n )); then  # all gone: Models > Local lists what is left
            (( ${#gone[@]} )) || info "Nothing to remove: the running model stays"
            return 0
        fi
        banner "Models > Local > Remove a model"
        c="models"; (( n == 1 )) && c="model"
        (( n < 2 )) || opts=("Remove all" "--|Models" "${opts[@]}")
        _MENU_TITLE="Models > Local > Remove a model"
        choose_long "${n} ${c} can be removed, ${total} GB" "${opts[@]}"
        pick=()
        case "$CHOICE" in
            Back) return 0 ;;
            "Remove all")
                question c "Remove all ${n} models, ${total} GB? [y/N]: " || c="n"
                [[ "$c" =~ ^[Yy] ]] || { cancelled "Nothing removed"; continue; }
                while IFS='|' read -r name mlabel state gb; do
                    [[ -n "$name" && "$state" != running && -z "${gone[$mlabel]:-}" ]] && pick+=("${name}|${mlabel}|${gb}")
                done <<<"$list" ;;
            *)
                while IFS='|' read -r name mlabel state gb; do [[ "$mlabel" == "$CHOICE" ]] && break; done <<<"$list"
                if [[ "$state" == running ]]; then info "${mlabel} is running: switch to another model to remove it"; continue; fi
                question c "Remove ${mlabel}, ${gb} GB? [y/N]: " || c="n"
                [[ "$c" =~ ^[Yy] ]] || { cancelled "Nothing removed"; continue; }
                pick=("${name}|${mlabel}|${gb}") ;;
        esac
        # A switch keeps the model it replaces until the new one works, but lists it as not running
        if vm_exec "$id" systemctl is-active -q hermes-llama; then
            warn "VM ${id} is busy with a model change; remove models after it"; continue
        fi
        total=0; fail=0
        for c in "${pick[@]}"; do
            IFS='|' read -r name mlabel gb <<<"$c"
            if llm_name_taken "$list" "$mlabel"; then fail=$((fail + 1)); continue; fi
            busy "Removing ${mlabel}..."
            if llm_vm_cmd "$id" remove "$name" >/dev/null; then gone[$mlabel]=1; total=$((total + gb))
            else busy_done; warn "Could not remove ${mlabel} in VM ${id}"; fail=$((fail + 1)); fi
        done
        busy_done
        n=$(( ${#pick[@]} - fail ))
        if (( n )); then  # keep what this run knows in step: no model list is read again
            S_LIST="$(while IFS='|' read -r name l c; do [[ -n "$name" && -z "${gone[$l]:-}" ]] && echo "${name}|${l}|${c}"; done <<<"$list" || true)"
            S_N="$(grep -c '|' <<<"$S_LIST" || true)"; S_PRESETS=""
            llm_cache_save
        fi
        if (( n == 1 && ${#pick[@]} == 1 )); then ok "${mlabel} removed, ${total} GB freed"
        elif (( n )); then ok "Completed: ${n} models removed, ${total} GB freed"; fi
        menu_stay  # the list and its status line show what went; a model that stayed is a warning
    done
}

# Thinking of the VM's local model and whether /local reaches it, read live; never asks.
# Sets LLM_VM, L_THINK (on|off) and L_CHAT (on|off|down: on, but Hermes cannot reach the VM).
# Returns 3 when there is no local model, 4 when its VM does not answer (LLM_VM set).
llm_state() {
    local id ip port vms=() down=()
    while read -r id; do
        [[ -n "$id" ]] && qm config "$id" 2>/dev/null | grep '^hostpci' >/dev/null && vms+=("$id")
    done < <(qm list 2>/dev/null | awk 'NR>1 {print $1}')
    for id in "${vms[@]}"; do
        { qm status "$id" 2>/dev/null | grep running >/dev/null && vm_agent_up "$id"; } || { down+=("$id"); continue; }
        LLM_DATA="$(vm_exec "$id" cat /etc/llama/env)" || continue
        LLM_VM="$id"
        L_THINK="$(llm_val THINKING)"; [[ "$L_THINK" == on ]] || L_THINK=off
        L_CHAT="$(llm_chat_state "$id")"
        if [[ "$L_CHAT" == on ]]; then
            ip="$(llm_val LAN_IP)"; port="$(llm_val PORT)"; port=$(( ${port:-8080} + 1 ))
            pct exec "$EXISTING_CTID" -- docker exec hermes curl -fs --max-time 5 "http://${ip}:${port}/health" \
                >/dev/null 2>&1 || L_CHAT=down
        fi
        return 0
    done
    [[ -f "$LLM_ENV" && ${#down[@]} -gt 0 ]] || return 3
    LLM_VM="${down[0]}"
    return 4
}

# What the model server of VM $1 does: on, loading, off (stopped on purpose) or failed (it stops while loading), as
# llama-remote.py tells them apart; nothing when the VM has no server. /health neither loads the model nor counts as use.
llm_server_state() {
    # shellcheck disable=SC2016
    vm_exec "$1" bash -c '[ -f /etc/systemd/system/llama.service ] || exit 0
        # a model change stops the server for a while
        if systemctl is-active -q hermes-llama; then echo loading; exit 0; fi
        . /etc/llama/env; a=""; n=0
        while IFS="=" read -r k v; do case "$k" in ActiveState) a=$v ;; NRestarts) n=$v ;; esac; done \
            < <(systemctl show llama -p ActiveState -p NRestarts)
        case "$a" in
            active|reloading)
                if curl -fs --max-time 3 "http://127.0.0.1:${PORT:-8080}/health" >/dev/null 2>&1; then echo on
                elif [ "${n:-0}" -gt 0 ]; then echo failed
                else echo loading; fi ;;
            inactive|deactivating|"") echo off ;;
            *) echo failed ;;
        esac' || true
}

# hermes-llm.sh state, for setup-hermes.sh > Status: "<vm>|<server>|<model>|<on demand>|<thinking>|</local>|<address>".
# <server>: as llm_server_state, or unreachable (it runs, but Hermes cannot reach it) or down (the VM does not answer).
# Empty: no local model. Asks only what leaves a sleeping model asleep.
llm_state_line() {
    local rc=0 srv="" label demand ip port
    llm_state || rc=$?
    case "$rc" in
        0) srv="$(llm_server_state "$LLM_VM")"; [[ -n "$srv" ]] || return 0 ;;
        4) LLM_DATA="$(cat "$LLM_ENV")"; L_THINK=""; L_CHAT="" ;;  # the copy on the host: only its name and address
        *) return 0 ;;
    esac
    label="$(llm_val MODEL_LABEL)"; label="${label:-$(llm_val MODEL_ALIAS)}"
    demand="$(llm_val ON_DEMAND)"; ip="$(llm_val LAN_IP)"; port="$(llm_val PORT)"
    if [[ "$rc" == 4 || "$srv" == on ]]; then
        if pct exec "$EXISTING_CTID" -- docker exec hermes curl -fs --max-time 5 "http://${ip}:${port:-8080}/health" \
            >/dev/null 2>&1; then srv=on
        elif (( rc )); then srv=down
        else srv=unreachable; fi
    fi
    echo "${LLM_VM}|${srv}|${label}|${demand:-off}|${L_THINK}|${L_CHAT}|${ip}"
}

# The two switches of the local model, for Models > Local and Models > Main > Local. They hold for every local model.
switch_rows() {
    if [[ "$S_DEMAND" == on ]]; then ROWS+=("Load on demand|[on]   off GPU after 15 min idle")
    else ROWS+=("Load on demand|[off]  always on the GPU"); fi
    if [[ "$S_THINK" == on ]]; then ROWS+=("Thinking mode|[on]")
    else ROWS+=("Thinking mode|[off]"); fi
}

# Load on demand: setup-llama.sh keeps the choice, restarts the server with it and goes back when that fails.
llm_demand_toggle() {
    local id="$1" c want=on rc=0
    if [[ "$S_DEMAND" == on ]]; then
        question c "Keep the local model on the GPU all the time? [y/N]: " || c=""
        [[ "$c" =~ ^[Yy] ]] || { cancelled "It stays on demand"; return 0; }
        want=off
    fi
    LLM_PRESET=""
    llm_run "$id" "on-demand ${want}" || rc=$?
    (( rc != 2 )) || return 0  # busy: nothing ran
    if (( rc )); then llm_refresh "$id"; return 0; fi
    S_DEMAND="$want"; S_ACTIVE=1; S_SERVER=""  # it may have updated llama.cpp
    llm_cache_save
}

# Thinking: the model reasons before it answers (smarter, slower replies); setup-llama.sh restarts the server,
# then Hermes's reasoning effort for the model follows (llm_effort).
llm_wait_model() {
    local i
    for (( i = 0; i < 90; i++ )); do
        curl -fsS --max-time 3 "$1/health" >/dev/null 2>&1 && return 0
        sleep 2
    done
    echo "No answer from $1 after 3 minutes."
    return 1
}
llm_thinking() {
    local id="$1" c want=on base key
    if [[ "$S_THINK" == on ]]; then
        question c "Turn off local thinking? Faster, but less careful replies [y/N]: " || c=""
        [[ "$c" =~ ^[Yy] ]] || { cancelled "Thinking stays on"; return 0; }
        want=off
    fi
    steps 2 "$STEPS_LOG"
    step "Turning thinking ${want} in VM ${id}" llm_vm_cmd "$id" thinking "$want" || { warn "Thinking not changed"; return 0; }
    S_THINK="$want"; S_ACTIVE=1; llm_cache_save  # it restarts the server
    LLM_DATA="$(vm_exec "$id" cat /etc/llama/env)" || { warn "Could not read the settings from VM ${id}"; return 0; }
    key="$(llm_val LLAMA_API_KEY)"; base="http://$(llm_val LAN_IP):$(llm_val PORT)"
    if step "Waiting for the model" llm_wait_model "$base"; then ok "Thinking ${want}; the model answers again"
    else warn "Thinking ${want}, but the model is not answering yet"; fi
    llm_effort "$EXISTING_CTID" "${base}/v1" "$key" "$(llm_val MODEL_ALIAS)" "$want"
}

# /local: on when the VM runs llama-remote and Hermes has the plugin.
llm_chat_state() {
    if vm_exec "$1" systemctl is-active -q llama-remote \
        && pct exec "$EXISTING_CTID" -- test -f "${CHAT_PLUGINS}/local/plugin.yaml"; then echo on; else echo off; fi
}

# Runs hermes-models in the Hermes container.
hmodels() {
    pct exec "$EXISTING_CTID" -- docker exec -i -u "$(hermes_uid "$EXISTING_CTID")" -e HOME=/opt/data hermes \
        python /opt/data/bin/hermes-models "$@"
}

# Installs the latest hermes-help and hermes-models in Hermes, then the uncensored rules and, with Telegram, /local.
# Writes 1 to the file CHAT_FLAG names when a plugin changed, so Hermes needs a restart. Run as a step (a subshell).
llm_chat_tools() {
    local ctid="$EXISTING_CTID" t src before
    for t in $CHAT_TOOLS; do
        src="$(wget -qLO- "${LLAMA_URL%/*}/${t}.py?$(date +%s)")" && [[ -n "$src" ]] || { warn "Could not download ${t}.py."; return 1; }
        printf '%s\n' "$src" | pct exec "$ctid" -- docker exec -i -u "$(hermes_uid "$ctid")" hermes \
            sh -c "mkdir -p /opt/data/bin && umask 022 && cat > /opt/data/bin/$t && chmod 755 /opt/data/bin/$t" \
            || { warn "Could not install $t in Hermes."; return 1; }
    done
    before="$(chat_plugin_sum)"
    hmodels install "$@" || { warn "Could not add the plugins to Hermes."; return 1; }
    if [[ "$before" != "$(chat_plugin_sum)" || "$(hmodels guard 2>/dev/null || true)" != on ]]; then echo 1 > "$CHAT_FLAG"; fi
}

chat_plugin_sum() {
    pct exec "$EXISTING_CTID" -- sh -c "cd ${CHAT_PLUGINS} 2>/dev/null && cat llm/*.* load/*.* local/*.* uncensored-guard/*.* daily-chat/*.* 2>/dev/null | md5sum" \
        2>/dev/null || true
}

tg_connected() { pct exec "$EXISTING_CTID" -- grep -q '^TELEGRAM_BOT_TOKEN=.' "${DATA_DIR}/data/.env" 2>/dev/null; }

# /local is for Telegram, and stays once it is there: the Hermes app runs it too after Telegram > Disconnect.
local_wanted() { tg_connected || pct exec "$EXISTING_CTID" -- test -f "${CHAT_PLUGINS}/local/plugin.yaml" 2>/dev/null; }

# The last step of llm_tools: llama-remote runs in VM $1 (empty: no VM to connect) and Hermes reaches it; with
# $2 set, Hermes has also loaded the uncensored rules. Says what is wrong in the step's log.
llm_tools_ready() {
    local i ip port
    if [[ -n "$1" ]]; then
        llm_vm_cmd "$1" remote on || return 1
        ip="$(llm_val LAN_IP)"; port="$(llm_val PORT)"; port=$(( ${port:-8080} + 1 ))
        pct exec "$EXISTING_CTID" -- docker exec hermes curl -fs --max-time 5 "http://${ip}:${port}/health" >/dev/null 2>&1 \
            || { echo "Hermes cannot reach VM $1 on port ${port}; check the VM's firewall"; return 1; }
    fi
    [[ -n "$2" ]] || return 0
    for (( i = 0; i < 15; i++ )); do
        [[ "$(hmodels guard 2>/dev/null || true)" != on ]] || return 0
        sleep 2
    done
    echo "Hermes has not loaded the uncensored rules; choose Update to retry"
    return 1
}

# hermes-llm.sh tools: run by Install, Update, Telegram > Connect and after a local model is installed or repaired.
llm_tools() {
    local flag rc=0 only=() what="Uncensored rules and /local" vm="" n=3
    if ! local_wanted; then only=(--guard-only); what="Uncensored rules"; fi
    if [[ -n "${LLM_VM:-}" && -n "${LLM_DATA:-}" ]]; then :  # the caller has read the VM already
    else busy "Checking the GPU VM..."; llm_state || rc=$?; busy_done; fi
    if (( rc == 0 && ${#only[@]} == 0 )); then vm="$LLM_VM"; fi
    if [[ "${1:-}" == later ]]; then n=1; [[ -z "$vm" ]] || n=2; fi
    # /model lists the local server as "Local (n)"; older installs named it after the model.
    cfg_has_provider "$EXISTING_CTID" local && { hx "$EXISTING_CTID" config set providers.local.name Local >/dev/null 2>&1 || true; }
    if [[ "${1:-}" != later ]]; then  # the caller has set them already
        busy "Checking the /model shortcuts..."; cloud_shortcuts "$EXISTING_CTID" || { busy_done; warn "Could not set the /model shortcuts."; }
        busy_done
    fi
    flag="$(mktemp)"
    steps "$n" "$STEPS_LOG"
    if ! CHAT_FLAG="$flag" step "Adding ${what/U/u}" llm_chat_tools "${only[@]}"; then
        rm -f "$flag"
        warn "Uncensored models are not limited yet; choose Update to retry"
        return 1
    fi
    if [[ "${1:-}" == later ]]; then  # the caller restarts Hermes, so the rules are not loaded yet
        [[ -z "$vm" ]] || step "Connecting /local to VM ${vm}" llm_tools_ready "$vm" "" || true
    else
        if [[ -s "$flag" ]]; then step "Restarting Hermes" hermes_restart_step "$EXISTING_CTID" || true
        else step_skip "Restarting Hermes"; fi
        [[ -n "$vm" ]] || what="Uncensored rules"
        step "${what} ready" llm_tools_ready "$vm" 1 || true
    fi
    rm -f "$flag"
    case "$(hmodels mail-job 2>/dev/null | tail -n 1 || true)" in
        moved)   ok "Gmail action items ask Claude now; the local model is the backup" ;;
        unknown) info "Gmail action items: the script was changed by hand, so its model stays" ;;
    esac
    (( ${#only[@]} == 0 )) || return 0
    case "$rc" in
        0) ;;
        3) info "/local needs a model: Models > Local" ;;
        *) warn "/local: VM ${LLM_VM} is not answering; start it, then Update" ;;
    esac
}

# Configure llama.cpp: build, port and speed, with Repair and Update.
llm_server() {
    local id="$1" st on
    while true; do
        banner "Models > Local > Configure llama.cpp"
        if [[ -z "$S_SERVER" ]]; then  # read once; Repair and Update read it again
            busy "Checking VM ${id}..."
            # shellcheck disable=SC2016
            S_SERVER="$(vm_exec "$id" bash -c '. /etc/llama/env 2>/dev/null; t=$(readlink -f /opt/llama/current | sed -n "s|.*/releases/\([^/]*\).*|\1|p")
                echo "${t:-unknown build} in VM $1, port ${PORT:-8080}${TOKENS_PER_SEC:+, ${TOKENS_PER_SEC} tokens/s}"' _ "$id" || true)"
            S_ACTIVE=0; vm_exec "$id" systemctl is-active -q llama && S_ACTIVE=1
            busy_done
            llm_cache_save
        fi
        st="$S_SERVER"; on=off; (( S_ACTIVE )) && on=on
        if [[ "$on" == on ]]; then ok "${st}"
        else warn "Stopped: ${st}"; fi
        menu "Server|[${on}]" "Repair" "Update" "Back"
        case "$CHOICE" in
            Server) llm_server_toggle "$id" "$on"; menu_stay ;;
            Repair) llm_repair "$id" || true; llm_refresh "$id" ;;
            Update) info "Updating llama.cpp in VM ${id}; the model and settings stay"
                    LLM_PRESET=""; llm_run "$id" update || true; llm_refresh "$id" ;;
            Back)   return 0 ;;
        esac
    done
}

# Configure llama.cpp > Server: stops the server (frees the GPU; the model stays the loaded one) or starts it.
llm_server_toggle() {
    local id="$1" c
    if [[ "$2" == on ]]; then
        roles_read
        if [[ "$R_MAIN_P" == local && -n "$R_FB_P" ]]; then info "Hermes answers with the fallback model while it is stopped"
        elif [[ "$R_MAIN_P" == local ]]; then warn "The local model is main and there is no fallback: Hermes cannot reply"; fi
        question c "Stop the local model server? [y/N]: " || c="n"
        [[ "$c" =~ ^[Yy] ]] || { cancelled; return 0; }
        _WARNED=0  # read and answered, so the row can show the result at once
        busy "Stopping llama.cpp in VM ${id}..."
        if vm_exec "$id" systemctl stop llama; then busy_done; S_ACTIVE=0
        else busy_done; warn "Could not stop llama.cpp in VM ${id}"; fi
    else
        busy "Starting llama.cpp in VM ${id}..."
        vm_exec "$id" systemctl start llama || true
        if vm_exec "$id" systemctl is-active -q llama; then busy_done; S_ACTIVE=1
        else busy_done; S_ACTIVE=0; warn "Did not start. Repair sets it up again"; fi
    fi
    llm_cache_save
}

# Repair: re-runs setup-llama.sh install in the VM (finished steps are skipped), then updates Hermes.
llm_repair() {
    local id="$1"
    info "Repairing the local LLM in VM ${id}"
    LLM_PRESET=""
    llm_run "$id" install || return 1
    LLM_DATA="$(vm_exec "$id" cat /etc/llama/env)" || { warn "Could not read the local LLM settings from VM $id."; return 1; }
    LLM_VM="$id"
    LLM_QUIET=1 llm_point_hermes
}

# Download a model: built-in models not on disk yet, or any Hugging Face GGUF that fits; then switches to it.
llm_download() {
    local id="$1" list name label state opts=() args="" repo out rc=0 vram ram file gb rec
    banner "Models > Local > Download a model"
    if [[ -z "$S_PRESETS" ]]; then  # read once; a switch or a removal reads it again
        busy "Checking VM ${id}..."
        S_PRESETS="$(llm_vm_cmd "$id" presets || true)"
        busy_done
        llm_cache_save
    fi
    list="$S_PRESETS"
    while IFS='|' read -r name label state; do
        [[ -n "$name" && -z "$state" ]] && opts+=("${label}")
    done <<<"$list"
    choose_long "Built-in models not downloaded yet, or any GGUF from Hugging Face" "Other model" "--|Models" "${opts[@]}"
    case "$CHOICE" in
        Back) return 0 ;;
        "Other model")
            info "Find a model on huggingface.co (search \"GGUF\") and copy its name"
            cont "from the page title, for example: unsloth/gpt-oss-20b-GGUF"
            question repo "Hugging Face repo (owner/name or link): " || repo=""
            [[ -n "$repo" ]] || { cancelled "No model chosen"; return 0; }
            out="$(llm_vm_cmd "$id" fits "$repo")" || rc=$?
            read -r _ vram ram <<<"$(head -n 1 <<<"$out")"
            case "$rc" in
                0) ;;
                3) warn "Nothing in ${repo} fits VM ${id} (${vram} GB GPU + ${ram} GB RAM)"; return 0 ;;
                *) warn "No GGUF models in ${repo} (or private / misspelt)"; return 0 ;;
            esac
            # The VM saves the path in a file it runs as root, so only plain names (FILE_RE in llama-remote.py)
            out="$(tail -n +2 <<<"$out" | grep -E '^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*\.gguf\|' || true)"
            [[ -n "$out" ]] || { warn "The file names in ${repo} cannot be used"; return 0; }
            opts=()
            while IFS='|' read -r file gb rec; do
                opts+=("${file##*/}|${gb} GB${rec:+  recommended}")
            done <<<"$out"
            choose_long "Files that fit VM ${id} (${vram} GB GPU + ${ram} GB RAM)" "${opts[@]}"
            case "$CHOICE" in
                Back) return 0 ;;
                *)    while IFS='|' read -r file gb rec; do [[ "${file##*/}" == "$CHOICE" ]] && break; done <<<"$out" ;;
            esac
            repo="${repo#https://huggingface.co/}"; repo="${repo%%/tree/*}"; repo="${repo%%/blob/*}"; repo="${repo%/}"
            if [[ "${repo,,}" != *qwen* ]]; then
                warn "This is not a Qwen model, so the reply settings may not suit it."
                cont "Hermes needs working tool calls; the test at the end shows whether they work."
            fi
            label="${CHOICE%.gguf}"; label="${repo##*/} (${label/-00001-of-[0-9][0-9][0-9][0-9][0-9]/})"
            args="switch ${repo} ${file}" ;;
        *)
            while IFS='|' read -r name label state; do [[ "$label" == "$CHOICE" && -z "$state" ]] && break; done <<<"$list"
            args="switch ${name}" ;;
    esac
    llm_switch_to "$id" "$args" "$label"
}

# Asks, then runs setup-llama.sh switch in the VM and points Hermes at the new model.
llm_switch_to() {
    local id="$1" args="$2" label="$3" fb c main
    echo ""
    info "${label}"
    fb="$(backup_model_get "$EXISTING_CTID")"; main="$(cfg_model "$EXISTING_CTID")"; main="$(provider_name "${main%%|*}")"
    if [[ "$main" =~ ^[A-Zx] && "$main" != Local ]]; then info "It takes a few minutes; ${main} keeps answering meanwhile"  # a cloud main model
    elif [[ -n "$fb" ]]; then cont "Replies use the fallback model (${fb% (*}) for a few minutes while it switches."
    else warn "No fallback: Hermes cannot reply for a few minutes while it switches"; fi
    question c "Switch to this model? [Y/n]: " || { (( ! _BACK )) || { cancelled; return 0; }; c="y"; }
    [[ "$c" =~ ^[Nn] ]] && { cancelled; return 0; }

    info "Switching VM ${id}. This runs in the VM and shows here."
    LLM_PRESET=""
    # llm_run and the lines from the VM say why, and whether the previous model runs again
    if ! llm_run "$id" "$args"; then
        llm_refresh "$id"
        return 1
    fi
    llm_refresh "$id"
    LLM_DATA="$(vm_exec "$id" cat /etc/llama/env)" || { warn "Could not read the local LLM settings from VM $id."; return 1; }
    LLM_VM="$id"
    llm_point_hermes
}

action_local_llm() {
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed yet."
    ensure_host_deps
    LLM_DATA=""
    # The VM's settings are the source of truth; the host copy is a backup.
    local rc=0
    llm_from_vm "$@" || rc=$?
    if (( rc == 3 )) && [[ -f "$LLM_ENV" ]]; then
        warn "Using the copy of the local LLM settings saved on the host (${LLM_ENV})."
        LLM_DATA="$(cat "$LLM_ENV")"
    elif (( rc )); then
        return 1
    fi
    llm_point_hermes
}

# With LLM_QUIET=1 (Repair) a line that only confirms what was already so is left out.
say() { [[ "${LLM_QUIET:-}" == 1 ]] || "$@"; }

# The /model shortcuts of the cloud providers Hermes has a key for, as "name provider model".
cloud_aliases() {
    local names
    names="$(pct exec "$1" -- sed -nE 's/^([A-Z_]+)=.+/\1/p' "${DATA_DIR}/data/.env" 2>/dev/null || true)"
    if grep -qx ANTHROPIC_API_KEY <<<"$names"; then
        printf '%s\n' "haiku anthropic $LLM_HAIKU" "sonnet anthropic $LLM_SONNET" "opus anthropic $LLM_OPUS"
    fi
    if grep -qx OPENAI_API_KEY <<<"$names"; then printf '%s\n' "sol openai-api $OPENAI_MODEL" "astra openai-api $OPENAI_STRONG"; fi
    if grep -qx VENICE_API_KEY <<<"$names"; then printf '%s\n' "deepseek venice $VENICE_MODEL" "uncensored venice $VENICE_FREE"; fi
}

# The /model shortcuts in Hermes' settings, in the same form.
saved_aliases() {
    pct exec "$1" -- awk '
        function put() { if (n != "") print n, p, m; n = p = m = "" }
        /^[^[:space:]#]/ { put(); t = $1; next }
        t == "model_aliases:" && /^  [^[:space:]#]/ { put(); n = $1; sub(/:$/, "", n); next }
        t == "model_aliases:" && ($1 == "provider:" || $1 == "model:") {
            gsub(/["\047]/, "", $2); if ($1 == "model:") m = $2; else p = $2 }
        END { put() }' "${DATA_DIR}/data/config.yaml" 2>/dev/null || true
}

# Hermes has no Venice of its own, so it is added as a named provider. Venice's own system prompt is left out.
venice_provider() {
    ! cfg_has_provider "$1" venice || return 0
    { hx "$1" config set providers.venice.name Venice \
        && hx "$1" config set providers.venice.key_env VENICE_API_KEY \
        && hx "$1" config set providers.venice.default_model "$VENICE_MODEL" \
        && hx "$1" config set providers.venice.extra_body.venice_parameters.include_venice_system_prompt false \
        && hx "$1" config set providers.venice.base_url "$VENICE_URL"; } </dev/null >/dev/null 2>&1
}

# Writes the shortcuts that are missing or name another model; returns 1 when one could not be saved.
cloud_shortcuts() {
    local ctid="$1" have want name p m rc=0
    have="$(saved_aliases "$ctid")"; want="$(cloud_aliases "$ctid")"
    if grep -q ' venice ' <<<"$want"; then venice_provider "$ctid" || return 1
    elif grep -qxF "$OLD_SHORTCUT" <<<"$have"; then cfg_drop_entry "$ctid" model_aliases deepseek; fi
    while read -r name p m; do
        [[ -n "$name" ]] || continue
        ! grep -qxF "$name $p $m" <<<"$have" || continue
        { hx "$ctid" config set "model_aliases.${name}.provider" "$p" \
            && hx "$ctid" config set "model_aliases.${name}.model" "$m"; } </dev/null >/dev/null 2>&1 || rc=1
    done <<<"$want"
    return "$rc"
}

# Points Hermes at the local model described by LLM_DATA, then tests it.
llm_point_hermes() {
    local key ip port model ctx base
    key="$(llm_val LLAMA_API_KEY)"; ip="$(llm_val LAN_IP)"; port="$(llm_val PORT)"
    model="$(llm_val MODEL_ALIAS)"; ctx="$(llm_val CTX)"
    if [[ -z "$ip" && -r /dev/tty ]]; then
        # Settings saved by an older setup-llama.sh have no address; ask once.
        question ip "GPU VM IP address (shown by 'setup-llama.sh > Status'): " || ip=""
        if (( _BACK )); then warn "Hermes does not use this model yet: no address given"; return 1; fi
    fi
    [[ -n "$key" && -n "$ip" && -n "$port" && -n "$model" ]] \
        || fail "Local LLM settings incomplete. In the GPU VM: setup-llama.sh > Install"
    base="http://${ip}:${port}/v1"

    say working "Checking the local model at ${base}..."
    # A model that is just being loaded on demand answers only once it is there
    if ! curl -fsS --connect-timeout 5 --max-time 300 -H "Authorization: Bearer ${key}" "${base}/models" >/dev/null 2>&1; then
        fail "Local LLM: no answer at ${base}. GPU VM on? setup-llama.sh > Status"
    fi
    say ok "Local model is online (${model})."

    local ctid="$EXISTING_CTID" pid pname prev asmain=1 had=0 c oldp oldm oldb saved=1 names
    # Provider and /model shortcut stay "local"; the model name and display name follow the loaded model.
    pid="local"; pname="$(llm_val MODEL_LABEL)"; pname="${pname:-$model}"
    prev="$(cfg_model "$ctid")"
    IFS='|' read -r oldp oldm oldb <<<"$prev"
    cfg_has_provider "$ctid" "$pid" && had=1
    # A cloud main model stays main unless asked (Models > Main > Local); a first local install asks.
    if [[ "${LLM_MAIN:-}" != 1 && -n "$oldp$oldm" && "$oldp" != "$pid" && "$oldb" != "$base" ]]; then
        asmain=0
        if (( ! had )) && [[ -r /dev/tty ]]; then
            question c "Use the local model as the main model? [Y/n]: " || c="n"
            [[ "$c" =~ ^[Nn] ]] || asmain=1
        fi
    fi
    busy "Pointing Hermes at the local model..."
    hx "$ctid" config set LLAMA_API_KEY "$key" >/dev/null 2>&1 || fail "Could not save the API key in Hermes."
    # A named provider shows by name in /model instead of "Custom endpoint".
    { hx "$ctid" config set "providers.${pid}.name" Local \
        && hx "$ctid" config set "providers.${pid}.base_url" "$base" \
        && hx "$ctid" config set "providers.${pid}.key_env" LLAMA_API_KEY \
        && hx "$ctid" config set "providers.${pid}.default_model" "$model" \
        && hx "$ctid" config set "providers.${pid}.context_length" "${ctx:-65536}"; } >/dev/null 2>&1 || saved=0
    # Not saved and no provider there: it is added to the file below
    (( saved )) || ! cfg_has_provider "$ctid" "$pid" || fail "Could not save the model settings in Hermes."
    if (( asmain )); then
        { hx "$ctid" config set model.provider "$pid" \
            && hx "$ctid" config set model.default "$model" \
            && hx "$ctid" config set model.context_length "${ctx:-65536}"; } >/dev/null 2>&1 \
            || fail "Could not make the local model the main model in Hermes."
        # model.base_url overrides the named provider; older installs set it.
        cfg_model_unset "$ctid" base_url key_env || fail "Could not edit config.yaml in Hermes."
    fi
    if [[ -n "$oldp" && "$oldp" != "$pid" && "$oldb" == "$base" ]]; then
        { cfg_drop_entry "$ctid" providers "$oldp" && cfg_drop_entry "$ctid" model_aliases "$oldp"; } \
            || warn "Could not remove the old ${oldp} entry from Hermes."
    fi
    { hx "$ctid" config set "model_aliases.${pid}.provider" "$pid" \
        && hx "$ctid" config set "model_aliases.${pid}.model" "$model"; } >/dev/null 2>&1 \
        || { busy_done; warn "Could not set the /model ${pid} shortcut."; }
    if ! cfg_has_provider "$ctid" "$pid"; then
        pct exec "$ctid" -- bash -c "grep -q '^providers:' ${DATA_DIR}/data/config.yaml 2>/dev/null \
            || printf '\nproviders:\n  %s:\n    name: \"%s\"\n    base_url: %s\n    key_env: LLAMA_API_KEY\n    default_model: %s\n    context_length: %s\n' \
                '${pid}' 'Local' '${base}' '${model}' '${ctx:-65536}' >> ${DATA_DIR}/data/config.yaml"
        cfg_has_provider "$ctid" "$pid" \
            || fail "Could not add the ${pname} provider to Hermes. See Logs, then retry."
    fi
    busy_done
    if (( asmain )); then say ok "Hermes now uses the local model by default: ${pname} (/model ${pid})."
    else say ok "Local model: ${pname} (/model ${pid}). Main stays $(provider_name "${oldp:-$oldm}")."; fi
    llm_effort "$ctid" "$base" "$key" "$model" "$(llm_val THINKING)"
    # Hermes cannot tell that a custom model reads images, so say so. Older setups (no VISION) are left as they are.
    (( asmain )) && case "$(llm_val VISION)" in
        gpu|cpu) hx "$ctid" config set agent.image_input_mode native >/dev/null 2>&1 \
                     && say ok "Images go straight to the local model." \
                     || warn "Could not turn on image reading in Hermes." ;;
        off)     hx "$ctid" config set agent.image_input_mode auto >/dev/null 2>&1 || true
                 say info "This model reads text only; Hermes handles images the usual way" ;;
    esac

    # Cloud models stay one command away.
    names="$(cloud_aliases "$ctid" | awk '{ printf "%s%s", s, $1; s = ", " }')"
    if [[ -z "$names" ]]; then say info "No cloud key, so no /model shortcuts. Add: Models > Main"
    elif cloud_shortcuts "$ctid"; then say ok "Cloud shortcuts: /model ${names}"
    else warn "Could not set the /model shortcuts."; fi
    (( asmain )) && local_fallback "$ctid" "$pid" "$prev"

    llm_tools later || true
    [[ "${LLM_QUIET:-}" != 1 ]] || busy "Restarting Hermes..."
    hermes_restart "$ctid"; busy_done
    smoke_test "$ctid" || return 1
    (( asmain )) && [[ "${LLM_QUIET:-}" != 1 ]] || return 0
    echo ""
    ok "Hermes works on the local GPU for free."
    if pct exec "$ctid" -- grep -q '^ANTHROPIC_API_KEY=.' "${DATA_DIR}/data/.env" 2>/dev/null; then
        cont "In any chat, put /model sonnet --once or /model opus --once before a question that needs Claude."
    fi
    if pct exec "$ctid" -- grep -q '^OPENAI_API_KEY=.' "${DATA_DIR}/data/.env" 2>/dev/null; then
        cont "In any chat, put /model sol --once or /model astra --once before a question that needs OpenAI."
    fi
    cont "/model ${pid} switches back to it. To use a cloud model for everything: choose Models > Main."
    echo ""
}

# --- Fallback model ----------------------------------------------------------
# Fallback providers as "id|Label|ENVVAR|where to get a key".
FB_PROVIDERS=(
    "anthropic|Anthropic|ANTHROPIC_API_KEY|console.anthropic.com > API keys > Create key"
    "openai-api|OpenAI|OPENAI_API_KEY|platform.openai.com > API keys > Create new secret key"
    "gemini|Google|GEMINI_API_KEY|aistudio.google.com > Get API key > Create API key"
    "openrouter|OpenRouter|OPENROUTER_API_KEY|openrouter.ai > Keys > New key (needs credits)"
    "venice|Venice|VENICE_API_KEY|venice.ai > Settings > API > Generate new key (needs credits)"
)

# Recommended models of provider $1 for a role ($2: main or fallback), best first; they lead the list.
fallback_models() {
    case "$1" in
        anthropic)  if [[ "${2:-}" == main ]]; then echo "$LLM_HAIKU $LLM_SONNET $LLM_OPUS"
                    else echo "$LLM_SONNET $LLM_HAIKU $LLM_OPUS"; fi ;;
        openai-api) echo "$OPENAI_MODEL $OPENAI_STRONG" ;;
        gemini)     echo "$GEMINI_MODEL" ;;
        openrouter) echo "$BACKUP_MODEL $BACKUP_STRONG" ;;
        venice)     echo "$VENICE_MODEL $VENICE_FREE" ;;
    esac
}

fb_key_save() {  # fb_key_save <ctid> <VAR> <key>
    printf '%s\n' "$3" | pct exec "$1" -- bash -c "umask 077; f='${DATA_DIR}/data/.env'; touch \"\$f\"
sed -i '/^$2=/d' \"\$f\"; [ -z \"\$(tail -c1 \"\$f\")\" ] || echo >> \"\$f\"; IFS= read -r k; echo \"$2=\$k\" >> \"\$f\"; chmod 600 \"\$f\""
}

# Prints provider $1's chat models as "id|name", newest first, using key $2 (sent on stdin).
# Returns 1 when the key is rejected, 2 when the provider is unreachable.
fb_list_models() {
    local p="$1" key="$2" url hdr out code body
    case "$p" in
        anthropic)  url="https://api.anthropic.com/v1/models?limit=1000"
                    hdr=$(printf 'header = "x-api-key: %s"\nheader = "anthropic-version: 2023-06-01"' "$key") ;;
        openai-api) url="https://api.openai.com/v1/models"; hdr=$(printf 'header = "Authorization: Bearer %s"' "$key") ;;
        gemini)     url="https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000"
                    hdr=$(printf 'header = "x-goog-api-key: %s"' "$key") ;;
        openrouter) url="https://openrouter.ai/api/v1/key"; hdr=$(printf 'header = "Authorization: Bearer %s"' "$key") ;;
        venice)     url="${VENICE_URL}/api_keys/rate_limits"; hdr=$(printf 'header = "Authorization: Bearer %s"' "$key") ;;
    esac
    out=$(printf '%s\n' "$hdr" | curl -s --max-time 30 -K - -w '\n%{http_code}' "$url" 2>/dev/null || true)
    code="${out##*$'\n'}"; body="${out%$'\n'*}"
    case "$code" in 200) ;; 400|401|403) return 1 ;; *) return 2 ;; esac
    # These two list their models without looking at the key.
    case "$p" in
        openrouter) body=$(curl -s --max-time 30 https://openrouter.ai/api/v1/models 2>/dev/null) || return 2 ;;
        venice)     body=$(curl -s --max-time 30 "${VENICE_URL}/models?type=text" 2>/dev/null) || return 2 ;;
    esac
    case "$p" in
        anthropic)  jq -r '.data[] | "\(.id)|\(.display_name // .id)"' <<<"$body" ;;
        openai-api) jq -r '.data | sort_by(-.created)[] | .id
                        | select(test("^(gpt-|o[0-9]|chatgpt-)"))
                        | select(test("audio|tts|realtime|transcribe|image|search|embed|instruct|moderation") | not)
                        | "\(.)|\(.)"' <<<"$body" ;;
        gemini)     jq -r '.models[] | select(.supportedGenerationMethods | index("generateContent"))
                        | select(.name | test("gemini")) | "\(.name | sub("^models/"; ""))|\(.displayName // .name)"' <<<"$body" ;;
        openrouter) jq -r '.data | sort_by(-.created)[] | select((.supported_parameters // []) | index("tools"))
                        | "\(.id)|\(.name // .id)"' <<<"$body" ;;
        # Private models only: Venice says it stores nothing of those; the others go on to another company.
        venice)     jq -r '.data | sort_by(-.created)[] | select(.model_spec | .privacy == "private"
                        and .capabilities.supportsFunctionCalling == true and .offline != true)
                        | "\(.id)|\(.model_spec.name // .id)"' <<<"$body" ;;
    esac 2>/dev/null || true
}

# Sets FB_MODEL to a model of provider $1 picked from list $2 ("id|name" lines); returns 1 on Back.
pick_fallback_model() {
    local p="$1" list="$2" cur="$3" m id name opts=() n=0
    local -A seen=()
    FB_MODEL=""
    for m in $(fallback_models "$p" "${4,,}"); do
        name=$(awk -F'|' -v i="$m" '$1 == i { print $2; exit }' <<<"$list")
        if (( n == 0 )); then opts+=("${m}|${name:+${name}, }recommended"); else opts+=("${m}|${name}"); fi
        seen["$m"]=1; n=$((n + 1))
    done
    while IFS='|' read -r id name; do
        [[ -z "$id" || -n "${seen[$id]:-}" ]] && continue
        seen["$id"]=1; [[ "$name" == "$id" ]] && name=""
        opts+=("${id}${name:+|${name}}")
    done <<<"$list"
    [[ "$cur" == *" (${p})" ]] && cur="${4:-Fallback} now: ${cur%% (*}" || cur="${#opts[@]} models"
    choose_long "$cur" "${opts[@]}"
    [[ "$CHOICE" == Back ]] && return 1
    FB_MODEL="$CHOICE"
}

# Saves provider $2 and model $3 as the fallback (old config: config.yaml.bak).
fallback_apply() {
    local ctid="$1" p="$2" m="$3"
    pct exec "$ctid" -- cp -p "${DATA_DIR}/data/config.yaml" "${DATA_DIR}/data/config.yaml.bak" 2>/dev/null || true
    backup_model_set "$ctid" "$p" "$m" || fail "Could not edit config.yaml (old copy: config.yaml.bak)."
    [[ "$(backup_model_get "$ctid")" == "${m} (${p})" ]] || fail "config.yaml did not take the change (old copy: config.yaml.bak)."
}

# Returns 0 when key $1 gets a reply from model $2, 2 when OpenRouter is unreachable.
openrouter_check() {
    local out code msg
    working "Testing the key with ${2} (one tiny paid request)..."
    out=$(printf 'header = "Authorization: Bearer %s"\n' "$1" | curl -s --max-time 60 -K - -w '\n%{http_code}' \
        https://openrouter.ai/api/v1/chat/completions -H "Content-Type: application/json" \
        -d "{\"model\":\"${2}\",\"messages\":[{\"role\":\"user\",\"content\":\"Reply with exactly: ok\"}],\"max_tokens\":10}" \
        2>/dev/null || true)
    code="${out##*$'\n'}"
    msg=$(jq -r '.error.message // empty' <<<"${out%$'\n'*}" 2>/dev/null || true)
    case "$code" in
        200)     ok "OpenRouter key works." ;;
        401|403) warn "OpenRouter rejected that key. Copy it again from openrouter.ai > Keys."; return 1 ;;
        402)     warn "No credits: add at openrouter.ai > Settings > Credits or raise key limit"; return 1 ;;
        404)     warn "OpenRouter has no model ${2}. Check the ID at openrouter.ai/models."; return 1 ;;
        000|"")  warn "Could not reach openrouter.ai from this host."; return 2 ;;
        *)       warn "OpenRouter test failed (HTTP ${code})${msg:+: ${msg}}"; return 1 ;;
    esac
}

# Saved keys from Hermes' .env, read once per screen: KEYS[<VAR>]=key (Google may be GOOGLE_API_KEY).
declare -A KEYS=() PICK=()
keys_load() {
    local line
    KEYS=()
    while IFS= read -r line; do
        [[ "$line" =~ ^([A-Z_]+)=(.+)$ ]] && KEYS[${BASH_REMATCH[1]}]="${BASH_REMATCH[2]}"
    done < <(pct exec "$EXISTING_CTID" -- cat "${DATA_DIR}/data/.env" 2>/dev/null || true)
    [[ -n "${KEYS[GEMINI_API_KEY]:-}" || -z "${KEYS[GOOGLE_API_KEY]:-}" ]] || KEYS[GEMINI_API_KEY]="${KEYS[GOOGLE_API_KEY]}"
}

# Provider rows for Main or Fallback: "<Label>|[on]  key ends 1a2b"; $1 is the provider in use.
provider_rows() {
    local e p label var where k st
    for e in "${FB_PROVIDERS[@]}"; do
        IFS='|' read -r p label var where <<<"$e"
        k="${KEYS[$var]:-}"; st="[off]"; [[ "$p" == "$1" ]] && st="[on] "
        if [[ -n "$k" ]]; then ROWS+=("${label}|${st}  key ends ${k: -4}"); else ROWS+=("${label}|${st}  no key"); fi
    done
}

# Main and fallback provider and model, into R_MAIN_P/M and R_FB_P/M (roles_read).
# Keys and roles for the Main and Fallback screens: read from the container once, and again after a choice
# that may have changed them (CFG_FRESH=1), never on a plain redraw or Back.
CFG_FRESH=1
cfg_load() { (( CFG_FRESH )) || return 0; keys_load; roles_read; CFG_FRESH=0; }
roles_read() {
    local fb
    IFS='|' read -r R_MAIN_P R_MAIN_M _ <<<"$(cfg_model "$EXISTING_CTID")"
    fb="$(backup_model_get "$EXISTING_CTID")"; R_FB_P=""; R_FB_M=""
    if [[ -n "$fb" ]]; then R_FB_P="${fb##* (}"; R_FB_P="${R_FB_P%)}"; R_FB_M="${fb% (*}"; fi
}

# API key of provider $2: asks for it, checks it with the provider, saves it. Sets PK_RC and PK_LIST.
key_enter() {
    local ctid="$EXISTING_CTID" p="$1" label="$2" var="$3" where="$4" old="${KEYS[$3]:-}" key c rc=0
    if [[ -n "$old" ]]; then
        question c "Replace the saved ${label} key? [y/N]: " || c="n"
        [[ "$c" =~ ^[Yy] ]] || { cancelled; return 1; }
    fi
    cont "Get a key: ${where}"
    question -s key "Paste the ${label} API key (typing is hidden): " || key=""
    key="${key//[[:space:]]/}"
    [[ -n "$key" ]] || { cancelled "No API key entered"; return 1; }
    busy "Checking the key with ${label}..."
    PK_LIST=$(fb_list_models "$p" "$key") || rc=$?
    busy_done
    (( rc == 1 )) && { warn "${label} rejected that key. Copy it again. Nothing changed."; return 1; }
    [[ "$var" == GEMINI_API_KEY ]] && pct exec "$ctid" -- sed -i '/^GOOGLE_API_KEY=/d' "${DATA_DIR}/data/.env" 2>/dev/null
    fb_key_save "$ctid" "$var" "$key" || fail "Could not save the key."
    PK_RC=$rc; KEYS[$var]="$key"
    if (( rc == 2 )); then warn "Key saved, ends ${key: -4}; ${label} unreachable, not checked"
    else ok "Key accepted, ends ${key: -4}"; fi
    roles_read
    if [[ "$p" == venice ]]; then  # a new provider for Hermes: it restarts to use it
        working "Adding Venice to Hermes..."
        if cloud_shortcuts "$ctid"; then ok "In any chat: /model deepseek or /model uncensored"
        else warn "Could not add Venice to Hermes; choose Update to retry"; fi
    fi
    if [[ "$p" == venice || "$R_MAIN_P" == "$p" || "$R_FB_P" == "$p" ]]; then working "Restarting Hermes..."; hermes_restart "$ctid"; busy_done; fi
    return 0
}

# Makes model $3 of provider $2 the main ($1 = main) or fallback model.
role_apply() {
    local ctid="$EXISTING_CTID" role="$1" p="$2" m="$3" label="$4"
    pct exec "$ctid" -- cp -p "${DATA_DIR}/data/config.yaml" "${DATA_DIR}/data/config.yaml.bak" 2>/dev/null || true
    [[ "$p" != venice ]] || venice_provider "$ctid" || fail "Could not add Venice to Hermes (old config: config.yaml.bak)."
    if [[ "$role" == fallback ]]; then
        fallback_apply "$ctid" "$p" "$m"
        working "Restarting Hermes..."
        hermes_restart "$ctid"
        ok "Fallback: ${m} via ${label} when the main model fails"
        [[ "$p" == openrouter ]] && cont "Spending stops at the key's credit limit. Usage: openrouter.ai > Activity."
        return 0
    fi
    hx "$ctid" config set model.provider "$p" >/dev/null 2>&1 || fail "Could not set the main model (old config: config.yaml.bak)."
    hx "$ctid" config set model.default "$m" >/dev/null 2>&1 || fail "Could not set the main model (old config: config.yaml.bak)."
    # The local model's context size, address and image setting do not suit a cloud model.
    cfg_model_unset "$ctid" context_length base_url key_env
    hx "$ctid" config set agent.image_input_mode auto >/dev/null 2>&1 || true
    cloud_shortcuts "$ctid" || warn "Could not set the /model shortcuts."
    working "Restarting Hermes..."
    hermes_restart "$ctid"
    smoke_test "$ctid" || true
    ok "Main: ${m} via ${label}"
    return 0
}

# Status line of a screen under Main: which model is main now, green when it is one of provider $1.
main_now() {
    local t="Main now: ${R_MAIN_M:-no model set}${R_MAIN_P:+ ($(provider_name "$R_MAIN_P"))}"
    if [[ -z "$R_MAIN_P$R_MAIN_M" ]]; then warn "No main model: Hermes cannot reply"
    elif [[ "$R_MAIN_P" == "$1" ]]; then ok "$t"
    else info "$t"; fi
}

# One provider for Main or Fallback ($1): Model, API key and Remove key, and for Fallback its switch. Under Main
# a model becomes the main one when it is chosen.
provider_screen() {
    local role="$1" p="$2" label="$3" var="$4" where="$5" Role key m cp cm c rc=0 checked=0 opts=()
    Role="Main"; [[ "$role" == fallback ]] && Role="Fallback"
    PK_LIST=""; PK_RC=0
    while true; do
        banner "${Role} model > ${label}"
        cfg_load; key="${KEYS[$var]:-}"
        if [[ "$role" == main ]]; then cp="$R_MAIN_P"; cm="$R_MAIN_M"; else cp="$R_FB_P"; cm="$R_FB_M"; fi
        m="${PICK[$role:$p]:-}"
        [[ -n "$m" || "$cp" != "$p" ]] || m="$cm"
        if [[ -z "$m" && "$role" != main ]]; then m="$(fallback_models "$p" "$role" | awk '{print $1}')"; fi
        if [[ -z "$key" ]]; then info "No key: get one at ${where%% >*}"
        else
            if (( ! checked )); then
                busy "Checking the key with ${label}..."; rc=0; PK_LIST=$(fb_list_models "$p" "$key") || rc=$?; PK_RC=$rc; busy_done
                checked=1
            fi
            case "$PK_RC" in
                0) ok "Key ends ${key: -4}, accepted" ;;
                1) warn "Key ends ${key: -4}, rejected. Choose API key to replace it" ;;
                *) warn "Key ends ${key: -4}, not checked: ${label} unreachable" ;;
            esac
        fi
        if [[ "$role" == main ]]; then main_now "$p"; opts=()
        elif [[ "$cp" == "$p" ]]; then opts=("Fallback|[on]")
        else opts=("Fallback|[off]"); fi
        if [[ -n "$key" ]]; then opts+=("Model${m:+|${m}}" "API key|ends ${key: -4}"); else opts+=("Model${m:+|${m}}" "API key|none"); fi
        [[ -n "$key" && "$R_MAIN_P" != "$p" && "$R_FB_P" != "$p" ]] && opts+=("Remove key")
        # Fixed options
        menu "${opts[@]}" "Back"
        [[ "$CHOICE" == Back ]] || CFG_FRESH=1
        case "$CHOICE" in
            Back) return 0 ;;
            Fallback)
                if [[ "$cp" == "$p" ]]; then
                    question c "Turn off the fallback model? [y/N]: " || c="n"
                    [[ "$c" =~ ^[Yy]$ ]] || { cancelled "Fallback stays on"; continue; }
                    backup_model_clear "$EXISTING_CTID" || fail "Could not edit config.yaml."
                    hermes_restart "$EXISTING_CTID"
                    ok "Fallback off. The ${label} key stays saved"; menu_stay
                    continue
                fi
                ;;&
            Model)
                if [[ -z "$key" ]]; then key_enter "$p" "$label" "$var" "$where" || { menu_pause; continue; }; checked=1; fi
                if [[ "$role" == main ]] && (( PK_RC == 1 )); then
                    warn "${label} rejected the key. Choose API key to replace it"; menu_pause; continue
                fi
                (( PK_RC == 2 )) && info "${label} unreachable: showing the recommended models"
                pick_fallback_model "$p" "$PK_LIST" "${cm} (${cp})" "$Role" || continue
                [[ "$role" == main ]] || PICK[$role:$p]="$FB_MODEL"
                if [[ "$cp" == "$p" && "$FB_MODEL" == "$cm" ]]; then menu_back; continue; fi  # in use already
                # A main model takes effect at once; a fallback one too while this provider is the fallback.
                [[ "$role" == main || "$cp" == "$p" ]] || continue
                m="$FB_MODEL"; key="${KEYS[$var]}"  # a key entered just now
                ;;&
            "API key")
                key_enter "$p" "$label" "$var" "$where" && checked=1
                menu_stay ;;  # the status line and the row show the key; a rejected one is a warning
            "Remove key")
                question c "Remove the saved ${label} key? [y/N]: " || c="n"
                if [[ "$c" =~ ^[Yy] ]]; then
                    c="/^${var}=/d"; [[ "$var" == GEMINI_API_KEY ]] && c+="; /^GOOGLE_API_KEY=/d"
                    pct exec "$EXISTING_CTID" -- sed -i "$c" "${DATA_DIR}/data/.env" 2>/dev/null || fail "Could not edit the key file."
                    checked=0; PK_LIST=""
                    menu_stay
                else cancelled; fi ;;
            *)  # a new main model, Fallback on, or a new fallback model
                if [[ -z "$key" ]]; then key_enter "$p" "$label" "$var" "$where" || { menu_pause; continue; }; key="${KEYS[$var]}"; checked=1; fi
                (( PK_RC == 1 )) && { warn "${label} rejected the key. Choose API key to replace it"; menu_pause; continue; }
                if [[ "$p" == openrouter ]]; then
                    rc=0; openrouter_check "$key" "$m" || rc=$?
                    (( rc == 1 )) && { info "Nothing changed."; menu_pause; continue; }
                    (( rc == 2 )) && warn "Setting it anyway; Hermes tests it on first use."
                fi
                role_apply "$role" "$p" "$m" "$label"
                # the screen shows the result; the Fallback spending note of OpenRouter and warnings stay on screen
                if [[ "$role:$p" != fallback:openrouter ]] && (( ! _WARNED )); then menu_stay; else menu_pause; fi ;;
        esac
    done
}

# Models > Main > Local: a downloaded model chosen under Model becomes the main one; one not running is loaded first.
local_main_screen() {
    local m name mlabel state gb rc opts=() ROWS=()
    while true; do
        banner "Main model > Local"
        llm_summary; cfg_load
        if [[ -n "$S_VM" && "$S_DEMAND" == on ]] && (( S_ACTIVE )); then ok "${S_LABEL:-Local model} on demand in VM ${S_VM}"
        elif [[ -n "$S_VM" ]] && (( S_ACTIVE )); then ok "${S_LABEL:-Local model} running in VM ${S_VM}"
        elif [[ -n "$S_VM" ]]; then warn "Stopped in VM ${S_VM}. Models > Local > Configure llama.cpp starts it"
        else warn "GPU VM not answering"; fi
        main_now local
        m=Model; [[ "$R_MAIN_P" != local ]] || m="Model|${R_MAIN_M}"
        ROWS=(); [[ -z "$S_VM" ]] || switch_rows
        menu "$m" "${ROWS[@]}" "Back"
        case "$CHOICE" in
            Back)  return 0 ;;
            "Load on demand") llm_demand_toggle "$S_VM"; menu_stay; continue ;;
            "Thinking mode") llm_thinking "$S_VM"; menu_stay; continue ;;
            Model) ;;  # below
        esac
        opts=(); state=running
        if [[ -n "$S_VM" ]]; then
            while IFS='|' read -r name mlabel state gb; do
                [[ -n "$name" ]] || continue
                if [[ "$state" == running ]]; then opts+=("${mlabel}|[on]   ${gb} GB")
                else opts+=("${mlabel}|[off]  ${gb} GB"); fi
            done <<<"$S_LIST"
            state=running
        fi
        if (( ${#opts[@]} )); then
            m=Running; (( S_ACTIVE )) || m=Stopped
            choose_long "${m}: ${S_LABEL}" "${opts[@]}"
            [[ "$CHOICE" != Back ]] || continue
            while IFS='|' read -r name mlabel state gb; do [[ "$mlabel" == "$CHOICE" ]] && break; done <<<"$S_LIST"
        fi
        if [[ "$state" == running && "$R_MAIN_P" == local ]]; then menu_back; continue; fi  # in use already
        CFG_FRESH=1; rc=0
        if [[ "$state" == running ]]; then LLM_MAIN=1 action_local_llm || rc=1
        elif llm_name_taken "$S_LIST" "$mlabel"; then rc=1
        else LLM_MAIN=1 llm_switch_to "$S_VM" "switch ${name}" "$mlabel" || rc=1; fi
        # the status line shows the result; a problem stays on screen
        if (( rc || _WARNED )); then menu_pause; else menu_stay; fi
    done
}

# Models > Main: the local model or a cloud provider, each with its key and model.
main_menu() {
    local ctid="$EXISTING_CTID" name st e p label var where ROWS=()
    while true; do
        banner "Main model"
        if [[ -n "$LLM_CACHE" && -s "$LLM_CACHE" ]]; then llm_summary
        else busy "Checking the GPU VM..."; llm_summary; busy_done; fi
        cfg_load
        if [[ "$R_MAIN_P" == local ]]; then
            name=""; [[ -n "$S_LABEL" ]] || name="$(pct exec "$ctid" -- awk '/^[^[:space:]#]/ { t = $1 } t == "providers:" && /^  local:/ { l = 1; next }
                l && /^  [^[:space:]]/ { exit } l && $1 == "name:" { sub(/^[^:]*:[[:space:]]*/, ""); gsub(/["\047]/, ""); print; exit }' \
                "${DATA_DIR}/data/config.yaml" 2>/dev/null || true)"
            ok "Main: Local (${S_LABEL:-${name:-local model}})"
        elif [[ -n "$R_MAIN_P$R_MAIN_M" ]]; then ok "Main: ${R_MAIN_M}${R_MAIN_P:+ (${R_MAIN_P})}"
        else warn "No main model: Hermes cannot reply"; fi
        ROWS=(); st="[off]"; [[ "$R_MAIN_P" == local ]] && st="[on] "
        if [[ -n "$S_VM" ]]; then
            name=running; [[ "$S_DEMAND" != on ]] || name="on demand"; (( S_ACTIVE )) || name=stopped
            ROWS+=("Local|${st}  ${name} in VM ${S_VM}")
        elif cfg_has_provider "$ctid" local; then ROWS+=("Local|${st}  VM not answering"); fi
        provider_rows "$R_MAIN_P"
        menu "${ROWS[@]}" "Back"
        case "$CHOICE" in
            Back) menu_leave ;;  # setup-hermes.sh shows Models again
            Local) local_main_screen; continue ;;
        esac
        for e in "${FB_PROVIDERS[@]}"; do IFS='|' read -r p label var where <<<"$e"; [[ "$label" == "$CHOICE" ]] && break; done
        [[ "$label" == "$CHOICE" ]] && provider_screen main "$p" "$label" "$var" "$where"
    done
}

fallback_menu() {
    local ctid="$EXISTING_CTID" c e p label var where ROWS=()
    while true; do
        banner "Fallback model"
        cfg_load
        if [[ -n "$R_FB_P" ]]; then ok "Fallback: ${R_FB_M} (${R_FB_P})"; else info "No fallback model. If the main model fails, the reply fails."; fi
        echo ""
        cont "When the main model fails during a reply, Hermes retries it on the"
        cont "fallback, which costs nothing until then."
        ROWS=(); provider_rows "$R_FB_P"
        menu "${ROWS[@]}" "Back"
        case "$CHOICE" in
            Back) menu_leave ;;  # setup-hermes.sh shows Models again
        esac
        for e in "${FB_PROVIDERS[@]}"; do IFS='|' read -r p label var where <<<"$e"; [[ "$label" == "$CHOICE" ]] && break; done
        [[ "$label" == "$CHOICE" ]] && provider_screen fallback "$p" "$label" "$var" "$where"
    done
}

# --- Main --------------------------------------------------------------------
trap busy_done EXIT
[[ -n "$EXISTING_CTID" ]] || fail "Run setup-hermes.sh and choose Models > Local."
case "${1:-}" in
    state)  ensure_host_deps; llm_state_line ;;
    tools)  ensure_host_deps; llm_tools "${2:-}" ;;
    guard)  hmodels guard 2>/dev/null | tail -n 1 || true ;;
    summary) ensure_host_deps; llm_summary; [[ -z "$S_VM" ]] || printf '%s\t%s\n' "$S_LABEL" "$S_N" ;;
    main)   ensure_host_deps; main_menu ;;
    fallback) ensure_host_deps; fallback_menu ;;
    *)      local_model_menu; (( ! _CANCELLED )) || menu_leave ;;  # cancelled before the menu: no stop in Models
esac
