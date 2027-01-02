#!/usr/bin/env bash
# bash <(wget -qLO- https://github.com/therepos/proxmox/raw/main/apps/setup-llama.sh?$(date +%s))
# Name: Llama.cpp
# Purpose: Installs Local LLM server (llama.cpp).
# =============================================================================
# Usage (run inside the GPU VM, e.g. VM 200 — not on the Proxmox host or in an LXC):
#   (no args)        menu
#   install [-y]     install or repair everything, then test (-y = no questions; exits 10 for a reboot)
#   status           service, GPU memory, speed, address and key for Hermes
#   test             one real tool-calling request + speed measurement
#   update           newest llama.cpp release (model and settings untouched)
#   thinking on|off  model thinks before answering (smarter) or not (faster)
#   on-demand on|off model leaves the GPU when idle and loads at the next request, or stays on it
#   new-key          replace the API key; prints the one command Hermes needs
#   model            switch model (official, uncensored or any GGUF); Hermes needs no change
#   presets          list the built-in and downloaded models, recommended first
#   downloaded       list the models on disk, with their size in GB
#   remove <model>   delete a model that is not running
#   fits <repo>      GGUF files in a Hugging Face repo that fit this VM
#   switch <model>   switch without questions: a preset name, or <repo> <file>
#   pause            stop the model to free the GPU for other apps (reboot or resume loads it again)
#   resume           load the model again
#   retune           redo the GPU/RAM split search for this model (drops its saved or pinned split)
#   split <n>|auto   pin this model's split at n MoE layers on the CPU, or let the tuner choose
#   extra [<flags>]  show, or set for this model, extra llama-server flags (allowed ones only; "off" clears)
#   remote on|off    Hermes can list and switch models from chat (/local), on port 8081 with the same key
#   uninstall        remove server + settings; asks separately about the model file
#
# Config (env): LLM_PORT=8080  LLM_CTX=65536  LLM_QUANT=UD-Q4_K_XL (or UD-Q3_K_XL: smaller,
#   faster, slightly less accurate)  LLM_THINKING=off (default, faster) or on (smarter, slower)  VIRTIOFS_TAG=sec  MOUNT_POINT=/mnt/sec
# Hermes needs at least 64K context; do not lower LLM_CTX below 65536.
# =============================================================================
SCRIPT_VERSION="2027.01.02.10"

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
SCRIPT_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-llama.sh"
# >>> root
if [[ $EUID -ne 0 && ! "${1:-}" =~ ^(-h|--help)$ ]]; then
  [[ -n "${SCRIPT_URL:-}" ]] || fail "Run as root."
  command -v sudo >/dev/null 2>&1 || fail "Run as root (sudo is not installed)."
  # shellcheck disable=SC2016  # expanded by the root shell
  exec sudo bash -c 'src=$(wget -qLO- "$0?$(date +%s)") && [ -n "$src" ] || { echo "[FAIL] Could not download $0" >&2; exit 1; }; bash <(printf "%s" "$src") "$@"' "$SCRIPT_URL" "$@"
fi
# <<< root

hr() { echo "----------------------------------------------------------------"; }

# Strict mode stops on any unexpected error; say so plainly instead of going quiet.
trap 'printf "%s[FAIL]%s Stopped unexpectedly (line %s). Re-run the same command; finished steps are skipped. If it happens again, send this screen.\n" "$_CE" "$_C0" "$LINENO" >&2' ERR

# Yes/no prompt that works under: bash -c "$(wget ...)". -y answers yes to all.
YES=0
ask_yn() { # ask_yn "question" default(y|n); Back is no, with _BACK=1
    local q="$1" def="${2:-n}" a; _BACK=0
    [[ "$YES" == "1" ]] && return 0
    if [[ -r /dev/tty ]]; then
        question a "${q} [$( [[ $def == y ]] && echo Y/n || echo y/N )]: " || { (( ! _BACK )) || return 1; a=""; }
    else
        a=""
    fi
    a="${a:-$def}"
    [[ "${a,,}" == "y" || "${a,,}" == "yes" ]]
}

# --- Config ------------------------------------------------------------------
PORT="${LLM_PORT:-8080}"
CTX="${LLM_CTX:-65536}"                 # Hermes rejects anything below 64K
QUANT="${LLM_QUANT:-UD-Q4_K_XL}"
THINKING="${LLM_THINKING:-off}"        # off = fast replies; judgement work goes to the fallback model
VIRTIOFS_TAG="${VIRTIOFS_TAG:-sec}"
MOUNT_POINT="${MOUNT_POINT:-/mnt/sec}"

# Model presets: "Name|repo|file|label". The Model menu saves the choice as MODEL_REPO,
# MODEL_FILE and MODEL_LABEL in the env file; install uses it from then on.
# A split model is named by its first part (-00001-of-0000N); install fetches every part.
PRESETS=(
    "Official|unsloth/Qwen3.6-35B-A3B-GGUF|Qwen3.6-35B-A3B-${QUANT}.gguf|Qwen3.6-35B-A3B (official)"
    "Qwen4|unsloth/Qwen4-35B-A3B-GGUF|${QUANT}/Qwen4-35B-A3B-${QUANT}-00001-of-00002.gguf|Qwen4-35B-A3B"
    "Uncensored|HauhauCS/Qwen3.6-35B-A3B-Uncensored-HauhauCS-Aggressive|Qwen3.6-35B-A3B-Uncensored-HauhauCS-Aggressive-Q4_K_M.gguf|Qwen3.6-35B-A3B Uncensored (HauhauCS)"
)
IFS='|' read -r _ HF_REPO MODEL_FILE_NAME MODEL_LABEL <<< "${PRESETS[0]}"
DEFAULT_REPO="$HF_REPO"
# Hand-found splits the tuner misses, pinned until a model has a saved one: "file|n_cpu_moe".
SPLIT_SEEDS=(
    "${QUANT}/Qwen4-35B-A3B-${QUANT}-00001-of-00002.gguf|11"
)
# Name the server answers to, set from the loaded file (model_slug).
MODEL_ALIAS="local"
# Folder of the official model, kept so existing downloads are reused.
DEFAULT_SUBDIR="qwen3.6-35b-a3b"
# Largest image size in tokens (bigger images are scaled down), so the GPU check covers every image.
IMAGE_MAX_TOKENS=4096
TEST_IMAGE_PX=2048                      # 2048x2048 = 4096 tokens: the worst case the check must survive
VISION_HEADROOM_MB=512                  # GPU memory that must stay free after the worst-case image

APP_DIR="/opt/llama"             # binaries: $APP_DIR/releases/<tag>, $APP_DIR/current -> active
CONF_DIR="/etc/llama"
ENV_FILE="$CONF_DIR/env"
# Words marking a model with refusals removed (same list as hermes-models.py; its guard reads the server name).
UNCENSORED_RE='un[-_. ]?censor|decensor|derestrict|unrestrict|ablit|ablat|heretic|obliterat|unbound|dealign|jailbr'
KNOWN_FILE="$CONF_DIR/models"           # other models switched to before: "name|repo|file|label"
TUNING_FILE="$CONF_DIR/tuning"          # per model: "file:ctx|n_cpu_moe|tok/s|pinned|vision|vision_for"
EXTRA_FILE="$CONF_DIR/extra"            # per model: "file|extra llama-server flags" (LLM_EXTRA sets them on a switch)
# Flags a model may add (a fix from chat included): only these, values without spaces, quotes, $, % or globs.
EXTRA_FLAGS=" -ot --override-tensor -ngl --n-gpu-layers -ctk --cache-type-k -ctv --cache-type-v -fa --flash-attn
 --no-mmproj --no-mmproj-offload -ub --ubatch-size -b --batch-size -nkvo --no-kv-offload --swa-full --override-kv
 --rope-scaling --rope-freq-base --rope-freq-scale --reasoning-format --chat-template --no-warmup --no-mmap --mlock
 -t --threads -tb --threads-batch --jinja --no-jinja --reasoning-budget "
REMOTE_PY="$APP_DIR/llama-remote.py"    # chat switching for Hermes (remote on)
REMOTE_SERVICE="llama-remote"
REMOTE_UNIT="/etc/systemd/system/${REMOTE_SERVICE}.service"
SERVICE="llama"
UNIT_FILE="/etc/systemd/system/${SERVICE}.service"
UNDO_DIR="/run/llama-undo"              # settings and unit from before a change that is under way (try_change)
TUNE_LOG="/var/log/llama-setup-tune.log"
TEST_PORT=18080
IDLE_SECONDS=900                        # on-demand on: idle time before the model leaves the GPU

GITHUB_BASE="https://github.com/therepos/proxmox/raw/main/apps"
LLAMA_RELEASES="https://github.com/ggml-org/llama.cpp/releases"
HERMES_CT=120                           # Hermes LXC on the Proxmox host (for the printed commands)

# The service runs as the user who called sudo (uid 1000 owns the share), else root.
SVC_USER="${SUDO_USER:-root}"
id "$SVC_USER" &>/dev/null || SVC_USER="root"

# --- Environment checks ------------------------------------------------------
is_container()    { systemd-detect-virt -c &>/dev/null; }
has_cmd()         { command -v "$1" &>/dev/null; }

require_root() { [[ $EUID -eq 0 ]] || fail "Run as root."; }

require_gpu_vm() {
    need_vm GPU
    ! is_container || fail "Run this on the GPU VM, not a container."
    has_cmd apt-get || fail "This script needs Ubuntu or Debian (apt-get not found)."
    lspci 2>/dev/null | grep -i nvidia >/dev/null \
        || fail "No NVIDIA GPU in this VM. On the host: setup-pve.sh > GPU passthrough"
}

usage() {
    cat <<EOF
  Usage: setup-llama.sh [command]  (run inside the GPU VM)
    (no args)         menu
    install [-y]      install or repair everything, then test
    status            service, GPU memory, speed, Hermes connection details
    test              one tool-calling request + speed measurement
    update            newest llama.cpp release
    thinking on|off   smarter (on) or faster (off) replies
    on-demand on|off  model leaves the GPU when idle (on) or stays on it (off)
    new-key           replace the API key (then update Hermes)
    model             switch model (Hermes needs no change)
    presets           list the built-in and downloaded models, recommended first
    downloaded        list the models on disk, with their size in GB
    remove <model>    delete a model that is not running
    fits <repo>       GGUF files in a Hugging Face repo that fit this VM
    switch <model>    switch without questions: a preset name, or <repo> <file>
    pause             stop the model to free the GPU
    resume            load the model again
    retune            redo the GPU/RAM split search for this model
    split <n>|auto    pin this model's GPU/RAM split, or let the tuner choose
    extra [<flags>]   extra llama-server flags for this model ("off" clears)
    remote on|off     Hermes can list and switch models from chat
    uninstall         remove server and settings (asks about the model file)
EOF
}

# Everything here touches /etc, systemd or apt, so root is needed throughout.
[[ "${1:-}" =~ ^(-h|--help)$ ]] || require_root

# Fetch and run a standalone installer from the repo (same pattern as setup-vm.sh).
run_remote() {
    local script="$1"; shift
    local body
    body="$(wget -qLO- "${GITHUB_BASE}/${script}?$(date +%s)")" || fail "Could not download ${script}. Is the VM online?"
    [[ -n "$body" ]] || fail "Downloaded ${script} but it was empty."
    bash <(printf '%s' "$body") "$@"
}

load_env() {
    [[ -f "$ENV_FILE" ]] || return 1
    set -a
    # shellcheck disable=SC1090
    . "$ENV_FILE"
    set +a
}

# Write or replace one KEY='value' line in the env file (mode 600, root). Values are
# single-quoted so both bash (load_env) and systemd (EnvironmentFile) read them alike.
set_env() {
    # The file is sourced as root, and some values come from a Hugging Face repo.
    [[ "$2" != *[\'$'\n']* ]] || fail "Unsafe characters in $1; nothing saved"
    mkdir -p "$CONF_DIR"
    touch "$ENV_FILE"; chmod 600 "$ENV_FILE"
    sed -i "/^$1=/d" "$ENV_FILE"
    printf "%s='%s'\n" "$1" "$2" >> "$ENV_FILE"
    backup_env
}

# Settings live on the VM (/etc) but a copy is kept on the host drive so a rebuilt VM
# gets the same API key and tuning back. Anyone with access to the 'sec' share can read
# that copy, so keep the share private.
STATE_DIR="${MOUNT_POINT}/apps/llama"
backup_env() {
    mountpoint -q "$MOUNT_POINT" 2>/dev/null || return 0
    # A change under way works on a copy (try_change), which is not the server's settings yet.
    mkdir -p "$STATE_DIR" 2>/dev/null || true
    [[ "$ENV_FILE" == *.new ]] || { cp -f "$ENV_FILE" "$STATE_DIR/env" && chmod 600 "$STATE_DIR/env"; } || true
    [[ -f "$KNOWN_FILE" ]] && cp -f "$KNOWN_FILE" "$STATE_DIR/models" || true
    [[ -f "$TUNING_FILE" ]] && cp -f "$TUNING_FILE" "$STATE_DIR/tuning" || true
    [[ -f "$EXTRA_FILE" ]] && cp -f "$EXTRA_FILE" "$STATE_DIR/extra" || true
}
restore_env() {
    [[ -f "$KNOWN_FILE" || ! -f "$STATE_DIR/models" ]] || { mkdir -p "$CONF_DIR"; cp -f "$STATE_DIR/models" "$KNOWN_FILE"; }
    [[ -f "$TUNING_FILE" || ! -f "$STATE_DIR/tuning" ]] || { mkdir -p "$CONF_DIR"; cp -f "$STATE_DIR/tuning" "$TUNING_FILE"; }
    [[ -f "$EXTRA_FILE" || ! -f "$STATE_DIR/extra" ]] || { mkdir -p "$CONF_DIR"; cp -f "$STATE_DIR/extra" "$EXTRA_FILE"; }
    [[ -f "$ENV_FILE" ]] && return 0
    [[ -f "$STATE_DIR/env" ]] || return 0
    mkdir -p "$CONF_DIR"; cp -f "$STATE_DIR/env" "$ENV_FILE"; chmod 600 "$ENV_FILE"
    ok "Restored settings and API key from ${STATE_DIR}; Hermes keeps working"
}
unset_env() { [[ -f "$ENV_FILE" ]] && sed -i "/^$1=/d" "$ENV_FILE"; backup_env; }
get_env() { { grep -s "^$1=" "$ENV_FILE" || true; } | cut -d= -f2- | tr -d "'"; }

is_installed() { [[ -f "$UNIT_FILE" && -f "$ENV_FILE" ]]; }
by_hermes() { [[ "${LLM_CALLER:-}" == hermes ]]; }
# A repair from setup-hermes shows only changes, the test and problems.
QUIET=0
same() { (( QUIET )) || ok "$@"; }
note() { (( QUIET )) || info "$@"; }

# Picks a preset by name (LLM_PRESET from setup-hermes.sh) and saves it as the model choice.
use_preset() {
    local p name repo file label
    for p in "${PRESETS[@]}"; do
        IFS='|' read -r name repo file label <<< "$p"
        [[ "${name,,}" == "${1,,}" ]] || continue
        HF_REPO="$repo"; MODEL_FILE_NAME="$file"; MODEL_LABEL="$label"
        set_env MODEL_REPO "$repo"; set_env MODEL_FILE "$file"; set_env MODEL_LABEL "$label"
        return 0
    done
    warn "Unknown model '${1}'; using ${MODEL_LABEL}."
}

# Every known model as "name|repo|file|label": presets (recommended first), then models switched to before.
known_models() { printf '%s\n' "${PRESETS[@]}"; cat "$KNOWN_FILE" 2>/dev/null || true; }

# Model files on disk that known_models does not cover (copied in by hand, another quantisation), in the same form,
# named after the file. In a folder no known model uses, the repo is local/<folder>: nothing is looked up for it.
folder_models() {
    local d f name repo file label part seen=$'\n'
    local -A of=()
    while IFS='|' read -r name repo file label; do
        [[ -n "$name" ]] || continue
        d="$(model_subdir "$repo")"; of[$d]="$repo"; seen+="$d/${file##*/}"$'\n'
    done < <(known_models)
    for f in "$(model_root)"/*/*.gguf; do
        d="${f%/*}"; file="${f##*/}"; name="${d##*/}"
        [[ "$name" =~ ^[A-Za-z0-9._-]+$ && "$seen" != *$'\n'"$name/$file"$'\n'* ]] || continue
        repo="${of[$name]:-local/$name}"
        [[ -s "$f" && "${file,,}" != *mmproj* && "$file" =~ ^[A-Za-z0-9._-]+$ ]] || continue
        [[ ! "$file" =~ -[0-9]{5}-of-[0-9]{5}\.gguf$ || "$file" == *-00001-of-* ]] || continue
        while IFS= read -r part; do [[ -s "$d/$part" ]] || continue 2; done < <(model_parts "$file")
        label="$(model_name "${file%.gguf}")"; name="${label,,}"
        if [[ "${repo,,}" =~ $UNCENSORED_RE && ! "$name" =~ $UNCENSORED_RE ]]; then name+="-uncensored"; fi
        echo "${name}|${repo}|${file}|${label}"
    done
}

# Known models, then those only on disk. A name already taken gets its folder added, so every name is one model.
all_models() {
    { known_models; folder_models; } | awk -F'|' -v OFS='|' '$1 != "" { d = $2; sub(/.*\//, "", d)
        if (n[tolower($1)]++) { $1 = $1 "-" d; $4 = $4 " (" d ")" } print }'
}
# The model of that name (as all_models prints it). With its folder added it is found too, once the other one is gone;
# a model with exactly that name goes first.
find_model() {
    all_models | awk -F'|' -v s="${1,,}" '{ d = $2; sub(/.*\//, "", d) }
        tolower($1) == s && !n++; tolower($1 "-" d) == s && !m { m = $0 } END { if (!n && m) print m }'
}
# The model a unit file loads, as "folder/file".
unit_model() { sed -n 's|^ExecStart=[^ ]* -m [^ ]*/\([^/ ]*/[^/ ]*\) .*|\1|p' "$1" 2>/dev/null || true; }
file_size() { stat -c %s "$1" 2>/dev/null || echo 0; }
disk_size() { # disk_size repo file -> bytes on disk of all its parts
    local f b=0 dir; dir="$(dirname "$(model_file_path "$1" "$2")")"
    while IFS= read -r f; do b=$(( b + $(file_size "$dir/$f") )); done < <(model_parts "${2##*/}")
    echo "$b"
}

# Prints every model as "Name|label|state", recommended first; state is running, downloaded or empty.
# With "sizes", only the models on disk, as "Name|label|state|GB".
list_presets() {
    local name repo file label state cur loaded
    cur="$(get_env MODEL_REPO)|$(get_env MODEL_FILE)"; loaded="$(unit_model "$UNIT_FILE")"
    while IFS='|' read -r name repo file label; do
        state=""
        if [[ "$cur" == "${repo}|${file}" || "$loaded" == "$(model_subdir "$repo")/${file##*/}" ]]; then state="running"
        elif [[ -s "$(model_file_path "$repo" "$file")" ]]; then state="downloaded"; fi
        if [[ "${1:-}" != sizes ]]; then echo "${name}|${label}|${state}"
        elif [[ -n "$state" ]]; then
            echo "${name}|${label}|${state}|$(( ($(disk_size "$repo" "$file") + 500000000) / 10**9 ))"; fi
    done < <(all_models)
}

# Remembers a model that is not a preset, so presets lists it and switch takes its name (model_slug).
remember_model() {
    local p name repo file label slug
    [[ "$HF_REPO" != local/* ]] || return 0  # folder_models finds it
    for p in "${PRESETS[@]}"; do
        IFS='|' read -r name repo file label <<< "$p"
        [[ "${repo}|${file}" == "${HF_REPO}|${MODEL_FILE_NAME}" ]] && return 0
    done
    slug="$(model_alias "$HF_REPO" "$MODEL_FILE_NAME")"
    { awk -F'|' -v s="$slug" '$1 != s' "$KNOWN_FILE" 2>/dev/null || true
      echo "${slug}|${HF_REPO}|${MODEL_FILE_NAME}|${MODEL_LABEL}"; } > "$KNOWN_FILE.tmp"
    mv -f "$KNOWN_FILE.tmp" "$KNOWN_FILE"
    backup_env
}

# switch <preset> | <repo> <file>, no questions. Returns 1 if it rolled back.
action_switch() {
    local p name repo file label
    require_root; require_gpu_vm; YES=1
    is_installed || fail "Not installed yet."
    if [[ -n "${2:-}" ]]; then
        repo="$(repo_from_input "$1")"; file="$2"
        [[ "$repo" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ && "$file" =~ ^([A-Za-z0-9._-]+/)*[A-Za-z0-9._-]+\.gguf$ ]] \
            || fail "Not a model file name this script accepts."
        label="$(model_name "$file")"; label="${repo##*/} (${label%.gguf})"
        by_hermes || untested_model_warning "$repo"
        switch_model "$repo" "$file" "$label" || exit 1; return
    fi
    p="$(find_model "${1:-}")"
    if [[ -n "${1:-}" && -n "$p" ]]; then
        IFS='|' read -r name repo file label <<< "$p"
        switch_model "$repo" "$file" "$label" || exit 1; return
    fi
    fail "Unknown model '${1:-}'."
}

# remove <name>: a model not running, its settings, and the vision file once the folder has no other model.
action_remove() {
    local p name repo file label f next FREED=0
    p="$(find_model "${1:-}")"
    [[ -n "${1:-}" && -n "$p" ]] || fail "Unknown model '${1:-}'."
    IFS='|' read -r name repo file label <<< "$p"
    f="$(model_subdir "$repo")/${file##*/}"
    if is_installed && [[ "$(get_env MODEL_REPO)|$(get_env MODEL_FILE)" == "${repo}|${file}" || "$(unit_model "$UNIT_FILE")" == "$f" ]]; then
        fail "${label} is running. Switch to another model first."
    fi
    if kill -0 "$(cat "$UNDO_DIR/pid" 2>/dev/null)" 2>/dev/null; then  # neither the model from before nor the new one
        next="$(model_subdir "$(ENV_FILE="$ENV_FILE.new" get_env MODEL_REPO)")/$(ENV_FILE="$ENV_FILE.new" get_env MODEL_FILE | sed 's|.*/||')"
        [[ "$f" != "$(unit_model "$UNDO_DIR/${UNIT_FILE##*/}")" && "$f" != "$next" ]] \
            || fail "A switch is running and may need ${label}; try again after it."
    fi
    delete_files "$(dirname "$(model_file_path "$repo" "$file")")" "$file"
    for f in "$KNOWN_FILE" "$TUNING_FILE" "$EXTRA_FILE"; do
        [[ -f "$f" ]] || continue
        awk -F'|' -v r="$repo" -v k="$file" '!($2 == r && $3 == k) && $1 != k && index($1, k ":") != 1' "$f" > "$f.tmp"
        mv -f "$f.tmp" "$f"; chmod 600 "$f"
    done
    backup_env
    ok "Removed ${label}: $(( (FREED + 500000000) / 10**9 )) GB freed"
}

# Deletes a model's parts, then the vision file and the folder once no other model is left there. Counts in FREED.
delete_files() { # delete_files folder file
    local f keep=0
    while IFS= read -r f; do FREED=$(( FREED + $(file_size "$1/$f") )); rm -f "$1/$f" "$1/$f.part"; done < <(model_parts "${2##*/}")
    for f in "$1"/*.gguf; do if [[ -e "$f" && "${f,,}" != *mmproj* ]]; then keep=1; fi; done
    if (( ! keep )); then
        for f in "$1"/*.gguf; do if [[ -e "$f" ]]; then FREED=$(( FREED + $(file_size "$f") )); rm -f "$f"; fi; done
        rmdir "$1" 2>/dev/null || true
    fi
}

# Saved model choice overrides the default preset.
load_model_choice() {
    local r f; r="$(get_env MODEL_REPO)"; f="$(get_env MODEL_FILE)"
    if [[ -n "$r" && -n "$f" ]]; then HF_REPO="$r"; MODEL_FILE_NAME="$f"; MODEL_LABEL="$(get_env MODEL_LABEL)"
    else IFS='|' read -r _ HF_REPO MODEL_FILE_NAME MODEL_LABEL <<< "${PRESETS[0]}"; fi
}
model_root() { if mountpoint -q "$MOUNT_POINT" 2>/dev/null; then echo "${MOUNT_POINT}/models"; else echo "${APP_DIR}/models"; fi; }
# The official model keeps its original folder so existing downloads are reused.
model_subdir() { # model_subdir repo
    if [[ "$1" == "$DEFAULT_REPO" ]]; then echo "$DEFAULT_SUBDIR"; return; fi
    if [[ "$1" == local/* ]]; then echo "${1#local/}"; return; fi
    local n="${1##*/}"; n="${n%-GGUF}"; n="${n%-gguf}"; echo "${n,,}"
}
model_file_path() { echo "$(model_root)/$(model_subdir "$1")/${2##*/}"; } # repo file
# Repo paths of every part of a model file: one line, or N for a split model (-00001-of-0000N).
model_parts() { # model_parts file
    local f="$1" pre n of i
    if [[ "$f" =~ ^(.*-)00001-of-([0-9]{5})\.gguf$ ]]; then
        pre="${BASH_REMATCH[1]}"; of="${BASH_REMATCH[2]}"; n=$((10#$of))
        for ((i = 1; i <= n; i++)); do printf '%s%05d-of-%s.gguf\n' "$pre" "$i" "$of"; done
    else echo "$f"; fi
}
# File name for messages and labels: no folder, no part number.
model_name() { local n="${1##*/}"; echo "${n/-00001-of-[0-9][0-9][0-9][0-9][0-9]/}"; }
svc_state()    { [[ -f "$UNIT_FILE" ]] || { echo "not installed"; return; }; systemctl is-active "$SERVICE" 2>/dev/null || true; }
lan_ip()       { ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") print $(i+1); exit}' || true; }

# Arguments shared by the tuner and the service. $1 = n-cpu-moe, $2 = host, $3 = port,
# $4 = where the vision file runs: gpu, cpu or empty (no image reading).
server_args() {
    local n="$1" host="$2" port="$3" vision="${4:-}"
    printf '%s ' -m "$MODEL_PATH" --alias "$MODEL_ALIAS" -c "$CTX" --parallel 1 -ngl 999 --n-cpu-moe "$n"
    [[ -n "${MODEL_OT:-}" ]] && printf '%s ' -ot "$MODEL_OT"
    printf '%s ' -fa on --cache-type-k q8_0 --cache-type-v q8_0 --jinja --reasoning-format auto \
         --temp 0.6 --top-p 0.95 --top-k 20 --min-p 0.0 \
         --host "$host" --port "$port"
    if [[ "$vision" =~ ^(gpu|cpu)$ && -n "${MMPROJ_PATH:-}" ]]; then
        printf '%s ' --mmproj "$MMPROJ_PATH"
        has_image_cap && printf '%s ' --image-max-tokens "$IMAGE_MAX_TOKENS"
        [[ "$vision" == cpu ]] && printf '%s ' --no-mmproj-offload
    fi
    # Last, so a model's own flags win over the defaults above.
    [[ -n "${MODEL_EXTRA:-}" ]] && printf '%s ' "$MODEL_EXTRA"
    return 0
}

# 0 when every flag in $1 is in EXTRA_FLAGS and every value is plain (safe unquoted in a unit and a command).
extra_ok() {
    local w -
    set -f  # the flags are split below, never globbed
    [[ "$1" =~ ^[][A-Za-z0-9_.,:=+()|^\ -]+$ ]] || return 1
    for w in $1; do
        if [[ "$w" == -* ]]; then [[ "$EXTRA_FLAGS" == *" $w "* || "$EXTRA_FLAGS" == *" $w"$'\n'* ]] || return 1
        else [[ "$w" =~ ^[][A-Za-z0-9_.,:=+()|^-]+$ ]] || return 1; fi
    done
    return 0
}
# This model's extra flags: LLM_EXTRA when given (a fix being tried), else the saved ones.
model_extra() {
    local e="${LLM_EXTRA:-}"
    [[ -n "$e" ]] || e="$(awk -v k="$MODEL_FILE_NAME|" 'index($0, k) == 1 { print substr($0, length(k) + 1); exit }' "$EXTRA_FILE" 2>/dev/null || true)"
    [[ "$e" == off ]] && e=""
    if [[ -n "$e" ]] && ! extra_ok "$e"; then warn "Ignoring extra flags that are not allowed: ${e:0:40}"; e=""; fi
    echo "$e"
}
extra_save() { # extra_save flags (empty clears)
    mkdir -p "$CONF_DIR"
    { awk -F'|' -v k="$MODEL_FILE_NAME" '$1 != k' "$EXTRA_FILE" 2>/dev/null || true
      [[ -n "$1" ]] && echo "${MODEL_FILE_NAME}|$1"; } > "$EXTRA_FILE.tmp"
    mv -f "$EXTRA_FILE.tmp" "$EXTRA_FILE"; chmod 600 "$EXTRA_FILE"; backup_env
}
# True when the llama.cpp build in use knows flag $1.
server_has() {
    local h; h="$(LD_LIBRARY_PATH="$APP_DIR/current" "$APP_DIR/current/llama-server" --help 2>&1 || true)"
    [[ "$h" == *"$1"* ]]
}
# Older llama.cpp builds lack --image-max-tokens; they then use the model's own limit.
has_image_cap() {
    if [[ -z "${IMAGE_CAP:-}" ]]; then
        if server_has --image-max-tokens; then IMAGE_CAP=1; else IMAGE_CAP=0; fi
    fi
    [[ "$IMAGE_CAP" == 1 ]]
}
thinking_args() { [[ "${THINKING}" == "off" ]] && echo '--chat-template-kwargs {"enable_thinking":false}' || true; }
# The service gets the same setting through llama-server's own environment variable,
# because systemd strips quotes from expanded $VARS in ExecStart (JSON would break).
apply_thinking_env() {
    unset_env THINK_ARGS
    if [[ "${THINKING}" == "off" ]]; then set_env LLAMA_ARG_CHAT_TEMPLATE_KWARGS '{"enable_thinking":false}'
    else unset_env LLAMA_ARG_CHAT_TEMPLATE_KWARGS; fi
}

# --- Step 1: NVIDIA driver ---------------------------------------------------
step_driver() {
    gpu_needs_reboot && fail "New NVIDIA driver not loaded yet. Reboot the VM, then choose Repair."
    # Older installs lack the pve-gpu.sh guard against automatic driver updates; its driver step adds it.
    if has_cmd nvidia-smi && nvidia-smi &>/dev/null && [[ -f /etc/apt/apt.conf.d/51nvidia-no-auto-upgrade ]]; then
        local g; g="$(nvidia-smi --query-gpu=name,memory.total,driver_version --format=csv,noheader | head -1)" || true
        same "GPU: $g"
        return 0
    fi
    info "Checking the NVIDIA driver"
    local rc=0
    run_remote pve-gpu.sh driver -y || rc=$?
    if [[ $rc -eq 10 ]]; then
        echo ""
        hr
        cont "The driver is installed but needs one reboot to start working."
        cont "After the VM is back, log in and run this same command again."
        cont "It carries on from here; nothing is repeated."
        hr
        # Unattended callers (setup-hermes.sh) restart the VM themselves.
        [[ "$YES" == "1" ]] && exit 10
        if ask_yn "Reboot now?" y; then systemctl reboot; fi
        exit 0
    fi
    [[ $rc -eq 0 ]] || fail "Driver install did not finish. To see why: setup-vm.sh > NVIDIA driver"
    nvidia-smi &>/dev/null || fail "Driver installed but nvidia-smi still fails. Reboot the VM and re-run."
}

# --- Step 2: model storage ---------------------------------------------------
step_storage() {
    if ! mountpoint -q "$MOUNT_POINT" 2>/dev/null; then
        info "Mounting the '${VIRTIOFS_TAG}' share at ${MOUNT_POINT}"
        run_remote vm-share.sh mount || true
    fi
    restore_env; load_model_choice
    # Saved settings stay unless this run gives its own.
    PORT="${LLM_PORT:-$(get_env PORT)}"; PORT="${PORT:-8080}"
    CTX="${LLM_CTX:-$(get_env CTX)}"; CTX="${CTX:-65536}"
    if [[ -n "${LLM_QUANT:-}" ]]; then
        local p repo file
        for p in "${PRESETS[@]}"; do
            IFS='|' read -r _ repo file _ <<< "$p"
            if [[ "$repo" == "$HF_REPO" && "$file" == *"$QUANT"* ]]; then MODEL_FILE_NAME="$file"; fi
        done
    fi
    [[ -n "${LLM_PRESET:-}" ]] && use_preset "$LLM_PRESET"
    # A run by hand keeps the saved server name so Hermes keeps working; setup-hermes.sh moves it to the new one.
    # An uncensored model never keeps or leaves its name: Hermes limits such a model by it.
    local old; old="$(get_env MODEL_ALIAS)"; MODEL_ALIAS="$(model_alias "$HF_REPO" "$MODEL_FILE_NAME")"
    [[ "${LLM_CALLER:-}" == "hermes" || -z "$old" || "$MODEL_ALIAS $old" =~ $UNCENSORED_RE ]] || MODEL_ALIAS="$old"
    # setup-hermes.sh shows this label in Hermes's model list.
    [[ "$(get_env MODEL_LABEL)" == "$MODEL_LABEL" ]] || set_env MODEL_LABEL "$MODEL_LABEL"
    if mountpoint -q "$MOUNT_POINT" 2>/dev/null; then
        MODEL_DIR="${MOUNT_POINT}/models/$(model_subdir "$HF_REPO")"
        same "Model storage: ${MODEL_DIR} (host drive, survives a VM rebuild)"
    else
        MODEL_DIR="${APP_DIR}/models/$(model_subdir "$HF_REPO")"
        warn "No '${VIRTIOFS_TAG}' share; the model would go on this VM's own disk"
        cont "To use the host's big drive instead, run setup-vm.sh on the Proxmox host and choose Share a folder."
        ask_yn "Continue with the VM disk (${MODEL_DIR})?" n || { (( _BACK )) || fail "Stopped. Fix the share, then re-run."; cancelled "Nothing installed"; return 0; }
    fi
    mkdir -p "$MODEL_DIR"
    MODEL_PATH="${MODEL_DIR}/${MODEL_FILE_NAME##*/}"
}

# --- Step 3: llama.cpp -------------------------------------------------------
# llama.cpp publishes binaries on numbered builds (b12032). The "latest" release may be
# a version tag (v0.8.0) holding only nightly-tag.txt, which names the recommended build.
latest_tag() {
    local tag
    tag="$(curl -fsSL --max-time 20 https://api.github.com/repos/ggml-org/llama.cpp/releases/latest \
        | jq -r '.tag_name // empty')"
    if [[ -n "$tag" && ! "$tag" =~ ^b[0-9]+$ ]]; then
        tag="$(curl -fsSL --max-time 20 "${LLAMA_RELEASES}/download/${tag}/nightly-tag.txt" | tr -dc 'b0-9')"
    fi
    if [[ ! "$tag" =~ ^b[0-9]+$ ]]; then
        tag="$(curl -fsSL --max-time 20 "https://api.github.com/repos/ggml-org/llama.cpp/releases?per_page=10" \
            | jq -r '[.[] | select(.tag_name | test("^b[0-9]+$")) | select(.assets | length > 1)][0].tag_name // empty')"
    fi
    [[ "$tag" =~ ^b[0-9]+$ ]] && echo "$tag"
    return 0
}

# Pick the prebuilt CUDA build the installed driver can run (CUDA 13 needs driver >= 580, CUDA 12.8 >= 570).
cuda_label() {
    local drv
    drv=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1 | cut -d. -f1)
    if   (( drv >= 580 )); then echo "13.4"
    elif (( drv >= 570 )); then echo "12.8"
    else echo ""; fi
}

# Download a release tarball pair into $APP_DIR/releases/<tag>. Returns 1 if not available.
fetch_prebuilt() {
    local tag="$1" label="$2" dest="$APP_DIR/releases/$1" tmp
    local base="${LLAMA_RELEASES}/download/${tag}"
    tmp="$(mktemp -d)"
    working "Downloading llama.cpp ${tag} (CUDA ${label}, prebuilt)..."
    # Without -S: a release that lacks this build is a plain 404, and the caller then tries another
    if ! curl -fsL --retry 3 -o "$tmp/llama.tar.gz"  "${base}/llama-${tag}-bin-ubuntu-cuda-${label}-x64.tar.gz" \
    || ! curl -fsL --retry 3 -o "$tmp/cudart.tar.gz" "${base}/cudart-llama-${tag}-bin-ubuntu-cuda-${label}-x64.tar.gz"; then
        rm -rf "$tmp"; return 1
    fi
    rm -rf "$dest"; mkdir -p "$dest"
    tar -xzf "$tmp/llama.tar.gz"  -C "$dest"
    local bin bindir
    bin="$(find "$dest" -type f -name llama-server | head -1)"
    [[ -n "$bin" ]] || { rm -rf "$tmp" "$dest"; return 1; }
    bindir="$(dirname "$bin")"
    tar -xzf "$tmp/cudart.tar.gz" -C "$bindir"
    # The binary loads its backends and the CUDA runtime from its own folder.
    find "$bindir" -mindepth 2 -name '*.so*' -exec mv -t "$bindir" {} + 2>/dev/null || true
    chmod +x "$bindir"/llama-* 2>/dev/null || true
    rm -rf "$tmp"
    ln -sfn "$bindir" "$APP_DIR/current"
}

llama_source() {
    if [[ -d "$1/.git" ]]; then git -C "$1" pull -q --ff-only || true
    else git clone -q --depth 1 https://github.com/ggml-org/llama.cpp "$1"; fi
}

build_from_source() {
    local src="$APP_DIR/src"
    warn "No prebuilt CUDA build for this driver; building from source (10-20 min)"
    export DEBIAN_FRONTEND=noninteractive
    steps 4 /var/log/setup-llama.log
    step "Installing build tools and CUDA" \
        apt-get install -y -qq build-essential cmake git libcurl4-openssl-dev nvidia-cuda-toolkit \
        || fail "Could not install the build tools or CUDA toolkit."
    step "Downloading the llama.cpp source" llama_source "$src" || fail "Could not download the llama.cpp source."
    step "Preparing the CUDA build" cmake -S "$src" -B "$src/build" -DGGML_CUDA=ON -DCMAKE_BUILD_TYPE=Release \
        || fail "CUDA build setup failed (toolkit vs driver). Retry after 'apt upgrade'."
    step "Building llama.cpp" cmake --build "$src/build" --config Release -j"$(nproc)" --target llama-server \
        || fail "Build failed. The last lines of its log are above."
    ln -sfn "$src/build/bin" "$APP_DIR/current"
}

# Confirms the active binary runs and actually sees the GPU.
verify_binary() {
    local bin="$APP_DIR/current/llama-server"
    [[ -x "$bin" ]] || return 1
    LD_LIBRARY_PATH="$APP_DIR/current" "$bin" --list-devices 2>&1 | grep -i cuda >/dev/null
}

step_llama() {
    export DEBIAN_FRONTEND=noninteractive
    apt-get install -y -qq curl jq ca-certificates pciutils >/dev/null 2>&1 || true
    mkdir -p "$APP_DIR/releases"
    local want="${1:-}" tag label used
    if [[ -z "$want" ]] && verify_binary; then
        same "llama.cpp present: $(readlink -f "$APP_DIR/current" | grep -oE 'b[0-9]+' | head -1 || echo 'source build')"
        return 0
    fi
    tag="${want:-$(latest_tag)}"
    [[ -n "$tag" ]] || fail "No latest llama.cpp release found; is GitHub reachable from the VM?"
    label="$(cuda_label)"
    used="$(readlink "$APP_DIR/current" || true)"; used="${used#"$APP_DIR/releases/"}"
    local done_prebuilt=0
    if [[ -n "$label" ]]; then
        fetch_prebuilt "$tag" "$label" && done_prebuilt=1
        # Fall back to the other CUDA generation if the asset for this one is missing.
        if [[ $done_prebuilt -eq 0 && "$label" == "13.4" ]]; then label="12.8"; fetch_prebuilt "$tag" "$label" && done_prebuilt=1; fi
    fi
    if [[ $done_prebuilt -eq 1 ]] && verify_binary; then
        ok "llama.cpp ${tag} installed (prebuilt CUDA ${label})."
    else
        build_from_source
        verify_binary || fail "llama-server built but sees no GPU. Check 'nvidia-smi' and reboot once."
        ok "llama.cpp built from source."
    fi
    # Keep the two newest prebuilt releases, and the one used until now: a failed change goes back to it.
    ls -1dt "$APP_DIR"/releases/*/ 2>/dev/null | tail -n +3 | { grep -vF "/releases/${used%%/*}/" || true; } | xargs -r rm -rf
}

# --- Step 4: model download --------------------------------------------------
# Only plain paths are taken from Hugging Face: they reach the env file, the unit and arithmetic here, all as root.
hf_tree() { # every file in a repo as "path|bytes|sha256", empty if offline (sha256 empty when not an LFS file)
    [[ "$1" != local/* ]] || return 0
    curl -fsSL --max-time 30 "https://huggingface.co/api/models/$1/tree/main?recursive=true" \
        | jq -r '.[] | select(.type=="file") | select(.path|test("\\A[A-Za-z0-9._/-]+\\z")) | "\(.path)|\(.lfs.size // .size)|\(.lfs.oid // "")"' 2>/dev/null || true
}
hf_model_size() { # hf_model_size repo file -> bytes of all its parts, empty if unknown
    local tree p sz total=0
    tree="$(hf_tree "$1")"; [[ -n "$tree" ]] || return 0
    while IFS= read -r p; do
        sz="$(awk -F'|' -v p="$p" '$1 == p { print $2; exit }' <<< "$tree")"
        [[ -n "$sz" ]] || return 0
        total=$(( total + sz ))
    done < <(model_parts "$2")
    echo "$total"
}

# Vision files of a repo, one "path|size" per line, preferred first: BF16, F16, then by size. Empty if none or offline.
hf_mmproj() {
    [[ "$1" != local/* ]] || return 0
    curl -fsSL --max-time 30 "https://huggingface.co/api/models/$1/tree/main?recursive=true" \
        | jq -r '[.[] | select(.type=="file") | select(.path|test("\\A([a-z0-9._-]+/)*[a-z0-9._-]*mmproj[a-z0-9._-]*\\.gguf\\z";"i"))
                  | {p: .path, s: (.lfs.size // .size)}]
                 | (map(select(.p|test("bf16";"i"))) + map(select(.p|test("f16";"i"))) + sort_by(.s))
                 | .[] | "\(.p)|\(.s)"' 2>/dev/null || true
}

# Downloads a repo file to <dest>.part (resumed on the next run) and moves it to <dest> once it is complete, so a file
# already there is never written into. No token needed (public repo).
fetch_file() { # fetch_file repo-path dest bytes sha256 (may be empty)
    local part="$2.part" size="$(( $3 / 10**6 )) MB"
    (( $(file_size "$part") <= $3 )) || rm -f "$part"
    if (( $(file_size "$part") < $3 )); then
        if (( $3 >= 10**9 )); then size="$(( $3 / 10**9 )) GB"; fi
        hf_get "$1" "$part" "$3" "Downloading ${2##*/} (${size})" \
            || fail "Download failed. Run again; it resumes where it stopped."
    fi
    [[ "$(file_size "$part")" == "$3" ]] \
        || { rm -f "$part"; fail "Download size does not match Hugging Face; removed. Run again."; }
    if [[ "$4" =~ ^[0-9a-f]{64}$ ]]; then
        working "Checking the download's checksum..."
        [[ "$(sha256sum "$part" | cut -d' ' -f1)" == "$4" ]] \
            || { rm -f "$part"; fail "Download is damaged (checksum differs); removed. Run again."; }
        busy_done
    fi
    chmod 644 "$part"; mv -f "$part" "$2" || fail "Could not save ${2##*/}."
}
# 0 when the model on disk has loaded before, so its files are whole even if Hugging Face now has another version.
model_ran() {
    if [[ "$(unit_model "$UNIT_FILE")" == "$(model_subdir "$HF_REPO")/${MODEL_PATH##*/}" ]]; then systemctl is-active --quiet "$SERVICE"
    else grep -qsF -- "${MODEL_FILE_NAME}:" "$TUNING_FILE"; fi
}

# The vision file lets the model read images. Sets MMPROJ_PATH, empty when the model has none.
step_mmproj() {
    MMPROJ_PATH=""
    local found file want have dest local_f
    found="$(hf_mmproj "$HF_REPO")"
    local_f="$(compgen -G "$(dirname "$MODEL_PATH")/mmproj*.gguf" | head -1 || true)"
    if [[ -z "$found" ]]; then
        if [[ -n "$local_f" && -s "$local_f" ]]; then
            MMPROJ_PATH="$local_f"; same "Vision file present: ${local_f##*/}"
        else
            note "This model has no vision file: it reads text only."
        fi
        return 0
    fi
    # Any of the repo's vision files suits the model: one already on disk at the right size is kept.
    local c
    while IFS= read -r c; do
        [[ "$(stat -c %s "$(dirname "$MODEL_PATH")/$(basename "${c%|*}")" 2>/dev/null)" == "${c##*|}" ]] && { found="$c"; break; }
    done <<< "$found"
    found="${found%%$'\n'*}"
    file="${found%|*}"; want="${found##*|}"
    dest="$(dirname "$MODEL_PATH")/${file##*/}"
    have="$(file_size "$dest")"
    if [[ "$have" != "$want" ]] && ! { (( have > 0 )) && [[ "$dest" == "$(get_env MMPROJ_PATH)" ]] && model_ran; }; then
        fetch_file "$file" "$dest" "$want" ""
    fi
    MMPROJ_PATH="$dest"
    same "Vision file present: ${file##*/} (the model can read images)"
}

# hf_get <file in the repo> <path> <bytes> <label>: one download, with its percentage on the live line. Without one
# curl shows its own, which hermes-llm.sh and llama-remote.py read from the log.
# -C - resumes a partial file; --retry survives flaky connections. No token needed (public repo).
hf_get() {
    local pid rc=0 fr=0 t0=$SECONDS old have err args
    args=(-L --fail --retry 10 --retry-all-errors --retry-delay 5 -C - -o "$2" "https://huggingface.co/${HF_REPO}/resolve/main/$1")
    if ! live_on; then
        info "$4"
        curl --progress-bar "${args[@]}"; return
    fi
    err="$(mktemp)"
    curl -sS "${args[@]}" 2>"$err" </dev/null &
    pid=$!; old="$(trap -p INT)"
    # shellcheck disable=SC2064  # pid is fixed now
    trap "kill $pid 2>/dev/null; printf '\n'; exit 130" INT
    while kill -0 "$pid" 2>/dev/null; do
        have=$(stat -c %s "$2" 2>/dev/null || echo 0)
        live_line "$fr" $(( SECONDS - t0 )) "$4  $(( have * 100 / (${3:-0} > 0 ? $3 : 1) ))%"
        fr=$((fr + 1)); sleep "$_LIVE_GAP"
    done
    wait "$pid" || rc=$?
    if [[ -n "$old" ]]; then eval "$old"; else trap - INT; fi
    live_clear
    if (( rc == 0 )); then _WORK_T0=$t0; ok "$4"; else tail -n 2 "$err" | cont >&2; fi
    rm -f "$err"
    return "$rc"
}

step_model() {
    local tree part dest want have total=0 missing=0 unsure=0 free parts=() get=()
    tree="$(hf_tree "$HF_REPO")"
    mapfile -t parts < <(model_parts "$MODEL_FILE_NAME")
    [[ -n "$tree" || "$HF_REPO" == local/* ]] || warn "Could not confirm the file size with Hugging Face (offline or API busy)."
    for part in "${parts[@]}"; do
        dest="$(dirname "$MODEL_PATH")/${part##*/}"
        want="$(awk -F'|' -v p="$part" '$1 == p { print $2; exit }' <<< "$tree")"
        have="$(file_size "$dest")"
        if [[ -z "$want" ]]; then
            (( have > 0 )) && { unsure=1; total=$(( total + have )); continue; }
            [[ -n "$tree" ]] && fail "${part} is not in ${HF_REPO} on Hugging Face."
            fail "Download needs Hugging Face; check the VM's internet and run again."
        fi
        total=$(( total + want ))
        [[ "$have" != "$want" ]] || continue
        if (( have > 0 )) && model_ran; then note "Kept ${part##*/}; Hugging Face has another version"; continue; fi
        get+=("$part"); have="$(file_size "$dest.part")"
        missing=$(( missing + want - (have > want ? 0 : have) ))
    done
    (( unsure )) && [[ "$HF_REPO" != local/* ]] && warn "A model file already exists; assuming it is complete."
    if (( ${#get[@]} == 0 )); then
        local n=""; (( ${#parts[@]} > 1 )) && n=", ${#parts[@]} parts"
        same "Model present: $(model_name "$MODEL_FILE_NAME")${n} ($(( total / 1024 / 1024 / 1024 )) GB)"
        return 0
    fi
    free=$(df -B1 --output=avail "$(dirname "$MODEL_PATH")" | tail -n1 | tr -dc '0-9')
    local need=$(( missing / 10**9 + 1 )) gb=$(( ${free:-0} / 10**9 ))
    (( missing == 0 || ${free:-0} > missing )) || fail "Needs ${need} GB, ${gb} GB free at ${MODEL_PATH%/*}"
    for part in "${get[@]}"; do
        IFS='|' read -r _ want have <<< "$(awk -F'|' -v p="$part" '$1 == p && !n++' <<< "$tree")"
        fetch_file "$part" "$(dirname "$MODEL_PATH")/${part##*/}" "$want" "$have"
    done
    ok "Model downloaded and verified."
}

# Tensors to keep in RAM, as an -ot value. Per-layer token embeddings (Qwen4) are large and only
# looked up, so the GPU memory goes to the layers instead. Empty when the model has none.
model_ot() {
    local part
    while IFS= read -r part; do
        grep -aqF per_layer_token_embd < <(head -c 268435456 "$(dirname "$MODEL_PATH")/${part##*/}" 2>/dev/null) \
            && { echo "per_layer_token_embd=CPU"; return 0; }
    done < <(model_parts "$MODEL_FILE_NAME")
    return 0
}

# --- Step 5: GPU/RAM split ---------------------------------------------------
# --n-cpu-moe N keeps the expert weights of the first N layers in RAM. Lower N = more
# on the GPU = faster. We try from 0 upward and keep the first value that loads with
# the full context. Results are stored so re-runs skip this (menu "install" with a new
# quant or 'retune' clears them).
wait_health() { # wait_health port pid timeout_s  -> 0 ready, 1 died/timeout
    local port="$1" pid="$2" t="$3" i
    for ((i=0; i<t; i+=2)); do
        kill -0 "$pid" 2>/dev/null || return 1
        curl -sf --max-time 2 "http://127.0.0.1:${port}/health" >/dev/null 2>&1 && return 0
        sleep 2
    done
    return 1
}

measure_tps() { # measure_tps port [api-key] -> integer tokens/sec (0 if unknown)
    local hdr=()
    [[ -n "${2:-}" ]] && hdr=(-H "Authorization: Bearer $2")
    local t
    t=$(curl -s --max-time 120 "${hdr[@]}" "http://127.0.0.1:$1/completion" \
        -d '{"prompt":"Write a short paragraph about Singapore.","n_predict":128,"temperature":0.6}' \
        | jq -r '.timings.predicted_per_second // 0' 2>/dev/null | cut -d. -f1 || true)
    echo "${t:-0}"
}

# Middle of three readings, so one slow or fast reply does not decide the split.
measure_tps3() { # measure_tps3 port [api-key]
    local a b c
    a="$(measure_tps "$@")"; b="$(measure_tps "$@")"; c="$(measure_tps "$@")"
    printf '%s\n' "$a" "$b" "$c" | sort -n | sed -n 2p
}

# Stops the server for a trial. Until write_service starts it again, whatever ends this script starts it.
free_gpu() {
    [[ "$(svc_state)" =~ ^(active|activating)$ ]] && trap 'systemctl start "$SERVICE" 2>/dev/null || true' EXIT
    systemctl stop "$SERVICE" 2>/dev/null || true
}

# Starts a trial server with split $1 and the vision file on $2; sets pid. Run in a subshell: the server ends with it,
# after Ctrl+C too. One left by an older run would hold the GPU and answer in its place, so it goes first.
trial_start() {
    if pkill -9 -f "llama-server .*--port ${TEST_PORT}( |\$)" 2>/dev/null; then sleep 1; fi
    trap '[[ -z "${pid:-}" ]] || kill -9 "$pid" 2>/dev/null || true' EXIT
    set -f  # extra flags may hold [ ] in a tensor pattern
    # The measurements send no key, and load_env may have exported the server's.
    # shellcheck disable=SC2046
    LD_LIBRARY_PATH="$APP_DIR/current" env -u LLAMA_API_KEY "$APP_DIR/current/llama-server" \
        $(server_args "$1" 127.0.0.1 "$TEST_PORT" "$2") $(thinking_args) >>"$TUNE_LOG" 2>&1 &
    pid=$!; set +f
}

# Trial server with split $1: prints tokens/sec, or "" if it did not fit.
# The vision file runs on the CPU here, so it takes no GPU memory away from the model.
try_split() {
    local n="$1" pid="" tps
    echo "=== --n-cpu-moe $n ===" >> "$TUNE_LOG"
    trial_start "$n" cpu
    if wait_health "$TEST_PORT" "$pid" 400; then
        tps="$(measure_tps3 "$TEST_PORT")"
        # A server that loaded but died on the first reply ran out of GPU memory: it does not fit.
        kill -0 "$pid" 2>/dev/null || tps=""
        kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true
        echo "$tps"
    else
        kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true
        echo ""
    fi
}

# Saved tuning of one model ("file:ctx"): its line in TUNING_FILE, empty when none.
tune_get() { awk -F'|' -v k="$1" '$1 == k { print; exit }' "$TUNING_FILE" 2>/dev/null || true; }
# Saves the env's split, speed and image setting as the current model's line; $1 pinned (1/0), else kept.
tune_save() {
    local key="${MODEL_FILE_NAME}:${CTX}" pin="${1:-}" old
    old="$(tune_get "$key")"; [[ -n "$pin" ]] || pin="$(cut -d'|' -f4 <<< "$old")"
    mkdir -p "$CONF_DIR"
    { awk -F'|' -v k="$key" '$1 != k' "$TUNING_FILE" 2>/dev/null || true
      echo "${key}|$(get_env N_CPU_MOE)|$(get_env TOKENS_PER_SEC)|${pin:-0}|$(get_env VISION)|$(get_env VISION_FOR)"; } > "$TUNING_FILE.tmp"
    mv -f "$TUNING_FILE.tmp" "$TUNING_FILE"; chmod 600 "$TUNING_FILE"
    backup_env
}
tune_drop() { { awk -F'|' -v k="$1" '$1 != k' "$TUNING_FILE" 2>/dev/null || true; } > "$TUNING_FILE.tmp"; mv -f "$TUNING_FILE.tmp" "$TUNING_FILE"; }

# Uses a split that is pinned or seeded: checks it fits once and measures it. 1 when it does not fit.
use_split() { # use_split n pinned_label
    local tps
    free_gpu
    : > "$TUNE_LOG"
    working "Trying --n-cpu-moe $1..."
    tps="$(try_split "$1")"
    if [[ -z "$tps" ]]; then warn "Pinned split $1 does not fit now; tuning instead"; return 1; fi
    set_env N_CPU_MOE "$1"; set_env TOKENS_PER_SEC "$tps"; set_env TUNED_FOR "${MODEL_FILE_NAME}:${CTX}"
    tune_save 1
    ok "GPU/RAM split ${2}: --n-cpu-moe $1 (~${tps} tokens/sec)"
}

# When nothing fits, the log tells whether llama.cpp knows the model at all.
unknown_arch() { grep -qiE "unknown model architecture|unknown \(magic|not supported" "$TUNE_LOG" 2>/dev/null; }

step_tune() {
    local prev_n prev_for prev_tps key saved s_n s_tps s_pin seed p
    key="${MODEL_FILE_NAME}:${CTX}"
    prev_n="$(get_env N_CPU_MOE)"; prev_for="$(get_env TUNED_FOR)"; prev_tps="$(get_env TOKENS_PER_SEC)"
    saved="$(tune_get "$key")"
    IFS='|' read -r _ s_n s_tps s_pin _ _ <<< "$saved"
    if [[ -n "$prev_n" && "$prev_for" == "$key" && ( -z "$s_n" || "$s_n" == "$prev_n" ) ]]; then
        [[ -n "$saved" ]] || tune_save 0
        same "GPU/RAM split tuned: --n-cpu-moe ${prev_n} (~${prev_tps:-?} tokens/sec)"
        return 0
    fi
    if [[ -n "$s_n" ]]; then
        set_env N_CPU_MOE "$s_n"; set_env TOKENS_PER_SEC "$s_tps"; set_env TUNED_FOR "$key"
        same "GPU/RAM split $([[ "$s_pin" == 1 ]] && echo pinned || echo saved): --n-cpu-moe ${s_n} (~${s_tps:-?} tokens/sec)"
        return 0
    fi
    for p in "${SPLIT_SEEDS[@]}"; do [[ "${p%|*}" == "$MODEL_FILE_NAME" ]] && seed="${p##*|}"; done
    [[ -n "${seed:-}" && "${NO_SEED:-}" != 1 ]] && use_split "$seed" "pinned" && return 0
    free_gpu
    info "Finding the fastest GPU/RAM split that fits (5-15 minutes)"
    : > "$TUNE_LOG"
    local n m tps best_n="" best_tps=0 extra=0 no_fit=-1
    # First value that fits is usually fastest; two more tries guard against a
    # "fits but slow" result when llama.cpp quietly moved layers off the GPU.
    for n in 0 4 8 12 16 20 24 28 32 40 48; do
        working "Trying --n-cpu-moe ${n}..."
        tps="$(try_split "$n")"
        if [[ -z "$tps" ]]; then info "--n-cpu-moe ${n} does not fit"; no_fit="$n"; unknown_arch && break; continue; fi
        ok "--n-cpu-moe ${n} fits, ~${tps} tokens/sec"
        if (( tps > best_tps )); then best_n="$n"; best_tps="$tps"; fi
        # The first fit after a miss: step back one at a time to the lowest value that fits.
        if (( extra == 0 )); then
            for (( m = n - 1; m > no_fit; m-- )); do
                working "Trying --n-cpu-moe ${m}..."
                tps="$(try_split "$m")"
                if [[ -z "$tps" ]]; then info "--n-cpu-moe ${m} does not fit"; break; fi
                ok "--n-cpu-moe ${m} fits, ~${tps} tokens/sec"
                if (( tps >= best_tps )); then best_n="$m"; best_tps="$tps"; fi
            done
        fi
        extra=$((extra + 1)); (( extra >= 3 )) && break
    done
    if [[ -z "$best_n" ]] && unknown_arch; then
        local tag; tag="$(latest_tag)"
        if [[ -n "$tag" && "${LLAMA_RETRIED:-}" != 1 ]] && ! readlink -f "$APP_DIR/current" | grep "/releases/${tag}/" >/dev/null; then
            info "llama.cpp does not know this model; updating to ${tag} and trying again"
            step_llama "$tag"; LLAMA_RETRIED=1; step_tune; return
        fi
        fail "llama.cpp ${tag:-} cannot run this model yet (unknown model type)"
    fi
    [[ -n "$best_n" ]] || fail "Fits no split; try LLM_QUANT=UD-Q3_K_XL (smaller). Log: ${TUNE_LOG}"
    set_env N_CPU_MOE "$best_n"
    set_env TOKENS_PER_SEC "$best_tps"
    set_env TUNED_FOR "${MODEL_FILE_NAME}:${CTX}"
    tune_save 0
    if (( best_tps > 0 && best_tps < 15 )); then
        warn "About ${best_tps} tokens/sec is on the slow side for an agent."
        cont "Options: 'thinking off' (big speed-up) or the smaller model LLM_QUANT=UD-Q3_K_XL (slightly less accurate)."
    fi
    ok "Chosen: --n-cpu-moe ${best_n} (~${best_tps} tokens/sec)"
}

# Base64 PNG of one solid colour, size $1 px square, colour $2 $3 $4. Fails without python3.
png_b64() {
    has_cmd python3 || return 1
    python3 - "$@" <<'PY2'
import base64, struct, sys, zlib
s, r, g, b = map(int, sys.argv[1:5])
raw = (b"\x00" + bytes((r, g, b)) * s) * s
def chunk(t, d):
    return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
png = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", s, s, 8, 2, 0, 0, 0))
       + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))
sys.stdout.write(base64.b64encode(png).decode())
PY2
}

# Sends one image question. vision_ask port key px r g b question -> the raw JSON reply ("" on failure).
vision_ask() {
    local port="$1" key="$2" img hdr=()
    img="$(png_b64 "$3" "$4" "$5" "$6" 2>/dev/null || true)"
    [[ -n "$img" ]] || return 0
    [[ -n "$key" ]] && hdr=(-H "Authorization: Bearer $key")
    jq -n --arg img "data:image/png;base64,${img}" --arg m "$MODEL_ALIAS" --arg q "$7" \
        '{model: $m, max_tokens: 1024, messages: [{role: "user", content: [
            {type: "text", text: $q}, {type: "image_url", image_url: {url: $img}}]}]}' \
        | curl -s --max-time 300 "${hdr[@]}" -H "Content-Type: application/json" \
            "http://127.0.0.1:${port}/v1/chat/completions" -d @- 2>/dev/null || true
}

# Loads split $1 with the vision file on the GPU and sends the largest image allowed.
# Succeeds only if the server survives it with VISION_HEADROOM_MB of GPU memory to spare.
try_vision_gpu() {
    local n="$1" pid="" reply free rc=1
    echo "=== vision on the GPU, --n-cpu-moe $n ===" >> "$TUNE_LOG"
    trial_start "$n" gpu
    if wait_health "$TEST_PORT" "$pid" 400; then
        reply="$(vision_ask "$TEST_PORT" "" "$TEST_IMAGE_PX" 255 255 255 "Describe this image in one word.")"
        free="$(nvidia-smi --query-gpu=memory.free --format=csv,noheader,nounits 2>/dev/null | head -1 | tr -dc '0-9' || true)"
        echo "vision test: free ${free:-?} MiB, reply: ${reply:0:300}" >> "$TUNE_LOG"
        if kill -0 "$pid" 2>/dev/null && jq -e '.choices[0].message' >/dev/null 2>&1 <<<"$reply" \
            && (( ${free:-0} >= VISION_HEADROOM_MB )); then rc=0; fi
    fi
    kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true
    return "$rc"
}

# Image reading goes on the GPU when it fits next to the model at the chosen split, else on the CPU
# (same answers, a few seconds slower per image). Sets VISION to gpu, cpu or off.
step_vision() {
    local n want_for
    n="$(get_env N_CPU_MOE)"
    if [[ -z "${MMPROJ_PATH:-}" ]]; then
        VISION="off"; set_env VISION off; unset_env VISION_FOR
        note "Image reading: not available for this model."
        return 0
    fi
    want_for="${MMPROJ_PATH##*/}:${MODEL_FILE_NAME}:${CTX}:${n}:${IMAGE_MAX_TOKENS}"
    local s_vis s_for
    IFS='|' read -r _ _ _ _ s_vis s_for <<< "$(tune_get "${MODEL_FILE_NAME}:${CTX}")"
    if [[ "$s_vis" =~ ^(gpu|cpu)$ && "$s_for" == "$want_for" ]]; then
        set_env VISION "$s_vis"; set_env VISION_FOR "$s_for"
    fi
    VISION="$(get_env VISION)"
    if [[ "$VISION" =~ ^(gpu|cpu)$ && "$(get_env VISION_FOR)" == "$want_for" ]]; then
        same "Image reading already checked: runs on the ${VISION^^}."
        return 0
    fi
    free_gpu
    working "Checking if image reading fits on the GPU too (1-3 minutes)..."
    if has_cmd python3 && ( try_vision_gpu "$n" ); then
        VISION="gpu"; ok "Image reading runs on the GPU."
    else
        VISION="cpu"; ok "Image reading runs on the CPU (GPU full); images take seconds longer"
        has_cmd python3 || cont "python3 is missing, so the GPU could not be checked; the CPU is the safe choice."
    fi
    set_env VISION "$VISION"
    set_env VISION_FOR "$want_for"
    tune_save
}

# --- Step 6: service ---------------------------------------------------------
# Makes the copy of the settings that try_change works on the live one.
commit_env() {
    [[ "$ENV_FILE" == *.new ]] || return 0
    mv -f "$ENV_FILE" "${ENV_FILE%.new}" || fail "Could not save the settings."
    ENV_FILE="${ENV_FILE%.new}"; backup_env
}

# Waits for the server to load its model (minutes for a big one); 1 when it stopped or never answered.
service_up() {
    local url="http://127.0.0.1:${PORT}/health"
    (( QUIET )) || working "Starting the server..."
    for _ in $(seq 1 200); do
        curl -sf --max-time 2 "$url" >/dev/null 2>&1 && break
        systemctl is-active --quiet "$SERVICE" || break
        sleep 2
    done
    curl -sf --max-time 2 "$url" >/dev/null 2>&1
}
# What of the settings the server itself reads, from an env file or a process's environment on stdin.
server_env() { grep -E '^(N_CPU_MOE|PORT|LLAMA_API_KEY|LLAMA_ARG_[A-Z_]+)=' | tr -d "'" | sort; }

write_service() {
    local key
    if ! grep -q '^LLAMA_API_KEY=' "$ENV_FILE" 2>/dev/null; then
        key="$(head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-40)"
        set_env LLAMA_API_KEY "$key"
    fi
    set_env MODEL_PATH "$MODEL_PATH"
    set_env MODEL_ALIAS "$MODEL_ALIAS"
    set_env MODEL_REPO "$HF_REPO"
    set_env MODEL_FILE "$MODEL_FILE_NAME"
    set_env MODEL_LABEL "$MODEL_LABEL"
    set_env CTX "$CTX"
    set_env PORT "$PORT"
    set_env THINKING "$THINKING"
    set_env LAN_IP "$(lan_ip)"
    set_env MMPROJ_PATH "${MMPROJ_PATH:-}"
    set_env MODEL_OT "${MODEL_OT:-}"
    set_env VISION "${VISION:-off}"
    apply_thinking_env
    commit_env; load_env
    # Only the service sleeps, never a trial server. The choice is not a model's own, so every model gets it.
    local idle=""
    if [[ "$(get_env ON_DEMAND)" == on ]]; then
        if server_has --sleep-idle-seconds; then idle="--sleep-idle-seconds ${IDLE_SECONDS}"
        else warn "This llama.cpp cannot load on demand; choose Update, then Repair"; fi
    fi
    local old_unit; old_unit="$(cat "$UNIT_FILE" 2>/dev/null || true)"
    cat > "$UNIT_FILE" <<EOF
[Unit]
Description=Local LLM server (llama.cpp, ${MODEL_ALIAS}) for Hermes
After=network-online.target remote-fs.target
Wants=network-online.target
RequiresMountsFor=$(dirname "$MODEL_PATH")

[Service]
User=${SVC_USER}
EnvironmentFile=${ENV_FILE}
Environment=LD_LIBRARY_PATH=${APP_DIR}/current
ExecStart=${APP_DIR}/current/llama-server $(server_args '${N_CPU_MOE}' 0.0.0.0 '${PORT}' "$VISION")${idle}
Restart=on-failure
RestartSec=5
# llama-server reads the key from LLAMA_API_KEY in the env file.

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable --now "$SERVICE" >/dev/null 2>&1
    trap - EXIT  # free_gpu's
    # A running server keeps its old model and settings until restarted.
    local mpid; mpid="$(systemctl show -p MainPID --value "$SERVICE" 2>/dev/null || true)"
    if [[ -n "$mpid" && "$mpid" != "0" ]] && { [[ "$old_unit" != "$(cat "$UNIT_FILE")" ]] \
        || ! tr '\0' ' ' < "/proc/$mpid/cmdline" 2>/dev/null | grep -F -- "$MODEL_PATH" >/dev/null \
        || [[ "$(tr '\0' '\n' < "/proc/$mpid/environ" 2>/dev/null | server_env)" != "$(server_env < "$ENV_FILE")" ]]; }; then
        systemctl restart "$SERVICE"
    fi
    service_up \
        || fail "The server did not start. Recent log:
$(journalctl -u "$SERVICE" --no-pager -n 15)"
    same "Service '${SERVICE}' is running on port ${PORT}."
}

# --- Step 7: test ------------------------------------------------------------
run_test() {
    load_env || fail "Not installed yet."
    local base="http://127.0.0.1:${PORT}" props nctx resp tool tps
    curl -sf --max-time 3 "$base/health" >/dev/null || fail "Server not responding. Choose Status to see why."

    props="$(curl -s --max-time 5 "$base/props" -H "Authorization: Bearer ${LLAMA_API_KEY}" || true)"
    nctx="$(echo "$props" | jq -r '.default_generation_settings.n_ctx // 0' 2>/dev/null || echo 0)"
    if (( nctx >= 64000 )); then same "Context: ${nctx} tokens (Hermes needs 64,000+)."
    else warn "Context is ${nctx}; Hermes needs 64,000+. Choose Repair."; fi

    note "Sending one tool-calling request..."
    # On demand, this request first loads the model
    resp=$(curl -s --max-time 400 "$base/v1/chat/completions" \
        -H "Authorization: Bearer ${LLAMA_API_KEY}" -H "Content-Type: application/json" \
        -d '{"model":"'"${MODEL_ALIAS}"'",
             "messages":[{"role":"user","content":"What is the weather in Singapore right now? Use the tool."}],
             "tools":[{"type":"function","function":{"name":"get_weather","description":"Get current weather for a city",
               "parameters":{"type":"object","properties":{"city":{"type":"string"}},"required":["city"]}}}]}' || true)
    tool="$(echo "$resp" | jq -c '.choices[0].message.tool_calls[0].function // empty' 2>/dev/null || true)"
    if [[ -n "$tool" ]]; then ok "Tool call works."
    else warn "No tool call came back. Raw reply:"; echo "$resp" | jq . 2>/dev/null | head -30 | cont || cont "$resp"; fi

    if [[ "${VISION:-off}" =~ ^(gpu|cpu)$ ]]; then
        note "Sending one image..."
        if ! has_cmd python3; then
            info "python3 is missing, so the image test was skipped."
        else
            resp="$(vision_ask "$PORT" "$LLAMA_API_KEY" 256 220 30 30 "What colour fills this image? Answer with one word.")"
            tool="$(jq -r '.choices[0].message.content // empty' 2>/dev/null <<<"$resp" || true)"
            if [[ "${tool,,}" == *red* ]]; then ok "Image reading works (on the ${VISION^^})."
            elif ! curl -sf --max-time 3 "$base/health" >/dev/null; then
                warn "The server stopped reading the image. Repair checks the GPU again."
            else warn "The image reply was unexpected: ${tool:-${resp:0:200}}"; fi
        fi
    fi

    tps="$(measure_tps "$PORT" "$LLAMA_API_KEY")"
    [[ "$tps" != "0" ]] && { set_env TOKENS_PER_SEC "$tps"; ok "Speed: ~${tps} tokens/sec"; }
    (( QUIET )) || cont "GPU now: $(nvidia-smi --query-gpu=memory.used,memory.total,utilization.gpu --format=csv,noheader 2>/dev/null | head -1)"
}

# --- Hermes connection details -----------------------------------------------
print_connect() {
    load_env || return 0
    # setup-hermes.sh connects itself and logs this output; keep the key out of it.
    by_hermes && return 0
    local ip; ip="$(lan_ip)"
    echo ""
    banner "Connect Hermes"
    echo "  On the Proxmox host:"
    echo "    - setup-hermes.sh, choose Models > Local"
    echo ""
    echo "  Other clients:"
    echo "    - URL      http://${ip:-<VM-IP>}:${PORT}/v1"
    echo "    - Model    ${MODEL_ALIAS}   context ${CTX}"
    echo "    - API key  ${LLAMA_API_KEY}"
    echo ""
}

# --- Actions -----------------------------------------------------------------
action_install() {
    require_root; require_gpu_vm
    by_hermes && is_installed && QUIET=1
    (( QUIET )) || banner "Install / Repair"
    note "Step 1/7  NVIDIA driver";        step_driver
    note "Step 2/7  Model storage";        step_storage
    (( ! _CANCELLED )) || return 0
    # A repair or model switch keeps the saved thinking setting unless LLM_THINKING is given.
    [[ -n "${LLM_THINKING:-}" ]] || THINKING="$(get_env THINKING)"; THINKING="${THINKING:-off}"
    note "Step 3/7  llama.cpp";            step_llama
    note "Step 4/7  Model download";       step_model; step_mmproj; MODEL_OT="$(model_ot)"; MODEL_EXTRA="$(model_extra)"
    # New flags change what fits, so a model tried with a fix is tuned again.
    [[ -n "${LLM_EXTRA:-}" ]] && { tune_drop "${MODEL_FILE_NAME}:${CTX}"; set_env TUNED_FOR ""; set_env VISION_FOR ""; }
    note "Step 5/7  GPU/RAM split";        step_tune; step_vision
    note "Step 6/7  Service";              write_service
    note "Step 7/7  Test";                 run_test
    remember_model
    [[ -n "${LLM_EXTRA:-}" ]] && extra_save "$MODEL_EXTRA"
    [[ -f "$REMOTE_UNIT" ]] && { remote_install >/dev/null || warn "Could not update chat switching; run: remote on"; }
    (( QUIET )) && return 0
    echo ""
    banner "Done. The model runs as a service and starts with the VM."
    action_status_brief
    print_connect
}

# True when the model has left the GPU and waits for a request. Asking does not load it.
is_asleep() {
    [[ "$(get_env ON_DEMAND)" == on ]] || return 1
    local p; p="$(printf 'header = "Authorization: Bearer %s"\n' "$(get_env LLAMA_API_KEY)" \
        | curl -fsS --max-time 3 -K - "http://127.0.0.1:${PORT:-8080}/props" 2>/dev/null || true)"
    [[ "$(jq -r '.is_sleeping // false' <<<"$p" 2>/dev/null || true)" == true ]]
}
loading_text() {
    if [[ "$(get_env ON_DEMAND)" != on ]]; then echo "always on the GPU"
    elif is_asleep; then echo "on demand, not on the GPU now"
    else echo "on demand, leaves the GPU after $(( IDLE_SECONDS / 60 )) idle minutes"; fi
}

action_status_brief() {
    load_env || return 0
    echo ""
    local st; st="$(svc_state)"
    cont "Service  : ${SERVICE}  [${st}]$([[ "$st" == inactive ]] && echo "  paused: choose Resume")"
    cont "Model    : ${MODEL_LABEL:-?}  (${MODEL_PATH:-?})"
    cont "Split    : --n-cpu-moe ${N_CPU_MOE:-?}   Speed: ~${TOKENS_PER_SEC:-?} tokens/sec   Thinking: ${THINKING:-off}"
    case "${VISION:-off}" in
        gpu) cont "Images   : read on the GPU" ;;
        cpu) cont "Images   : read on the CPU (the GPU is full with the model)" ;;
        *)   cont "Images   : not available for this model" ;;
    esac
    cont "GPU      : $(gpu_mem)"
    cont "Loading  : $(loading_text)"
    cont "Address  : http://$(lan_ip):${PORT:-8080}/v1"
    [[ -f "$REMOTE_UNIT" ]] && cont "Chat     : Hermes can switch models (/local), port $(( ${PORT:-8080} + 1 ))"
    return 0
}

action_status() {
    is_installed || { info "Local LLM is not installed. Choose Install first."; return; }
    load_env
    gpu_needs_reboot && warn "NVIDIA driver updated: reboot the VM so the model can use the GPU"
    action_status_brief
    cont "Health   : $(curl -fsS --max-time 3 "http://127.0.0.1:${PORT}/health" 2>/dev/null || echo "(no response)")"
    echo ""
    cont "Recent log:"
    journalctl -u "$SERVICE" --no-pager -n 8 2>/dev/null | cont || true
    print_connect
}

action_update() {
    require_root; is_installed || fail "Not installed yet."
    load_env
    local tag; tag="$(latest_tag)"
    [[ -n "$tag" ]] || fail "Could not look up the latest release."
    if readlink -f "$APP_DIR/current" | grep "/releases/${tag}/" >/dev/null; then
        ok "Already on llama.cpp ${tag}."; return
    fi
    try_change "update llama.cpp" update_to "$tag" || exit 1
}
update_to() {
    step_llama "$1"; commit_env
    systemctl restart "$SERVICE"
    service_up || fail "The server does not start with llama.cpp $1"
    run_test
}

action_thinking() {
    require_root; is_installed || fail "Not installed yet."
    case "${1:-}" in
        on|off) THINKING="$1" ;;
        *) fail "Use: thinking on   (smarter, slower)   or   thinking off   (faster)" ;;
    esac
    set_env THINKING "$THINKING"
    apply_thinking_env
    systemctl restart "$SERVICE"
    ok "Thinking ${THINKING}. Server restarting (about a minute)."
}

# On demand: llama-server unloads the model after IDLE_SECONDS without a request and loads it again at the next
# one. Kept in the env file, so every model, Repair, Update and restart follows it.
action_on_demand() {
    require_root; load_env || fail "Not installed yet."
    [[ "${1:-}" =~ ^(on|off)$ ]] || fail "Use: on-demand on   (GPU free when idle)   or   on-demand off"
    use_loaded_model
    try_change "change how the model loads" on_demand_to "$1" || exit 1
    if [[ "$1" == on ]]; then ok "On demand: leaves the GPU after $(( IDLE_SECONDS / 60 )) idle minutes"
    else ok "The model stays on the GPU"; fi
}
on_demand_to() {
    local tag
    if [[ "$1" == on ]] && ! server_has --sleep-idle-seconds; then
        tag="$(latest_tag)"; [[ -n "$tag" ]] || fail "Could not look up the latest llama.cpp."
        info "This llama.cpp cannot load on demand; updating it to ${tag}"
        step_llama "$tag"
        server_has --sleep-idle-seconds || fail "llama.cpp ${tag} cannot load on demand."
    fi
    set_env ON_DEMAND "$1"; write_service
}

action_uninstall() {
    require_root; is_installed || { info "Nothing to remove."; return; }
    load_env
    echo ""
    cont "This stops and removes the LLM server, its settings and API key."
    ask_yn "Remove the server?" n || { cancelled "Cancelled"; return; }
    systemctl disable --now "$SERVICE" "$REMOTE_SERVICE" >/dev/null 2>&1 || true
    rm -f "$UNIT_FILE" "$REMOTE_UNIT" "$REMOTE_PY"; systemctl daemon-reload
    rm -rf "$CONF_DIR" "$APP_DIR/releases" "$APP_DIR/src" "$APP_DIR/current"
    ok "Server removed."
    if [[ -f "$STATE_DIR/env" ]]; then
        echo ""
        cont "A copy of the settings and API key is kept on the host drive: ${STATE_DIR}"
        cont "Keep it and a reinstall reconnects to Hermes with no changes needed."
        if ask_yn "Delete that saved copy too?" n; then rm -rf "$STATE_DIR"; ok "Saved settings deleted."; fi
    fi
    if [[ -n "${MODEL_PATH:-}" && -f "$MODEL_PATH" ]]; then
        echo ""
        cont "The model file is still on disk ($(du -h "$MODEL_PATH" | cut -f1)): ${MODEL_PATH}"
        cont "Keep it for a possible reinstall later (saves the 22 GB download)."
        if ask_yn "Delete the model file too?" n; then
            local FREED=0; delete_files "$(dirname "$MODEL_PATH")" "$MODEL_PATH"; ok "Model deleted."
        fi
    fi
    rmdir "$APP_DIR" 2>/dev/null || true
    echo ""
    info "Hermes: pick another model in setup-hermes.sh > Models > Main"
}

# Replace the API key. The server restarts with the new key; Hermes keeps the old
# one until the printed command is run on the Proxmox host, so it is shown here.
action_new_key() {
    load_env || fail "Not installed yet."
    cont "The old key stops working immediately. Hermes will be offline until the"
    cont "two commands printed below are run on the Proxmox host."
    ask_yn "Generate a new API key?" n || { cancelled "Cancelled"; return; }
    local key; key="$(head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-40)"
    set_env LLAMA_API_KEY "$key"
    systemctl restart "$SERVICE"
    ok "New API key set. Server restarting (about a minute)."
    echo ""
    cont "Now give Hermes the new key (copy-paste on the Proxmox host shell):"
    echo ""
    cont --whole "CT=${HERMES_CT}; HU=\$(pct exec \$CT -- stat -L -c %u /opt/hermes/data)"
    cont --whole "pct exec \$CT -- docker exec -u \$HU hermes hermes config set LLAMA_API_KEY ${key}"
    cont "pct exec \$CT -- docker restart hermes"
    echo ""
}

# --- Model ------------------------------------------------------------------
# Runs a change of the model, its split, flags or llama.cpp on a copy of the settings, which write_service (or
# commit_env) makes live. When it fails or Ctrl+C stops it, the settings, unit, tuning and llama.cpp from before
# come back and the server runs again. Returns 0 done, 1 undone.
try_change() { # try_change "<what, for the message>" command [args]
    local what="$1" f how=start link int; shift
    link="$(readlink "$APP_DIR/current" || true)"; int="$(trap -p INT)"
    ! kill -0 "$(cat "$UNDO_DIR/pid" 2>/dev/null)" 2>/dev/null || fail "Another change of the model is running; try again after it"
    rm -rf "$UNDO_DIR"; mkdir -m 700 "$UNDO_DIR"; echo "$$" > "$UNDO_DIR/pid"
    for f in "$ENV_FILE" "$UNIT_FILE" "$TUNING_FILE"; do [[ ! -f "$f" ]] || cp -fp "$f" "$UNDO_DIR/"; done
    [[ -s "$UNDO_DIR/env" && -s "$UNDO_DIR/${UNIT_FILE##*/}" ]] && cp -fp "$ENV_FILE" "$ENV_FILE.new" \
        || fail "Could not keep a copy of the settings; nothing changed"
    trap : INT  # ends the command below, not this function
    # The default again first: trap -p in the subshell still shows the line above, which step and hf_get would put back
    if ( trap - INT; ENV_FILE="$ENV_FILE.new"; "$@" ); then
        rm -rf "$UNDO_DIR"; if [[ -n "$int" ]]; then eval "$int"; else trap - INT; fi
        return 0
    fi
    rm -f "$ENV_FILE.new"
    for f in "$ENV_FILE" "$UNIT_FILE"; do
        cmp -s "$UNDO_DIR/${f##*/}" "$f" || { cp -fp "$UNDO_DIR/${f##*/}" "$f"; how=restart; }
    done
    if [[ "$(readlink "$APP_DIR/current" || true)" != "$link" && -x "$link/llama-server" ]]; then
        ln -sfn "$link" "$APP_DIR/current"; how=restart
    fi
    if [[ -f "$UNDO_DIR/tuning" ]]; then  # splits found for other models stay
        awk -F'|' '!n[$1]++' "$UNDO_DIR/tuning" "$TUNING_FILE" > "$TUNING_FILE.tmp" && mv -f "$TUNING_FILE.tmp" "$TUNING_FILE"
        chmod 600 "$TUNING_FILE"
    fi
    backup_env
    systemctl daemon-reload || true; systemctl "$how" "$SERVICE" 2>/dev/null || true
    PORT="$(get_env PORT)"; PORT="${PORT:-8080}"
    if QUIET=1 service_up; then warn "Could not ${what}; the previous model is running again."
    else warn "Could not ${what}, and the previous model does not answer (Status)"; fi
    rm -rf "$UNDO_DIR"; if [[ -n "$int" ]]; then eval "$int"; else trap - INT; fi
    return 1
}

# Switch by re-running install with another model: download (kept on disk for later),
# retune, restart. Address, key and model name stay the same, so Hermes needs no change.
switch_model() { # switch_model repo file label
    local repo="$1" file="$2" label="$3" size path r f
    size="$(hf_model_size "$repo" "$file")"
    path="$(model_file_path "$repo" "$file")"
    # Two publishers may use the same folder and file name; one's file must not pass for, or replace, the other's.
    if [[ "$repo" != local/* && -s "$path" && "$(disk_size "$repo" "$file")" != "$size" ]]; then
        while IFS='|' read -r _ r f _; do
            [[ "$r" != "$repo" && "$(model_file_path "$r" "$f")" == "$path" ]] || continue
            warn "A different ${file##*/} is on disk; remove that one first"; return 1
        done < <(all_models)
    fi
    echo ""
    info "${label}"
    cont "${repo}/$(model_name "$file")${size:+, $(( size / 1000000000 )) GB}"
    [[ -s "$path" ]] && cont "Already downloaded."
    cont "Hermes keeps the same address and key. While it switches, Hermes replies with its fallback model."
    ask_yn "Switch to this model?" y || { cancelled "Cancelled"; return 0; }
    if ! is_installed; then
        HF_REPO="$repo"; MODEL_FILE_NAME="$file"; MODEL_LABEL="$label"; action_install; return 0
    fi
    try_change switch switch_to "$repo" "$file" "$label" || return 1
    ok "Switched to ${label}."
    if ! by_hermes; then
        info "If Hermes uses it: on the host, setup-hermes.sh > Models > Local,"
        cont "so Hermes shows the new name and matches its image setting."
    fi
}
switch_to() {
    HF_REPO="$1"; MODEL_FILE_NAME="$2"; MODEL_LABEL="$3"
    set_env MODEL_REPO "$1"; set_env MODEL_FILE "$2"; set_env MODEL_LABEL "$3"
    action_install
}

# Prints the GGUF files in a repo that fit this VM: "@@fit <gpu GB> <ram GB>", then "file|GB|rec" (rec marks
# the largest file within GPU + 4 GB). Returns 2 for a bad or empty repo, 3 when nothing fits.
fit_files() {
    local repo="$1" files vram ram rec="" name sz n=0
    [[ "$repo" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || return 2
    files="$(curl -fsSL --max-time 30 "https://huggingface.co/api/models/${repo}/tree/main?recursive=true" \
        | jq -r '[.[] | select(.type=="file") | select(.path|test("\\A([A-Za-z0-9._-]+/)*[A-Za-z0-9._-]+\\.gguf\\z")) | select(.path|test("mmproj";"i")|not)
                  | {p: .path, s: (.lfs.size // .size), g: (.path|sub("-[0-9]{5}-of-[0-9]{5}\\.gguf$";""))}]
                 | group_by(.g)[] | (sort_by(.p) | .[0].p) as $f
                 | select(($f|test("-[0-9]{5}-of-[0-9]{5}\\.gguf$")|not) or ($f|test("-00001-of-[0-9]{5}\\.gguf$")))
                 | "\($f)|\(map(.s) | add)"' 2>/dev/null | sort -t'|' -k2 -n || true)"
    [[ -n "$files" ]] || return 2
    vram=$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null | head -1 | tr -dc '0-9' || true)
    vram=$(( ${vram:-0} / 1024 )); ram=$(free -g | awk '/^Mem:/ {print $2}')
    while IFS='|' read -r name sz; do
        (( sz / 1000000000 <= vram + 4 )) && rec="$name"
    done <<< "$files"
    echo "@@fit ${vram} ${ram}"
    while IFS='|' read -r name sz; do
        (( sz / 1000000000 > vram + ram - 8 )) && continue
        echo "${name}|$(( sz / 1000000000 ))|$([[ "$name" == "$rec" ]] && echo rec)"; n=$((n + 1))
    done <<< "$files"
    (( n )) || return 3
}

# Model name from a GGUF file name, without the quantisation suffix: lower case, letters, digits, . and -.
model_slug() {
    local n="${1##*/}"; n="${n%.gguf}"; n="${n,,}"; n="${n%-[0-9][0-9][0-9][0-9][0-9]-of-[0-9][0-9][0-9][0-9][0-9]}"
    n="$(sed -E 's/[-_.](ud-)?(i?q[0-9]+(_[a-z0-9]+)*|bf16|f16|f32|mxfp4)$//' <<< "$n")"
    n="$(tr -c 'a-z0-9.\n-' '-' <<< "$n")"
    echo "${n:-local}"
}

# The server name for a repo's file: model_slug, marked when only the repo or folder name says it is uncensored.
model_alias() { # model_alias repo file
    local n; n="$(model_slug "$2")"
    if [[ "${1,,}" =~ $UNCENSORED_RE && ! "$n" =~ $UNCENSORED_RE ]]; then n+="-uncensored"; fi
    echo "$n"
}

repo_from_input() { local r="${1#https://huggingface.co/}"; r="${r%%/tree/*}"; r="${r%%/blob/*}"; echo "${r%/}"; }

custom_model() {
    local repo out rc=0 vram ram name gb rec opts=() line
    question repo "Hugging Face repo (owner/name or link): " || repo=""
    [[ -n "$repo" ]] || { cancelled "No model chosen"; return 0; }
    repo="$(repo_from_input "$repo")"
    out="$(fit_files "$repo")" || rc=$?
    case "$rc" in
        0) ;;
        2) warn "No GGUF in ${repo:-that repo}; check owner/name"; return 0 ;;
        *) read -r _ vram ram <<< "$(head -n 1 <<< "$out")"
           warn "Nothing in ${repo} fits this VM (${vram} GB GPU + ${ram} GB RAM)"; return 0 ;;
    esac
    read -r _ vram ram <<< "$(head -n 1 <<< "$out")"
    while IFS='|' read -r name gb rec; do
        line="${name##*/}|${gb} GB"; [[ -n "$rec" ]] && line+="  recommended"
        opts+=("$line")
    done < <(tail -n +2 <<< "$out")
    choose_long "Files that fit this VM (${vram} GB GPU + ${ram} GB RAM)" "${opts[@]}"
    case "$CHOICE" in
        Back) return 0 ;;
        *)  while IFS='|' read -r name gb rec; do [[ "${name##*/}" == "$CHOICE" ]] && break; done < <(tail -n +2 <<< "$out")
            untested_model_warning "$repo"
            switch_model "$repo" "$name" "${repo##*/} ($(model_name "${CHOICE%.gguf}"))" || true ;;
    esac
}

untested_model_warning() {
    [[ "${1,,}" == *qwen* ]] && return 0
    warn "Not a tested model family; the reply settings may not suit it."
    cont "Hermes needs working tool calls; the test at the end shows whether they work."
}

delete_model() {
    local root cur d opts size gone=0
    root="$(model_root)"; load_env || true; cur="$(dirname "${MODEL_PATH:-/nonexistent/x}")"
    while true; do  # the list stays open, so several can go in one visit
        opts=()
        for d in "$root"/*/; do
            d="${d%/}"; [[ -d "$d" && "$d" != "$cur" ]] || continue
            compgen -G "$d/*.gguf*" >/dev/null || continue
            size="$(du -sh "$d" 2>/dev/null | cut -f1)"
            opts+=("${d##*/}|${size}")
        done
        if (( ${#opts[@]} == 0 )); then
            (( gone )) || info "No other downloaded models (the running one cannot be deleted)."
            return 0
        fi
        banner "Local LLM > Model > Delete a model"
        _MENU_TITLE="Local LLM > Model > Delete a model"
        choose_long "Downloaded models in ${root}, without the running one" "${opts[@]}"
        case "$CHOICE" in
            Back) return 0 ;;
            *)  ask_yn "Delete ${root}/${CHOICE}?" n || { cancelled "Nothing deleted"; continue; }
                rm -rf "${root:?}/${CHOICE:?}"
                gone=1; menu_stay ;;
        esac
    done
}

model_menu() {
    local p name repo file label opts cur
    while true; do
        load_model_choice
        cur="$HF_REPO|$MODEL_FILE_NAME"
        banner "Local LLM > Model"
        info "Current: ${MODEL_LABEL}"
        opts=()
        for p in "${PRESETS[@]}"; do
            IFS='|' read -r name repo file label <<< "$p"
            opts+=("$label")
        done
        menu "Custom GGUF" "Delete a model" "--|Models" "${opts[@]}" "Back"
        case "$CHOICE" in
            "Custom GGUF")    custom_model ;;
            "Delete a model") delete_model ;;
            Back)             return 0 ;;
            *)  for p in "${PRESETS[@]}"; do
                    IFS='|' read -r name repo file label <<< "$p"
                    [[ "$label" == "$CHOICE" ]] || continue
                    if [[ "$repo|$file" == "$cur" ]] && is_installed; then cancelled "Already running ${label}"
                    else switch_model "$repo" "$file" "$label" || true; fi
                done ;;
        esac
    done
}

# What write_service needs to know of the model in use, after load_env.
use_loaded_model() {
    load_model_choice; MODEL_PATH="$(get_env MODEL_PATH)"; MODEL_OT="$(model_ot)"; MMPROJ_PATH="$(get_env MMPROJ_PATH)"
    MODEL_EXTRA="$(model_extra)"
}

# Pins this model's split (n MoE layers on the CPU) or hands it back to the tuner, then restarts the server.
action_split() {
    require_root; load_env || fail "Not installed yet."
    use_loaded_model
    [[ "${1:-}" =~ ^([0-9]{1,3}|auto)$ ]] || fail "Use: split <number of layers>   or   split auto"
    try_change "change the split" split_to "$1" || exit 1
}
split_to() {
    if [[ "$1" == auto ]]; then NO_SEED=1 tune_again; return; fi
    use_split "$1" "pinned" || { tune_drop "${MODEL_FILE_NAME}:${CTX}"; step_tune; }
    step_vision; write_service; run_test
}
# Tunes the running model from scratch, then restarts and tests the server.
tune_again() {
    tune_drop "${MODEL_FILE_NAME}:${CTX}"; set_env TUNED_FOR ""; set_env VISION_FOR ""
    step_tune; step_vision; write_service; run_test
}

# Shows, or sets for the running model, extra llama-server flags, then restarts and tests the server.
action_extra() {
    require_root; load_env || fail "Not installed yet."
    load_model_choice
    if [[ -z "${1:-}" ]]; then MODEL_EXTRA="$(model_extra)"; info "Extra flags: ${MODEL_EXTRA:-none}"; return 0; fi
    LLM_EXTRA="$*"
    [[ "$LLM_EXTRA" == off ]] || extra_ok "$LLM_EXTRA" || fail "Only these flags are allowed:${EXTRA_FLAGS//$'\n'/}"
    MODEL_PATH="$(get_env MODEL_PATH)"; MODEL_OT="$(model_ot)"; MMPROJ_PATH="$(get_env MMPROJ_PATH)"
    MODEL_EXTRA="$(model_extra)"
    try_change "use these flags" tune_again || exit 1
    extra_save "$MODEL_EXTRA"
}

split_menu() {
    local n pin c
    load_model_choice
    IFS='|' read -r _ n _ pin _ _ <<< "$(tune_get "$(get_env MODEL_FILE):${CTX}")"
    n="${n:-$(get_env N_CPU_MOE)}"
    info "${MODEL_LABEL}: --n-cpu-moe ${n:-?} ($([[ "$pin" == 1 ]] && echo pinned || echo tuned))"
    cont "More layers on the CPU use less GPU memory but run slower."
    question c "Layers on the CPU (a number, a for auto, Enter keeps it): " || c=""
    case "$c" in
        "") cancelled ;;
        a|A|auto) action_split auto ;;
        *[!0-9]*|????*) warn "Enter a number, or a for auto" ;;
        *) action_split "$c" ;;
    esac
}

# --- Chat switching ----------------------------------------------------------
# llama-remote.py lets Hermes list the models and switch them from chat (/local). It listens on PORT + 1,
# takes the same API key and runs the same switch as setup-hermes.sh > Models > Local.
remote_install() { # 0 when running; prints one status line
    local src old port i
    src="$(wget -qLO- "${GITHUB_BASE}/llama-remote.py?$(date +%s)")" || { warn "Could not download llama-remote.py."; return 1; }
    [[ "$src" == '#!/usr/bin/env python3'* ]] || { warn "Downloaded llama-remote.py looks wrong."; return 1; }
    has_cmd python3 || { warn "python3 is missing in this VM."; return 1; }
    old="$(cat "$REMOTE_PY" 2>/dev/null || true)"
    mkdir -p "$APP_DIR"
    [[ "$old" == "$src" ]] || { printf '%s\n' "$src" > "$REMOTE_PY.tmp" && mv -f "$REMOTE_PY.tmp" "$REMOTE_PY"; }
    chmod 755 "$REMOTE_PY"
    cat > "$REMOTE_UNIT.tmp" <<UNIT
[Unit]
Description=Model switching from chat for Hermes (llama-remote)
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=/usr/bin/python3 ${REMOTE_PY}
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT
    if cmp -s "$REMOTE_UNIT.tmp" "$REMOTE_UNIT"; then rm -f "$REMOTE_UNIT.tmp"
    else mv -f "$REMOTE_UNIT.tmp" "$REMOTE_UNIT"; systemctl daemon-reload; old=""; fi
    systemctl enable "$REMOTE_SERVICE" >/dev/null 2>&1 || true
    if [[ "$old" != "$src" ]] || ! systemctl is-active -q "$REMOTE_SERVICE"; then systemctl restart "$REMOTE_SERVICE"; fi
    port="$(get_env PORT)"; port=$(( ${port:-$PORT} + 1 ))
    for i in $(seq 1 10); do
        curl -fs --max-time 2 "http://127.0.0.1:${port}/health" >/dev/null 2>&1 && { ok "Chat switching on, port ${port}"; return 0; }
        sleep 1
    done
    warn "Chat switching did not start: journalctl -u ${REMOTE_SERVICE}"
    return 1
}

action_remote() {
    require_root; is_installed || fail "Not installed yet."
    case "${1:-}" in
        on)     remote_install || exit 1 ;;
        off)    systemctl disable --now "$REMOTE_SERVICE" >/dev/null 2>&1 || true
                rm -f "$REMOTE_UNIT" "$REMOTE_PY"; systemctl daemon-reload
                ok "Chat switching off" ;;
        status) if systemctl is-active -q "$REMOTE_SERVICE"; then echo on; else echo off; fi ;;
        *)      fail "Use: remote on   or   remote off" ;;
    esac
}

# --- Pause / Resume ----------------------------------------------------------
gpu_mem() {
    local out
    out="$(nvidia-smi --query-gpu=memory.used,memory.total --format=csv,noheader 2>&1 || true)"
    if [[ "$out" == *"version mismatch"* ]]; then echo "unavailable (driver updated: reboot the VM)"
    elif [[ "$out" == *MiB* ]]; then echo "${out%%$'\n'*}"
    else echo "unavailable"; fi
}

# A driver update replaced the libraries but the old kernel module stays loaded until a reboot.
gpu_needs_reboot() { [[ "$(nvidia-smi 2>&1 || true)" == *"version mismatch"* ]]; }

action_pause() {
    require_root; is_installed || fail "Not installed yet."
    case "$(svc_state)" in
        active|activating|reloading) ;;
        *) ok "Already paused. GPU: $(gpu_mem)"; return 0 ;;
    esac
    working "Unloading the model..."
    systemctl stop "$SERVICE"
    ok "Paused: the model is unloaded. GPU: $(gpu_mem)"
    cont "Hermes uses its fallback model meanwhile, if one is set. Resume or a VM reboot loads it again."
}

action_resume() {
    require_root; is_installed || fail "Not installed yet."
    load_env
    local health="http://127.0.0.1:${PORT:-8080}/health"
    if [[ "$(svc_state)" == active ]] && curl -fsS --max-time 3 "$health" >/dev/null 2>&1; then
        ok "Already running. GPU: $(gpu_mem)"; return 0
    fi
    systemctl start "$SERVICE"
    working "Loading the model (up to 3 minutes)..."
    for _ in $(seq 1 90); do
        curl -fsS --max-time 3 "$health" >/dev/null 2>&1 && { ok "Model is back. GPU: $(gpu_mem)"; return 0; }
        [[ "$(svc_state)" == failed ]] && break
        sleep 2
    done
    fail "Model did not come back. Free GPU memory, then Resume (log: Status)"
}

# --- Settings menu -----------------------------------------------------------
settings_menu() {
    local think demand
    load_env || fail "Not installed yet. Choose Install first."
    while true; do
        load_env
        banner "Local LLM > Settings"
        think=on; [[ "${THINKING:-off}" == on ]] || think=off
        demand=on; [[ "$(get_env ON_DEMAND)" == on ]] || demand=off
        menu "Load on demand|[${demand}]" "Thinking mode|[${think}]" "GPU/RAM split" "New API key" "Back"
        case "$CHOICE" in
            "GPU/RAM split")     split_menu ;;
            "Thinking mode")     if [[ "$think" == on ]]; then action_thinking off; else action_thinking on; fi; menu_stay ;;
            "Load on demand")    if [[ "$demand" == on ]]; then action_on_demand off; else action_on_demand on; fi; menu_stay ;;
            "New API key")       action_new_key ;;
            Back)                return 0 ;;
        esac
    done
}

# --- Menu --------------------------------------------------------------------
main_menu() {
    local st
    while true; do
        banner "Local LLM"
        if ! is_installed; then
            info "Not installed"
            # Main menu
            menu "Install"
            case "$CHOICE" in
                Install) action_install ;;
            esac
            continue
        fi
        load_env; load_model_choice
        st="$(svc_state)"
        case "$st" in
            active)     if is_asleep; then ok "On demand, not on the GPU now · ${MODEL_LABEL}"
                        else ok "Running · ${MODEL_LABEL}"; fi ;;
            inactive)   ok "Paused · ${MODEL_LABEL}" ;;
            activating) info "Starting · ${MODEL_LABEL}" ;;
            *)          warn "Not running (${st}) · ${MODEL_LABEL}. Choose Status to see why." ;;
        esac
        gpu_needs_reboot && warn "NVIDIA driver updated: reboot the VM so the model can use the GPU"
        if [[ "$st" == active || "$st" == activating ]]; then
            # Main menu
            menu "Status" "Pause" "Test" "Model" "Settings" "Update" "Repair" "Uninstall"
        else
            # Main menu
            menu "Status" "Resume" "Test" "Model" "Settings" "Update" "Repair" "Uninstall"
        fi
        case "$CHOICE" in
            Status)    action_status ;;
            Pause)     action_pause; menu_stay ;;  # the status line and the row show it
            Resume)    action_resume; menu_stay ;;
            Test)      run_test ;;
            Model)     model_menu ;;
            Settings)  settings_menu ;;
            Update)    action_update ;;
            Repair)    action_install ;;
            Uninstall) action_uninstall ;;
        esac
    done
}

# --- Dispatch ----------------------------------------------------------------
ARGS=()
for a in "$@"; do
    case "$a" in -y|--yes) YES=1 ;; *) ARGS+=("$a") ;; esac
done
set -- "${ARGS[@]+"${ARGS[@]}"}"

case "${1:-}" in
    "")         need_vm GPU; main_menu ;;
    model)      model_menu ;;
    presets)    list_presets ;;
    downloaded) list_presets sizes ;;
    remove)     action_remove "${2:-}" ;;
    fits)       rc=0; fit_files "$(repo_from_input "${2:-}")" || rc=$?; exit "$rc" ;;
    switch)     action_switch "${2:-}" "${3:-}" ;;
    remote)     action_remote "${2:-}" ;;
    install)    action_install ;;
    status)     action_status ;;
    pause)      action_pause ;;
    resume)     action_resume ;;
    test)       run_test ;;
    update)     action_update ;;
    thinking)   action_thinking "${2:-}" ;;
    on-demand)  action_on_demand "${2:-}" ;;
    new-key)    action_new_key ;;
    retune)     load_env || fail "Not installed yet."
                load_model_choice; MODEL_OT="$(model_ot)"; MODEL_EXTRA="$(model_extra)"
                NO_SEED=1 try_change "tune this model" tune_again || exit 1 ;;
    split)      action_split "${2:-}" ;;
    extra)      shift; action_extra "$@" ;;
    uninstall)  action_uninstall ;;
    -h|--help)  usage ;;
    *)          echo ""; usage; fail "Unknown command '${1}'." ;;
esac
