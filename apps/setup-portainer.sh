#!/usr/bin/env bash
# bash <(wget -qLO- https://github.com/therepos/proxmox/raw/main/apps/setup-portainer.sh?$(date +%s))
# Name: Portainer
# Purpose: Installs Portainer.
# =============================================================================
# Usage:
#   setup-portainer                      Interactive menu
#   setup-portainer install              Install and start Portainer (setup continues in the menu)
#   setup-portainer update               Pull latest image, recreate container
#   setup-portainer add [app ...]        Deploy apps from the docker repo (no names: pick from a list)
#   setup-portainer uninstall            Remove Portainer (needs CONFIRM=yes when run without a terminal)
#
# Non-interactive:
#   bash <(wget -qLO- https://github.com/therepos/proxmox/raw/main/apps/setup-portainer.sh?$(date +%s)) update
#
# Stored on this machine (root only, mode 600):
#   /etc/portainer-setup/github.env    GitHub PAT for the docker repo
#   /etc/portainer-setup/portainer.env Portainer API token
# Data: /mnt/sec/apps/portainer (Portainer's settings and stacks)
# =============================================================================
SCRIPT_VERSION="2027.01.02.7"

set -euo pipefail

# --- Settings ----------------------------------------------------------------
IMAGE="portainer/portainer-ce:lts"
NAME="portainer"
PORT_HTTPS="9443"
HOST_BIND="${HOST_BIND-/mnt/sec/apps}"   # optional; leave empty to disable. Also the app data folder.
DATA_DIR="${PORTAINER_DATA:-/mnt/sec/apps/portainer}"   # Portainer's /data, backed up like any app
OLD_VOLUME="portainer_data"   # where older installs kept it; moved by Update
PORTAINER_URL="${PORTAINER_URL:-https://127.0.0.1:${PORT_HTTPS}}"
GH_REPO_DEFAULT="therepos/docker"      # compose files
GH_BRANCH="main"
CONF_DIR="${CONF_DIR:-/etc/portainer-setup}"
STATE_DIR="${STATE_DIR:-/var/lib/portainer-setup}"   # older installs only, removed on the next run
SCRIPT_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-portainer.sh"
OLD_SELF="${OLD_SELF:-/usr/local/sbin/portainer-setup}"   # local copy of older installs, removed on the next run
TIMER="portainer-backup"   # nightly GitHub backup of older installs, removed on the next run
UNIT_DIR="${UNIT_DIR:-/etc/systemd/system}"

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
# True only if a controlling terminal can actually be opened. Testing -r alone
# is not enough: /dev/tty exists and looks readable even with no controlling
# terminal, and the open then fails at runtime.
have_tty(){ [[ -r /dev/tty ]] && { : </dev/tty; } 2>/dev/null; }

ask(){ # ask "prompt" [default] -> answer on stdout; 1 when the user went back
  local p="$1" def="${2:-}" in=""
  have_tty || fail "No terminal to ask: $p"
  if [[ -n "$def" ]]; then p+=" (default: $def)"; fi
  question in "$p: " || return 1
  printf '%s' "${in:-$def}"
}
askv(){ # askv "LABEL" [default] [e.g.] -> prompts "LABEL (default: x) = "; 1 when the user went back
  local l="$1" def="${2:-}" eg="${3:-}" in="" h=""
  have_tty || fail "No terminal to ask: $l"
  [[ -n "$eg" ]] && h="e.g. $eg"
  [[ -n "$def" ]] && h="${h:+$h, }default: $def"
  question in "$l${h:+ ($h)} = " || return 1
  printf '%s' "${in:-$def}"
}
ask_secret(){ # ask_secret "prompt" -> answer on stdout (hidden); 1 when the user went back
  local in=""
  have_tty || fail "No terminal to ask: $1"
  question -s in "$1: " || return 1
  printf '%s' "$in"
}
ask_new_secret(){ # ask_new_secret "prompt" [minlen] -> asks twice; 1 when the user went back
  local a b min="${2:-1}"
  while true; do
    a="$(ask_secret "$1")" && b="$(ask_secret "Confirm password")" || return 1
    [[ "$a" == "$b" ]] || { warn "Passwords do not match." 2>/dev/tty; continue; }
    (( ${#a} >= min )) || { warn "Must be at least $min characters." 2>/dev/tty; continue; }
    printf '%s' "$a"; return
  done
}
yesno(){ # yesno "prompt" default(y|n); Back is no, with _BACK=1
  local in d="${2:-y}"; _BACK=0
  have_tty || { [[ "$d" == y ]]; return; }
  question in "$1 [$([[ $d == y ]] && echo Y/n || echo y/N)]: " || return 1
  in="${in:-$d}"; [[ "${in,,}" == y* ]]
}

write_env(){ # write_env file KEY=VALUE ...  (mode 600, values single-quoted)
  local f="$1"; shift
  mkdir -p "$(dirname "$f")"; chmod 700 "$(dirname "$f")"
  ( umask 077; : >"$f.tmp"
    for kv in "$@"; do printf "%s='%s'\n" "${kv%%=*}" "$(printf '%s' "${kv#*=}" | sed "s/'/'\\\\''/g")" >>"$f.tmp"; done )
  mv "$f.tmp" "$f"; chmod 600 "$f"
}
# shellcheck disable=SC1090  # env file path is a runtime argument
load_env(){ [[ -f "$1" ]] && { set -a; . "$1"; set +a; }; return 0; }

# --- Prechecks ---------------------------------------------------------------
# >>> root
if [[ $EUID -ne 0 && ! "${1:-}" =~ ^(-h|--help)$ ]]; then
  [[ -n "${SCRIPT_URL:-}" ]] || fail "Run as root."
  command -v sudo >/dev/null 2>&1 || fail "Run as root (sudo is not installed)."
  # shellcheck disable=SC2016  # expanded by the root shell
  exec sudo bash -c 'src=$(wget -qLO- "$0?$(date +%s)") && [ -n "$src" ] || { echo "[FAIL] Could not download $0" >&2; exit 1; }; bash <(printf "%s" "$src") "$@"' "$SCRIPT_URL" "$@"
fi
# <<< root
need_vm Docker
if ! command -v docker >/dev/null; then
  have_tty || fail "Docker not found. Install it first: setup-docker.sh"
  question c "Docker is not installed. Install it now? [Y/n]: " || c=n
  (( ! _BACK )) || { cancelled "Nothing installed"; exit 0; }
  [[ "${c:-y}" =~ ^[Yy]$ ]] || fail "Docker is required."
  src=$(wget -qLO- "https://github.com/therepos/proxmox/raw/main/apps/setup-docker.sh?$(date +%s)") && [[ -n "$src" ]] \
    || fail "Could not download setup-docker.sh."
  bash <(printf '%s' "$src") || fail "Docker install failed."
  command -v docker >/dev/null || fail "Docker still not found."
fi
command -v python3 >/dev/null || fail "python3 not found"
[[ -S /var/run/docker.sock ]] || fail "Docker socket missing: /var/run/docker.sock"
[[ -n "${HOST_BIND}" ]] && mkdir -p "${HOST_BIND}"

load_env "$CONF_DIR/github.env"
load_env "$CONF_DIR/portainer.env"
GH_REPO="${GH_REPO:-$GH_REPO_DEFAULT}"

exists_container(){ docker ps -a --format '{{.Names}}' | grep -x "$NAME" >/dev/null; }

# --- Engine: Portainer and GitHub API calls -----------------------------------
engine(){ # engine <action> [args]  — secrets are passed via environment, never argv
  local py rc=0; py="$(mktemp)"
  cat >"$py" <<'PY'
import datetime, json, os, re, secrets, signal, ssl, string, subprocess, sys, textwrap, threading, time
import urllib.error, urllib.request

E = os.environ
P = E.get("PORTAINER_URL", "https://127.0.0.1:9443").rstrip("/")
GHAPI = E.get("GH_API", "https://api.github.com").rstrip("/")
REPO = E.get("GH_REPO", "")       # compose files
BRANCH = E.get("GH_BRANCH", "main")
COLOR = bool(E.get("FORCE_COLOR") or sys.stdout.isatty())
WIDE = int(E.get("SCREEN_COLS") or 79) - 7
def under(m):    # as _wrap of the admonition block: every line of a message under its text, 7 in
    out = []
    for line in str(m).split("\n"):
        gap = line[:len(line) - len(line.lstrip(" "))]
        out += textwrap.wrap(line, WIDE, subsequent_indent=gap, break_on_hyphens=False) or [""]
    return "\n       ".join(out)
def cont(m, whole=False): print("       " + (m if whole else under(m)), flush=True)   # goes on from the message above it
def c(code, tag, m, err=False):
    s = f"\033[1;{code}m{tag}\033[0m" if COLOR else tag
    print(f"{s} {under(m)}", file=sys.stderr if err else sys.stdout, flush=True)
ok   = lambda m: c(32, "[ OK ]", m)
info = lambda m: c(36, "[INFO]", m)
warn = lambda m: c(33, "[WARN]", m, True)
class Fail(Exception): pass
def fail(m): raise Fail(m)

# The live line of the admonition block while a slow request runs: with live("1 of 3  jellyfin"): ...
class live:
    def __init__(self, text): self.text, self.end = text[:62], threading.Event()
    def __enter__(self):
        if sys.stdout.isatty(): self.t = threading.Thread(target=self.run, daemon=True); self.t.start()
        else: self.t = None
    def run(self):
        t0, i = time.time(), 0
        while not self.end.wait(0.25):
            s = int(time.time() - t0)
            sys.stdout.write(f"\r\033[2K\033[96m[ {'|/-' [i % 4:i % 4 + 1] or chr(92)}  ]\033[0m {self.text}  \033[90m{s // 60}:{s % 60:02d}\033[0m")
            sys.stdout.flush(); i += 1
    def __exit__(self, *_a):
        if self.t: self.end.set(); self.t.join(); sys.stdout.write("\r\033[2K"); sys.stdout.flush()

CTX = ssl.create_default_context(); CTX.check_hostname = False; CTX.verify_mode = ssl.CERT_NONE
def http(method, url, body=None, headers=None, raw=False, data=None, timeout=600, ctx=CTX):
    h = dict(headers or {})
    if body is not None: data = json.dumps(body).encode(); h.setdefault("Content-Type", "application/json")
    req = urllib.request.Request(url, method=method, headers=h, data=data)
    with urllib.request.urlopen(req, context=ctx, timeout=timeout) as r:
        d = r.read()
        return d if raw else (json.loads(d) if d else None)
def errtext(e):
    try: return e.read().decode()[:300]
    except Exception: return str(e)

# ---- Portainer ----
def phdr():
    t = E.get("PORTAINER_TOKEN")
    if not t: fail("No Portainer API token")
    return {"X-API-Key": t}
def api(method, path, body=None, **kw):
    try: return http(method, P + "/api" + path, body, phdr(), **kw)
    except urllib.error.HTTPError as e:
        if e.code == 401: fail("Portainer API token no longer valid; run setup-portainer.sh to log in again")
        raise
def endpoint_id():
    eps = api("GET", "/endpoints")
    if len(eps) == 1: return eps[0]["Id"]
    local = [e for e in eps if str(e.get("URL", "")).startswith("unix://")]
    if len(local) == 1: return local[0]["Id"]
    fail("Several Portainer environments found; cannot pick one automatically")
def stacks(): return api("GET", "/stacks") or []
def wait_up(seconds=120):
    t0 = time.time()
    while time.time() - t0 < seconds:
        try: return http("GET", P + "/api/system/status", timeout=5)["Version"]
        except Exception: time.sleep(2)
    fail(f"Portainer did not answer at {P}")

# ---- GitHub ----
def ghdr(accept="application/vnd.github+json"):
    return {"Authorization": "Bearer " + E.get("GH_PAT", ""), "Accept": accept, "User-Agent": "portainer-setup",
            "X-GitHub-Api-Version": "2022-11-28"}
def repo_url(): return f"https://github.com/{REPO}"
def gh_tree(repo=None):
    repo = repo or REPO
    try: t = http("GET", f"{GHAPI}/repos/{repo}/git/trees/{BRANCH}?recursive=1", headers=ghdr(), timeout=30, ctx=None)
    except urllib.error.HTTPError as e:
        if e.code == 429 or e.code >= 500: raise          # GitHub's trouble, not the PAT's
        fail(f"GitHub PAT cannot read {repo} ({e.code}). Needs Repository access: {repo}, Contents: Read")
    return {x["path"] for x in t.get("tree", []) if x.get("type") == "blob"}
def gh_get(path, raw=True, repo=None):
    return http("GET", f"{GHAPI}/repos/{repo or REPO}/contents/{path}?ref={BRANCH}",
                headers=ghdr("application/vnd.github.raw" if raw else "application/vnd.github+json"),
                raw=raw, timeout=120, ctx=None)
# ---- questions: the script's own, with its Back row (QUESTION is question_code of the question block) ----
class Back(Exception):
    """Back, or Esc on the way to the main menu: code is what the engine exits with, for the shell."""
    def __init__(self, code=20): self.code = code
def question(text, secret=False):
    """The answer, None without a terminal; raises Back when the user went back."""
    p = subprocess.Popen(["bash", "-c", E["QUESTION"] + '\nquestion $2 v "$1" || { r=$?; (( ! _MENU_HOME )) || r=11; exit $((10 + r)); }; printf %s "$v"',
                          "bash", text, "-s" if secret else ""], stdout=subprocess.PIPE, text=True)
    old = signal.signal(signal.SIGINT, signal.SIG_IGN)     # Ctrl+C is the question's: it puts the terminal back first
    try: v = p.communicate()[0]
    finally: signal.signal(signal.SIGINT, old)
    if p.returncode == 0: return v
    if p.returncode in (11, 21): raise Back(p.returncode if p.returncode == 21 else 20)
    if p.returncode == 12: return None
    raise KeyboardInterrupt

# ================= actions =================
def a_wait_up():
    print(wait_up())

def a_setup_token():
    # Portainer >= 2.45 prints a one-time setup token in its startup log
    logs = subprocess.run(["docker", "logs", E.get("NAME", "portainer")], capture_output=True, text=True)
    toks = re.findall(r"setup_token=([0-9a-f]{64})", logs.stdout + logs.stderr)
    print(toks[-1] if toks else "")

def a_init_admin():
    h = {"X-Setup-Token": E.get("SETUP_TOKEN", "")} if E.get("SETUP_TOKEN") else {}
    try: http("POST", P + "/api/users/admin/init", {"Username": E["ADMIN_USER"], "Password": E["ADMIN_PASS"]}, h, timeout=30)
    except urllib.error.HTTPError as e: fail(f"Admin account not created ({e.code}): {errtext(e)}")
    ok("Admin account created")

def a_make_token():
    try:
        jwt = http("POST", P + "/api/auth", {"username": E["P_USER"], "password": E["P_PASS"]}, timeout=30)["jwt"]
    except urllib.error.HTTPError as e:
        if e.code >= 500: raise
        fail(f"Portainer login failed ({e.code})")
    h = {"Authorization": "Bearer " + jwt}
    me = http("GET", P + "/api/users/me", headers=h, timeout=30)
    desc = f"portainer-setup {datetime.date.today()}"
    r = http("POST", P + f"/api/users/{me['Id']}/tokens", {"password": E["P_PASS"], "description": desc}, h, timeout=30)
    print(r["rawAPIKey"])

def a_check_token():   # exit 3: token missing or refused, 4: no answer
    try: api("GET", "/users/me", timeout=30)
    except Fail: sys.exit(3)
    except urllib.error.HTTPError as e: sys.exit(3 if e.code < 500 else 4)
    except Exception: sys.exit(4)

def a_has_admin():     # exit 3: no admin account yet (303: and Portainer closed itself after 5 minutes without one), 4: no answer
    try: http("GET", P + "/api/users/admin/check", timeout=30)
    except urllib.error.HTTPError as e: sys.exit(3 if e.code in (303, 404) else 4)
    except Exception: sys.exit(4)

def a_check_pat():
    gh_tree(); ok(f"PAT works ({REPO})")

def a_update_source():
    # Portainer keeps its own copy of the PAT on the git source shared by the stacks
    url = repo_url().lower()
    src = api("GET", "/gitops/sources?type=git")
    src = src.get("items", src) if isinstance(src, dict) else src
    hit = [s for s in src if ((s.get("git") or {}).get("URL", "").rstrip("/").removesuffix(".git").lower() == url)]
    for s in hit:
        api("PUT", f"/gitops/sources/{s['id']}", {"authentication": {"username": REPO.split("/")[0], "password": E["GH_PAT"]}})
    n = sum(1 for s in stacks() if (s.get("GitConfig") or {}).get("URL", "").rstrip("/").removesuffix(".git").lower() == url)
    if hit: ok(f"Portainer updated ({n} stacks)")

# ---- add stacks ----
VAR_RE = re.compile(r"(?<!\$)\$\{([A-Za-z_][A-Za-z0-9_]*)(?::?-([^}]*))?\}")   # $${X} is an escaped $, not a variable
def compose_vars(text):
    """[(name, compose_default, hint)] in order of first appearance."""
    out, seen = [], set()
    for line in text.splitlines():
        code, _, comment = line.partition("#")
        m_h = re.search(r"#\s*hint:\s*(.+)$", line)
        hint = m_h.group(1).strip() if m_h else ""
        for m in VAR_RE.finditer(code):
            if m.group(1) in seen: continue
            seen.add(m.group(1)); out.append((m.group(1), m.group(2), hint))
    return out
def label(name, cdef, hint):
    parts = []
    is_random = hint.lower().split(";")[-1].strip() == "random" or hint.lower() == "random"
    eg = [p.strip() for p in hint.split(";") if p.strip() and p.strip().lower() != "random"]
    parts += eg
    if is_random: parts.append("default: random")
    elif cdef not in (None, ""): parts.append(f"default: {cdef}")
    else: parts.append("Enter leaves it empty")
    if len(parts) == 1 or is_random or cdef not in (None, ""): return f"{name} ({', '.join(parts)})", is_random
    return f"{name} ({', '.join(parts[:-1])}) ({parts[-1]})", is_random
def rand_secret(n=32):
    a = string.ascii_letters + string.digits
    return "".join(secrets.choice(a) for _ in range(n))
def free_apps():
    deployed = {s["Name"].lower() for s in stacks()}
    avail = sorted(f[:-len("-compose.yml")] for f in gh_tree() if f.endswith("-compose.yml") and "/" not in f)
    return avail, deployed
def a_stack_apps():
    avail, deployed = free_apps()
    for a in sorted(set(avail) | deployed): print(a, "on" if a in deployed else "off")
def a_remove(names):
    by = {s["Name"].lower(): s for s in stacks()}
    failed = []
    for n in [n.strip().lower() for n in names]:
        s = by.get(n)
        if not s: info(f"{n} has no stack, skipped"); continue
        try: api("DELETE", f"/stacks/{s['Id']}?endpointId={s['EndpointId']}"); ok(f"{n} removed")
        except urllib.error.HTTPError as e: failed.append(n); warn(f"{n} FAILED {e.code}: {errtext(e)}")
    if failed: fail(f"{len(failed)} stack(s) not removed: {', '.join(failed)}")

DEPLOY_WAIT = int(E.get("DEPLOY_WAIT", "900"))
def settle(sent):
    """Portainer 2.45 and later answers before a deployment ends: wait for the result of each {id: name}; returns the failed names."""
    left, failed, t0, pause = dict(sent), [], time.time(), 0.25
    if left and not sys.stdout.isatty(): info(f"Waiting for {len(left)} app(s) to start")
    while left:
        done = []
        with live(f"Waiting for {len(left)} app(s) to start"):
            while not done and time.time() - t0 <= DEPLOY_WAIT:
                try: now = {s["Id"]: s for s in api("GET", "/stacks", timeout=30) or []}
                except Fail: raise
                except Exception: now = None              # busy or restarting, or no usable answer: ask again
                if now is not None: done = [(i, s) for i in left for s in [now.get(i, {"Status": 4})] if s.get("Status") != 3]   # 3: still deploying
                if not done: time.sleep(pause); pause = min(pause * 2, 3)
        for i, s in done:
            n = left.pop(i)
            if s.get("Status") != 4: ok(n); continue
            try: why = s["DeploymentStatus"][-1]["Message"].strip()
            except (KeyError, IndexError, TypeError, AttributeError): why = ""
            failed.append(n); warn(f"{n} FAILED: {why[-300:] or 'see the stack in Portainer'}")
        if not done:
            for n in left.values(): warn(f"{n} is still being deployed; see Portainer")
            break
    return failed

def a_add(names):
    eid = endpoint_id()
    avail, deployed = free_apps()
    if not names: fail("Pass app names, e.g. add jellyfin vaultwarden")
    names = [n.strip().lower() for n in names]
    bad = [n for n in names if n not in avail]
    if bad: fail(f"Not in repo: {', '.join(bad)}. Available: {', '.join(avail)}")
    for n in [n for n in names if n in deployed]: info(f"{n} already deployed, skipped")
    names = [n for n in names if n not in deployed]
    plan, generated = [], []
    for n in names:   # collect every value before creating anything
        vars_ = compose_vars(gh_get(f"{n}-compose.yml").decode())
        env = []
        if vars_:
            cont(f"{n} (Enter = default):")
            for name, cdef, hint in vars_:
                lab, is_random = label(name, cdef, hint)
                val = E.get(name)
                if val is None:
                    val = question(f"{lab} = ", secret=bool(re.search(r"PASS|SECRET|TOKEN|KEY", name)) and not is_random)
                    if val is None:                       # no terminal: take the default if there is one
                        if is_random or cdef not in (None, ""): val = ""
                        else: fail(f"No terminal to ask for {name}; pass it as a variable, e.g. {name}=...")
                if val == "":
                    if is_random: val = rand_secret(); generated.append((n, name, val))
                    elif cdef not in (None, ""): continue           # compose default applies
                    else: warn(f"{n}: {name} left empty")
                env.append({"name": name, "value": val})
        plan.append((n, env))
    failed, sent = [], {}
    for i, (n, env) in enumerate(plan, 1):
        body = {"name": n, "repositoryURL": repo_url(), "repositoryReferenceName": f"refs/heads/{BRANCH}",
                "composeFile": f"{n}-compose.yml", "env": env, "tlsskipVerify": False,
                "repositoryAuthentication": True, "repositoryUsername": REPO.split("/")[0], "repositoryPassword": E["GH_PAT"]}
        try:
            with live(f"{i} of {len(plan)}  Deploying {n}"): r = api("POST", f"/stacks/create/standalone/repository?endpointId={eid}", body)
            if isinstance(r, dict) and "Id" in r: sent[r["Id"]] = n
            else: warn(f"{n}: Portainer did not say how it went; see Portainer")
        except urllib.error.HTTPError as e: failed.append(n); warn(f"{n} FAILED {e.code}: {errtext(e)}")
    if generated:
        cont("Generated values (also in Portainer → stack → Environment variables):")
        for n, k, v in generated: cont(f"  {n}: {k} = {v}", whole=True)
    failed += settle(sent)
    if failed: fail(f"{len(failed)} app(s) failed: {', '.join(failed)}")

def running(name):   # Portainer runs on this machine, so its Docker can be asked
    return bool(subprocess.run(["docker", "ps", "-q", "--filter", f"label=com.docker.compose.project={name.lower()}"],
                               capture_output=True, text=True).stdout.strip())
def a_redeploy_all():
    eid = endpoint_id(); failed, sent = [], {}
    st = sorted(stacks(), key=lambda s: s["Name"])
    for i, s in enumerate(st, 1):
        try:
            with live(f"{i} of {len(st)}  Starting {s['Name']}"):
                if s.get("GitConfig"):
                    api("PUT", f"/stacks/{s['Id']}/git/redeploy?endpointId={eid}", {"RepullImageAndRedeploy": False})
                else:
                    try: api("POST", f"/stacks/{s['Id']}/start?endpointId={eid}")
                    except urllib.error.HTTPError as e:
                        # Already active: 400 in older versions, 409 since. A restored database says so on a new server
                        # too, where nothing runs, so a 409 counts only when its containers are there
                        if e.code != 400 and not (e.code == 409 and running(s["Name"])): raise
            sent[s["Id"]] = s["Name"]
        except urllib.error.HTTPError as e:
            failed.append(s["Name"]); warn(f"{s['Name']} FAILED {e.code}: {errtext(e)}")
    failed += settle(sent)
    if failed: fail(f"{len(failed)} stack(s) failed: {', '.join(failed)}. Retry them in Portainer (Pull and redeploy).")

def a_stack_names():
    for s in sorted(stacks(), key=lambda s: s["Name"]): print(s["Name"])

act, args = sys.argv[1], sys.argv[2:]
try:
    {"wait-up": a_wait_up, "setup-token": a_setup_token, "init-admin": a_init_admin, "make-token": a_make_token,
     "check-token": a_check_token, "has-admin": a_has_admin, "check-pat": a_check_pat, "update-source": a_update_source,
     "add": lambda: a_add(args), "redeploy-all": a_redeploy_all, "stack-names": a_stack_names,
     "stack-apps": a_stack_apps,
     "remove": lambda: a_remove(args)}[act]()
except KeyboardInterrupt:
    print(file=sys.stderr); sys.exit(130)
except Back as b: sys.exit(b.code)
except Fail as e:
    c(31, "[FAIL]", str(e), True); sys.exit(1)
except OSError as e:           # exit 4: no answer, so nothing is known about the login or the PAT
    c(31, "[FAIL]", f"Network error: {getattr(e, 'reason', e)}", True); sys.exit(4)
PY
  QUESTION="$(question_code)" SCREEN_COLS="$_COLS" PORTAINER_URL="$PORTAINER_URL" GH_REPO="$GH_REPO" GH_BRANCH="$GH_BRANCH" NAME="$NAME" python3 "$py" "$@" || rc=$?
  if (( rc == 21 )); then question_home; rc=20; fi   # Esc at a question of its own
  rm -f "$py"
  return "$rc"
}

# --- Portainer container -----------------------------------------------------
has_db(){ [[ -f "$1/portainer.db" || -f "$1/portainer.edb" ]]; }
volume_dir(){ docker volume inspect -f '{{.Mountpoint}}' "$OLD_VOLUME" 2>/dev/null || true; }
in_volume(){ # data still in the old Docker volume, not yet in $DATA_DIR
  local v; v="$(volume_dir)"
  ! has_db "$DATA_DIR" && [[ -n "$v" ]] && has_db "$v"
}
data_mount(){ if in_volume; then printf '%s' "$OLD_VOLUME"; else printf '%s' "$DATA_DIR"; fi; }

BEFORE="${NAME}-before-update"   # the container a new one replaces, kept until that one answers
WENT_BACK=0                      # 1 when run_portainer failed and the container from before runs again
go_back(){ # go_back <data dir>: the container from before again, with its database as it was
  local f err
  docker container inspect "$BEFORE" >/dev/null 2>&1 || return 0
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  # A newer version may have converted the database, which the version from before then refuses
  for f in "$1/portainer.db" "$1/portainer.edb"; do [[ ! -f "$f.before-update" ]] || mv -f "$f.before-update" "$f"; done
  err="$( { docker rename "$BEFORE" "$NAME" && docker update --restart=always "$NAME" && docker start "$NAME"; } 2>&1 >/dev/null)" \
    || { warn "$err"; return 1; }
  WENT_BACK=1
}
still_starting(){ # it runs and never crashed, so it may still be converting its database
  [[ "$(docker inspect -f '{{.State.Status}} {{.RestartCount}}' "$NAME" 2>/dev/null)" == "running 0" ]]
}
run_portainer(){ # run_portainer <data dir or volume>; returns non-zero when it does not answer
  local src="$1" dir f err sock_gid; sock_gid="$(stat -c '%g' /var/run/docker.sock)"
  WENT_BACK=0
  if [[ "$src" == /* ]]; then mkdir -p "$src"; chmod 700 "$src"; dir="$src"; else dir="$(volume_dir)"; fi
  [[ -n "$dir" ]] || return 1
  if exists_container; then
    docker rm -f "$BEFORE" >/dev/null 2>&1 || true
    err="$(docker rename "$NAME" "$BEFORE" 2>&1)" || { warn "$err"; return 1; }
    docker update --restart=no "$BEFORE" >/dev/null 2>&1 || true   # never two of them after a reboot
    docker stop "$BEFORE" >/dev/null 2>&1 || true
  else
    docker pull "$IMAGE" >/dev/null 2>&1 || true              # offline, docker run uses the image that is here
  fi
  rm -f "${dir:?}/portainer.db.before-update" "${dir:?}/portainer.edb.before-update"
  for f in "$dir/portainer.db" "$dir/portainer.edb"; do
    [[ ! -f "$f" ]] || err="$(cp -p "$f" "$f.before-update" 2>&1)" || { warn "$err"; rm -f "${f:?}.before-update"; go_back "$dir"; return 1; }
  done
  local -a bind=() sec=()
  [[ -n "${HOST_BIND}" ]] && bind=(-v "${HOST_BIND}:/mnt/sec/apps")
  # Inside a Proxmox LXC, runc's Nov 2025 fix fails under AppArmor; a VM keeps the defaults.
  [[ "$(systemd-detect-virt --container 2>/dev/null)" == lxc ]] && sec=(--security-opt apparmor=unconfined)
  err="$(docker run -d --name "${NAME}" \
    --restart=always \
    "${sec[@]}" \
    -p ${PORT_HTTPS}:${PORT_HTTPS} \
    -v /var/run/docker.sock:/var/run/docker.sock \
    -v "${src}:/data" \
    "${bind[@]}" \
    --group-add "${sock_gid}" \
    "${IMAGE}" \
    -H unix:///var/run/docker.sock 2>&1 >/dev/null)" || { warn "$err"; go_back "$dir"; return 1; }
  if ! engine wait-up >/dev/null 2>&1; then
    still_starting || go_back "$dir"      # never stop a conversion halfway
    return 1
  fi
  docker rm -f "$BEFORE" >/dev/null 2>&1 || true
  rm -f "${dir:?}/portainer.db.before-update" "${dir:?}/portainer.edb.before-update"
}

start_portainer(){
  working "Starting Portainer..."
  if ! run_portainer "$(data_mount)"; then
    (( ! WENT_BACK )) || fail "The new Portainer did not start; the one from before runs again"
    ! still_starting || fail "Portainer runs but does not answer yet; wait before updating again"
    fail "Container failed to start"
  fi
  local ip; ip=$(hostname -I | awk '{print $1}')
  ok "${1:-}Portainer is up at https://${ip}:${PORT_HTTPS}"
}

tree_sum(){ # tree_sum <dir> -> "<entries> <bytes>"
  printf '%s %s' "$(cd "$1" && find . | wc -l)" "$(find "$1" -type f -printf '%s\n' | awk '{s+=$1} END {print s+0}')"
}

move_data(){ # copy the old Docker volume to $DATA_DIR, check it, switch; the volume is kept
  local src parent tmp need free bad err ts token=0
  src="$(volume_dir)"; parent="$(dirname "$DATA_DIR")"; tmp="$parent/.portainer-moving"
  [[ -n "$src" ]] && has_db "$src" || fail "No Portainer data in the Docker volume $OLD_VOLUME"
  [[ -d "$parent" ]] || fail "$parent not found on this VM"
  if [[ -e "$DATA_DIR" && -n "$(ls -A "$DATA_DIR" 2>/dev/null)" ]]; then
    fail "$DATA_DIR is not empty; move it away first"
  fi
  [[ "$(findmnt -n -o TARGET -T "$parent" 2>/dev/null)" == / ]] && warn "$parent is on this VM's own disk"
  need="$(du -sb "$src" | cut -f1)"; free="$(df -B1 --output=avail "$parent" | tail -n1 | tr -d ' ')"
  (( free > need + need / 10 + 10485760 )) || fail "Not enough free space in $parent"
  # A token that already fails here says nothing about the move
  if [[ -n "${PORTAINER_TOKEN:-}" ]] && engine check-token 2>/dev/null; then token=1; fi
  working "Moving Portainer's data to $DATA_DIR..."
  docker stop "$NAME" >/dev/null 2>&1 || true
  rm -rf "${tmp:?}"; mkdir -m 700 "$tmp"
  bad=""
  err="$(cp -a "$src/." "$tmp/" 2>&1)" || { bad="Copy failed"; warn "$(tail -n 1 <<<"$err")"; }
  [[ -z "$bad" && "$(tree_sum "$src")" != "$(tree_sum "$tmp")" ]] && bad="Copy does not match"
  if [[ -n "$bad" ]]; then
    rm -rf "${tmp:?}"; run_portainer "$OLD_VOLUME" || true
    fail "$bad; Portainer still uses its Docker volume"
  fi
  [[ -d "$DATA_DIR" ]] && rmdir "$DATA_DIR"
  mv "$tmp" "$DATA_DIR"
  if ! run_portainer "$DATA_DIR" || { (( token )) && ! engine check-token 2>/dev/null; }; then
    ts="$(date +%Y%m%d-%H%M)"
    (( WENT_BACK )) || go_back "$DATA_DIR" || true      # slow is no reason to wait here: it works on a copy
    (( WENT_BACK )) || docker rm -f "$NAME" >/dev/null 2>&1 || true
    mv "$DATA_DIR" "$parent/.portainer-failed-$ts"
    (( WENT_BACK )) || run_portainer "$OLD_VOLUME" || true
    fail "Portainer failed on $DATA_DIR; back on its Docker volume"
  fi
  ok "Portainer's data moved to $DATA_DIR"
  info "Old Docker volume kept; Settings > Delete old copy removes it"
}

# --- Credentials -------------------------------------------------------------
PAT_OK=""; TOKEN_OK=""  # the PAT and the token that passed their check in this run: checked once, not per screen
ask_pat(){ # ask for a PAT until one works, then save it; 1 when cancelled or GitHub does not answer
  local v rc
  while true; do
    v="$(ask_secret "GitHub PAT for ${GH_REPO} (Contents: Read)")" || v=""
    [[ -n "$v" ]] || { cancelled "GitHub PAT unchanged"; return 1; }
    rc=0; GH_PAT="$v" engine check-pat || rc=$?
    (( rc )) || break
    (( rc != 4 )) || return 1
  done
  GH_PAT="$v"; export GH_PAT; PAT_OK="$v"
  write_env "$CONF_DIR/github.env" "GH_REPO=$GH_REPO" "GH_PAT=$GH_PAT"
}

need_pat(){ # ensure a working PAT is stored; re-ask if the stored one stopped working; 1 when there is none
  local rc=0
  if [[ -n "${GH_PAT:-}" && "$PAT_OK" == "$GH_PAT" ]]; then return 0; fi
  if [[ -n "${GH_PAT:-}" ]]; then
    engine check-pat >/dev/null 2>&1 || rc=$?
    (( rc )) || { PAT_OK="$GH_PAT"; return 0; }
    (( rc != 4 )) || { warn "GitHub is not reachable"; return 1; }
    warn "Stored GitHub PAT no longer works"
  fi
  have_tty || fail "GitHub PAT missing or invalid; run setup-portainer in a terminal"
  ask_pat || return 1
  if [[ -n "${PORTAINER_TOKEN:-}" ]] && engine check-token 2>/dev/null; then engine update-source || true; fi
}

save_token(){ PORTAINER_TOKEN="$1"; export PORTAINER_TOKEN; write_env "$CONF_DIR/portainer.env" "PORTAINER_TOKEN=$PORTAINER_TOKEN"; }

make_admin(){ # make_admin <username> <password>: the admin account and its API token, in the first 5 minutes after a start
  local tok; tok="$(engine setup-token)"
  ADMIN_USER="$1" ADMIN_PASS="$2" SETUP_TOKEN="$tok" engine init-admin || fail "Admin account not created"
  tok="$(P_USER="$1" P_PASS="$2" engine make-token)" || fail "Could not create API token"
  save_token "$tok"
}

need_token(){ # ensure a working Portainer API token is stored; 1 when cancelled or Portainer does not answer
  if [[ -n "${PORTAINER_TOKEN:-}" && "$TOKEN_OK" == "$PORTAINER_TOKEN" ]]; then return 0; fi
  local rc=0 u p t
  if [[ -n "${PORTAINER_TOKEN:-}" ]]; then
    engine check-token 2>/dev/null || rc=$?
    (( rc )) || { TOKEN_OK="$PORTAINER_TOKEN"; return 0; }
  fi
  if (( rc != 4 )); then rc=0; engine has-admin || rc=$?; fi
  (( rc != 4 )) || { warn "Portainer is not reachable"; return 1; }
  have_tty || fail "Portainer API token missing or bad; run setup-portainer in a terminal"
  if (( rc == 3 )); then                   # installed without a terminal, or the setup was not finished
    info "Portainer has no admin account yet; make one now"
    u="$(ask 'Admin username' admin)" && p="$(ask_new_secret 'Admin password (min 12 chars)' 12)" || { cancelled; return 1; }
    working "Restarting Portainer..."
    docker restart "$NAME" >/dev/null 2>&1 || fail "Portainer did not restart"
    engine wait-up >/dev/null 2>&1 || { warn "Portainer is not reachable"; return 1; }
    busy_done
    make_admin "$u" "$p"
    return 0
  fi
  while true; do
    u="$(ask 'Portainer username' admin)" && p="$(ask_secret 'Portainer password')" || { cancelled; return 1; }
    rc=0; t="$(P_USER="$u" P_PASS="$p" engine make-token)" || rc=$?
    (( rc )) || break
    (( rc != 4 )) || return 1
  done
  save_token "$t"
}

# --- Manage stacks -----------------------------------------------------------
CHECK_ON=(); CHECK_DONE=0; PICKED=()
# check_list <title> <status> <name|detail>...: a checklist a page at a time (key or Space turns a row on or off,
# Enter is Done); PICKED gets the names turned on, CHECK_DONE is 0 after Back. CHECK_ON=(names) on the line
# before starts those rows on and lets Done leave every row off.
check_list(){
  local title="$1" hint="$2" per page=0 pages o a d v note="" preset=${#CHECK_ON[@]}; shift 2
  local rows=("$@") opts=() on=(); local -A sel=()
  for a in "${CHECK_ON[@]}"; do sel[$a]=1; done
  CHECK_ON=(); PICKED=(); CHECK_DONE=0
  per=$(menu_per 9); pages=$(( (${#rows[@]} + per - 1) / per ))
  while true; do
    on=(); for o in "${rows[@]}"; do a="${o%%|*}"; (( ${sel[$a]:-0} )) && on+=("$a"); done
    opts=("All" "None" "Done" "--|Apps")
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
# Every app as a checklist, deployed ones on; Done deploys the apps turned on and, after a [y/N],
# removes the stacks turned off (their data stays)
manage_stacks(){
  local o n st free=() was=() add=() del=() v gone=0
  local -A run=() pick=()
  have_tty || fail "No terminal; pass app names, e.g. add jellyfin vaultwarden"
  busy "Reading the apps..."
  o="$(engine stack-apps)" || { busy_done; return 0; }
  busy_done
  [[ -n "$o" ]] || { info "No apps in $GH_REPO"; return 0; }
  while read -r n st; do free+=("$n"); [[ "$st" == on ]] && { was+=("$n"); run[$n]=1; }; done <<<"$o"
  CHECK_ON=("${was[@]}")
  check_list "Portainer > Manage stacks" "Space or a key turns an app on or off. Enter is Done" "${free[@]}"
  (( CHECK_DONE )) || return 0
  for n in "${PICKED[@]}"; do pick[$n]=1; (( ${run[$n]:-0} )) || add+=("$n"); done
  for n in "${was[@]}"; do (( ${pick[$n]:-0} )) || del+=("$n"); done
  (( ${#add[@]} + ${#del[@]} )) || { cancelled "No changes"; return 0; }
  if (( ${#del[@]} )); then
    v="Turned off: ${del[*]}"; (( ${#v} <= 60 )) || v="Turned off: ${#del[@]} stacks"
    warn "$v"
    if yesno "Remove these stacks? Their app data stays" n; then gone=1; engine remove "${del[@]}" || true   # it says what failed; the apps to add still follow
    elif (( _BACK )); then cancelled "No changes"; return 0
    elif (( ${#add[@]} )); then info "No stack removed"
    else cancelled "No stack removed"; fi
  fi
  (( ${#add[@]} )) || return 0
  local rc=0; engine add "${add[@]}" || rc=$?
  if (( rc == 20 )); then if (( gone )); then info "No app added"; else cancelled "No app added"; fi; fi   # Back at one of their values
}

# --- Old nightly backup ------------------------------------------------------
# Older installs backed up to GitHub every night; the data folder is now backed up like any app.
drop_old_backup(){
  local done=0
  if [[ -f "${UNIT_DIR:?}/${TIMER:?}.timer" || -f "${UNIT_DIR:?}/${TIMER:?}.service" ]]; then
    systemctl disable --now "$TIMER.timer" >/dev/null 2>&1 || true
    rm -f "${UNIT_DIR:?}/${TIMER:?}.service" "${UNIT_DIR:?}/${TIMER:?}.timer"
    systemctl daemon-reload >/dev/null 2>&1 || true
    done=1
  fi
  [[ -e "$OLD_SELF" || -e "$CONF_DIR/backup.env" || -d "$STATE_DIR" ]] && done=1
  rm -rf "${OLD_SELF:?}" "${CONF_DIR:?}/backup.env" "${STATE_DIR:?}"
  if [[ -f "$CONF_DIR/github.env" ]] && grep -q '^BK_REPO=' "$CONF_DIR/github.env"; then
    sed -i '/^BK_REPO=/d' "$CONF_DIR/github.env"
  fi
  (( done )) && info "Nightly GitHub backup removed; the data folder is backed up instead"
  return 0
}

# --- Flows -------------------------------------------------------------------
# App data comes from setup-recovery.sh (separate tool): "restore <app>" exits 0 when
# restored, 3 when it has no backup for that app, 20-22 for Back, Esc and 0, anything else on failure.
BACKUP_TOOL_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-recovery.sh"
BACKUP_TOOL=""

backup_restore(){ # backup_restore <app> -> setup-recovery's exit code (2: tool not downloaded)
  if [[ -z "$BACKUP_TOOL" ]]; then
    BACKUP_TOOL="$(wget -qLO- "${BACKUP_TOOL_URL}?$(date +%s)" 2>/dev/null)" || BACKUP_TOOL=""
    [[ -n "$BACKUP_TOOL" ]] || return 2
  fi
  local rc=0; MENU_ROW="$_MENU_ROW" MENU_FROM="$_MENU_FROM" bash <(printf '%s' "$BACKUP_TOOL") restore "$1" || rc=$?
  return "$rc"
}

restore_app_data(){ # restore_app_data <stack...>
  local app rc restored=0 fresh=0 from
  from="$(cat /var/lib/setup-recovery/restore-from 2>/dev/null || true)"   # where Portainer's own data came from
  for app in "$@"; do
    rc=0; RESTORE_FROM="$from" backup_restore "$app" || rc=$?
    case "$rc" in
      0) restored=$((restored + 1)) ;;
      3) fresh=$((fresh + 1)) ;;
      *) warn "App data restore failed: $app" ;;
    esac
  done
  ok "App data restored: $restored of $#"
  (( fresh )) && info "No backup: $fresh start fresh"
  return 0
}

has_files(){ # has_files <dir>: it holds data (when it cannot be read, too), not just empty folders
  local f
  [[ -e "$1" ]] || return 1
  f="$(find "$1" ! -type d -print -quit 2>/dev/null)" || return 0
  [[ -n "$f" ]]
}

flow_restore(){ # Portainer's data folder, then its stacks' app data, from setup-recovery
  local rc=0 n names=() empty=() full=() chosen=()
  rm -f /var/lib/setup-recovery/restore-from
  backup_restore portainer || rc=$?
  case "$rc" in
    0) ok "Portainer's data restored to $DATA_DIR" ;;
    20|21|22) menu_sub "$rc"; return 1 ;;
    3) warn "No Portainer backup found"; return 1 ;;
    *) warn "Restore failed; restore portainer in setup-recovery, then Install"; return 1 ;;
  esac
  start_portainer
  info "Log in with the Portainer account from the backup"
  PORTAINER_TOKEN=""
  need_token || { _MENU_BACK=0; _CANCELLED=0; warn "The stacks and their app data are not restored yet"; return 0; }   # 0: the screen stays
  if need_pat; then engine update-source >/dev/null || true      # stacks pull with the current PAT
  else _MENU_BACK=0; _CANCELLED=0; fi                # without one the rest still runs, and its result stays
  mapfile -t names < <(engine stack-names)
  for n in "${names[@]}"; do if has_files "${HOST_BIND:-/mnt/sec/apps}/$n"; then full+=("$n"); else empty+=("$n"); fi; done
  _BACK=0
  if (( ${#empty[@]} )) && yesno "Restore the app data of ${#empty[@]} stack(s)?" y; then chosen+=("${empty[@]}"); fi
  if (( ! _BACK && ${#full[@]} )) && yesno "Replace the current data of ${#full[@]} stack(s) with the backup?" n; then chosen+=("${full[@]}"); fi
  if (( _BACK )); then info "App data left as it is"   # Portainer itself is back already, so the rest still runs
  elif (( ${#chosen[@]} )); then restore_app_data "${chosen[@]}"; fi
  engine redeploy-all || true
  ok "Completed: log in with the account from the backup"
}

flow_fresh(){
  local u p
  u="$(ask 'Admin username' admin)" && p="$(ask_new_secret 'Admin password (min 12 chars)' 12)" || { cancelled; return 0; }
  start_portainer
  make_admin "$u" "$p"
  if need_pat; then manage_stacks; fi
}

do_install(){
  if has_db "$DATA_DIR"; then
    info "Using Portainer's data in $DATA_DIR"
    start_portainer
    have_tty || return 0
    if need_token && need_pat; then engine update-source >/dev/null || true; fi
    return 0
  fi
  if in_volume; then move_data; return 0; fi
  if ! have_tty; then
    start_portainer; info "Finish setup by running setup-portainer in a terminal"; return 0
  fi
  local tok
  while true; do
    banner "Portainer > Install"
    menu "Restore from backup" "Start fresh" "Finish in the browser" "Back"
    case "$CHOICE" in
      "Back")                  return 0 ;;
      "Restore from backup")   flow_restore && return 0 ;;
      "Start fresh")           flow_fresh; ! exists_container || return 0 ;;   # none: cancelled, so this menu again
      "Finish in the browser") start_portainer
                               info "Finish setup there within 5 minutes"
                               tok="$(engine setup-token)"; [[ -z "$tok" ]] || info "Setup token: $tok"
                               return 0 ;;
    esac
  done
}

do_update(){
  steps 0 /var/log/setup-portainer.log
  step "Downloading Portainer" docker pull "${IMAGE}" || fail "Download failed. Check this VM's internet, then try again."
  if in_volume; then move_data; else start_portainer "Completed: "; fi
}

reset_password(){ # a new password for the first admin account; Portainer runs again whatever the helper does
  local out rc=0 img="portainer/helper-reset-password"
  working "Setting a new password..."
  docker pull "$img" >/dev/null 2>&1 || docker image inspect "$img" >/dev/null 2>&1 \
    || { warn "Could not download Portainer's password tool; nothing changed"; return 0; }
  docker stop "$NAME" >/dev/null 2>&1 || true
  out="$(docker run --rm -v "$(data_mount):/data" "$img" 2>&1)" || rc=$?
  docker start "$NAME" >/dev/null 2>&1 || fail "Portainer did not start again"
  if (( rc )) || [[ "$out" != *"Use the following"* ]]; then
    warn "Password not reset: $(tail -n1 <<<"$out" | cut -c1-200)"; return 0
  fi
  engine wait-up >/dev/null 2>&1 || rc=1
  busy_done
  sed -n 's/.*\(Password succes.*\|Use the following.*\)/\1/p' <<<"$out" | cont
  (( ! rc )) || { warn "Portainer does not answer yet; try again in a minute"; return 0; }
  ok "Log in with the password above, then change it in Portainer (My account)"
}

menu_settings(){
  local old opts err
  while true; do
    banner "Portainer > Settings"
    shortcut_info
    opts=("Change GitHub PAT" "Reset Portainer admin password")
    if ! in_volume && [[ -n "$(volume_dir)" ]]; then opts+=("Delete old copy"); fi
    menu "${opts[@]}" "Shortcut|[$(shortcut_state)]" "Back"
    case "$CHOICE" in
      "Change GitHub PAT") old="${GH_PAT:-}"
         if ask_pat; then
           ok "Saved"
           if need_token && engine update-source && [[ -n "$old" && "$old" != "$GH_PAT" ]]; then info "Delete the old PAT on GitHub"; fi
         fi ;;
      "Reset Portainer admin password")
         if yesno "Reset the original admin account's password?" n; then reset_password
         else cancelled; fi ;;
      "Delete old copy")
         info "Portainer runs from $DATA_DIR; the old Docker volume is unused"
         if yesno "Delete the old Docker volume $OLD_VOLUME?" n; then
           if err="$(docker volume rm "$OLD_VOLUME" 2>&1)"; then ok "Old copy deleted"; menu_stay; else warn "$err"; fi
         else cancelled; fi ;;
      "Shortcut") shortcut_toggle; menu_stay ;;
      "Back") return 0 ;;
    esac
  done
}

do_uninstall(){
  local kept="$DATA_DIR; delete it by hand to start fresh"
  if in_volume; then kept="the Docker volume $OLD_VOLUME"; fi
  if have_tty; then yesno "Remove Portainer? (stacks keep running; its data is kept)" n || { cancelled "Cancelled"; return; }
  else [[ "${CONFIRM:-}" == yes ]] || fail "Run with CONFIRM=yes to uninstall without a terminal"; fi
  docker rm -f "${NAME}" "$BEFORE" >/dev/null 2>&1 || true
  # Only a copy that was moved away: without a database in the data folder the volume may hold the only one
  if has_db "$DATA_DIR"; then docker volume rm "$OLD_VOLUME" >/dev/null 2>&1 || true; fi
  docker images --format '{{.Repository}}:{{.Tag}}' | grep -i '^portainer/portainer-ce:' | xargs -r docker rmi -f >/dev/null 2>&1 || true
  rm -rf "${CONF_DIR:?}" "${STATE_DIR:?}" "${OLD_SELF:?}"
  ok "Uninstalled Portainer (container, images, saved secrets)"
  info "Data kept in $kept"
}

usage(){
  cat <<'EOF'
Usage:
  setup-portainer.sh                   # interactive menu (CLI)
  setup-portainer.sh install           # install, then set up in the menu
  setup-portainer.sh update
  setup-portainer.sh add [app ...]     # deploy apps from the docker repo
  setup-portainer.sh uninstall         # CONFIRM=yes when no terminal

Straight from GitHub:
  bash <(wget -qLO- .../setup-portainer.sh?$(date +%s)) update
EOF
}

run_action(){
  case "$1" in
    install)    exists_container && { info "Portainer is already installed"; return; }; do_install ;;
    update)     exists_container || fail "Portainer is not installed (try: install)"; do_update ;;
    backup-run) ;;   # the old nightly timer; drop_old_backup has just removed it
    add)        shift; need_token || exit 1; need_pat || exit 1; if (( $# )); then engine add "$@"; else manage_stacks; fi ;;
    uninstall)  do_uninstall ;;
    help|-h|--help) usage ;;
    *) usage >&2; fail "Unknown action '$1' (try: install|update|add|uninstall)" ;;
  esac
}

# Parse optional CLI args (works in Webmin).
# Under `bash -c "$(wget …)" update` the word lands in $0 rather than $1, so
# accept it from there too — but only when it names a known action.
args=("$@")
if [[ $# -eq 0 ]]; then
  case "$0" in
    install|update|backup-run|add|uninstall|help|-h|--help) args=("$0") ;;
  esac
fi
drop_old_backup
if (( ${#args[@]} )); then run_action "${args[@]}"; exit 0; fi

if ! have_tty; then
  usage >&2
  fail "No terminal for the interactive menu — pass an action (e.g. update)."
fi

main_menu(){
  banner "Portainer"
  if exists_container; then
    if in_volume; then warn "Data still in a Docker volume; Update moves it to $DATA_DIR"
    else ok "Installed, data in $DATA_DIR"; fi
    # Main menu
    menu "Update" "Manage stacks" "Settings" "Uninstall"
    case "$CHOICE" in
      "Update")       do_update ;;
      "Manage stacks") if need_token && need_pat; then manage_stacks; fi
                       (( _MENU_BACK )) || menu_pause ;;   # its last title was the checklist's, so the result needs its own stop
      "Settings")     menu_settings ;;
      "Uninstall")    do_uninstall ;;
    esac
  else
    info "Not installed"
    # Main menu
    menu "Install"
    case "$CHOICE" in
      "Install") do_install; (( _MENU_BACK )) || menu_pause ;;
    esac
  fi
}

while true; do main_menu; done
