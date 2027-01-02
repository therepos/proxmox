#!/usr/bin/env bash
# Run by setup-pve.sh, menu option "File sharing". Not run directly.
# Name: PVE SMB
# Purpose: Samba server on Proxmox host / SMB client mounts in VM (Debian/Ubuntu)
# =============================================================================
# Usage:
#   Proxmox host  -> install / status / passwd / add user / repair / auto-fix / uninstall
#   VM            -> install / uninstall SMB client mounts
#
# Flags: --server-install | --server-status | --server-passwd
#        --server-adduser [name] | --server-repair | --server-autofix [on|off]
#        --server-uninstall [share]
#        --client-install | --client-uninstall [path] | -y
#
# Note: Samba runs as root (force user) to match FileBrowser, so its files stay editable.
#       A cron job (auto-fix) keeps shared folders writable for VM users; see
#       SHARE_AUTOFIX_PATHS below for why and where. Install and repair skip
#       SHARE_SKIP_PATHS (app data keeps its own owners and modes).
# Config (env): HOST_IP, SMB_USER, SMB_PASS, ASSUME_YES, SHARE_ACCESS_UIDS,
#   SHARE_AUTOFIX_PATHS, SHARE_AUTOFIX_MINUTES, SHARE_SKIP_PATHS.
# =============================================================================
SCRIPT_VERSION="2027.01.02.6"

set -euo pipefail

# --- Helpers -----------------------------------------------------------------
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

[[ $EUID -eq 0 ]] || fail "This script must be run as root (or via sudo)."

# Prompt that still works when piped from wget (reads the real terminal).
askstr() { # askstr "prompt" [default]: 1 when the user went back
    local p="$1" def="${2:-}" in=""
    if [[ "${ASSUME_YES:-0}" == "1" ]]; then echo "$def"; return; fi
    if [[ -r /dev/tty ]]; then
        question in "$p" || { (( ! _BACK )) || return 1; in="$def"; }
    else
        in="$def"
    fi
    echo "${in:-$def}"
}

# --- Variables ---------------------------------------------------------------
ASSUME_YES="${ASSUME_YES:-0}"

# Host IP is auto-detected (never hardcode — it differs per machine and changes
# with DHCP). Override by exporting HOST_IP before running.
HOST_IP="${HOST_IP:-$(ip route get 1.1.1.1 2>/dev/null | grep -oP 'src \K\S+' || hostname -I | awk '{print $1}')}"

SAMBA_GROUP="sambausers"
SAMBA_USERS=("${SMB_USER:-toor}")

# Server shares: "share_name:share_path"
SHARES=(
    "sec:/mnt/sec"
)

# Client mounts: "share_name:mount_path"
# NOTE: For host->VM sharing use virtiofs, not SMB (see vm-share.sh).
MOUNTS=(
    "sec:/mnt/sec"
)

# Samba runs all file operations as root (force user = root). This is deliberate:
# FileBrowser also runs as root, so files it creates are root-owned. Files stay
# owned by root, but the share is group 'sambausers' with setgid + default ACLs
# (see apply_share_access) so VM users and containers reaching /mnt/sec over
# virtiofs can read/write too — not just root over SMB.
SHARE_OWNER="root"
SHARE_OWNER_GROUP="$SAMBA_GROUP"   # group-own the share so members can write

# Extra UIDs that get direct read/write via a default ACL. These are the VM
# users and containers (e.g. the Brave/Kasm container, uid 1000) that reach the
# share through virtiofs. Naming the UID directly is deliberate: the
# 'sambausers' group has different GID numbers on the host and inside the VM, so
# group membership alone does not carry across virtiofs — a named-UID ACL does.
# Space-separated; override via env. Set to "" to disable.
SHARE_ACCESS_UIDS="${SHARE_ACCESS_UIDS:-1000}"

# The ACLs above have a catch: any root process with the usual umask 022
# (FileBrowser, a root shell, most containers) creates folders whose ACL *mask*
# is r-x, and the mask caps every ACL entry to read-only. The entries are still
# there, but VM users get "Permission denied" until the mask is re-opened.
# A folder can also lose its group (root instead of sambausers) or its setgid
# bit, after which everything created inside it belongs to group root and VM
# users cannot write there either. server_repair() fixes all of it once; the
# auto-fix cron below keeps it fixed by re-checking group, setgid and the mask
# every few minutes. It is scoped to the folders people share with VMs rather
# than the whole share on purpose: app data such as Postgres directories must
# stay 0700/0750 or the app refuses to start.
# The cron job is the autofix block: these folders are its media.group rule; other scripts add owner
# rules of their own (setup-hermes.sh keeps /mnt/sec/apps/hermes private to Hermes).
SHARE_AUTOFIX_PATHS="${SHARE_AUTOFIX_PATHS:-/mnt/sec/media}"
SHARE_AUTOFIX_MINUTES="${SHARE_AUTOFIX_MINUTES:-5}"

# For the same reason, install and repair never touch app data: nothing under these
# folders is chown'd, chgrp'd, chmod'd or given ACLs (space-separated; "" for none).
SHARE_SKIP_PATHS="${SHARE_SKIP_PATHS:-/mnt/sec/apps}"

SMB_USER="${SMB_USER:-toor}"
SMB_PASS="${SMB_PASS:-}"   # prompted at install time; never hardcoded
SMB_CREDS_FILE="/etc/samba/.smbcreds"

# Returns 1 when the user went back. Asked before an action changes anything.
prompt_smb_pass() {
    [[ -n "$SMB_PASS" ]] && return 0
    [[ -r /dev/tty ]] || fail "No password set. Export SMB_PASS=... for headless runs."
    local p1 p2
    while true; do
        question -s p1 "Set Samba password for '${SMB_USER}': " || { (( ! _BACK )) || return 1; fail "No password set. Export SMB_PASS=... for headless runs."; }
        question -s p2 "Confirm password: " || { (( ! _BACK )) || return 1; fail "No password set. Export SMB_PASS=... for headless runs."; }
        [[ "$p1" != "$p2" ]] && { warn "Passwords do not match."; continue; }
        SMB_PASS="$p1"
        return 0
    done
}

# dpkg -s also succeeds for a removed package whose settings are kept, so read the state itself.
pkg_installed() { [[ "$(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null || true)" == installed ]]; }

# --- Server functions (Proxmox host) -----------------------------------------

# Populate SHARE_NAMES / SHARE_PATHS from smb.conf (skips global/printers).
enum_shares() {
    SHARE_NAMES=(); SHARE_PATHS=()
    local line name path
    while IFS= read -r line; do
        name=$(echo "$line" | sed 's/[][]//g' | xargs)
        [[ -z "$name" || "$name" == "global" || "$name" == "printers" || "$name" == "print$" ]] && continue
        path=$(sed -n "/^\[$name\]/,/^\[/{ /path/s/.*= *//p; }" /etc/samba/smb.conf 2>/dev/null | head -1)
        SHARE_NAMES+=("$name"); SHARE_PATHS+=("$path")
    done < <(grep '^\[' /etc/samba/smb.conf 2>/dev/null || true)
}

# Print the client connection details for a share (the summary shown after install).
print_connection_info() {
    local share="$1" user="$2" note="${3:-}"
    cont --whole "Windows:  \\\\${HOST_IP}\\${share}"
    cont --whole "Mac:      smb://${HOST_IP}/${share}"
    cont "Login:    ${user}  ${note}"
    echo ""
    cont "Works from any Tailscale device, provided the ${HOST_IP%.*}.0/24"
    cont "subnet route is approved in the Tailscale admin console."
}

check_server() {
    local found=0

    # Proxmox itself brings an smb.conf with a [homes] share, but not the Samba server.
    pkg_installed samba || return 1

    # Check if Samba is running
    if systemctl is-active --quiet smbd 2>/dev/null; then
        cont "Samba server: running"
        found=1
    fi

    # Check for configured shares in smb.conf
    while IFS= read -r line; do
        local share_name
        share_name=$(echo "$line" | sed 's/[][]//g' | xargs)
        if [[ -n "$share_name" && "$share_name" != "global" && "$share_name" != "printers" && "$share_name" != "print$" ]]; then
            local share_path
            share_path=$(sed -n "/^\[$share_name\]/,/^\[/{ /path/s/.*= *//p; }" /etc/samba/smb.conf 2>/dev/null | head -1)
            cont "Share: [$share_name] -> $share_path"
            found=1
        fi
    done < <(grep '^\[' /etc/samba/smb.conf 2>/dev/null || true)

    return $((1 - found))
}

# Make a share path writable by everyone who needs it — SMB clients (via
# force user = root), FileBrowser (root), and VM users / containers (uid 1000)
# reaching it over virtiofs. Files stay root-owned; access for the rest comes
# from group ownership + setgid + ACLs:
#   * chgrp to $SAMBA_GROUP + setgid on dirs  -> new files inherit the group.
#   * default ACLs for the group AND each $SHARE_ACCESS_UIDS -> every file,
#     existing or created later by ANY app, is writable by them regardless of
#     the creator's umask (this is what tames root-owned FileBrowser/SMB files).
# Requires the 'acl' package (installed by server_install). Idempotent.
# find arguments that prune SHARE_SKIP_PATHS: find "$path" "${SKIP[@]}" <tests> -exec ...
skip_args() {
    local s
    SKIP=()
    for s in $SHARE_SKIP_PATHS; do SKIP+=(-path "${s%/}" -prune -o); done
}

# share_own <path> <owner[:group]|:group>: chown -R that leaves SHARE_SKIP_PATHS alone.
share_own() {
    skip_args
    find "$1" "${SKIP[@]}" -exec chown -h "$2" {} +
}

# share_mode <path> <mode>: chmod -R that leaves SHARE_SKIP_PATHS alone and never follows symlinks.
share_mode() {
    skip_args
    find "$1" "${SKIP[@]}" ! -type l -exec chmod "$2" {} +
}

# set_share_perms <path>: owner, group, modes and ACLs of a whole share. A file that disappears during the walk,
# or a drive without Linux permissions (exFAT, NTFS), gives one warning and returns 1.
set_share_perms() {
    local bad=0
    share_own "$1" "${SHARE_OWNER}:${SHARE_OWNER_GROUP}" 2>/dev/null || bad=1
    share_mode "$1" u+rwX 2>/dev/null || bad=1
    apply_share_access "$1"
    (( bad == 0 )) || { warn "Not every file on $1 took the new permissions."; return 1; }
}

apply_share_access() {
    local path="$1"
    [[ -d "$path" ]] || return 0

    share_own "$path" ":$SAMBA_GROUP" 2>/dev/null || true
    share_mode "$path" g+rwX 2>/dev/null || true
    skip_args
    find "$path" "${SKIP[@]}" -type d -exec chmod g+s {} + 2>/dev/null || true

    if command -v setfacl >/dev/null 2>&1; then
        local spec="g:${SAMBA_GROUP}:rwX" u
        for u in $SHARE_ACCESS_UIDS; do spec="${spec},u:${u}:rwX"; done
        # Apply to existing tree and as the inherited default for new entries.
        find "$path" "${SKIP[@]}" ! -type l -exec setfacl -m "$spec" {} + 2>/dev/null \
            || warn "setfacl (existing) failed on $path"
        find "$path" "${SKIP[@]}" -type d -exec setfacl -d -m "$spec" {} + 2>/dev/null \
            || warn "setfacl (default) failed on $path"
    else
        warn "acl tools not found; skipping ACLs (install the 'acl' package)."
    fi
}

# The cron job comes from the autofix block. Each SHARE_AUTOFIX_PATHS folder is
# one line of its media.group rule: one walk, three checks (GNU find's ','),
# wrong group -> chgrp; group write bit (the ACL mask, when ACLs are present)
# missing -> chmod g+rwX; directory without setgid -> chmod g+s. Only entries
# that fail a check are touched, so a steady-state run is a metadata walk and
# nothing else. Owner rules of other scripts (*.rule) run in the same job.
autofix_media_on() {
    [[ -f "$AUTOFIX_DIR/media.group" ]] && return 0
    # An older version wrote the folders into the cron line; autofix_sync turns it into the rule.
    [[ -f "$AUTOFIX_CRON" ]] && ! grep -qF "$AUTOFIX_DIR" "$AUTOFIX_CRON"
}

# server_autofix_on [later]: later also takes folders that do not exist yet (the cron job skips them until they do).
server_autofix_on() {
    local p paths=()
    for p in $SHARE_AUTOFIX_PATHS; do
        if [[ -d "$p" || "${1:-}" == later ]]; then paths+=("$p"); fi
    done
    [[ ${#paths[@]} -gt 0 ]] || fail "None of SHARE_AUTOFIX_PATHS exist: ${SHARE_AUTOFIX_PATHS}"
    mkdir -p "$AUTOFIX_DIR"
    printf "%s ${SAMBA_GROUP}\n" "${paths[@]}" > "$AUTOFIX_DIR/media.group"
    autofix_sync "$SHARE_AUTOFIX_MINUTES"
    autofix_run
    ok "Auto-fix: every ${SHARE_AUTOFIX_MINUTES} min on ${SHARE_AUTOFIX_PATHS}"
}

server_autofix_off() {
    if autofix_media_on; then
        autofix_sync
        rm -f "$AUTOFIX_DIR/media.group"
        autofix_sync
        ok "Auto-fix off for ${SHARE_AUTOFIX_PATHS}."
        [[ ! -f "$AUTOFIX_CRON" ]] || info "Owner rules of other apps (${AUTOFIX_DIR}) keep running."
    else
        ok "Auto-fix was not enabled."
    fi
}

# server_autofix [on|off]; no argument shows the state and asks.
server_autofix() {
    case "${1:-}" in
        on)  server_autofix_on ;;
        off) server_autofix_off ;;
        "")
            if autofix_media_on; then
                info "Auto-fix is ON: every ${SHARE_AUTOFIX_MINUTES} min."
                cont "Folders: ${SHARE_AUTOFIX_PATHS}"
                if [[ "$(askstr 'Turn it off? [y/N]: ' n)" =~ ^[yY]$ ]]; then
                    server_autofix_off
                else
                    info "Left on."
                fi
            else
                info "Auto-fix is OFF. VM users lose write access whenever a root"
                cont "process creates a folder in the share (see SHARE_AUTOFIX_PATHS)."
                if [[ "$(askstr 'Turn it on? [Y/n]: ' y)" =~ ^[yY]$ ]]; then
                    server_autofix_on
                else
                    info "Left off."
                fi
            fi
            ;;
        *) fail "Usage: --server-autofix [on|off]" ;;
    esac
}

apt_add() { apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"; }
apt_del() { DEBIAN_FRONTEND=noninteractive apt-get remove -y "$@"; }

server_install() {
    local ENTRY SMB_PASS="$SMB_PASS"  # asked again by the next action of the menu
    for ENTRY in "${SHARES[@]}"; do
        [[ -d "${ENTRY#*:}" ]] || fail "${ENTRY#*:} does not exist. Mount the drive first (Mount a drive)."
    done
    prompt_smb_pass || { cancelled "Nothing set up"; return 0; }

    # Install samba if not present
    if ! pkg_installed samba; then
        steps 0 /var/log/pve-smb.log
        step "Installing Samba" apt_add samba samba-common-bin acl || fail "Samba was not installed. Check the internet, then try again."
    else
        ok "Samba already installed."
    fi

    # Create samba group
    getent group "$SAMBA_GROUP" &>/dev/null || groupadd "$SAMBA_GROUP"
    ok "Group '$SAMBA_GROUP' ready."

    # Create users and samba credentials.
    # The Samba password is what you type from Windows/Mac; it is set from the
    # prompt above rather than being the username (the old behaviour).
    for u in "${SAMBA_USERS[@]}"; do
        id "$u" &>/dev/null || useradd -m "$u"
        (echo "$SMB_PASS"; echo "$SMB_PASS") | smbpasswd -s -a "$u" 2>&1 | cont
        usermod -aG "$SAMBA_GROUP" "$u"
        ok "User '$u' enabled for Samba."
    done

    # Backup existing config
    cp /etc/samba/smb.conf /etc/samba/smb.conf.bak 2>/dev/null || true

    # The new config is written beside the old one and takes its place only when complete and valid
    local NEW_CONF=/etc/samba/smb.conf.new
    cat >"$NEW_CONF" <<'GLOBAL_EOF'
[global]
   workgroup = WORKGROUP
   logging = file
   map to guest = bad user
   server role = standalone server
   vfs objects = acl_xattr
   map acl inherit = yes
   store dos attributes = yes
   server min protocol = SMB2
   server max protocol = SMB3
   load printers = no
   printing = bsd
   disable spoolss = yes
GLOBAL_EOF

    # Add each share
    for ENTRY in "${SHARES[@]}"; do
        local SHARE_NAME="${ENTRY%%:*}"
        local SHARE_PATH="${ENTRY#*:}"

        echo ""
        info "Share [$SHARE_NAME] -> $SHARE_PATH"

        # force user = root is the key line. Clients still authenticate as
        # '$SMB_USER', but every read/write executes as root — so anything
        # FileBrowser wrote (as root) is fully editable from Windows/Mac.
        # Trade-off: an authenticated client has root-level write access to
        # this path. Acceptable here because it is Tailscale-only and
        # FileBrowser already exposes the filesystem as root.
        cat >>"$NEW_CONF" <<SHARE_EOF

[$SHARE_NAME]
   path = $SHARE_PATH
   browseable = yes
   read only = no
   guest ok = no
   create mask = 0664
   directory mask = 2775
   force create mode = 0664
   force directory mode = 2775
   force user = $SHARE_OWNER
   force group = $SHARE_OWNER_GROUP
   valid users = @${SAMBA_GROUP}
   write list = @${SAMBA_GROUP}
SHARE_EOF
    done

    # Validate and restart
    local out
    out=$(testparm -s "$NEW_CONF" 2>&1 >/dev/null) || { rm -f "$NEW_CONF"; fail "Samba config invalid.${out:+$'\n'$out}"; }
    chmod 644 "$NEW_CONF"
    mv "$NEW_CONF" /etc/samba/smb.conf
    systemctl enable --now smbd 2>&1 | cont
    systemctl restart smbd

    # Owner stays root (FileBrowser and force-user=root Samba create files
    # as root), but the share is group-owned by $SAMBA_GROUP and made
    # writable to the group + the VM/container UIDs via setgid and ACLs, so
    # VM users reaching /mnt/sec over virtiofs can read/write too.
    for ENTRY in "${SHARES[@]}"; do
        if set_share_perms "${ENTRY#*:}"; then
            ok "Permissions set on '${ENTRY#*:}': ${SHARE_OWNER}, ${SAMBA_GROUP} + ACLs"
        fi
    done

    echo ""
    server_autofix_on later

    local SHARE1="${SHARES[0]%%:*}"
    echo ""
    ok "Samba server setup complete"
    echo ""
    print_connection_info "$SHARE1" "$SMB_USER" "(password as just set)"
    echo ""
}

# Show running state, configured shares, Samba users, and the client
# connection details (the same summary printed after install).
server_status() {
    if systemctl is-active --quiet smbd 2>/dev/null; then
        ok "Samba service: running"
    else
        warn "Samba service: not running"
    fi

    if [[ ! -f /etc/samba/smb.conf ]]; then
        echo ""
        warn "No /etc/samba/smb.conf found — server not configured."
        return 0
    fi

    enum_shares
    echo ""
    if [[ ${#SHARE_NAMES[@]} -eq 0 ]]; then
        cont "Shares: none configured"
    else
        cont "Shares:"
        for i in "${!SHARE_NAMES[@]}"; do
            cont "  [${SHARE_NAMES[$i]}] -> ${SHARE_PATHS[$i]}"
        done
    fi

    # Samba-enabled accounts (pdbedit lists the passdb, not just /etc/passwd).
    local users
    users=$(pdbedit -L 2>/dev/null | cut -d: -f1 | paste -sd', ' - || true)
    echo ""
    cont "Samba users: ${users:-none}"

    if autofix_media_on; then
        cont "Auto-fix:    on (every ${SHARE_AUTOFIX_MINUTES} min on ${SHARE_AUTOFIX_PATHS})"
    else
        cont "Auto-fix:    off (turn it on with the Auto-fix option)"
    fi

    # Client connection details (per share).
    if [[ ${#SHARE_NAMES[@]} -gt 0 ]]; then
        local login_user
        login_user=$(pdbedit -L 2>/dev/null | cut -d: -f1 | head -1 || true)
        login_user="${login_user:-${SAMBA_USERS[0]:-$SMB_USER}}"
        echo ""
        cont "--- Connection details ---"
        echo ""
        for name in "${SHARE_NAMES[@]}"; do
            print_connection_info "$name" "$login_user" "(password as set)"
            echo ""
        done
    fi
}

# Change the Samba password for an existing user (does not touch the Linux login).
server_passwd() {
    info "Change Samba password"
    echo ""

    local users user
    mapfile -t users < <(pdbedit -L 2>/dev/null | cut -d: -f1)
    if [[ ${#users[@]} -eq 0 ]]; then
        fail "No Samba users found. Run the server install first."
    fi

    if [[ ${#users[@]} -eq 1 ]]; then
        user="${users[0]}"
        info "Changing password for '$user'."
    else
        info "Choose the Samba user."
        menu "--|Users" "${users[@]}" "Back"
        case "$CHOICE" in
            Back) return 0 ;;
            *)    user="$CHOICE" ;;
        esac
    fi

    # Reuse prompt_smb_pass (prompts twice, honours SMB_PASS for headless runs).
    local SMB_USER="$user" SMB_PASS="$SMB_PASS"
    prompt_smb_pass || { cancelled "Password unchanged"; return 0; }
    (echo "$SMB_PASS"; echo "$SMB_PASS") | smbpasswd -s "$user" 2>&1 | cont
    ok "Password updated for '$user'."
}

# Add a new Samba user: create the Linux account if needed, set a Samba
# password, and add it to the share group so it can access all shares.
server_adduser() {
    info "Add Samba user"
    echo ""

    pkg_installed samba || fail "Samba not installed. Run the server install first."

    local newuser="${1:-}"
    [[ -n "$newuser" ]] || newuser=$(askstr "New username: " "") || newuser=""
    if [[ -z "$newuser" ]]; then
        [[ -n "$_MENU_FROM" ]] || fail "Username cannot be empty."
        cancelled "No user added"; return 0
    fi

    local SMB_USER="$newuser" SMB_PASS="$SMB_PASS"
    prompt_smb_pass || { cancelled "No user added"; return 0; }
    getent group "$SAMBA_GROUP" &>/dev/null || groupadd "$SAMBA_GROUP"
    id "$newuser" &>/dev/null || useradd -m "$newuser"
    (echo "$SMB_PASS"; echo "$SMB_PASS") | smbpasswd -s -a "$newuser" 2>&1 | cont
    usermod -aG "$SAMBA_GROUP" "$newuser"

    ok "User '$newuser' enabled for Samba and added to '$SAMBA_GROUP'."
    echo ""
    info "This user can now access all shares (valid users = @${SAMBA_GROUP})."
}

# Repair ownership/permissions on files created before this fix (or by any
# writer that used a different UID). Safe to re-run; idempotent. Run this to
# retro-fix VM/container write access on an already-installed share.
server_repair() {
    for ENTRY in "${SHARES[@]}"; do
        local SHARE_PATH="${ENTRY#*:}"
        [[ -d "$SHARE_PATH" ]] || { info "$SHARE_PATH does not exist, skipped"; continue; }
        working "Repairing $SHARE_PATH..."
        if set_share_perms "$SHARE_PATH"; then ok "$SHARE_PATH repaired"; fi
    done
    echo ""
    info "Repair complete"
    cont "Files stay owned by ${SHARE_OWNER}; group ${SAMBA_GROUP} + ACLs make"
    cont "them read/write for VM users, containers (uid ${SHARE_ACCESS_UIDS// /, }), and SMB."
    [[ -z "$SHARE_SKIP_PATHS" ]] || cont "Left as they were (app data keeps its own owners): ${SHARE_SKIP_PATHS}"
    echo ""
    # A one-off repair does not stop the next umask-022 folder from clamping
    # the mask again, so (re)enable the cron that keeps it open.
    server_autofix_on later
}

CHECK_ON=(); CHECK_DONE=0; PICKED=()
# check_list <title> <status> <name|detail>...: a checklist a page at a time (key or Space turns a row on or off,
# Enter is Done); PICKED gets the names turned on, CHECK_DONE is 0 after Back. CHECK_ON=(names) on the line
# before starts those rows on and lets Done leave every row off.
# shellcheck disable=SC2034  # CHECK_DONE is for callers that need it
check_list(){
  local title="$1" hint="$2" per page=0 pages o a d v note="" preset=${#CHECK_ON[@]}; shift 2
  local rows=("$@") opts=() on=(); local -A sel=()
  for a in "${CHECK_ON[@]}"; do sel[$a]=1; done
  CHECK_ON=(); PICKED=(); CHECK_DONE=0
  per=$(menu_per 9); pages=$(( (${#rows[@]} + per - 1) / per ))
  while true; do
    on=(); for o in "${rows[@]}"; do a="${o%%|*}"; (( ${sel[$a]:-0} )) && on+=("$a"); done
    opts=("All" "None" "Done" "--|Shares")
    for o in "${rows[@]:page*per:per}"; do
      a="${o%%|*}"; d=""; [[ "$o" == *"|"* ]] && d="  ${o#*|}"
      if (( ${sel[$a]:-0} )); then opts+=("$a|[on]$d"); else opts+=("$a|[off]$d"); fi
    done
    (( page + 1 < pages )) && opts+=("More")
    opts+=("Back")
    menu_back; banner "$title"
    if [[ -n "$note" ]]; then warn "$note"; note=""
    else
      if (( ${#on[@]} )); then v="${#on[@]} of ${#rows[@]} on: ${on[*]}"; (( ${#v} <= 56 )) || v="${#on[@]} of ${#rows[@]} on"
      else v="$hint"; fi
      (( pages > 1 )) && v+=". Page $((page + 1)) of $pages"
      info "$v"
    fi
    MENU_DEFAULT=Done; MENU_MULTI=1
    menu "${opts[@]}"
    case "$CHOICE" in
      "Back") if (( page )); then page=$((page - 1)); else return 0; fi ;;
      "More") page=$((page + 1)) ;;
      "All")  for o in "${rows[@]}"; do sel[${o%%|*}]=1; done ;;
      "None") sel=() ;;
      "Done") if (( ${#on[@]} || preset )); then PICKED=("${on[@]}"); CHECK_DONE=1; return 0; fi
              note="Nothing is on. Turn one on, or choose Back"; unset '_MENU_LAST[$title]' ;;
      "__RANGE__")                            # Shift+arrows: all on, or all off when all were on
        v=0
        for a in "${MENU_RANGE[@]}"; do case "$a" in More|"All"|"None"|Done|Back) ;; *) (( ${sel[$a]:-0} )) || v=1 ;; esac; done
        for a in "${MENU_RANGE[@]}"; do case "$a" in More|"All"|"None"|Done|Back) ;; *) sel[$a]=$v ;; esac; done ;;
      *)      if (( ${sel[$CHOICE]:-0} )); then sel[$CHOICE]=0; else sel[$CHOICE]=1; fi ;;
    esac
  done
}

server_uninstall() {
    local filter_names=("$@")
    # Build list of all shares from smb.conf
    local entries=()
    local paths=()

    while IFS= read -r line; do
        local share_name
        share_name=$(echo "$line" | sed 's/[][]//g' | xargs)
        if [[ -n "$share_name" && "$share_name" != "global" && "$share_name" != "printers" && "$share_name" != "print$" ]]; then
            local share_path
            share_path=$(sed -n "/^\[$share_name\]/,/^\[/{ /path/s/.*= *//p; }" /etc/samba/smb.conf 2>/dev/null | head -1)
            entries+=("$share_name")
            paths+=("$share_path")
        fi
    done < <(grep '^\[' /etc/samba/smb.conf 2>/dev/null || true)

    if [[ ${#entries[@]} -eq 0 ]]; then
        ok "No Samba shares found. Nothing to do."
        return 0
    fi

    # Determine selected entries
    local selected=()

    if [[ ${#filter_names[@]} -gt 0 ]]; then
        # Piped mode with specific share names
        for fn in "${filter_names[@]}"; do
            local matched=0
            for i in "${!entries[@]}"; do
                if [[ "${entries[$i]}" == "$fn" ]]; then
                    selected+=("$i")
                    matched=1
                    break
                fi
            done
            if [[ "$matched" -eq 0 ]]; then
                warn "Share '$fn' not found, skipping."
            fi
        done
    elif [[ ! -t 0 ]]; then
        # Piped mode without names = all
        for i in "${!entries[@]}"; do
            selected+=("$i")
        done
    else
        # Interactive mode
        local rows=() pick
        for i in "${!entries[@]}"; do rows+=("${entries[$i]}|${paths[$i]}"); done
        check_list "$_MENU_TITLE" "Space or a key marks a share to remove. Enter is Done" "${rows[@]}"
        (( ${#PICKED[@]} )) || return 0
        for pick in "${PICKED[@]}"; do
            for i in "${!entries[@]}"; do [[ "${entries[$i]}" == "$pick" ]] && selected+=("$i"); done
        done
    fi

    if [[ ${#selected[@]} -eq 0 ]]; then
        info "No valid entries selected. Cancelled."
        return 0
    fi

    echo ""

    # Remove selected share sections from smb.conf
    for idx in "${selected[@]}"; do
        local share_name="${entries[$idx]}"
        info "Removing share: [$share_name]"
        # Remove share section from config
        sed -i "/^\[$share_name\]/,/^\[/{/^\[/!d}" /etc/samba/smb.conf
        sed -i "/^\[$share_name\]/d" /etc/samba/smb.conf
    done

    # Check if any shares remain
    local remaining=0
    while IFS= read -r line; do
        local sn
        sn=$(echo "$line" | sed 's/[][]//g' | xargs)
        if [[ -n "$sn" && "$sn" != "global" && "$sn" != "printers" && "$sn" != "print$" ]]; then
            remaining=1
            break
        fi
    done < <(grep '^\[' /etc/samba/smb.conf 2>/dev/null || true)

    if [[ "$remaining" -eq 0 ]]; then
        working "Stopping Samba..."
        systemctl disable --now smbd 2>/dev/null || true
        server_autofix_off

        # Remove samba users from group
        for u in "${SAMBA_USERS[@]}"; do
            smbpasswd -x "$u" >/dev/null 2>&1 || true
        done

        if pkg_installed samba; then
            steps 0 /var/log/pve-smb.log
            step "Removing Samba" apt_del samba samba-common-bin || warn "Samba's packages were not removed."
        fi
    else
        working "Restarting Samba for the shares that stay..."
        systemctl restart smbd
    fi
    ok "Samba server uninstalled."
}

# --- Client functions (VM) ---------------------------------------------------

check_client() {
    local found=0

    # Check live mounts for script-defined paths
    for ENTRY in "${MOUNTS[@]}"; do
        local MOUNT_PATH="${ENTRY#*:}"
        if mountpoint -q "$MOUNT_PATH" 2>/dev/null; then
            local fstype
            fstype=$(findmnt -n -o FSTYPE "$MOUNT_PATH" 2>/dev/null)
            cont "$MOUNT_PATH (mounted, $fstype)"
            found=1
        fi
    done

    # Discover any cifs fstab entries for this host not already reported
    while IFS= read -r line; do
        local fstab_path
        fstab_path=$(echo "$line" | awk '{print $2}')
        local already=0
        for ENTRY in "${MOUNTS[@]}"; do
            local MOUNT_PATH="${ENTRY#*:}"
            if [[ "$fstab_path" == "$MOUNT_PATH" ]]; then
                already=1
                break
            fi
        done
        if [[ "$already" -eq 0 ]]; then
            if mountpoint -q "$fstab_path" 2>/dev/null; then
                cont "$fstab_path (mounted, from fstab)"
            else
                cont "$fstab_path (fstab entry, not currently mounted)"
            fi
            found=1
        fi
    done < <(grep "//$HOST_IP/.*cifs" /etc/fstab 2>/dev/null || true)

    # Check script-defined paths that exist in fstab but aren't mounted
    for ENTRY in "${MOUNTS[@]}"; do
        local SHARE_NAME="${ENTRY%%:*}"
        local MOUNT_PATH="${ENTRY#*:}"
        if ! mountpoint -q "$MOUNT_PATH" 2>/dev/null; then
            if grep -q "//$HOST_IP/$SHARE_NAME" /etc/fstab 2>/dev/null; then
                cont "$MOUNT_PATH (fstab entry, not currently mounted)"
                found=1
            fi
        fi
    done

    return $((1 - found))
}

client_install() {
    local SMB_PASS="$SMB_PASS"
    prompt_smb_pass || { cancelled "Nothing mounted"; return 0; }
    # Install cifs-utils if not present
    if ! pkg_installed cifs-utils; then
        steps 0 /var/log/pve-smb.log
        step "Installing cifs-utils" apt_add cifs-utils || fail "cifs-utils was not installed. Check the internet, then try again."
    else
        ok "cifs-utils already installed."
    fi

    # Create credentials file
    sudo mkdir -p "$(dirname "$SMB_CREDS_FILE")"
    cat <<EOF | sudo tee "$SMB_CREDS_FILE" >/dev/null
username=$SMB_USER
password=$SMB_PASS
EOF
    sudo chmod 600 "$SMB_CREDS_FILE"
    ok "Credentials file created (root-only readable)."

    # Clean up any existing cifs entries for this host first
    if grep -q "//$HOST_IP/.*cifs" /etc/fstab 2>/dev/null; then
        while IFS= read -r line; do
            local old_path
            old_path=$(echo "$line" | awk '{print $2}')
            if mountpoint -q "$old_path" 2>/dev/null; then
                working "Unmounting $old_path..."
                sudo umount "$old_path" 2>/dev/null || fail "$old_path is in use. Close what uses it, then try again."
                ok "$old_path unmounted"
            fi
        done < <(grep "//$HOST_IP/.*cifs" /etc/fstab 2>/dev/null || true)

        sudo sed -i "\|//$HOST_IP/.*cifs|d" /etc/fstab
    fi

    for ENTRY in "${MOUNTS[@]}"; do
        local SHARE_NAME="${ENTRY%%:*}"
        local MOUNT_PATH="${ENTRY#*:}"

        echo ""
        info "Share //$HOST_IP/$SHARE_NAME -> $MOUNT_PATH"

        # Create mount point
        sudo mkdir -p "$MOUNT_PATH"

        # Unmount if already mounted
        if mountpoint -q "$MOUNT_PATH" 2>/dev/null; then
            working "Unmounting existing mount..."
            sudo umount "$MOUNT_PATH"
        fi

        # Mount the SMB share
        working "Mounting //$HOST_IP/$SHARE_NAME to $MOUNT_PATH..."
        sudo mount -t cifs "//$HOST_IP/$SHARE_NAME" "$MOUNT_PATH" \
            -o credentials="$SMB_CREDS_FILE",uid=1000,gid=1000,file_mode=0777,dir_mode=0777

        # Verify mount
        if mountpoint -q "$MOUNT_PATH"; then
            ok "Mount successful."
            ls "$MOUNT_PATH" | head -10 | cont
        else
            fail "Mount failed for $MOUNT_PATH"
        fi

        # Add to fstab
        FSTAB_ENTRY="//$HOST_IP/$SHARE_NAME $MOUNT_PATH cifs credentials=$SMB_CREDS_FILE,uid=1000,gid=1000,file_mode=0777,dir_mode=0777,_netdev,nofail 0 0"
        echo "$FSTAB_ENTRY" >> /etc/fstab
    done

    sudo systemctl daemon-reload

    echo ""
    ok "SMB mounts configured and persisted in /etc/fstab."
}

client_uninstall() {
    local filter_paths=("$@")
    # Build list of all CIFS entries for this host
    local entries=()
    local statuses=()

    # From fstab
    while IFS= read -r line; do
        local fstab_path
        fstab_path=$(echo "$line" | awk '{print $2}')
        if mountpoint -q "$fstab_path" 2>/dev/null; then
            entries+=("$fstab_path")
            statuses+=("mounted")
        else
            entries+=("$fstab_path")
            statuses+=("fstab entry, not currently mounted")
        fi
    done < <(grep "//$HOST_IP/.*cifs" /etc/fstab 2>/dev/null || true)

    # From live mounts not in fstab
    while IFS= read -r line; do
        local live_path
        live_path=$(echo "$line" | awk '{print $3}')
        if [[ -n "$live_path" ]]; then
            local already=0
            for existing in "${entries[@]}"; do
                if [[ "$existing" == "$live_path" ]]; then
                    already=1
                    break
                fi
            done
            if [[ "$already" -eq 0 ]]; then
                entries+=("$live_path")
                statuses+=("mounted, no fstab entry")
            fi
        fi
    done < <(mount | grep "//$HOST_IP/" 2>/dev/null || true)

    if [[ ${#entries[@]} -eq 0 ]]; then
        ok "No SMB entries found. Nothing to do."
        return 0
    fi

    # Determine selected entries
    local selected=()

    if [[ ${#filter_paths[@]} -gt 0 ]]; then
        # Piped mode with specific paths
        for fp in "${filter_paths[@]}"; do
            local matched=0
            for entry in "${entries[@]}"; do
                if [[ "$entry" == "$fp" ]]; then
                    selected+=("$entry")
                    matched=1
                    break
                fi
            done
            if [[ "$matched" -eq 0 ]]; then
                warn "$fp not found in SMB entries, skipping."
            fi
        done
    elif [[ ! -t 0 ]]; then
        # Piped mode without paths = all
        selected=("${entries[@]}")
    else
        # Interactive mode
        local rows=()
        for i in "${!entries[@]}"; do rows+=("${entries[$i]}|${statuses[$i]}"); done
        check_list "$_MENU_TITLE" "Space or a key marks an entry to remove. Enter is Done" "${rows[@]}"
        (( ${#PICKED[@]} )) || return 0
        selected=("${PICKED[@]}")
    fi

    if [[ ${#selected[@]} -eq 0 ]]; then
        info "No valid entries selected. Cancelled."
        return 0
    fi

    echo ""

    # Unmount and remove selected entries
    for path in "${selected[@]}"; do
        if mountpoint -q "$path" 2>/dev/null; then
            working "Unmounting $path..."
            sudo umount "$path" 2>/dev/null || fail "$path is in use. Close what uses it, then try again."
            ok "$path unmounted"
        fi
        if grep -q "//$HOST_IP/.*[[:space:]]${path}[[:space:]].*cifs" /etc/fstab 2>/dev/null; then
            sudo sed -i "\|//$HOST_IP/.*[[:space:]]${path}[[:space:]].*cifs|d" /etc/fstab
        # Also match by mount path in second column
        elif grep -q " $path .*cifs" /etc/fstab 2>/dev/null; then
            sudo sed -i "\| $path .*cifs|d" /etc/fstab
        fi
    done

    sudo systemctl daemon-reload

    # Remove cifs-utils and credentials file only if all entries were removed
    if ! grep -q "//$HOST_IP/.*cifs" /etc/fstab 2>/dev/null && \
       ! mount | grep "//$HOST_IP/" >/dev/null; then
        # Remove credentials file
        if [[ -f "$SMB_CREDS_FILE" ]]; then
            sudo rm -f "$SMB_CREDS_FILE"
        fi

        if pkg_installed cifs-utils; then
            steps 0 /var/log/pve-smb.log
            step "Removing cifs-utils" apt_del cifs-utils || warn "cifs-utils was not removed."
        fi
    fi

    echo ""
    ok "SMB mounts uninstalled."
}

# --- Main --------------------------------------------------------------------

# Consume -y/--yes anywhere in the args (§7: non-interactive path).
args=()
for a in "$@"; do
    case "$a" in
        -y|--yes) ASSUME_YES=1 ;;
        *) args+=("$a") ;;
    esac
done
set -- "${args[@]:-}"

banner "File sharing (SMB)"
echo ""

# Non-interactive mode via flags
case "${1:-}" in
    --server-install)
        server_install
        exit 0
        ;;
    --server-repair)
        server_repair
        exit 0
        ;;
    --server-autofix)
        shift
        server_autofix "$@"
        exit 0
        ;;
    --server-status)
        server_status
        exit 0
        ;;
    --server-passwd)
        server_passwd
        exit 0
        ;;
    --server-adduser)
        shift
        server_adduser "$@"
        exit 0
        ;;
    --server-uninstall)
        shift
        server_uninstall "$@"
        exit 0
        ;;
    --client-install)
        client_install
        exit 0
        ;;
    --client-uninstall)
        shift
        client_uninstall "$@"
        exit 0
        ;;
esac

# "n" to the set-up question: setup-pve.sh shows its menu again at once
not_now() { (( _CANCELLED )) || cancelled "Nothing set up"; (( ! _MENU_CHILD )) || menu_leave; exit 0; }

# Interactive mode: the host runs the Samba server, a VM mounts its shares
if is_pve_host; then
    if check_server; then
        while true; do
            ok "File sharing is set up (shown above)."
            sw=off; if autofix_media_on; then sw=on; fi
            menu "Status" "Change a password" "Add a user" "Reinstall" "Repair permissions" "Auto-fix|[$sw]" "Uninstall" "Back"
            case "$CHOICE" in
                Status)               server_status ;;
                "Change a password")  server_passwd ;;
                "Add a user")         server_adduser ;;
                Reinstall)            server_install ;;
                "Repair permissions") server_repair ;;
                Auto-fix)
                    if [[ $sw == on ]]; then server_autofix_off
                    else working "Repairing ${SHARE_AUTOFIX_PATHS}..."; server_autofix_on later; fi
                    menu_stay ;;
                Uninstall)            server_uninstall; check_server >/dev/null || exit 0 ;;
                Back)                 menu_leave ;;  # setup-pve.sh shows its menu again
            esac
            (( ! _MENU_PENDING )) || menu_pause  # a result after a picker, which has a title of its own
            banner "File sharing (SMB)"
            echo ""
            check_server || true
        done
    else
        info "File sharing is not set up on this host."
        question choice "Set it up now? [Y/n]: " || choice=n
        [[ "$choice" =~ ^[Nn] ]] && not_now
        server_install
        (( ! _CANCELLED )) || not_now
    fi
else
    if check_client; then
        while true; do
            ok "SMB shares are mounted in this VM (shown above)."
            menu "Reinstall" "Uninstall" "Back"
            case "$CHOICE" in
                Reinstall) client_install ;;
                Uninstall) client_uninstall; check_client >/dev/null || exit 0 ;;
                Back)      menu_leave ;;
            esac
            (( ! _MENU_PENDING )) || menu_pause  # a result after a picker, which has a title of its own
            banner "File sharing (SMB)"
            echo ""
            check_client || true
        done
    else
        info "No SMB shares are mounted in this VM."
        question choice "Mount them now? [Y/n]: " || choice=n
        [[ "$choice" =~ ^[Nn] ]] && not_now
        client_install
        (( ! _CANCELLED )) || not_now
    fi
fi
