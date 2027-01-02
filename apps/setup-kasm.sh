#!/usr/bin/env bash
# bash <(wget -qLO- https://github.com/therepos/proxmox/raw/main/apps/setup-kasm.sh?$(date +%s))
# Name: Kasm
# Purpose: Installs Kasm Workspaces.
# =============================================================================
# Usage:
#   setup-kasm                     Interactive menu
#   setup-kasm install|upgrade     Install, or update to KASM_VERSION
#   setup-kasm uninstall           Remove Kasm and the watchdog
#   setup-kasm guide               Login, getting started, persistent profiles
#   setup-kasm watchdog            Check the gateways once (what the watchdog timer runs)
#
# Stored on this machine (root only, mode 600):
#   /etc/setup-kasm/logins         Admin and user passwords set at install
#   /etc/setup-kasm/watchdog.env   Component Registration Token for the watchdog
#   /etc/homelab/mail.env          Alert email settings
#
# Defaults:
#   KASM_VERSION             Target version, or "latest"        (default: latest)
#   KASM_SWAP_GB             Swap size in GB                    (default: 4)
#   KASM_PORT                Web UI port                        (default: 443)
#   SKIP_QEMU_AGENT          Set "true" to skip                 (default: false)
#   SKIP_PERSISTENT          Set "true" to skip dirs            (default: false)
#   KASM_REGISTRATION_TOKEN  Turn the watchdog on with it       (default: unset)
#
# Uninstall flags (opt-in; also prompted interactively):
#   REMOVE_DATA              Delete /data/kasm-profiles + -shared  (default: false)
#   REMOVE_SWAP              Remove the install swap file          (default: false)
#   FORCE                    Skip the uninstall confirmation       (default: false)
# =============================================================================
SCRIPT_VERSION="2027.01.02.7"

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

# --- Root check --------------------------------------------------------------
SCRIPT_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-kasm.sh"
# >>> root
if [[ $EUID -ne 0 && ! "${1:-}" =~ ^(-h|--help)$ ]]; then
  [[ -n "${SCRIPT_URL:-}" ]] || fail "Run as root."
  command -v sudo >/dev/null 2>&1 || fail "Run as root (sudo is not installed)."
  # shellcheck disable=SC2016  # expanded by the root shell
  exec sudo bash -c 'src=$(wget -qLO- "$0?$(date +%s)") && [ -n "$src" ] || { echo "[FAIL] Could not download $0" >&2; exit 1; }; bash <(printf "%s" "$src") "$@"' "$SCRIPT_URL" "$@"
fi
# <<< root
need_vm Ubuntu

# --- Configuration -----------------------------------------------------------
# "latest" resolves the newest stable release at runtime; pin an explicit
# version (e.g. KASM_VERSION=1.18.1) to override.
KASM_VERSION="${KASM_VERSION:-latest}"
KASM_FALLBACK_VERSION="1.18.1"   # used if the latest cannot be resolved online
KASM_BASE_URL="https://kasm-static-content.s3.amazonaws.com"
KASM_TARBALL=""                  # set by resolve_target()
KASM_URL=""                      # set by resolve_target()
KASM_SWAP_GB="${KASM_SWAP_GB:-4}"
KASM_PORT_ASKED="${KASM_PORT:-}"   # empty: an update keeps the port in use
KASM_PORT="${KASM_PORT:-443}"
SKIP_QEMU_AGENT="${SKIP_QEMU_AGENT:-false}"
SKIP_PERSISTENT="${SKIP_PERSISTENT:-false}"
FORCE="${FORCE:-false}"
KASM_APP_DIR="${KASM_APP_DIR:-/opt/kasm/current/conf/app}"
WD_CONF_DIR="${WD_CONF_DIR:-/etc/setup-kasm}"
WD_CONF="$WD_CONF_DIR/watchdog.env"
LOGINS="$WD_CONF_DIR/logins"
PENDING="$WD_CONF_DIR/pending"   # versions of an install or update that has not finished
WD_STATE_DIR="${WD_STATE_DIR:-/var/lib/setup-kasm}"
MAIL_CONF="${MAIL_CONF:-/etc/homelab/mail.env}"
UNIT_DIR="${UNIT_DIR:-/etc/systemd/system}"
WD_UNIT="setup-kasm-watchdog"
# <config folder under $KASM_APP_DIR>:<container> for each component the watchdog re-registers
WD_COMPONENTS=(rdp_gateway:kasm_rdp_gateway rdp_https_gateway:kasm_rdp_https_gateway)

# --- Input helpers -----------------------------------------------------------
have_tty(){ [[ -r /dev/tty ]] && { : </dev/tty; } 2>/dev/null; }
askv(){ # askv "LABEL" [default] [e.g.] -> prompts "LABEL (default: x) = "; 1 when the user went back
  local l="$1" def="${2:-}" eg="${3:-}" in="" h=""
  have_tty || fail "No terminal to ask: $l"
  [[ -n "$eg" ]] && h="e.g. $eg"
  [[ -n "$def" ]] && h="${h:+$h, }default: $def"
  question in "$l${h:+ ($h)} = " || return 1
  printf '%s' "${in:-$def}"
}
ask_secret(){ local in=""; have_tty || fail "No terminal to ask: $1"
  question -s in "$1: " || return 1; printf '%s' "$in"; }
write_env(){ # write_env file KEY=VALUE ...  (mode 600, values single-quoted)
  local f="$1" kv; shift
  mkdir -p "$(dirname "$f")"; chmod 700 "$(dirname "$f")"
  ( umask 077; : >"$f.tmp"
    for kv in "$@"; do printf "%s='%s'\n" "${kv%%=*}" "$(printf '%s' "${kv#*=}" | sed "s/'/'\\\\''/g")" >>"$f.tmp"; done )
  mv "$f.tmp" "$f"; chmod 600 "$f"
}
# shellcheck disable=SC1090  # env file path is a runtime argument
load_env(){ [[ -f "$1" ]] && { set -a; . "$1"; set +a; }; return 0; }

askyn(){ # askyn "prompt"  -> exit 0 if yes; Back is no, with _BACK=1
  local p="$1" in=""
  _BACK=0
  if [[ -r /dev/tty ]]; then
    question in "$p [y/N]: " || in=""
  else
    read -rp "${_ASK}$p [y/N]: " in || in=""
  fi
  [[ "$in" =~ ^[Yy]([Ee][Ss])?$ ]]
}

# --- Logins ------------------------------------------------------------------
# Letters and digits only: Kasm's installer hashes the password unquoted.
gen_pass(){ head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-20; }
login_get(){ ( load_env "$LOGINS"; printf '%s' "${!1:-}" ); }
pw_state(){ # pw_state <username> <password> -> same | changed | unknown (Kasm's sha256 of password + salt)
  local row="" salt="" hash=""
  command -v docker >/dev/null 2>&1 || { echo unknown; return 0; }
  row="$(docker exec kasm_db psql -U kasmapp -d kasm -tA -F ' ' \
    -c "SELECT salt, pw_hash FROM users WHERE username='$1'" 2>/dev/null || true)"
  read -r salt hash <<<"$row" || true
  [[ -n "$salt" && -n "$hash" ]] || { echo unknown; return 0; }
  if [[ "$(printf '%s%s' "$2" "$salt" | sha256sum | cut -c-64)" == "$hash" ]]; then echo same; else echo changed; fi
}
login_lines(){ # login_lines <label> <username> <saved password>; the password only on a terminal, never into a log
  local shown
  if [[ -n "$3" ]]; then
    if [[ "$(pw_state "$2" "$3")" == changed ]]; then shown="changed in Kasm since install"
    elif [[ -t 1 ]]; then shown="$3"
    else shown="in $LOGINS"; fi
  elif [[ "$(pw_state "$2" password)" == same ]]; then shown="password   (old default: change it in Admin > Users)"
  else shown="as set in Kasm"; fi
  printf '  %-13s %s\n  %-13s %s\n' "$1" "$2" "Password" "$shown"
}

# --- Version resolution ------------------------------------------------------
# List available "kasm_release_<version>[.<hash>].tar.gz" artifact names, one
# per line. Tries the S3 bucket listing first (authoritative), then falls back
# to scraping the public downloads page. Empty output / non-zero => unknown.
list_release_tarballs(){
  local xml html page
  xml="$(curl -fsSL --max-time 15 \
    "${KASM_BASE_URL}/?list-type=2&prefix=kasm_release_&max-keys=2000" 2>/dev/null || true)"
  if [[ -n "$xml" ]]; then
    printf '%s' "$xml" \
      | grep -oE 'kasm_release_[0-9]+\.[0-9]+\.[0-9]+(\.[0-9a-f]+)?\.tar\.gz' \
      | grep -viE 'rc|beta|alpha|develop' | sort -u && return 0
  fi
  for page in "https://www.kasmweb.com/downloads" "https://kasm.com/downloads"; do
    html="$(curl -fsSL --max-time 15 "$page" 2>/dev/null || true)"
    [[ -n "$html" ]] || continue
    printf '%s' "$html" \
      | grep -oE 'kasm_release_[0-9]+\.[0-9]+\.[0-9]+(\.[0-9a-f]+)?\.tar\.gz' \
      | grep -viE 'rc|beta|alpha|develop' | sort -u && return 0
  done
  return 1
}

# Given a set of tarball names on stdin, print the one for the highest version.
highest_tarball(){
  local names ver
  names="$(cat)"
  [[ -n "$names" ]] || return 1
  ver="$(printf '%s\n' "$names" \
    | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | sort -V | tail -n1)"
  [[ -n "$ver" ]] || return 1
  printf '%s\n' "$names" | grep -F "kasm_release_${ver}" | head -n1
}

# Populate KASM_VERSION / KASM_TARBALL / KASM_URL for the install/upgrade.
resolve_target(){
  local names tarball
  if [[ "$KASM_VERSION" == "latest" ]]; then
    working "Resolving the latest Kasm version..."
    names="$(list_release_tarballs || true)"
    tarball="$(printf '%s' "$names" | highest_tarball 2>/dev/null || true)"
    if [[ -z "$tarball" ]]; then
      # The fallback can be older than what is installed: only good for a fresh install
      [[ "$MODE" != "upgrade" ]] || fail "Could not look up the latest Kasm. Nothing changed, try again later"
      warn "Latest version unknown (offline?) - using ${KASM_FALLBACK_VERSION}."
      KASM_VERSION="$KASM_FALLBACK_VERSION"
      tarball="kasm_release_${KASM_VERSION}.tar.gz"
    else
      KASM_VERSION="$(printf '%s' "$tarball" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1)"
      ok "Latest stable is Kasm ${KASM_VERSION}."
    fi
  else
    # Explicit pin: resolve the exact artifact (handles hashed names) if we can,
    # otherwise assume the plain naming.
    names="$(list_release_tarballs || true)"
    tarball="$(printf '%s\n' "$names" | grep -F "kasm_release_${KASM_VERSION}" | head -n1 || true)"
    [[ -n "$tarball" ]] || tarball="kasm_release_${KASM_VERSION}.tar.gz"
  fi
  KASM_TARBALL="$tarball"
  KASM_URL="${KASM_BASE_URL}/${KASM_TARBALL}"
}

# --- Alert email -------------------------------------------------------------
mail_ready(){ [[ -n "${SMTP_HOST:-}" && -n "${SMTP_PASSWORD:-}" && -n "${ALERT_TO:-}" ]]; }
send_mail(){ # send_mail subject body; returns 1 when email is not set up or sending fails
  mail_ready || return 1
  SUBJECT="$1" BODY="$2" python3 - <<'PY'
import os, smtplib
from email.message import EmailMessage
E = os.environ
m = EmailMessage(); m["Subject"] = E["SUBJECT"]; m["From"] = E.get("SMTP_FROM") or E["SMTP_USERNAME"]; m["To"] = E["ALERT_TO"]
m.set_content(E["BODY"])
port = int(E.get("SMTP_PORT") or 587); sec = E.get("SMTP_SECURITY") or "starttls"
if sec == "force_tls" or port == 465:
    s = smtplib.SMTP_SSL(E["SMTP_HOST"], port, timeout=30)
else:
    s = smtplib.SMTP(E["SMTP_HOST"], port, timeout=30)
    if sec != "off": s.starttls()
with s:
    s.login(E["SMTP_USERNAME"], E["SMTP_PASSWORD"]); s.send_message(m)
PY
}
setup_mail(){ # 1 when the user went back; nothing is saved then
  local pw h p u a
  cont "Alert email (Enter = default):"
  h="$(askv 'SMTP_HOST' "${SMTP_HOST:-smtp.zoho.com}")" \
    && p="$(askv 'SMTP_PORT' "${SMTP_PORT:-587}")" \
    && u="$(askv 'SMTP_USERNAME' "${SMTP_USERNAME:-}" admin@example.com)" \
    && question -s pw "SMTP_PASSWORD${SMTP_PASSWORD:+ (Enter keeps it)} = " \
    && a="$(askv 'ALERT_TO' "${ALERT_TO:-$u}")" || { cancelled "Alert email unchanged"; return 1; }
  SMTP_HOST="$h"; SMTP_PORT="$p"; SMTP_SECURITY="${SMTP_SECURITY:-starttls}"; SMTP_USERNAME="$u"; ALERT_TO="$a"
  SMTP_PASSWORD="${pw:-${SMTP_PASSWORD:-}}"
  export SMTP_HOST SMTP_PORT SMTP_SECURITY SMTP_USERNAME SMTP_PASSWORD ALERT_TO
  write_env "$MAIL_CONF" "SMTP_HOST=$SMTP_HOST" "SMTP_PORT=$SMTP_PORT" "SMTP_SECURITY=$SMTP_SECURITY" \
    "SMTP_USERNAME=$SMTP_USERNAME" "SMTP_PASSWORD=$SMTP_PASSWORD" "ALERT_TO=$ALERT_TO"
  mail_test
}
mail_test(){
  local err
  if err="$(send_mail "[$(hostname)] Test alert" "Alert email from setup-kasm is working." 2>&1)"; then ok "Test email sent to ${ALERT_TO}."
  else warn "Test email failed. Fix it with Watchdog settings > Change alert email."
    [[ -z "$err" ]] || cont "$(tail -n 1 <<<"$err")"; fi
}

# --- Token watchdog ----------------------------------------------------------
# Kasm components renew their own token; when that fails they loop on "JWT token has expired".
# Kasm reads registration_token.txt from the component's config folder, re-registers and deletes it.
wd_on(){ [[ -f "$UNIT_DIR/$WD_UNIT.timer" ]] && systemctl is-enabled "$WD_UNIT.timer" >/dev/null 2>&1; }
wd_state(){ if wd_on; then printf on; else printf off; fi; }
wd_token(){ ( KASM_REGISTRATION_TOKEN=""; load_env "$WD_CONF"; printf '%s' "$KASM_REGISTRATION_TOKEN" ); }
st_get(){ cat "$WD_STATE_DIR/$1" 2>/dev/null || true; }
st_set(){ mkdir -p "$WD_STATE_DIR"; printf '%s' "$2" >"$WD_STATE_DIR/$1"; }
st_del(){ rm -f "$WD_STATE_DIR/$1"; }

wd_alert(){ # wd_alert <container> <problem> <fix>; logs every time, emails at most once a day per container
  local now last
  warn "$1: $2"
  now="$(date +%s)"; last="$(st_get "mailed_$1")"
  [[ -n "$last" ]] && (( now - last < 86400 )) && return 0
  if send_mail "[$(hostname)] Kasm: $1 needs attention" "$2

Fix: $3
"; then st_set "mailed_$1" "$now"; else warn "Alert email not sent (not set up, or sending failed)."; fi
}

wd_check(){
  load_env "$WD_CONF"; load_env "$MAIL_CONF"
  [[ -n "${KASM_REGISTRATION_TOKEN:-}" ]] || fail "No token saved. Run setup-kasm and choose Token watchdog."
  command -v docker >/dev/null 2>&1 || fail "Docker not found."
  local now c dir ctr f placed since logs fix
  now="$(date +%s)"
  fix="Copy the Component Registration Token from Kasm Admin > Settings > Global, run setup-kasm, choose Watchdog settings > Change token."
  for c in "${WD_COMPONENTS[@]}"; do
    dir="$KASM_APP_DIR/${c%%:*}"; ctr="${c#*:}"; f="$dir/registration_token.txt"
    docker inspect "$ctr" >/dev/null 2>&1 || continue
    placed="$(st_get "placed_$ctr")"
    since=$(( now - 900 )); [[ -n "$placed" ]] && (( placed + 5 > since )) && since=$(( placed + 5 ))
    logs="$(docker logs --since "$since" "$ctr" 2>&1 | grep -iE 'registration|register_component|JWT' || true)"
    if grep -q 'registration successful' <<<"$logs"; then
      [[ -n "$placed" ]] && ok "$ctr re-registered."
      st_del "placed_$ctr"; st_del "mailed_$ctr"
    elif grep -qiE 'JWT token has expired|Expired JWT' <<<"$logs"; then
      [[ -f "$f" ]] && continue                      # placed, not read yet
      if [[ -n "$placed" ]] && (( now - placed < 3600 )); then
        wd_alert "$ctr" "Its token expired and re-registering with the saved token did not fix it." "$fix"
      elif [[ -d "$dir" ]]; then
        ( umask 077; printf '%s\n' "$KASM_REGISTRATION_TOKEN" >"$f" )
        chown --reference="$dir" "$f" 2>/dev/null || true
        st_set "placed_$ctr" "$now"
        ok "$ctr: token expired, gave it the saved registration token."
      else
        wd_alert "$ctr" "Its token expired and its config folder $dir is missing." "Reinstall or update Kasm with setup-kasm."
      fi
    elif grep -q 'Access Denied' <<<"$logs"; then
      wd_alert "$ctr" "Kasm rejected the saved registration token." "$fix"
    fi
  done
  return 0
}

wd_save_token(){ # wd_save_token [token]; asks when not given; 1 when nothing was entered
  local tok="${1:-}"
  if [[ -z "$tok" ]]; then
    info "Kasm Admin > Settings > Global, under Authentication:"
    cont "Component Registration Token (unmask to copy)"
    tok="$(ask_secret 'Paste the Component Registration Token')" || tok=""
  fi
  tok="$(printf '%s' "$tok" | tr -d '[:space:]')"
  if [[ -z "$tok" ]]; then
    if [[ -n "${1:-}" ]]; then warn "That token is empty. Nothing changed."; else cancelled "Token unchanged"; fi
    return 1
  fi
  write_env "$WD_CONF" "KASM_REGISTRATION_TOKEN=$tok"
  ok "Token saved to $WD_CONF (root only)."
}

wd_enable(){
  cat >"$UNIT_DIR/$WD_UNIT.service" <<EOF
[Unit]
Description=Kasm token watchdog (setup-kasm)
After=docker.service network-online.target
Wants=network-online.target
[Service]
Type=oneshot
ExecStart=/bin/bash -c 'src=\$\$(wget -qLO- "$SCRIPT_URL?\$\$(date +%%s)") || { echo "could not download setup-kasm.sh from GitHub"; exit 1; }; exec bash -c "\$\$src" setup-kasm watchdog'
EOF
  cat >"$UNIT_DIR/$WD_UNIT.timer" <<EOF
[Unit]
Description=Kasm token watchdog every 10 minutes
[Timer]
OnActiveSec=1min
OnBootSec=5min
OnUnitActiveSec=10min
[Install]
WantedBy=timers.target
EOF
  systemctl daemon-reload
  systemctl enable --now "$WD_UNIT.timer" >/dev/null 2>&1
  ok "Watchdog on: every 10 minutes it fixes an expired gateway token"
}
wd_disable(){
  systemctl disable --now "$WD_UNIT.timer" >/dev/null 2>&1 || true
  rm -f "${UNIT_DIR:?}/${WD_UNIT:?}.service" "${UNIT_DIR:?}/${WD_UNIT:?}.timer"
  systemctl daemon-reload 2>/dev/null || true
  ok "Watchdog off."
}

wd_toggle(){ # the token and the email question only the first time: off keeps the token
  if wd_on; then wd_disable; return 0; fi
  if [[ -z "$(wd_token)" ]]; then
    wd_save_token || return 0
    load_env "$MAIL_CONF"
    if ! mail_ready; then
      info "The watchdog sends an email only when it cannot fix something itself."
      if askyn "Set up alert email now? (recommended)"; then setup_mail || return 0
      elif (( _BACK )); then cancelled "Watchdog still off"; return 0; fi
    fi
  fi
  wd_enable
}

# --- Uninstall ---------------------------------------------------------------
uninstall_kasm(){
  local HAVE_DOCKER=false
  command -v docker >/dev/null 2>&1 && HAVE_DOCKER=true

  # Optional removals: an explicit env flag wins; otherwise ask when interactive.
  local remove_data="${REMOVE_DATA:-false}"
  local remove_swap="${REMOVE_SWAP:-false}"

  if [[ "$FORCE" != "true" && -r /dev/tty ]]; then
    askyn "Uninstall Kasm? Removes all containers, images and /opt/kasm" \
      || { cancelled "Cancelled"; return 0; }
    if [[ "$remove_data" != "true" ]] && { [[ -d /data/kasm-profiles ]] || [[ -d /data/kasm-shared ]]; }; then
      askyn "Also delete user data in /data/kasm-profiles and /data/kasm-shared?" && remove_data=true
      (( ! _BACK )) || { cancelled "Cancelled"; return 0; }
    fi
    if [[ "$remove_swap" != "true" && -f "/mnt/${KASM_SWAP_GB}GiB.swap" ]]; then
      askyn "Also remove the swap file /mnt/${KASM_SWAP_GB}GiB.swap?" && remove_swap=true
      (( ! _BACK )) || { cancelled "Cancelled"; return 0; }
    fi
  fi

  echo ""

  if [[ -f "$UNIT_DIR/$WD_UNIT.timer" || -f "$WD_CONF" ]]; then
    wd_disable
    ok "Token watchdog removed (alert email settings kept: $MAIL_CONF)."
  fi
  rm -rf "${WD_CONF_DIR:?}" "${WD_STATE_DIR:?}"

  # Stop services
  if [[ -x /opt/kasm/current/bin/stop ]]; then
    working "Stopping Kasm services..."
    bash /opt/kasm/current/bin/stop >/dev/null 2>&1 || warn "Stop script returned an error - continuing."
    ok "Kasm services stopped."
  fi

  if [[ "$HAVE_DOCKER" == "true" ]]; then
    working "Removing Kasm containers..."
    # Workspace sessions are named after their user; Kasm labels them kasm.kasmid
    mapfile -t _containers < <({ docker ps -a --format '{{.Names}}' 2>/dev/null | grep '^kasm_' || true
      docker ps -a --filter label=kasm.kasmid --format '{{.Names}}' 2>/dev/null || true; } | sort -u)
    if [[ ${#_containers[@]} -gt 0 ]]; then
      if docker rm -f "${_containers[@]}" >/dev/null 2>&1; then ok "Removed ${#_containers[@]} container(s)."
      else warn "Some Kasm containers could not be removed"; fi
    else
      ok "No Kasm containers found."
    fi

    working "Removing Kasm images..."
    mapfile -t _images < <(docker images --format '{{.Repository}}:{{.Tag}}' 2>/dev/null | grep -i '^kasmweb/' || true)
    if [[ ${#_images[@]} -gt 0 ]]; then
      if docker rmi -f "${_images[@]}" >/dev/null 2>&1; then ok "Removed ${#_images[@]} image(s)."
      else warn "Some Kasm images could not be removed"; fi
    else
      ok "No Kasm images found."
    fi

    working "Removing Kasm networks..."
    mapfile -t _networks < <(docker network ls --format '{{.Name}}' 2>/dev/null | grep -i 'kasm' || true)
    if [[ ${#_networks[@]} -gt 0 ]]; then
      if docker network rm "${_networks[@]}" >/dev/null 2>&1; then ok "Removed ${#_networks[@]} network(s)."
      else warn "Some Kasm networks could not be removed"; fi
    else
      ok "No Kasm networks found."
    fi

    working "Removing Kasm volumes..."
    mapfile -t _volumes < <(docker volume ls --format '{{.Name}}' 2>/dev/null | grep -i 'kasm' || true)
    if [[ ${#_volumes[@]} -gt 0 ]]; then
      if docker volume rm "${_volumes[@]}" >/dev/null 2>&1; then ok "Removed ${#_volumes[@]} volume(s)."
      else warn "Some Kasm volumes could not be removed"; fi
    else
      ok "No Kasm volumes found."
    fi
  else
    warn "Docker not found - skipping container/image cleanup."
  fi

  if [[ -d /opt/kasm ]]; then
    working "Removing /opt/kasm..."
    rm -rf /opt/kasm
    ok "Removed /opt/kasm."
  fi

  if [[ "$remove_swap" == "true" ]]; then
    local swap_file="/mnt/${KASM_SWAP_GB}GiB.swap"
    if [[ -f "$swap_file" ]]; then
      working "Removing swap file ${swap_file}..."
      swapoff "$swap_file" 2>/dev/null || true
      sed -i "\#^${swap_file} #d" /etc/fstab 2>/dev/null || true
      rm -f "$swap_file"
      ok "Swap file removed and fstab entry cleaned."
    else
      warn "Swap file ${swap_file} not found - skipping."
    fi
  fi

  if [[ "$remove_data" == "true" ]]; then
    local d
    for d in /data/kasm-profiles /data/kasm-shared; do
      if [[ -d "$d" ]]; then
        working "Removing ${d}..."
        rm -rf "$d"
        ok "Removed ${d}."
      fi
    done
  elif [[ -d /data/kasm-profiles || -d /data/kasm-shared ]]; then
    info "Keeping user data (set REMOVE_DATA=true to delete):"
    [[ -d /data/kasm-profiles ]] && cont "/data/kasm-profiles"
    [[ -d /data/kasm-shared ]]   && cont "/data/kasm-shared"
  fi

  banner "Uninstall Complete"
  echo ""
  echo "  Kasm Workspaces has been removed."
  [[ "$remove_data" != "true" && ( -d /data/kasm-profiles || -d /data/kasm-shared ) ]] && \
    echo "  User data was preserved under /data (see above)."
  if [[ "$HAVE_DOCKER" == "true" ]]; then
    echo "  Docker was left installed. To remove it too (only if nothing"
    echo "  else uses it): apt-get purge docker-ce docker-ce-cli containerd.io"
  fi
  echo ""
}

# --- Post-install guide ------------------------------------------------------
# Login credentials, getting-started steps and the persistent-profiles guide.
# Shown after a fresh install and on demand via the menu / `guide` argument.
show_guide(){
  local ip port
  ip="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"; [[ -n "$ip" ]] || ip="<this-vm-ip>"
  port="$(installed_port)"
  [[ -n "$port" ]] || port="${KASM_PORT}"

  banner "Kasm UI Login Credentials"
  echo ""
  echo "  Web UI        https://${ip}:${port}"
  echo ""
  login_lines "Admin login" admin@kasm.local "$(login_get KASM_ADMIN_PASSWORD)"
  echo ""
  login_lines "User login" user@kasm.local "$(login_get KASM_USER_PASSWORD)"
  echo ""
  echo "  A self-signed certificate warning is expected."
  echo ""
  banner "Getting Started"
  echo ""
  echo "  1. Open https://${ip}:${port} in a browser."
  echo "     Accept the self-signed certificate warning."
  echo ""
  echo "  2. Log in as admin@kasm.local with the password above."
  echo ""
  echo "  3. To change a password:"
  echo "     Admin > Users > select user > edit > update password."
  echo ""
  banner "Persistent Profiles Setup Guide"
  echo ""
  echo "  Kasm does not persist user data between sessions by default."
  echo "  To enable it, configure each workspace in the Admin UI:"
  echo ""
  echo "    1. Go to Admin > Workspaces > edit the workspace image."
  echo "    2. Under 'Persistent Profile Path', enter:"
  echo "       /data/kasm-profiles/<workspace-name>/{user_id}"
  echo ""
  echo "       Examples:"
  echo "       /data/kasm-profiles/brave/{user_id}"
  echo "       /data/kasm-profiles/desktop/{user_id}"
  echo ""
  echo "       Use any name that identifies the workspace. Kasm creates"
  echo "       the subdirectories automatically on first session launch."
  echo ""
  echo "    3. Under 'Docker Run Config Override', add a shared volume:"
  echo '       {'
  echo '         "/data/kasm-shared": {'
  echo '           "bind": "/home/kasm-user/shared",'
  echo '           "mode": "rw",'
  echo '           "uid": 1000,'
  echo '           "gid": 1000'
  echo '         }'
  echo '       }'
  echo ""
  echo "       This mounts /data/kasm-shared on the host to"
  echo "       /home/kasm-user/shared inside every workspace,"
  echo "       giving users a common folder to share files across"
  echo "       different workspace types."
  echo ""
  echo "  Storage locations:"
  echo "    Profiles    /data/kasm-profiles/"
  echo "    Shared      /data/kasm-shared/"
  echo ""
  banner "Token watchdog"
  echo ""
  echo "  Kasm's RDP gateways renew their own login token. If that fails,"
  echo "  they restart every few minutes and RDP stops working."
  echo "  The watchdog (now: $(wd_state)) re-registers them with the saved"
  echo "  Component Registration Token and sends an email if that does not work."
  echo ""
  echo "  On or off  run this again and choose Token watchdog"
  echo "  Token      Admin > Settings > Global, under Authentication"
  echo "  Test       Watchdog settings > Check now"
  echo "  Log        journalctl -u ${WD_UNIT}"
  echo ""
}

# --- Install state -----------------------------------------------------------
# MODE: "upgrade" when Kasm is installed (an install over it would reset its logins), else "install".
detect_install(){
  MODE="install"; EXISTING_VERSION=""
  if [[ -d /opt/kasm/current ]]; then
    EXISTING_VERSION=$(readlink -f /opt/kasm/current | grep -oP '\d+\.\d+\.\d+' || true)
    MODE="upgrade"
  fi
}
installed_port(){ # the web page's port now, from its container or, while Kasm is stopped, its compose file
  local p
  p="$(docker port kasm_proxy 2>/dev/null | awk -F: 'NR==1{print $NF}' || true)"
  [[ "$p" =~ ^[0-9]+$ ]] || p="$(awk '/container_name:/{p=/kasm_proxy/} p && match($0,/[0-9]+:[0-9]+"?$/){split(substr($0,RSTART),a,":"); print a[1]; exit}' \
    /opt/kasm/current/docker/docker-compose.yaml 2>/dev/null || true)"
  [[ ! "$p" =~ ^[0-9]+$ ]] || printf '%s' "$p"
}

# Kasm's installer points "current" at the new version before it restores the database and starts Kasm, so after a
# failure the new version looks installed. A second update from there would save its empty database over the backup.
pend_get(){ ( load_env "$PENDING"; printf '%s' "${!1:-}" ); }
half_done(){ [[ "$MODE" == "upgrade" && -f "$PENDING" && "$EXISTING_VERSION" == "$(pend_get PENDING_TO)" ]]; }
check_half_done(){
  local from
  half_done || return 0
  from="$(pend_get PENDING_FROM)"
  warn "The last install or update stopped halfway"
  if askyn "Does logging in to Kasm work, and do the workspaces show?"; then rm -f "$PENDING"; return 0; fi
  (( ! _BACK )) || { cancelled; return 0; }
  [[ -n "$from" && -d "/opt/kasm/$from" ]] || fail "Kasm is not complete. Choose Uninstall, then Install"
  info "Kasm $from and its data are still there. To go back to it, run:"
  cont "ln -sfn /opt/kasm/$from /opt/kasm/current"
  # Kasm 1.18 and newer start from a service that 1.17 and older do not have the files for
  [[ -f "/opt/kasm/$from/bin/start_network_plugin" ]] || ! systemctl is-enabled --quiet kasm.service 2>/dev/null \
    || cont "systemctl disable kasm.service kasm-network-plugin.service"
  cont "bash /opt/kasm/$from/bin/start"
  cont "and restart this VM. Then choose Update to try again."
  fail "Kasm $EXISTING_VERSION is not complete. Nothing changed"
}

# Kasm's db_backup starts a second database on the same files, which is only safe while Kasm is stopped. While it
# runs, the running database makes the same copy. An older backup is replaced only by a complete one.
db_dump(){ # db_dump <file>
  local rc=0
  if [[ "$(docker inspect -f '{{.State.Running}}' kasm_db 2>/dev/null || true)" == true ]]; then
    docker exec kasm_db pg_dump -b -C -U kasmapp -Ft kasm >"$1.new" || rc=1
  else
    bash /opt/kasm/current/bin/utils/db_backup -f "$1.new" -p /opt/kasm/current/ || rc=1
  fi
  (( rc == 0 )) && [[ -s "$1.new" ]] || { rm -f "$1.new"; return 1; }
  mv -f "$1.new" "$1"
}

# --- Install or update ------------------------------------------------------
KASM_DL=.   # the download folder of this run

# Kasm's installer prints the passwords at the end: keep them out of the log
kasm_installer(){ bash "$KASM_DL/kasm_release/install.sh" "$@" 2>&1 | sed -u 's/\(password: \).*/\1<hidden>/'; return "${PIPESTATUS[0]}"; }

# Kasm's installer asks this in the middle of its run, where nobody sees it; ask before it starts.
KASM_ARGS=()
check_space(){
  local free
  free="$(df --output=avail -B 1G /var/lib/docker 2>/dev/null | tail -n1 | tr -dc 0-9 || true)"
  [[ -n "$free" ]] || free="$(df --output=avail -B 1G /var/lib | tail -n1 | tr -dc 0-9)"
  (( free < 50 )) || return 0
  warn "Kasm wants 50 GB free for its workspaces; this VM has ${free} GB"
  if [[ "$FORCE" != "true" ]]; then
    askyn "Install anyway?" || { (( ! _BACK )) || { cancelled "Nothing installed"; return 0; }; fail "Stopped. Enlarge the VM's disk: setup-vm.sh > Expand VM disk"; }
  fi
  KASM_ARGS=(--no-check-disk)
}

do_install(){
  local admin_pw="" user_pw="" rc=0 f
  if [[ "$MODE" == "upgrade" ]]; then banner "Kasm Workspaces > Update"; else banner "Kasm Workspaces > Install"; fi
  check_half_done
  (( ! _CANCELLED )) || return 0
  resolve_target

  # Existing install already on the target version -> nothing to do.
  if [[ -d /opt/kasm/current && "$EXISTING_VERSION" == "$KASM_VERSION" ]]; then
      ok "Kasm ${KASM_VERSION} is already installed (latest). Nothing to do."
      return 0
  fi
  # Kasm cannot go back: an older version does not understand the newer database
  if [[ "$MODE" == "upgrade" && -n "$EXISTING_VERSION" ]] \
      && [[ "$(printf '%s\n' "$EXISTING_VERSION" "$KASM_VERSION" | sort -V | tail -n1)" == "$EXISTING_VERSION" ]]; then
      warn "Kasm ${EXISTING_VERSION} is newer than ${KASM_VERSION}. Nothing changed"
      return 0
  fi

  if [[ "$MODE" == "upgrade" ]]; then
      [[ -n "$KASM_PORT_ASKED" ]] || KASM_PORT="$(installed_port)"
      KASM_PORT="${KASM_PORT:-443}"
      info "Updating Kasm ${EXISTING_VERSION} -> ${KASM_VERSION}"
  else
      info "Installing Kasm ${KASM_VERSION}"
  fi

  export DEBIAN_FRONTEND=noninteractive
  local n=7 agent=0
  [[ "$MODE" == "install" && "${SKIP_QEMU_AGENT}" != "true" ]] && agent=1
  [[ "$MODE" == "upgrade" ]] || n=$(( 6 + agent ))
  [[ "$MODE" == "upgrade" ]] || check_space
  (( ! _CANCELLED )) || return 0
  steps "$n" /var/log/setup-kasm.log
  step "Updating the package lists" apt-get update -qq || fail "Check this VM's internet, then try again."
  step "Upgrading the system" apt-get upgrade -y -qq || fail "The system upgrade failed."
  step "Installing prerequisites" apt-get install -y -qq curl wget apt-transport-https ca-certificates \
      || fail "The prerequisites were not installed."
  if (( agent )); then
      step "Installing the QEMU guest agent" apt-get install -y -qq qemu-guest-agent || fail "The guest agent was not installed."
      systemctl enable --now qemu-guest-agent >/dev/null 2>&1 || true
  fi

  # Swap (install only)
  if [[ "$MODE" == "install" ]]; then
      SWAP_FILE="/mnt/${KASM_SWAP_GB}GiB.swap"
      if [[ ! -f "${SWAP_FILE}" ]]; then
          fallocate -l "${KASM_SWAP_GB}g" "${SWAP_FILE}"
          chmod 600 "${SWAP_FILE}"
          mkswap "${SWAP_FILE}" >/dev/null
          swapon "${SWAP_FILE}"
          grep -q "${SWAP_FILE}" /etc/fstab || echo "${SWAP_FILE} none swap sw 0 0" >> /etc/fstab
          ok "Swap file on (${KASM_SWAP_GB} GB)"
      fi
  fi

  cd /tmp   # Kasm writes its logs here
  KASM_DL="$(mktemp -d)"
  # shellcheck disable=SC2064  # the folder of this run
  trap "rm -rf '$KASM_DL'" EXIT
  step "Downloading Kasm ${KASM_VERSION}" curl -fsSL --retry 3 -o "$KASM_DL/${KASM_TARBALL}" "${KASM_URL}" \
      || fail "Download failed. Check KASM_VERSION and this VM's internet."
  step "Extracting Kasm" tar -xf "$KASM_DL/${KASM_TARBALL}" -C "$KASM_DL" || fail "The download is damaged. Try again."

  if [[ "$MODE" == "upgrade" ]]; then
      mkdir -p /opt/kasm/backups
      chown -R 70:70 /opt/kasm/backups
      BACKUP_FILE="/opt/kasm/backups/kasm_db_backup_pre_${KASM_VERSION}.tar"
      if ! step "Backing up the database" db_dump "$BACKUP_FILE"; then
          warn "Database backup failed. Consider a VM snapshot as fallback."
          askyn "Update without this backup?" || { (( _BACK )) || fail "Not updated: there is no database backup"; info "Kasm not updated"; return 0; }
          BACKUP_FILE=""
      fi
      write_env "$PENDING" "PENDING_FROM=$EXISTING_VERSION" "PENDING_TO=$KASM_VERSION"
      step "Updating Kasm (several minutes)" bash "$KASM_DL/kasm_release/upgrade.sh" -L "${KASM_PORT}" \
          || fail "Update failed. Check /tmp for kasm_upgrade_*.log."
      rm -f "$PENDING"
  else
      admin_pw="$(gen_pass)"; user_pw="$(gen_pass)"
      [[ ${#admin_pw} -ge 16 && ${#user_pw} -ge 16 ]] || fail "Could not generate the login passwords."
      write_env "$LOGINS" "KASM_ADMIN_PASSWORD=$admin_pw" "KASM_USER_PASSWORD=$user_pw"
      write_env "$PENDING" "PENDING_FROM=" "PENDING_TO=$KASM_VERSION"
      step "Installing Kasm (several minutes)" kasm_installer -L "${KASM_PORT}" -e "${KASM_ARGS[@]+"${KASM_ARGS[@]}"}" \
          --admin-password "$admin_pw" --user-password "$user_pw" || rc=$?
      # Its own log (cwd) holds the passwords: delete it, or blank them when it is needed to debug
      for f in /tmp/kasm_install_*.log; do
          [[ -f "$f" ]] || continue
          if (( rc == 0 )); then rm -f "$f"; else sed -i 's/\(password: \).*/\1<removed>/' "$f"; fi
      done
      (( rc == 0 )) || fail "Installer failed. Its log: /tmp/kasm_install_*.log"
      rm -f "$PENDING"
  fi

  # --- Docker group ----------------------------------------------------------
  # Kasm's installer sets up Docker. Add the invoking user to the docker group
  # so they can run docker commands without sudo.
  if [[ "$MODE" == "install" ]]; then
      REAL_USER="${SUDO_USER:-root}"
      if getent group docker > /dev/null 2>&1; then
          usermod -aG docker "${REAL_USER}" 2>/dev/null || true
          ok "'${REAL_USER}' added to the docker group (takes effect at next login)"
      fi
  fi

  # --- Persistent storage ----------------------------------------------------
  if [[ "${SKIP_PERSISTENT}" != "true" ]]; then
      mkdir -p /data/kasm-profiles
      chown -R 1000:1000 /data/kasm-profiles
      mkdir -p /data/kasm-shared
      chown -R 1000:1000 /data/kasm-shared
      ok "Persistent storage ready."
  fi

  # --- Cleanup ---------------------------------------------------------------
  rm -rf "$KASM_DL"; trap - EXIT

  # --- Token watchdog --------------------------------------------------------
  if [[ -n "${KASM_REGISTRATION_TOKEN:-}" ]]; then
      wd_save_token "$KASM_REGISTRATION_TOKEN" && wd_enable
  elif ! wd_on; then
      info "Tip: Token watchdog fixes an expired gateway token by itself"
  fi

  # --- Summary ---------------------------------------------------------------
  echo ""
  if [[ "$MODE" == "upgrade" ]]; then
      SERVER_IP=$(hostname -I | awk '{print $1}')
      banner "Upgrade Complete"
      echo ""
      echo "  ${EXISTING_VERSION} -> ${KASM_VERSION}"
      echo "  Web UI        https://${SERVER_IP}:${KASM_PORT}"
      [[ -z "$BACKUP_FILE" ]] || echo "  Backup        ${BACKUP_FILE}"
      echo ""
      echo "  Log in with the existing credentials."
      echo "  Check the Workspace Registry for updated images."
      echo ""
      echo "  Tip: run this again and choose Guide to see setup info."
      echo ""
  else
      banner "Install Complete"
      show_guide
  fi
}

# --- Menu --------------------------------------------------------------------
wd_menu(){
  local tok
  while true; do
    banner "Kasm Workspaces > Watchdog settings"
    load_env "$MAIL_CONF"
    ok "Checks every 10 minutes, alerts $(mail_ready && printf 'to %s' "$ALERT_TO" || printf 'not emailed')"
    tok="$(wd_token)"; if (( ${#tok} > 8 )); then tok="ends ${tok: -4}"; else tok="saved"; fi
    menu "Check now" "Change token|$tok" "Change alert email" "Test email" "Back"
    case "$CHOICE" in
      "Check now")          wd_check; ok "Gateways checked" ;;
      "Change token")       if wd_save_token; then menu_stay; fi ;;
      "Change alert email") setup_mail || true; menu_stay ;;
      "Test email")         if mail_ready; then mail_test; else setup_mail || true; menu_stay; fi ;;
      "Back")               return 0 ;;
    esac
  done
}

# Never auto-installs: a fresh box asks first.
main_menu(){
  local opts
  while true; do
    detect_install
    banner "Kasm Workspaces"
    if [[ -d /opt/kasm/current ]]; then
      if half_done; then warn "Kasm ${EXISTING_VERSION}: the last install or update stopped halfway"
      else ok "Kasm ${EXISTING_VERSION:-unknown} installed"; fi
      opts=("Update" "Token watchdog|[$(wd_state)]")
      if wd_on; then opts+=("Watchdog settings"); fi
      # Main menu
      menu "${opts[@]}" "Guide" "Uninstall"
      case "$CHOICE" in
        "Update")            MODE="upgrade"; do_install ;;
        "Token watchdog")    wd_toggle; menu_stay ;;
        "Watchdog settings") wd_menu ;;
        "Guide")             show_guide ;;
        "Uninstall")         uninstall_kasm ;;
      esac
    else
      info "Not installed"
      # Main menu
      menu "Install" "Guide"
      case "$CHOICE" in
        "Install") MODE="install"; do_install ;;
        "Guide")   show_guide ;;
      esac
    fi
  done
}

# --- Main --------------------------------------------------------------------
detect_install
case "${1:-}" in
  uninstall)      uninstall_kasm ;;
  guide)          show_guide ;;
  watchdog)       wd_check ;;
  help|-h|--help) echo "Usage: setup-kasm.sh [install|upgrade|uninstall|guide|watchdog]" ;;
  install|upgrade) do_install ;;
  "")             if have_tty; then main_menu; else do_install; fi ;;
  *)              fail "Unknown action '$1' (try: install|upgrade|uninstall|guide|watchdog)" ;;
esac
