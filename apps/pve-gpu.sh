#!/usr/bin/env bash
# Run by setup-pve.sh, menu option "GPU passthrough" (host), and setup-vm.sh, "NVIDIA driver" (VM). Not run directly.
# Name: PVE GPU
# Purpose: GPU passthrough (host) + NVIDIA driver install (VM) — combined
# =============================================================================
# Usage (auto-detects Proxmox host vs VM):
#
# Host commands (Proxmox only):
#   pve-gpu.sh                           Interactive menu
#   pve-gpu.sh status                    Show current GPU passthrough state
#   pve-gpu.sh enable                    Configure host for passthrough (may need reboot)
#   pve-gpu.sh bind                      Assign GPU to a VM (interactive selection)
#   pve-gpu.sh bind 200                  Assign GPU to VM 200
#   pve-gpu.sh bind free                 Unbind GPU from all VMs
#   pve-gpu.sh revert                    Undo all changes
#   pve-gpu.sh snapshot                  Save diagnostics to /root/
#
# VM commands (Ubuntu VM only):
#   pve-gpu.sh driver                    Install NVIDIA driver (auto: desktop/compute)
#   pve-gpu.sh driver --desktop          Force full driver + Vulkan/OpenGL
#   pve-gpu.sh driver --compute          Force headless (CUDA/Docker only)
#   pve-gpu.sh driver --update           Update driver to newest compatible branch
#   pve-gpu.sh driver --uninstall        Remove NVIDIA driver + container toolkit
#
# Advanced overrides (not needed for normal use — the script self-heals):
#   NVIDIA_DRIVER_VERSION=610            Pin a specific driver branch
#   GPU_PROFILE=desktop|compute          Override profile auto-detection
# The graphics-drivers PPA is added automatically only if no compatible driver
# is available from the base archive.
#
# Non-interactive (for Webmin custom commands):
#   bash <(wget -qLO- ...) bind 200 -y
#   bash <(wget -qLO- ...) bind free -y
#   bash <(wget -qLO- ...) driver
#   bash <(wget -qLO- ...) driver --uninstall
# =============================================================================

set -euo pipefail

# --- Environment detection ---------------------------------------------------

# Remove the old saved copy and the .bashrc commands of earlier standalone versions
cleanup_old_install() {
  local rc="${HOME:-/root}/.bashrc" f found=0
  for f in /usr/local/bin/gpu-setup.sh /usr/local/bin/gpu-passthrough.sh; do
    [[ -e "$f" ]] && { rm -f "$f"; found=1; }
  done
  if [[ -f "$rc" ]] && grep -qE '^(gpu-setup|gpu-passthrough|pve-gpu.sh)\(\)' "$rc"; then
    sed -i -E '/^(gpu-setup|gpu-passthrough|pve-gpu.sh)\(\)/d' "$rc"; found=1
  fi
  (( found )) && info "Removed the old GPU command; it is in setup-pve.sh and setup-vm.sh now"
  return 0
}

# --- Version -----------------------------------------------------------------
SCRIPT_VERSION="2027.01.02.7"

# --- UI ----------------------------------------------------------------------
# Detect non-interactive mode early (full arg parsing happens in main)
NONINTERACTIVE="${NONINTERACTIVE:-0}"
for _arg in "$@"; do [[ "$_arg" == "-y" || "$_arg" == "--yes" ]] && NONINTERACTIVE=1; done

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
# Back-compat aliases used within this script:
say()  { ok "$@"; }
err()  { busy_done; _put "$_CE" FAIL "$*" >&2; }   # print-only (no exit)
die()  { fail "$@"; }

prompt_yn() {
  local q="$1" default="${2:-n}"
  _BACK=0
  if [[ "$NONINTERACTIVE" == "1" ]]; then
    info "(auto-yes) $q"
    return 0
  fi
  local hint="[y/N]"
  [[ "${default,,}" == "y" ]] && hint="[Y/n]"
  { true </dev/tty; } 2>/dev/null || return 1  # nobody to ask: never assume yes, whatever the default
  question ans "$q $hint: " || return 1        # Back is no, whatever the default; _BACK tells them apart
  ans="${ans:-$default}"
  [[ "${ans,,}" == "y" || "${ans,,}" == "yes" ]]
}

# The owner said no to something that is needed: the menu again at once; from the command line it is a failure.
declined() { [[ -n "$_MENU_FROM" ]] || die "$1"; cancelled "No changes made"; }

has_cmd() { command -v "$1" >/dev/null 2>&1; }

run_qm() {
  # Never suppress errors.
  local rc=0
  qm "$@" 2>&1 | cont || rc=$?
  if [[ $rc -ne 0 ]]; then
    err "Command failed (exit $rc): qm $*"
    exit 1
  fi
}

# Pre-Requisites
[[ $EUID -eq 0 ]] || die "Run as root (use: sudo $0)"

apt_install_if_missing() {
  local bin="$1" pkg="$2"
  if has_cmd "$bin"; then return 0; fi
  warn "Missing '$bin'. Installing: $pkg"
  export DEBIAN_FRONTEND=noninteractive
  if ! apt-get update -y >/dev/null 2>&1; then
    die "apt-get update failed. Check network connectivity."
  fi
  if ! apt-get install -y "$pkg" >/dev/null 2>&1; then
    die "Failed to install $pkg."
  fi
  has_cmd "$bin" || die "Installed $pkg but '$bin' is still missing."
  say "Installed $pkg"
}

# Host-only prereqs
if is_pve_host; then
  apt_install_if_missing lspci pciutils
  apt_install_if_missing update-initramfs initramfs-tools

# Hard requirements on Proxmox host
  for c in qm awk grep sed tee find date lsmod lscpu cat sort paste tail tr cut readlink; do
    has_cmd "$c" || die "Missing required command '$c'. This does not look like a standard Proxmox host."
  done

  # Boot refresh tooling
  if [[ -f /etc/kernel/cmdline ]]; then
    has_cmd proxmox-boot-tool || die "Missing 'proxmox-boot-tool' but systemd-boot detected."
  else
    has_cmd update-grub || warn "GRUB detected but 'update-grub' missing; IOMMU enable/revert may fail."
  fi
fi

# --- Constants/State ---------------------------------------------------------
STATE_DIR="/var/lib/gpu-setup"
STATE_FILE="$STATE_DIR/state.env"
TS="$(date +%Y%m%d-%H%M%S)"
if is_pve_host; then
  mkdir -p "$STATE_DIR"
  # Migrate old gpu-passthrough state if present
  if [[ -f /var/lib/gpu-passthrough/state.env ]] && [[ ! -f "$STATE_FILE" ]]; then
    cp /var/lib/gpu-passthrough/state.env "$STATE_FILE"
    info "Migrated state from /var/lib/gpu-passthrough/"
  fi
fi

# Script-owned modprobe files (do not touch user generic vfio.conf etc.)
MODPROBE_VFIO="/etc/modprobe.d/gpu-setup-vfio.conf"
MODPROBE_BL_NOUVEAU="/etc/modprobe.d/gpu-setup-blacklist-nouveau.conf"
MODPROBE_BL_NVIDIA="/etc/modprobe.d/gpu-setup-blacklist-nvidia.conf"

# --- State helpers -----------------------------------------------------------
load_state() {
  # Reset all state vars to empty before sourcing to prevent stale data
  # shellcheck disable=SC2034  # written to the state file for future migrations
  STATE_VERSION=""
  STATE_CREATED_AT=""
  BOOT_METHOD=""
  IOMMU_FLAGS_ADDED=""
  VFIO_MODULE_LINES_ADDED=""
  GPU_PCI_FUNCS=""
  if [[ -f "$STATE_FILE" ]]; then
    # shellcheck disable=SC1090
    source "$STATE_FILE"
  fi
}

write_state() {
  mkdir -p "$STATE_DIR" || return 1  # Revert removes it, and the menu goes on
  write_file_atomic "$STATE_FILE" <<EOF
# gpu-setup state (auto-generated). Remove only via: gpu-setup revert
STATE_VERSION="1"
STATE_CREATED_AT="${STATE_CREATED_AT:-$TS}"

BOOT_METHOD="${BOOT_METHOD:-}"                 # systemd-boot | grub
IOMMU_FLAGS_ADDED="${IOMMU_FLAGS_ADDED:-}"     # exact tokens added by script
VFIO_MODULE_LINES_ADDED="${VFIO_MODULE_LINES_ADDED:-}"  # exact lines added to /etc/modules
GPU_PCI_FUNCS="${GPU_PCI_FUNCS:-}"             # space-separated, e.g. "0000:01:00.0 0000:01:00.1"
EOF
}

ensure_state() {
  load_state
  [[ -f "$STATE_FILE" ]] || { STATE_CREATED_AT="$TS"; write_state; }
}

# --- Detection helpers -------------------------------------------------------
boot_method_detect() {
  if [[ -f /etc/kernel/cmdline ]]; then echo "systemd-boot"; else echo "grub"; fi
}

cpu_vendor() {
  lscpu 2>/dev/null | awk -F: '/Vendor ID:/ {gsub(/^[ \t]+/,"",$2); print $2; exit}'
}

iommu_flag_tokens_for_cpu() {
  local v; v="$(cpu_vendor || true)"
  case "$v" in
    GenuineIntel) echo "intel_iommu=on iommu=pt" ;;
    AuthenticAMD) echo "amd_iommu=on iommu=pt" ;;
    *) echo "" ;;
  esac
}

# FIX: original find returned 0 even with no symlinks; now checks output exists
iommu_active() {
  [[ -d /sys/kernel/iommu_groups ]] && \
    [[ -n "$(find /sys/kernel/iommu_groups -type l -maxdepth 3 2>/dev/null | head -1)" ]]
}

# Correct for lspci -Dn numeric output
detect_nvidia_gpu_addrs() {
  lspci -Dn | awk '($2 ~ /^0300:/ || $2 ~ /^0302:/) && $3 ~ /^10de:/ {print $1}'
}

choose_gpu() {
  mapfile -t GPUS < <(detect_nvidia_gpu_addrs)
  [[ ${#GPUS[@]} -gt 0 ]] || die "No NVIDIA GPU found on this host."
  CHOSEN_GPU="${GPUS[0]}"
  if [[ ${#GPUS[@]} -eq 1 ]] || [[ "$NONINTERACTIVE" == "1" ]]; then
    [[ "$NONINTERACTIVE" == "1" ]] && [[ ${#GPUS[@]} -gt 1 ]] && info "(auto) Selecting first GPU: ${GPUS[0]}"
    return 0
  fi

  info "Detected NVIDIA GPUs. Choose one."
  local g opts=()
  for g in "${GPUS[@]}"; do
    opts+=("${g#0000:}|$(lspci -s "${g#0000:}" | sed -E 's/^[0-9a-fA-F:.]+ //')")
  done
  menu "--|GPUs" "${opts[@]}" "Back"
  case "$CHOICE" in
    Back) return 1 ;;
    *) for g in "${GPUS[@]}"; do if [[ "${g#0000:}" == "$CHOICE" ]]; then CHOSEN_GPU="$g"; fi; done ;;
  esac
}

gpu_model_for_addr() {
  local addr="$1"
  lspci -s "${addr#0000:}" 2>/dev/null | sed -E 's/^[0-9a-fA-F:.]+ //'
}

sibling_functions() {
  local addr="$1"
  local prefix="${addr%.*}"
  lspci -Dn | awk -v pfx="$prefix" '$1 ~ ("^" pfx "\\.") {print $1}' | sort
}

driver_in_use() {
  local addr="$1"
  lspci -s "${addr#0000:}" -k 2>/dev/null | awk -F': ' '/Kernel driver in use:/ {print $2; exit}'
}

# FIX: tighter regex — original had operator precedence bug matching partial names
host_has_nvidia_modules_loaded() {
  # Not lsmod | grep -q: grep stops at the match, lsmod then fails on the closed pipe and pipefail hides the hit
  grep -Eq '^(nvidia|nvidia_drm|nvidia_modeset|nvidia_uvm|nouveau) ' <<<"$(lsmod)"
}

list_vms() {
  qm list 2>/dev/null | awk 'NR>1 {print $1}' | sort -n
}

vm_running() {
  local vmid="$1"
  qm status "$vmid" 2>/dev/null | grep 'status: running' >/dev/null
}

vm_exists() {
  local vmid="$1"
  qm status "$vmid" >/dev/null 2>&1
}

# The hostpci lines of a VM config (on stdin) that hold this GPU function: by its address, as the whole card
# (All Functions, 0000:01:00) or through a resource mapping.
hostpci_lines_for_addr() {
  local maps=/etc/pve/mapping/pci.cfg
  [[ -f "$maps" ]] || maps=/dev/null
  awk -v addr="${1,,}" '
    function holds(list,   n, i, p) {
      n = split(tolower(list), p, ";")
      for (i = 1; i <= n; i++) {
        if (p[i] !~ /^[0-9a-f]+:[0-9a-f]+:/) p[i] = "0000:" p[i]
        if (p[i] == addr || p[i] == card) return 1
      }
      return 0
    }
    BEGIN { card = addr; sub(/\.[0-9a-f]+$/, "", card) }
    inmaps && /^[^ \t#]/ { name = $1; next }
    inmaps { if (match($0, /[ \t,]path=[^, \t]+/) && holds(substr($0, RSTART + 6, RLENGTH - 6))) map[name] = 1; next }
    /^\[/ { exit }
    /^hostpci[0-9]+:/ {
      v = $0; sub(/^hostpci[0-9]+:[ \t]*/, "", v)
      n = split(v, o, ",")
      for (i = 1; i <= n; i++) {
        sub(/^host=/, "", o[i])
        if ((o[i] ~ /^mapping=/ && substr(o[i], 9) in map) || (o[i] !~ /=/ && holds(o[i]))) { print; break }
      }
    }' inmaps=1 "$maps" inmaps=0 -
}

find_vm_assignments_for_addr() {
  local addr="$1"
  local vmid f
  # The config files, not qm list and qm config: those take about a second per VM.
  for f in $(ls /etc/pve/qemu-server/*.conf 2>/dev/null | sort -V); do
    vmid="$(basename "$f" .conf)"
    hostpci_lines_for_addr "$addr" <"$f" 2>/dev/null | sed "s/^/$vmid /" || true
  done
}

# --- IOMMU group isolation check ---------------------------------------------
check_iommu_group_isolation() {
  local addr="$1"
  local group_link="/sys/bus/pci/devices/${addr}/iommu_group"

  if [[ ! -L "$group_link" ]]; then
    warn "Could not determine IOMMU group for $addr (no symlink)."
    return 0  # non-fatal: might not be booted with IOMMU yet
  fi

  local group_path
  group_path="$(readlink -f "$group_link")"
  local group_num
  group_num="$(basename "$group_path")"

  local non_gpu=()
  local dev
  for dev in "$group_path"/devices/*; do
    dev="$(basename "$dev")"
    local class
    class="$(cat /sys/bus/pci/devices/"$dev"/class 2>/dev/null || echo "0x000000")"
    # 0x0604xx = PCI bridge — safe to share
    [[ "$class" == 0x0604* ]] && continue
    # Check if it's one of the GPU sibling functions
    local prefix="${addr%.*}"
    if [[ "$dev" == "${prefix}."* ]]; then continue; fi
    non_gpu+=("$dev")
  done

  if [[ ${#non_gpu[@]} -gt 0 ]]; then
    echo
    warn "IOMMU group $group_num contains non-GPU devices alongside the GPU:"
    local d
    for d in "${non_gpu[@]}"; do
      cont "- $d ($(lspci -s "${d#0000:}" 2>/dev/null | sed -E 's/^[0-9a-fA-F:.]+ //' || echo unknown))"
    done
    warn "Passthrough may not work, or may require ACS override patch."
    warn "If the VM fails to start, this is the most likely cause."
    echo
    if ! prompt_yn "Continue anyway?"; then
      declined "Aborted due to IOMMU group isolation concern."
      return 0
    fi
  else
    say "IOMMU group $group_num is clean (GPU functions + bridges only)."
  fi
}

# --- File helpers ------------------------------------------------------------
# Fails with the old file untouched when the new one could not be written in full (disk full) or is empty.
write_file_atomic() {
  local path="${1:?write_file_atomic: missing destination path}"
  local tmp="${path}.tmp.$$"
  if cat >"$tmp" && [[ -s "$tmp" ]] && mv "$tmp" "$path"; then return 0; fi
  rm -f "$tmp"
  return 1
}

remove_exact_line_from_file() {
  local file="$1" line="$2"
  [[ -f "$file" ]] || return 0
  grep -qxF "$line" "$file" || return 0
  if awk -v l="$line" '$0 != l' "$file" > "${file}.tmp.$$" && mv "${file}.tmp.$$" "$file"; then return 0; fi
  rm -f "${file}.tmp.$$"
  return 1
}

# IOMMU kernel flags (tracked)
cmdline_has_token() {
  local text="$1" token="$2"
  [[ " $text " == *" $token "* ]]
}

# The kernel line is what the host boots from: it is only replaced when the new one is complete, and the boot
# entries are only rebuilt after that.
write_kernel_cmdline() {
  local new="$1"
  if [[ " $new" != *" root="* ]]; then
    err "/etc/kernel/cmdline would have no root=. It was not changed."
    return 1
  fi
  write_file_atomic /etc/kernel/cmdline <<<"$new"
}

# Splits the GRUB kernel line into GRUB_VAR, GRUB_Q (its quote), GRUB_VAL and GRUB_TAIL (a comment). Returns 1 for a
# line that cannot be edited safely (no quotes, quotes inside, set twice).
read_grub_line() {
  local f="/etc/default/grub" line re
  GRUB_VAR="GRUB_CMDLINE_LINUX_DEFAULT"
  grep -q "^${GRUB_VAR}=" "$f" || GRUB_VAR="GRUB_CMDLINE_LINUX"
  line="$(grep "^${GRUB_VAR}=" "$f" || true)"
  re="^${GRUB_VAR}=([\"'])([^\"']*)([\"'])([[:space:]]*(#.*)?)$"
  [[ "$line" != *$'\n'* && "$line" =~ $re && "${BASH_REMATCH[1]}" == "${BASH_REMATCH[3]}" ]] || return 1
  GRUB_Q="${BASH_REMATCH[1]}" GRUB_VAL="${BASH_REMATCH[2]}" GRUB_TAIL="${BASH_REMATCH[4]}"
}

write_grub_line() {
  local f="/etc/default/grub" text
  text="$(L="${GRUB_VAR}=${GRUB_Q}$1${GRUB_Q}${GRUB_TAIL}" awk -v v="${GRUB_VAR}=" '
    index($0, v) == 1 { print ENVIRON["L"]; next } { print }' "$f")" || return 1
  [[ -n "$text" ]] || return 1
  write_file_atomic "$f" <<<"$text"
}

refresh_boot_entries() {
  local cmd=(update-grub)
  if [[ "$1" == "systemd-boot" ]]; then
    cmd=(proxmox-boot-tool refresh)
    if ! grep -qE '(^|[[:space:]])root=' /etc/kernel/cmdline; then
      err "/etc/kernel/cmdline has no root=. Repair it before any reboot."
      return 1
    fi
  fi
  "${cmd[@]}" 2>&1 >/dev/null | cont >&2 && return 0
  err "Boot entries not updated: '${cmd[*]}' failed."
  err "Do not reboot before that command runs without an error."
  return 1
}

# Sets FLAGS_CHANGED=1 when it added flags. Stops the script, with the old kernel line back in place, on any failure.
enable_iommu_kernel_flags_if_missing() {
  FLAGS_CHANGED=0
  local tokens; tokens="$(iommu_flag_tokens_for_cpu)"
  [[ -n "$tokens" ]] || die "Unsupported CPU vendor; cannot determine IOMMU flags."

  local method f cur t added_tokens=()
  method="$(boot_method_detect)"
  BOOT_METHOD="$method"
  if [[ "$method" == "systemd-boot" ]]; then
    f="/etc/kernel/cmdline"
    cur="$(cat "$f")"
  else
    f="/etc/default/grub"
    [[ -f "$f" ]] || die "GRUB config not found at /etc/default/grub"
    if read_grub_line; then
      cur="$GRUB_VAL"
    else
      # Not a line to edit, but fine when the flags are already in it
      cur="$(grep '^GRUB_CMDLINE_LINUX' "$f" | tr "\"'\n" '   ' || true)"
      for t in $tokens; do
        cmdline_has_token "$cur" "$t" || die "Add '$tokens' to the kernel line in $f by hand."
      done
      return 0
    fi
  fi

  for t in $tokens; do
    if ! cmdline_has_token "$cur" "$t"; then
      cur="${cur} ${t}"
      added_tokens+=("$t")
    fi
  done
  (( ${#added_tokens[@]} )) || return 0
  cur="$(echo "$cur" | tr -s ' ' | sed 's/^ //;s/ $//')"

  # Tracked before the change, so Revert always knows about it
  local before="$IOMMU_FLAGS_ADDED" old="${f}.old.$$" applied=1
  IOMMU_FLAGS_ADDED="${added_tokens[*]}"
  write_state || die "Could not write $STATE_FILE. No kernel flags were changed."
  if ! cp -p "$f" "$old"; then
    applied=0
  elif [[ "$method" == "systemd-boot" ]]; then
    write_kernel_cmdline "$cur" || applied=0
  else
    write_grub_line "$cur" || applied=0
  fi
  if (( applied )) && ! refresh_boot_entries "$method"; then
    applied=0
    mv "$old" "$f" || die "Could not put $f back. The old one is $old."
  fi
  rm -f "$old"
  if (( ! applied )); then
    IOMMU_FLAGS_ADDED="$before"
    write_state || true
    die "Kernel flags not added; $f is as it was."
  fi
  FLAGS_CHANGED=1
  say "Enabled IOMMU kernel flags: ${IOMMU_FLAGS_ADDED}"
}

# Returns 1, with the flags still tracked so Revert can be run again, when the boot entries were not updated.
remove_iommu_kernel_flags_we_added() {
  ensure_state
  load_state
  [[ -n "${IOMMU_FLAGS_ADDED:-}" ]] || return 0

  local method="${BOOT_METHOD:-}" cur t
  [[ -n "$method" ]] || method="$(boot_method_detect)"
  if [[ "$method" == "systemd-boot" ]]; then
    cur="$(cat /etc/kernel/cmdline)" || return 1
  else
    read_grub_line || { warn "The kernel line in /etc/default/grub cannot be edited here."; return 1; }
    cur="$GRUB_VAL"
  fi
  for t in $IOMMU_FLAGS_ADDED; do
    cur="$(echo " $cur " | sed -E "s/[[:space:]]${t}[[:space:]]/ /g" | sed 's/^ //;s/ $//')"
  done
  cur="$(echo "$cur" | tr -s ' ' | sed 's/^ //;s/ $//')"
  if [[ "$method" == "systemd-boot" ]]; then
    write_kernel_cmdline "$cur" || return 1
  else
    write_grub_line "$cur" || return 1
  fi
  refresh_boot_entries "$method" || return 1

  IOMMU_FLAGS_ADDED=""
  BOOT_METHOD="$method"
  write_state
}

# VFIO host config (tracked)
compute_ids_csv_for_funcs() {
  local funcs=("$@")
  local ids
  ids="$(
    for f in "${funcs[@]}"; do
      # lspci -Dn numeric output: "0000:01:00.0 0300: 10de:27b0 (rev a1)"
      # field 3 is the vendor:device ID. Strip any trailing junk.
      lspci -Dn -s "${f#0000:}" | awk '{print $3}'
    done | sort -u | paste -sd, -
  )"
  [[ -n "$ids" ]] || die "Could not compute PCI IDs for GPU functions: ${funcs[*]}"
  echo "$ids"
}

ensure_vfio_modules_boot() {
  ensure_state
  load_state
  local f="/etc/modules"
  touch "$f"
  # A last line without a newline would swallow the first name added below
  [[ ! -s "$f" || -z "$(tail -c1 "$f")" ]] || echo >> "$f"

  # FIX: vfio_virqfd was merged into vfio in kernel 5.16+; only add if it exists as a module
  local required_modules=(vfio vfio_pci vfio_iommu_type1)
  if modinfo vfio_virqfd &>/dev/null; then
    required_modules+=(vfio_virqfd)
  fi

  local added=()
  local m
  for m in "${required_modules[@]}"; do
    if ! grep -qxF "$m" "$f" 2>/dev/null; then
      echo "$m" >> "$f" || die "Could not write $f."
      added+=("$m")
    fi
  done

  if [[ ${#added[@]} -gt 0 ]]; then
    VFIO_MODULE_LINES_ADDED="${added[*]}"
    write_state || die "Could not write $STATE_FILE."
    echo 1
  else
    echo 0
  fi
}

write_modprobe_file() {
  local text; text="$(cat)"
  [[ -f "$1" && "$(cat "$1")" == "$text" ]] && return 0
  write_file_atomic "$1" <<<"$text" || die "Could not write $1."
  VFIO_FILES_CHANGED=1
}

# Sets VFIO_FILES_CHANGED=1 when a file is new or its content changed (another GPU).
write_vfio_and_blacklist_files() {
  local funcs=("$@")
  VFIO_FILES_CHANGED=0
  local ids_csv; ids_csv="$(compute_ids_csv_for_funcs "${funcs[@]}")"

  # Fallback defaults: guarantee these are set even if globals were lost
  local f_vfio="${MODPROBE_VFIO:-/etc/modprobe.d/gpu-setup-vfio.conf}"
  local f_noub="${MODPROBE_BL_NOUVEAU:-/etc/modprobe.d/gpu-setup-blacklist-nouveau.conf}"
  local f_nvid="${MODPROBE_BL_NVIDIA:-/etc/modprobe.d/gpu-setup-blacklist-nvidia.conf}"

  write_modprobe_file "$f_vfio" <<EOF
# managed by gpu-setup — do not edit manually
options vfio-pci ids=${ids_csv} disable_vga=1
EOF

  write_modprobe_file "$f_noub" <<'EOF'
# managed by gpu-setup — do not edit manually
blacklist nouveau
options nouveau modeset=0
EOF

  write_modprobe_file "$f_nvid" <<'EOF'
# managed by gpu-setup — do not edit manually
blacklist nvidia
blacklist nvidia_drm
blacklist nvidia_modeset
blacklist nvidia_uvm
EOF

  say "VFIO binding: ids=${ids_csv}"
  say "Blacklisted: nvidia, nvidia_drm, nvidia_modeset, nvidia_uvm, nouveau"
}

remove_vfio_and_blacklist_files() {
  rm -f "$MODPROBE_VFIO" "$MODPROBE_BL_NOUVEAU" "$MODPROBE_BL_NVIDIA" || true
  # Clean up old gpu-passthrough file names if present
  rm -f /etc/modprobe.d/gpu-passthrough-vfio.conf \
        /etc/modprobe.d/gpu-passthrough-blacklist-nouveau.conf \
        /etc/modprobe.d/gpu-passthrough-blacklist-nvidia.conf 2>/dev/null || true
}

remove_vfio_module_lines_we_added() {
  ensure_state
  load_state
  [[ -n "${VFIO_MODULE_LINES_ADDED:-}" ]] || return 0
  local f="/etc/modules"
  local m
  for m in $VFIO_MODULE_LINES_ADDED; do
    remove_exact_line_from_file "$f" "$m" || return 1
  done
  VFIO_MODULE_LINES_ADDED=""
  write_state
}

# --- VM menu -----------------------------------------------------------------
prompt_vmid_menu() {
  local q="$1" vmid name status opts=()
  TARGET="__EXIT__"
  while read -r vmid name status _; do
    [[ -n "$vmid" ]] && opts+=("VM $vmid|$name  [$status]")
  done < <(qm list 2>/dev/null | tail -n +2)

  if [[ ${#opts[@]} -eq 0 ]]; then
    warn "No VMs found. Create a VM in Proxmox first."
    return 0
  fi

  info "$q"
  menu "Free GPU" "--|VMs" "${opts[@]}" "Back"
  case "$CHOICE" in
    Back)       ;;
    "Free GPU") TARGET="__FREE__" ;;
    *)          TARGET="${CHOICE#VM }" ;;
  esac
}

# --- VM bind/switch helpers --------------------------------------------------
vm_is_q35() { grep -qE '^machine:.*q35' <<<"$(qm config "$1" 2>/dev/null)"; }

# True when the VM already holds every GPU function, on lines it can start with. --current: a running VM does not
# have what is still pending.
vm_has_gpu() {
  local vmid="$1" cfg lines f; shift
  cfg="$(qm config "$vmid" --current 1 2>/dev/null)" || return 1
  for f in "$@"; do
    lines="$(hostpci_lines_for_addr "$f" <<<"$cfg")"
    [[ -n "$lines" ]] || return 1
    if grep -qE 'pcie=(1|on|yes|true)' <<<"$lines" && ! grep -qE '^machine:.*q35' <<<"$cfg"; then return 1; fi
  done
}

remove_from_vm_if_present() {
  local vmid="$1"; shift
  local addr line
  for addr in "$@"; do
    while read -r line; do
      [[ -n "$line" ]] || continue
      # The whole line: its options (romfile, x-vga) are not kept anywhere else
      warn "Removing from VM $vmid: $line"
      run_qm set "$vmid" --delete "${line%%:*}"
    done < <(qm config "$vmid" 2>/dev/null | hostpci_lines_for_addr "$addr")
  done
}

add_funcs_to_vm() {
  local vmid="$1"; shift
  local funcs=("$@")

  local used
  used="$(qm config "$vmid" 2>/dev/null | awk -F: '/^hostpci[0-9]+:/{gsub("hostpci","",$1); print $1}' | sort -n | paste -sd, -)"
  local slots=() i
  for i in $(seq 0 9); do
    if ! echo ",$used," | grep ",$i," >/dev/null; then slots+=("$i"); fi
  done

  # pcie=1 on another machine type (i440fx) stops the VM from starting
  local opt=",pcie=1"
  vm_is_q35 "$vmid" || opt=""

  local idx=0 f short
  for f in "${funcs[@]}"; do
    [[ ${#slots[@]} -gt $idx ]] || die "No free hostpci slots on VM $vmid (all 10 used)."
    short="${f#0000:}"
    info "Adding $short to VM $vmid as hostpci${slots[$idx]}"
    run_qm set "$vmid" --"hostpci${slots[$idx]}" "${short}${opt}"
    idx=$((idx+1))
  done
}


# --- VM stop/start helpers ---------------------------------------------------
stop_vm_with_wait() {
  local vmid="$1"
  local interval=3

  if ! vm_running "$vmid"; then
    say "VM $vmid is already stopped."
    return 0
  fi

  # Also without a guest agent: Proxmox then presses the VM's power button (ACPI)
  local waited=0
  working "Shutting down VM $vmid (up to 3 minutes)..."
  if qm shutdown "$vmid" --timeout 180 >/dev/null 2>&1; then
    # A VM under HA is still running here: the shutdown was only requested
    while vm_running "$vmid" && (( waited < 180 )); do
      sleep "$interval"
      waited=$((waited + interval))
    done
  fi

  if vm_running "$vmid"; then
    warn "VM $vmid did not shut down in time"
    working "Stopping VM $vmid..."
    qm stop "$vmid" >/dev/null 2>&1 || true
    waited=0
    while vm_running "$vmid" && (( waited < 30 )); do
      sleep "$interval"
      waited=$((waited + interval))
    done
    if vm_running "$vmid"; then
      err "Could not stop VM $vmid."
      return 1
    fi
  fi

  say "VM $vmid stopped."
  sleep 2  # brief pause to let resources release
  return 0
}

start_vm_with_wait() {
  local vmid="$1"

  # Safety: if VM is somehow running, stop it first
  if vm_running "$vmid"; then
    warn "VM $vmid is currently running. Stopping it first..."
    stop_vm_with_wait "$vmid" || return 1
  fi

  working "Starting VM $vmid..."
  local start_output
  if ! start_output="$(qm start "$vmid" 2>&1)"; then
    err "Failed to start VM $vmid."
    cont "$start_output" >&2
    echo
    err "Common causes:"
    cont "• Missing EFI disk (if OVMF was enabled)"
    cont "• IOMMU group conflict"
    cont "• GPU not properly bound to vfio-pci (try rebooting host)"
    echo
    info "Choose Snapshot and check the output for clues."
    return 1
  fi

  # Wait briefly and verify it's actually running
  sleep 3
  if vm_running "$vmid"; then
    say "VM $vmid is running"
  else
    warn "VM $vmid was started but doesn't appear to be running."
    warn "Check the Proxmox UI or run: qm status $vmid"
  fi
}

# Runs when Bind ends early (an error, Ctrl+C): the VMs it switched off start again.
restart_stopped_vms() {
  local vmid
  for vmid in $STOPPED_VMS; do
    vm_running "$vmid" && continue
    working "Starting VM $vmid again..."
    if qm start "$vmid" >/dev/null 2>&1; then ok "VM $vmid started again"; else warn "Could not start VM $vmid."; fi
  done
}

# --- Modes -------------------------------------------------------------------
mode_status() {
  local gpu; choose_gpu || return 0; gpu="$CHOSEN_GPU"
  mapfile -t FUNCS < <(sibling_functions "$gpu")

  echo
  echo "  CPU vendor : $(cpu_vendor || echo unknown)"
  echo "  Boot method: $(boot_method_detect)"
  echo "  IOMMU      : $(iommu_active && echo "ACTIVE [ok]" || echo "NOT ACTIVE [err]")"
  echo "  NVIDIA GPU : ${gpu#0000:} ($(gpu_model_for_addr "$gpu"))"

  local f
  for f in "${FUNCS[@]}"; do
    local drv
    drv="$(driver_in_use "$f" || echo "none")"
    local marker=""
    [[ "$drv" == "vfio-pci" ]] && marker=" (ready for passthrough)"
    echo "    ${f#0000:} → driver: ${drv}${marker}"
  done

  # Show IOMMU group info
  if iommu_active; then
    local group_link="/sys/bus/pci/devices/${gpu}/iommu_group"
    if [[ -L "$group_link" ]]; then
      local gnum
      gnum="$(basename "$(readlink -f "$group_link")")"
      echo "  IOMMU group: $gnum"
    fi
  fi

  echo
  echo "  VM assignments:"
  local assigns
  # One line can hold every function of the card: show it once
  assigns="$(for f in "${FUNCS[@]}"; do find_vm_assignments_for_addr "$f"; done | awk '!seen[$0]++' || true)"
  if [[ -n "$assigns" ]]; then
    echo "$assigns" | awk '{vm=$1; $1=""; sub(/^ /,""); print "    VM " vm ": " $0}'
  else
    echo "    (not assigned to any VM)"
  fi

  # Show state file status
  echo
  if [[ -f "$STATE_FILE" ]]; then
    echo "  State file: $STATE_FILE (GPU passthrough has been set up before)"
  else
    echo "  State file: none (nothing configured yet)"
  fi
}

mode_snapshot() {
  local out="/root/gpu-preflight-${TS}.txt"
  local gpu; choose_gpu || return 0; gpu="$CHOSEN_GPU"
  mapfile -t FUNCS < <(sibling_functions "$gpu")

  {
    echo "===== GPU snapshot ====="
    echo "Version: $SCRIPT_VERSION"
    echo
    echo "===== DATE ====="; date
    echo; echo "===== KERNEL ====="; uname -r || true
    echo; echo "===== CPU ====="; lscpu | grep -iE 'Vendor ID|Model name' || true
    echo; echo "===== BOOT METHOD ====="; boot_method_detect
    echo; echo "===== KERNEL CMDLINE ====="; cat /proc/cmdline || true
    echo; echo "===== IOMMU GROUPS ====="
    if [[ -d /sys/kernel/iommu_groups ]]; then
      find /sys/kernel/iommu_groups -type l 2>/dev/null | sort -V || true
    else
      echo "(no IOMMU groups directory — IOMMU likely not active)"
    fi
    echo; echo "===== GPU ====="; echo "${gpu#0000:} ($(gpu_model_for_addr "$gpu"))"
    echo; echo "===== GPU FUNCS + DRIVER ====="
    for f in "${FUNCS[@]}"; do echo "${f#0000:} driver: $(driver_in_use "$f" || echo none)"; done
    echo; echo "===== GPU IOMMU GROUP ====="
    local glink="/sys/bus/pci/devices/${gpu}/iommu_group"
    if [[ -L "$glink" ]]; then
      ls "$(readlink -f "$glink")/devices/" 2>/dev/null || true
    else
      echo "(not available)"
    fi
    echo; echo "===== LOADED NVIDIA/VFIO MODULES ====="
    lsmod | grep -iE 'nvidia|nouveau|vfio' || echo "(none loaded)"
    echo; echo "===== SCRIPT MODPROBE FILES ====="
    for f in "$MODPROBE_VFIO" "$MODPROBE_BL_NOUVEAU" "$MODPROBE_BL_NVIDIA"; do
      [[ -f "$f" ]] && { echo "--- $f ---"; cat "$f"; } || echo "(missing) $f"
    done
    echo; echo "===== /etc/modules ====="; cat /etc/modules 2>/dev/null || true
    echo; echo "===== VM hostpci lines ====="
    local found=0
    for vm in $(list_vms); do
      local lines
      lines="$(qm config "$vm" 2>/dev/null | grep -E '^hostpci[0-9]+:' || true)"
      if [[ -n "$lines" ]]; then
        echo "VMID $vm:"
        echo "$lines"
        found=1
      fi
    done
    [[ $found -eq 0 ]] && echo "(no VMs have hostpci entries)"
    echo; echo "===== STATE FILE ====="
    [[ -f "$STATE_FILE" ]] && cat "$STATE_FILE" || echo "(no state file)"
  } >"$out" 2>&1

  say "Saved snapshot to: $out"
  info "Share this file to get help with troubleshooting."
}

mode_enable() {
  local gpu; choose_gpu || return 0; gpu="$CHOSEN_GPU"
  mapfile -t FUNCS < <(sibling_functions "$gpu")

  echo
  say "NVIDIA GPU: ${gpu#0000:} ($(gpu_model_for_addr "$gpu"))"
  info "Functions: ${FUNCS[*]}"

  if host_has_nvidia_modules_loaded; then
    echo
    err "Host currently has NVIDIA or nouveau kernel modules loaded."
    err "This means the host is using the GPU. Passthrough requires the"
    err "host to NOT use the GPU."
    echo
    info "On a new Proxmox install without NVIDIA drivers on the host,"
    info "try rebooting first. If the modules are still loaded after that,"
    info "the host NVIDIA driver package may need to be removed."
    die "Cannot proceed while host NVIDIA/nouveau modules are loaded."
  fi

  # Pre-flight summary
  echo
  info "This will make the following changes:"
  cont "1. Add IOMMU kernel flags (if missing)"
  cont "2. Add VFIO modules to /etc/modules (if missing)"
  cont "3. Create modprobe configs to bind GPU to vfio-pci"
  cont "4. Blacklist nvidia/nouveau drivers on host"
  cont "5. Rebuild initramfs"
  echo
  if ! prompt_yn "Proceed?"; then
    cancelled "No changes made"
    return 0
  fi

  ensure_state; load_state
  GPU_PCI_FUNCS="${FUNCS[*]}"
  write_state || die "Could not write $STATE_FILE. Nothing was changed."

  local changes=0

  enable_iommu_kernel_flags_if_missing
  [[ "$FLAGS_CHANGED" == "1" ]] && changes=1

  if ! iommu_active; then
    warn "IOMMU is not active yet."
    if [[ "$FLAGS_CHANGED" == "1" ]]; then
      warn "Reboot required to activate IOMMU after adding kernel flags."
      echo
      info "After reboot, run this script again and choose Enable."
      exit 0
    fi
    local t
    for t in $(iommu_flag_tokens_for_cpu); do
      cmdline_has_token "$(cat /proc/cmdline)" "$t" && continue
      # An earlier run may have ended before the boot entries got the flags
      refresh_boot_entries "$BOOT_METHOD" || die "IOMMU is not active."
      err "The kernel flags are set, but this start did not use them ($t)."
      info "Reboot and choose Enable again. If this stays, the host starts"
      info "from another boot loader than the one that got the flags."
      die "IOMMU is not active."
    done
    echo
    err "IOMMU is not active and no kernel flags were missing."
    err "This usually means VT-d (Intel) or AMD-Vi is disabled in BIOS."
    echo
    info "Steps to fix:"
    cont "1. Reboot into BIOS/UEFI setup"
    cont "2. Enable VT-d (Intel) or IOMMU/AMD-Vi (AMD)"
    cont "3. Save and reboot"
    cont "4. Run this again and choose Enable"
    die "IOMMU is not active."
  fi
  say "IOMMU is active"

  # Check IOMMU group isolation
  check_iommu_group_isolation "$gpu"
  (( ! _CANCELLED )) || return 0

  local mod_changed
  mod_changed="$(ensure_vfio_modules_boot)"
  [[ "$mod_changed" == "1" ]] && changes=1

  write_vfio_and_blacklist_files "${FUNCS[@]}"
  [[ "$VFIO_FILES_CHANGED" == "1" ]] && changes=1

  update-initramfs -u 2>&1 | cont
  say "initramfs updated"

  echo
  if [[ $changes -eq 1 ]]; then
    warn "REBOOT REQUIRED to complete GPU setup"
    echo
    info "After reboot, run this script again and choose Bind."
  else
    say "Host is already configured for GPU passthrough."
    say "No reboot required. Next: Bind."
  fi
}

mode_bind() {
  local target_vmid="${1:-}"

  if ! iommu_active; then
    die "IOMMU is not active. Choose Enable (and reboot if instructed)."
  fi

  local gpu; choose_gpu || return 0; gpu="$CHOSEN_GPU"
  mapfile -t FUNCS < <(sibling_functions "$gpu")

  echo

  # Verify GPU functions are bound to vfio-pci
  local all_vfio=1
  local f
  for f in "${FUNCS[@]}"; do
    local drv
    drv="$(driver_in_use "$f" || echo "none")"
    if [[ "$drv" != "vfio-pci" ]]; then
      all_vfio=0
      warn "${f#0000:} is bound to '$drv' instead of 'vfio-pci'."
    fi
  done
  if [[ $all_vfio -eq 0 ]]; then
    echo
    warn "Not all GPU functions are bound to vfio-pci."
    info "Likely cause: Enable was not run, or no reboot followed it."
    info "Try: Enable, reboot, then Bind"
    if ! prompt_yn "Continue anyway (advanced users only)?"; then
      declined "Aborted. Choose Enable first."
      return 0
    fi
  else
    say "All GPU functions bound to vfio-pci."
  fi

  # FIX: filter empty entries from REF_VMS
  local raw_vms=()
  mapfile -t raw_vms < <(
    for f in "${FUNCS[@]}"; do
      find_vm_assignments_for_addr "$f" | awk '{print $1}'
    done | sort -u
  )
  local REF_VMS=()
  local v
  for v in "${raw_vms[@]}"; do
    [[ -n "$v" ]] && REF_VMS+=("$v")
  done

  if [[ ${#REF_VMS[@]} -gt 0 ]]; then
    say "GPU is currently assigned to VM(s): ${REF_VMS[*]}"
  else
    info "GPU is not currently assigned to any VM."
  fi

  local target
  if [[ -n "$target_vmid" ]]; then
    # Non-interactive: VMID passed as argument
    if [[ "$target_vmid" == "free" || "$target_vmid" == "FREE" ]]; then
      target="__FREE__"
    else
      vm_exists "$target_vmid" || die "VM $target_vmid does not exist."
      target="$target_vmid"
    fi
    info "Target: ${target//__FREE__/Free GPU (unbind)}"
  else
    prompt_vmid_menu "What should happen with the GPU?"; target="$TARGET"
  fi

  if [[ "$target" == "__EXIT__" ]]; then
    say "No changes made."
    return 0
  fi

  # Writing the lines again would drop their options (romfile, x-vga)
  local target_has=0
  if [[ "$target" != "__FREE__" ]] && vm_has_gpu "$target" "${FUNCS[@]}"; then
    target_has=1
    say "VM $target already has the GPU; its GPU settings stay as they are."
  fi

  # Collect all VMs that need to be stopped before we can proceed
  local vms_to_stop=()
  local vms_were_running=()  # track which VMs to restart after changes
  local vmid

  # Running VMs that currently reference the GPU
  for vmid in "${REF_VMS[@]}"; do
    [[ $target_has -eq 1 && "$vmid" == "$target" ]] && continue
    vm_running "$vmid" && vms_to_stop+=("$vmid")
  done

  # Target VM (if assigning, not freeing) may also be running
  if [[ "$target" != "__FREE__" && $target_has -eq 0 ]]; then
    if vm_running "$target"; then
      # Avoid duplicates
      local already=0
      for vmid in "${vms_to_stop[@]+"${vms_to_stop[@]}"}"; do
        [[ "$vmid" == "$target" ]] && already=1
      done
      [[ $already -eq 0 ]] && vms_to_stop+=("$target")
    fi
  fi

  # If any VMs need stopping, offer to do it
  if [[ ${#vms_to_stop[@]} -gt 0 ]]; then
    echo
    warn "The following VM(s) must be stopped first: ${vms_to_stop[*]}"
    info "PCI passthrough changes need a full VM stop+start, not a guest reboot."
    info "VMs will be automatically restarted after changes are applied."
    echo
    if prompt_yn "Stop VM(s) ${vms_to_stop[*]}, apply changes, and restart?"; then
      STOPPED_VMS=""
      trap restart_stopped_vms EXIT
      for vmid in "${vms_to_stop[@]}"; do
        stop_vm_with_wait "$vmid" || die "Could not stop VM $vmid. Please stop it manually and try again."
        vms_were_running+=("$vmid")
        STOPPED_VMS+=" $vmid"
      done
    else
      declined "Cannot proceed while VM(s) are running. Stop them manually and try again."
      return 0
    fi
  fi

  # ---- FREE path ----
  if [[ "$target" == "__FREE__" ]]; then
    if [[ ${#REF_VMS[@]} -eq 0 ]]; then
      say "GPU is already free (not assigned to any VM)."
      return 0
    fi
    for vmid in "${REF_VMS[@]}"; do
      remove_from_vm_if_present "$vmid" "${FUNCS[@]}"
    done
    say "GPU freed (no VM references remain)."

    # Restart VMs that were running (they'll now run without the GPU)
    if [[ ${#vms_were_running[@]} -gt 0 ]]; then
      for vmid in "${vms_were_running[@]}"; do
        start_vm_with_wait "$vmid" || warn "Could not restart VM $vmid. Start it manually: qm start $vmid"
      done
    fi
    trap - EXIT
    return 0
  fi

  # ---- ASSIGN path ----

  # Switch: remove from other VMs, then add to target
  for vmid in "${REF_VMS[@]}"; do
    [[ "$vmid" == "$target" ]] && continue
    remove_from_vm_if_present "$vmid" "${FUNCS[@]}"
  done
  if [[ $target_has -eq 0 ]]; then
    # Avoid duplicates in target
    remove_from_vm_if_present "$target" "${FUNCS[@]}" || true
    add_funcs_to_vm "$target" "${FUNCS[@]}"

    echo
    say "GPU bound to VM $target successfully!"
    echo
  fi

  # Restart VMs that were running
  # Target VM always gets restarted (it now has the GPU)
  # Other VMs that were running get restarted too (without GPU)

  # Start target VM
  local target_was_running=0
  for vmid in "${vms_were_running[@]+"${vms_were_running[@]}"}"; do
    [[ "$vmid" == "$target" ]] && target_was_running=1
  done

  if [[ $target_was_running -eq 1 ]]; then
    start_vm_with_wait "$target" || warn "Could not start VM $target. Start it manually: qm start $target"
  elif ! vm_running "$target"; then
    info "GPU passthrough needs the VM started from Proxmox, not from the guest."
    echo
    if prompt_yn "Start VM $target now?"; then
      start_vm_with_wait "$target" || warn "Could not start VM $target. Start it manually: qm start $target"
    else
      echo
      info "When ready, start the VM with:"
      cont "qm start $target"
      cont "(or use the Proxmox web UI)"
    fi
  fi

  # Restart other VMs that were running (without GPU)
  for vmid in "${vms_were_running[@]+"${vms_were_running[@]}"}"; do
    [[ "$vmid" == "$target" ]] && continue
    start_vm_with_wait "$vmid" || warn "Could not restart VM $vmid. Start it manually: qm start $vmid"
  done

  trap - EXIT

  echo
  info "Once the VM is running, install NVIDIA drivers inside the VM."
}

mode_revert() {
  ensure_state
  load_state

  echo
  warn "This will undo ONLY what this tool added:"
  cont "• Remove script VFIO binding + blacklists"
  cont "• Remove VFIO boot module lines that this tool added"
  cont "• Remove IOMMU kernel flags that this tool added (if any)"
  cont "• Rebuild initramfs"
  echo

  if ! prompt_yn "Proceed with revert?"; then
    cancelled "No changes made"
    return 0
  fi

  # Optional: remove GPU from VMs
  local from_vms=0
  if prompt_yn "Also remove GPU from all VMs (hostpci entries)?"; then from_vms=1; fi
  if (( _BACK )); then cancelled "No changes made"; return 0; fi
  if (( from_vms )); then
    if [[ -n "$(detect_nvidia_gpu_addrs)" ]]; then
      choose_gpu || { cancelled; return 0; }
      mapfile -t FUNCS < <(sibling_functions "$CHOSEN_GPU")
    else
      # The card was taken out: use the address Enable saved, unless another device sits there now
      read -r -a FUNCS <<<"${GPU_PCI_FUNCS:-}"
      local slot="${FUNCS[0]:-}"; slot="${slot#0000:}"
      if [[ -z "$slot" || -n "$(lspci -s "${slot%.*}")" ]]; then
        FUNCS=()
        warn "No NVIDIA GPU found; the VMs were left as they are."
      fi
    fi

    # FIX: filter empties
    local raw_vms=()
    mapfile -t raw_vms < <(
      for f in "${FUNCS[@]}"; do
        find_vm_assignments_for_addr "$f" | awk '{print $1}'
      done | sort -u
    )
    local REF_VMS=()
    local v
    for v in "${raw_vms[@]}"; do
      [[ -n "$v" ]] && REF_VMS+=("$v")
    done

    local vmid
    local vms_to_stop=()
    for vmid in "${REF_VMS[@]}"; do
      vm_running "$vmid" && vms_to_stop+=("$vmid")
    done
    if [[ ${#vms_to_stop[@]} -gt 0 ]]; then
      warn "Running VM(s) reference the GPU: ${vms_to_stop[*]}"
      if prompt_yn "Stop them now to proceed?"; then
        for vmid in "${vms_to_stop[@]}"; do
          stop_vm_with_wait "$vmid" || die "Could not stop VM $vmid. Stop it manually and try again."
        done
      else
        declined "Cannot remove GPU from running VMs. Stop them manually and try again."
        return 0
      fi
    fi
    for vmid in "${REF_VMS[@]}"; do
      remove_from_vm_if_present "$vmid" "${FUNCS[@]}"
    done
    [[ ${#REF_VMS[@]} -gt 0 ]] && say "GPU removed from VMs."
  fi

  remove_vfio_and_blacklist_files
  say "Removed script VFIO binding + blacklists"

  remove_vfio_module_lines_we_added || warn "Could not clean up /etc/modules."
  remove_iommu_kernel_flags_we_added || warn "Kernel flags not removed. Fix the error above and choose Revert again."

  update-initramfs -u 2>&1 | cont
  say "initramfs updated"

  echo
  warn "REBOOT RECOMMENDED"
  info "Reboot to fully return to default host behavior."

  # Clear state dir if nothing left to track
  load_state
  if [[ -z "${IOMMU_FLAGS_ADDED:-}" && -z "${VFIO_MODULE_LINES_ADDED:-}" ]]; then
    rm -f "$STATE_FILE" || true
    rmdir "$STATE_DIR" 2>/dev/null || true
    say "State cleared."
  else
    warn "State retained (some tracked items remain)."
  fi
}

# --- Interactive menu --------------------------------------------------------
interactive_menu() {
  if is_pve_host; then
    while true; do
      banner "GPU setup"
      info "Proxmox host"
      menu "Status" "Enable" "Bind" "Snapshot" "Revert" "Back"
      case "$CHOICE" in
        Status)   mode_status ;;
        Enable)   mode_enable ;;
        Bind)     mode_bind ;;
        Snapshot) mode_snapshot ;;
        Revert)   mode_revert ;;
        Back)     menu_leave ;;  # caller shows its menu again
      esac
      (( ! _MENU_PENDING )) || menu_pause  # a result after a picker, which has a title of its own
    done
  else
    while true; do
      banner "GPU setup"
      info "VM"
      menu "Install" "Update" "Uninstall" "Back"
      case "$CHOICE" in
        Install)   mode_driver_install ;;
        Update)    mode_driver_update ;;
        Uninstall) mode_driver_uninstall ;;
        Back)      menu_leave ;;
      esac
    done
  fi
}

# =============================================================================
# Driver functions (run on VM only)
# =============================================================================

# --- Driver profile + verification helpers -----------------------------------
# GPU_PROFILE selects the driver stack:
#   compute — nvidia-headless + nvidia-utils (CUDA/Docker only, no GL/Vulkan)
#   desktop — full nvidia-driver + libnvidia-gl + Vulkan loader (graphics apps)
resolve_gpu_profile() {
  # Explicit override (env var or --desktop/--compute flag) always wins.
  if [[ -n "${GPU_PROFILE:-}" ]]; then
    case "$GPU_PROFILE" in
      compute|desktop) return 0 ;;
      *) die "Invalid GPU_PROFILE='${GPU_PROFILE}' (expected 'compute' or 'desktop')." ;;
    esac
  fi

  # Auto-detect: desktop if a graphical stack is present, otherwise compute.
  if dpkg -s xserver-xorg-core &>/dev/null \
     || [[ -n "${XDG_SESSION_TYPE:-}" ]] \
     || [[ -x /usr/bin/Xorg ]]; then
    GPU_PROFILE="desktop"
  else
    GPU_PROFILE="compute"
  fi
}

# Guard against NVIDIA branches whose libnvidia-glcore references glibc malloc
# hooks (__malloc_hook etc.) removed in glibc 2.36. Such a library cannot be
# dlopen'd, so Vulkan/GL silently fall back to CPU (llvmpipe). Desktop only —
# the compute stack never loads libnvidia-glcore.
check_glibc_compat() {
  local glcore glibc_ver
  glcore=$(ls /usr/lib/x86_64-linux-gnu/libnvidia-glcore.so.* 2>/dev/null | head -1) || return 0
  [[ -n "$glcore" ]] || return 0
  glibc_ver=$(ldd --version 2>/dev/null | head -1 | grep -oP '\d+\.\d+$' || true)
  [[ -n "$glibc_ver" ]] || return 0
  # Not nm | grep -q: grep stops at the match, nm then fails on the closed pipe and pipefail hides the hit
  if grep -q '__malloc_hook' <<<"$(nm -D "$glcore" 2>/dev/null)"; then
    if [[ "$(printf '%s\n2.36\n' "$glibc_ver" | sort -V | head -1)" == "2.36" ]]; then
      # Too old for this system's glibc. The self-healing installer handles the
      # fix automatically (newer branch / PPA escalation); no user action needed.
      info "Branch ${BRANCH:-current} needs newer libraries (glibc ${glibc_ver})."
      return 1
    fi
  fi
  return 0
}

# Real verification of the installed stack for the active profile. Returns 0
# only when the profile's graphics/compute path is actually usable.
verify_gpu_stack() {
  nvidia-smi &>/dev/null || return 1

  if [[ "${GPU_PROFILE:-}" == "desktop" ]]; then
    # Vulkan ICD manifest must be present.
    [[ -f /usr/share/vulkan/icd.d/nvidia_icd.json ]] || return 1

    # vulkaninfo must enumerate at least one real (non-CPU) device. Its benign
    # headless errors (DISPLAY not set, XDG_RUNTIME_DIR, display-KHR probes) go
    # to stderr and are irrelevant — grep only for enumerated deviceName lines.
    local devices
    devices=$(vulkaninfo --summary 2>/dev/null | grep -oP 'deviceName\s+=\s+\K.*' || true)
    echo "$devices" | grep -viE 'llvmpipe|lavapipe' | grep . >/dev/null || return 1

    # glibc symbol compatibility (silent CPU fallback otherwise).
    check_glibc_compat || return 1
  fi
  return 0
}

# --- Self-healing driver install engine --------------------------------------
# The script is meant to run unattended on machines whose owner is not expected
# to know anything about driver branches, glibc, or apt. Everything below picks
# a working driver automatically and repairs itself; it never asks the user to
# run a command or set an environment variable.

# Packages for a profile+branch. Echoes a space-separated list.
profile_packages() {
  local profile="$1" n="$2"
  if [[ "$profile" == "desktop" ]]; then
    echo "nvidia-driver-${n} libnvidia-gl-${n} libvulkan1 vulkan-tools"
  else
    echo "nvidia-headless-${n} nvidia-utils-${n}"
  fi
}

# Candidate branch numbers for a profile, newest first. Desktop needs a plain
# (non-server) nvidia-driver-N package; compute can use any branch number. Prints nothing when there is none.
list_candidate_branches() {
  local profile="$1" list
  list=$(ubuntu-drivers list 2>/dev/null || true)
  if [[ "$profile" == "desktop" ]]; then
    echo "$list" | grep -v -- '-server' | grep -oP 'nvidia-driver-\K[0-9]+' | sort -rn | awk '!seen[$0]++' || true
  else
    echo "$list" | grep -oP 'nvidia-driver-\K[0-9]+' | sort -rn | awk '!seen[$0]++' || true
  fi
}

# Which profile is currently installed (desktop|compute|""). Desktop wins if
# both somehow appear, since it is the superset.
detect_installed_profile() {
  local pkgs
  pkgs=$(dpkg -l 2>/dev/null | awk '/^ii/ {print $2}' || true)
  if echo "$pkgs" | grep -E '^nvidia-driver-[0-9]+$' >/dev/null; then
    echo "desktop"
  elif echo "$pkgs" | grep -E '^nvidia-headless-[0-9]+' >/dev/null; then
    echo "compute"
  else
    echo ""
  fi
}

# Highest installed branch number (from nvidia-driver-N / nvidia-headless-N).
detect_installed_branch() {
  dpkg -l 2>/dev/null \
    | awk '/^ii/ {print $2}' \
    | grep -oP '^nvidia-(driver|headless)-\K[0-9]+' \
    | sort -rn | head -1 || true
}

# Enable the graphics-drivers PPA (source of newer branches) and refresh.
enable_graphics_ppa() {
  apt_install_if_missing add-apt-repository software-properties-common 2>/dev/null || true
  add-apt-repository -y ppa:graphics-drivers/ppa > /dev/null 2>&1 \
    || warn "Could not add the graphics-drivers PPA; using the existing sources."
  apt-get update -qq 2>/dev/null || true
}

# Purge every NVIDIA driver/userspace package (not the container toolkit or its
# libnvidia-container libraries: Docker needs them for every GPU container) and
# refresh the linker cache. Used for cross-branch switches and fallback cleanup.
purge_nvidia_packages() {
  local pkgs
  pkgs=$(dpkg -l 2>/dev/null | awk '/^ii/ && $2 ~ /^(nvidia-|libnvidia-)/ && $2 !~ /^(lib)?nvidia-container/ {print $2}' || true)
  [[ -n "$pkgs" ]] || return 0
  # shellcheck disable=SC2086
  apt-get purge -y -qq $pkgs > /dev/null 2>&1 || true
  [[ "${1:-}" == "keep-deps" ]] || apt-get autoremove -y -qq > /dev/null 2>&1 || true
  ldconfig 2>/dev/null || true
}

# Download one profile+branch without installing it: nothing on the machine changes, so a
# failure here (no network, disk full, no such package) leaves the present driver working.
download_branch() {
  local pkgs
  read -r -a pkgs <<<"$(profile_packages "$1" "$2")"
  apt-get install -y -qq --download-only "${pkgs[@]}" > /dev/null 2>&1
}

# True when apt knows this branch but cannot fit it beside the NVIDIA packages already here (other versions of them).
branch_is_blocked() {
  local pkgs
  read -r -a pkgs <<<"$(profile_packages "$1" "$2")"
  ! apt-get install -s "${pkgs[@]}" > /dev/null 2>&1 && apt-cache show "${pkgs[0]}" > /dev/null 2>&1
}

# Attempt to install one profile+branch. Returns apt's success/failure.
try_install_branch() {
  local profile="$1" n="$2" pkgs
  read -r -a pkgs <<<"$(profile_packages "$profile" "$n")"
  apt-get install -y -qq "${pkgs[@]}" > /dev/null 2>&1
}

# Core self-healing loop. On success sets globals BRANCH and DRIVER_PKG and
# returns 0. Tries newest→oldest, drops branches that won't install or are too
# old for this system's glibc, and escalates to the graphics-drivers PPA once
# if nothing in the current sources works. Only dies if truly nothing works.
# Unattended upgrades would replace the driver libraries while the old kernel module stays
# loaded ("Driver/library version mismatch") until the next reboot. Driver updates come from this script.
hold_driver_auto_updates() {
  local f=/etc/apt/apt.conf.d/51nvidia-no-auto-upgrade
  local want='Unattended-Upgrade::Package-Blacklist { "nvidia-"; "libnvidia-"; "xserver-xorg-video-nvidia-"; };'
  [[ -f "$f" && "$(cat "$f")" == "$want" ]] && return 0
  echo "$want" > "$f"
  say "Automatic updates no longer replace the NVIDIA driver (re-run this script to update it)."
}

install_driver_selfhealing() {
  local profile="$GPU_PROFILE"
  local ppa_tried=0 n exhausted_reason candidates

  while :; do
    exhausted_reason="apt"
    if [[ -n "${NVIDIA_DRIVER_VERSION:-}" ]]; then
      candidates="${NVIDIA_DRIVER_VERSION}"
    else
      candidates="$(list_candidate_branches "$profile")"
    fi

    for n in $candidates; do
      BRANCH="$n"
      working "Trying NVIDIA driver branch ${n} (${profile} profile)..."
      # Only for packages that block it, not a failed download. No working driver is lost: this runs when the
      # present one failed its check.
      if branch_is_blocked "$profile" "$n"; then
        warn "Other NVIDIA packages are in the way"
        working "Removing them..."
        purge_nvidia_packages
        working "Trying NVIDIA driver branch ${n} (${profile} profile)..."
      fi
      if ! download_branch "$profile" "$n"; then
        warn "Branch ${n} could not be downloaded."
        continue
      fi
      if ! try_install_branch "$profile" "$n"; then
        warn "Branch ${n} did not install cleanly — trying an older branch."
        purge_nvidia_packages
        continue
      fi
      # Desktop: reject a branch too old for this system's glibc. Older branches
      # are only worse, so stop iterating and escalate to a newer source.
      if [[ "$profile" == "desktop" ]] && ! check_glibc_compat; then
        warn "Branch ${n} is too old for this system — looking for a newer one."
        purge_nvidia_packages
        exhausted_reason="glibc"
        break
      fi
      if [[ "$profile" == "desktop" ]]; then
        DRIVER_PKG="nvidia-driver-${n}"
      else
        DRIVER_PKG="nvidia-headless-${n}"
      fi
      return 0
    done

    # Current sources exhausted. Escalate to the PPA once for newer branches.
    if [[ $ppa_tried -eq 0 && -z "${NVIDIA_DRIVER_VERSION:-}" ]]; then
      working "Adding the graphics-drivers PPA..."
      enable_graphics_ppa
      ppa_tried=1
      continue
    fi

    if [[ "$exhausted_reason" == "glibc" ]]; then
      die "No NVIDIA driver new enough for this Ubuntu version is available. This GPU may not be supported here yet."
    fi
    die "Could not install a working NVIDIA driver from any available source. This GPU may not be supported on this Ubuntu version yet."
  done
}

# Offer to reboot so the flow completes itself. Interactive: ask (default yes).
# Non-interactive: leave it to the caller/orchestrator (exit-code 10 contract).
maybe_offer_reboot() {
  echo ""
  if [[ "$NONINTERACTIVE" == "1" ]]; then
    info "A reboot is required to finish; the caller handles it (exit code 10)."
    return 0
  fi
  if prompt_yn "Reboot now to finish? (recommended)" y; then
    info "Rebooting"
    if has_cmd systemctl; then systemctl reboot; else reboot; fi
  else
    info "No problem — please reboot when convenient to finish."
  fi
}

install_binutils() {
  apt-get install -y -qq binutils > /dev/null 2>&1 \
    || warn "binutils did not install; skipping the driver library check."
}

mode_driver_install() {
  need_vm GPU

  banner "NVIDIA GPU Driver — Install"
  echo ""

  # Resolve driver profile (compute vs desktop) and announce it.
  resolve_gpu_profile
  info "Driver profile: ${GPU_PROFILE}"

  # Check for NVIDIA GPU
  working "Checking for NVIDIA GPU..."
  if ! lspci | grep -i nvidia >/dev/null; then
    say "No NVIDIA GPU present — skipping NVIDIA driver."
    return 0
  fi
  local GPU_MODEL
  GPU_MODEL=$(lspci | grep -i nvidia | head -1 | sed 's/.*: //')
  say "Found: ${GPU_MODEL}"

  # Install prerequisites
  export DEBIAN_FRONTEND=noninteractive
  steps 0 /var/log/pve-gpu.log
  step "Updating package lists" apt-get update -qq
  step "Installing prerequisites" apt-get install -y -qq ubuntu-drivers-common curl gnupg2 ca-certificates
  # binutils provides 'nm', used by the glibc compatibility guard (desktop only).
  if [[ "${GPU_PROFILE}" == "desktop" ]]; then install_binutils; fi

  # Install NVIDIA driver
  local NEEDS_REBOOT=false
  local CURRENT_DRIVER=""
  local DRIVER_PKG=""
  local BRANCH=""

  # "Already installed" fast-path: only skip when nvidia-smi works AND the
  # profile's real verification passes. A working nvidia-smi with a broken
  # graphics stack (the original bug) now falls through and repairs.
  if has_cmd nvidia-smi && nvidia-smi &>/dev/null && verify_gpu_stack; then
    CURRENT_DRIVER=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1 || true)
    say "NVIDIA driver already installed and verified (version: ${CURRENT_DRIVER}, profile: ${GPU_PROFILE}). Skipping driver install."
  else
    if has_cmd nvidia-smi && nvidia-smi &>/dev/null; then
      warn "nvidia-smi works, but the ${GPU_PROFILE} stack failed — repairing."
    fi
    working "Installing NVIDIA driver (${GPU_PROFILE} profile)..."
    apt-get update -qq

    # Self-healing selection + install: picks the newest branch that actually
    # installs and is glibc-compatible, escalating to the graphics-drivers PPA
    # on its own if needed. Sets BRANCH and DRIVER_PKG, or dies with a plain
    # message only if no source has a working driver.
    install_driver_selfhealing
    say "NVIDIA driver installed (${DRIVER_PKG})."
    NEEDS_REBOOT=true
  fi

  hold_driver_auto_updates

  # Docker integration (optional)
  local HAS_DOCKER=false
  local HAS_CONTAINER_TK=false

  if has_cmd docker && dpkg -s nvidia-container-toolkit &>/dev/null \
     && docker info --format '{{json .Runtimes}}' 2>/dev/null | grep nvidia >/dev/null; then
    # Already set up: reinstalling would restart Docker and every container
    HAS_DOCKER=true
    HAS_CONTAINER_TK=true
    say "NVIDIA Container Toolkit already set up for Docker. Skipping."
  elif has_cmd docker; then
    HAS_DOCKER=true
    working "Adding the Container Toolkit repository..."

    curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey \
      | gpg --yes --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg 2>/dev/null

    # Checked before it is saved: an error page in this folder breaks every later apt-get update
    local tk_list
    tk_list=$(curl -fsL https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list \
      | sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' || true)
    grep -q '^deb ' <<<"$tk_list" && [[ "$tk_list" != *"<"* ]] \
      || die "Could not download the NVIDIA Container Toolkit source list."
    echo "$tk_list" > /etc/apt/sources.list.d/nvidia-container-toolkit.list

    apt-get update -qq
    steps 0 /var/log/pve-gpu.log
    step "Installing NVIDIA Container Toolkit" apt-get install -y -qq nvidia-container-toolkit

    working "Configuring Docker to use NVIDIA runtime..."
    nvidia-ctk runtime configure --runtime=docker > /dev/null 2>&1
    say "Docker NVIDIA runtime configured."

    working "Restarting Docker..."
    systemctl restart docker
    say "Docker restarted."
    HAS_CONTAINER_TK=true

    # Restart Kasm agent if it happens to be running
    if docker ps --format '{{.Names}}' | grep kasm_agent >/dev/null; then
      working "Restarting the Kasm agent..."
      docker restart kasm_agent > /dev/null 2>&1
      say "Kasm agent restarted."
    fi
  else
    info "Docker not found. Skipping container toolkit setup."
    info "If Docker is installed later, re-run this script to add GPU support."
  fi

  # Summary
  banner "Install Complete"
  echo ""
  cont "GPU             ${GPU_MODEL}"
  if [[ "${NEEDS_REBOOT}" == "true" ]]; then
    cont "Driver          ${DRIVER_PKG} (REBOOT REQUIRED)"
  else
    cont "Driver          ${CURRENT_DRIVER:-installed}"
  fi
  if [[ "${HAS_CONTAINER_TK}" == "true" ]]; then
    cont "Container TK    installed"
    cont "Docker runtime  nvidia"
  else
    cont "Container TK    skipped (no Docker)"
  fi

  if [[ "${NEEDS_REBOOT}" == "true" ]]; then
    echo ""
    cont "REBOOT REQUIRED to load the NVIDIA kernel module."
    cont "After reboot, verify with: nvidia-smi"
  else
    echo ""
    cont "Verify with: nvidia-smi"
    if [[ "${HAS_DOCKER}" == "true" ]]; then
      cont "Test Docker GPU access with:"
      cont --whole "  docker run --rm --gpus all nvidia/cuda:12.8.0-base-ubuntu24.04 nvidia-smi"
    fi
  fi
  echo ""

  # Post-install verification. The kernel module is not loaded until reboot, so
  # skip verification (with a note) when a reboot is pending.
  if [[ "${NEEDS_REBOOT}" == "true" ]]; then
    info "Skipping stack verification until reboot (kernel module not yet loaded)."
    maybe_offer_reboot
  else
    working "Verifying ${GPU_PROFILE} GPU stack..."
    if verify_gpu_stack; then
      say "GPU stack verified (${GPU_PROFILE})."
    else
      die "GPU stack verification failed for the ${GPU_PROFILE} profile. See warnings above."
    fi
  fi

  # Exit-code contract for orchestrators (e.g. setup-vm.sh):
  #   0  = driver present/loaded, no reboot needed
  #   10 = driver freshly installed, REBOOT REQUIRED to load the kernel module
  # Any other non-zero is a genuine failure (die ...). This lets callers tell
  # "success, pending reboot" apart from "install broke" without re-probing.
  [[ "${NEEDS_REBOOT}" == "true" ]] && exit 10
  return 0
}

mode_driver_update() {
  need_vm GPU

  banner "NVIDIA GPU Driver — Update"
  echo ""

  working "Checking for NVIDIA GPU..."
  if ! lspci | grep -i nvidia >/dev/null; then
    say "No NVIDIA GPU present — nothing to update."
    return 0
  fi
  local GPU_MODEL
  GPU_MODEL=$(lspci | grep -i nvidia | head -1 | sed 's/.*: //')
  say "Found: ${GPU_MODEL}"

  # Nothing installed yet → a fresh install is the right action, not an update.
  local cur_profile
  cur_profile="$(detect_installed_profile)"
  if [[ -z "$cur_profile" ]] || ! has_cmd nvidia-smi; then
    info "No NVIDIA driver installed yet — running a fresh install instead."
    mode_driver_install
    return
  fi

  GPU_PROFILE="$cur_profile"
  info "Installed profile: ${GPU_PROFILE}"

  export DEBIAN_FRONTEND=noninteractive
  working "Refreshing package lists..."
  apt-get update -qq
  if [[ "$GPU_PROFILE" == "desktop" ]]; then install_binutils; fi

  local cur_branch cur_ver newest
  cur_branch="$(detect_installed_branch)"
  if ! cur_ver="$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null)"; then
    warn "The installed driver does not work. Repairing it..."
    mode_driver_install
    return
  fi
  cur_ver="${cur_ver%%$'\n'*}"
  if [[ -z "$cur_branch" ]]; then
    info "Could not determine the installed branch — reinstalling."
    mode_driver_install
    return
  fi
  info "Installed: branch ${cur_branch} (driver ${cur_ver:-unknown})"

  newest="$(list_candidate_branches "$GPU_PROFILE" | head -1)"

  local NEEDS_REBOOT=false
  local DRIVER_PKG=""
  local BRANCH=""

  if [[ -n "$newest" && "$newest" -gt "$cur_branch" ]]; then
    # A newer branch exists → clean cross-branch switch (purge old, install new).
    info "Newer driver branch: ${newest} (now ${cur_branch})"
    local n found=""
    for n in ${NVIDIA_DRIVER_VERSION:-$(list_candidate_branches "$GPU_PROFILE")}; do
      [[ -n "${NVIDIA_DRIVER_VERSION:-}" || "$n" -gt "$cur_branch" ]] || break
      working "Downloading branch ${n}..."
      if download_branch "$GPU_PROFILE" "$n"; then found="$n"; break; fi
      warn "Branch ${n} could not be downloaded."
    done
    [[ -n "$found" ]] || die "Could not download a newer driver. The present driver stays."
    working "Removing branch ${cur_branch}..."
    purge_nvidia_packages keep-deps  # the download left out what is installed now
    install_driver_selfhealing
    say "Updated to ${DRIVER_PKG}."
    NEEDS_REBOOT=true
  else
    # Already on the newest branch → look for an in-branch point-release update.
    working "Checking branch ${cur_branch} for updates..."
    local pkgs
    read -r -a pkgs <<<"$(profile_packages "$GPU_PROFILE" "$cur_branch")"
    if apt-get -s install --only-upgrade "${pkgs[@]}" 2>/dev/null | grep -E '^Inst ' >/dev/null; then
      working "Applying point-release update for branch ${cur_branch}..."
      apt-get install -y -qq --only-upgrade "${pkgs[@]}" > /dev/null 2>&1 \
        || die "Point-release update failed."
      if [[ "$GPU_PROFILE" == "desktop" ]]; then
        BRANCH="$cur_branch"
        check_glibc_compat || die "The updated driver is not compatible with this system's libraries."
      fi
      DRIVER_PKG="$(profile_packages "$GPU_PROFILE" "$cur_branch" | awk '{print $1}')"
      say "NVIDIA driver updated within branch ${cur_branch}."
      NEEDS_REBOOT=true
    else
      say "NVIDIA driver is already up to date (branch ${cur_branch}, driver ${cur_ver:-unknown})."
      return 0
    fi
  fi

  banner "Update Complete"
  echo ""
  cont "GPU             ${GPU_MODEL}"
  cont "Driver          ${DRIVER_PKG} (REBOOT REQUIRED)"
  echo ""
  cont "REBOOT REQUIRED to load the updated NVIDIA kernel module."
  info "Skipping stack verification until reboot (kernel module not yet loaded)."
  maybe_offer_reboot

  # Same exit-code contract as install: 10 = updated, reboot required.
  exit 10
}

mode_driver_uninstall() {
  need_vm GPU

  banner "NVIDIA GPU Driver — Uninstall"
  echo ""

  local removed_something=false

  # Remove NVIDIA Container Toolkit
  if dpkg -s nvidia-container-toolkit &>/dev/null; then
    working "Removing NVIDIA Container Toolkit..."
    apt-get remove -y -qq nvidia-container-toolkit > /dev/null 2>&1
    rm -f /etc/apt/sources.list.d/nvidia-container-toolkit.list 2>/dev/null
    rm -f /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg 2>/dev/null
    say "NVIDIA Container Toolkit removed."
    removed_something=true

    # Reconfigure Docker runtime if Docker is present
    if has_cmd docker; then
      working "Resetting Docker runtime config..."
      if [[ -f /etc/docker/daemon.json ]]; then
        # Remove nvidia runtime from daemon.json
        python3 -c "
import json, sys
try:
    with open('/etc/docker/daemon.json') as f:
        cfg = json.load(f)
    cfg.pop('default-runtime', None)
    cfg.get('runtimes', {}).pop('nvidia', None)
    if not cfg.get('runtimes'):
        cfg.pop('runtimes', None)
    with open('/etc/docker/daemon.json', 'w') as f:
        json.dump(cfg, f, indent=2)
except:
    pass
" 2>/dev/null || true
      fi
      systemctl restart docker 2>/dev/null || true
      say "Docker runtime reset."
    fi
  fi

  # Remove NVIDIA driver packages. Match every nvidia-/libnvidia- userspace
  # package (the old regex missed libnvidia-*, nvidia-firmware-*,
  # nvidia-compute-utils-*, leaving orphaned libs that later trip
  # "Failed to initialize NVML: Driver/library version mismatch"). The
  # container toolkit (nvidia-container-*) is handled separately above.
  local nvidia_pkgs
  nvidia_pkgs=$(dpkg -l | awk '/^ii/ && $2 ~ /^(nvidia-|libnvidia-)/ && $2 !~ /^nvidia-container/ {print $2}' || true)
  if [[ -n "$nvidia_pkgs" ]]; then
    working "Removing NVIDIA driver packages..."
    # shellcheck disable=SC2086
    apt-get purge -y -qq $nvidia_pkgs > /dev/null 2>&1
    apt-get autoremove -y -qq > /dev/null 2>&1
    # Refresh the linker cache so no stale NVIDIA .so entries linger.
    ldconfig
    say "NVIDIA driver packages removed."
    removed_something=true
    # vulkan-tools / libvulkan1 are shared, harmless, and left in place.
  fi

  # Remove PPA if added
  if compgen -G "/etc/apt/sources.list.d/graphics-drivers-*" >/dev/null; then
    working "Removing graphics-drivers PPA..."
    add-apt-repository -y --remove ppa:graphics-drivers/ppa > /dev/null 2>&1 || true
    say "PPA removed."
  fi

  if [[ "$removed_something" == "true" ]]; then
    banner "Uninstall Complete"
    echo ""
    warn "REBOOT RECOMMENDED to fully unload NVIDIA kernel modules."
    echo ""
  else
    info "Nothing to remove — no NVIDIA driver or toolkit found."
  fi
}

# =============================================================================
# Main
# =============================================================================

# Parse -y/--yes flag from any position
ARGS=()
for arg in "$@"; do
  case "$arg" in
    -y|--yes) NONINTERACTIVE=1 ;;
    *) ARGS+=("$arg") ;;
  esac
done
set -- "${ARGS[@]+"${ARGS[@]}"}"

cleanup_old_install
MODE="${1:-}"
case "$MODE" in
  "")        interactive_menu ;;
  # Host commands
  status)    need_host; mode_status ;;
  snapshot)  need_host; mode_snapshot ;;
  enable)    need_host; mode_enable ;;
  bind)      need_host; mode_bind "${2:-}" ;;
  revert)    need_host; mode_revert ;;
  # VM commands
  driver)
    case "${2:-}" in
      --uninstall) mode_driver_uninstall ;;
      --update)    mode_driver_update ;;
      --desktop)   GPU_PROFILE="desktop"; mode_driver_install ;;
      --compute)   GPU_PROFILE="compute"; mode_driver_install ;;
      "")          mode_driver_install ;;
      *) err "Unknown driver option: ${2}"; cont "Valid: --desktop | --compute | --update | --uninstall"; exit 1 ;;
    esac
    ;;
  --version|-v) echo "pve-gpu.sh v${SCRIPT_VERSION}" ;;
  --help|-h)
    echo "Usage: pve-gpu.sh [OPTIONS] COMMAND [ARGS]"
    echo
    echo "Host commands (Proxmox only):"
    echo "  status              Show current GPU passthrough state"
    echo "  snapshot            Save full diagnostics to /root/"
    echo "  enable              Configure host for GPU passthrough (may need reboot)"
    echo "  bind [VMID|free]    Assign GPU to a VM (or free it)"
    echo "  revert              Undo all changes made by this script"
    echo
    echo "VM commands (Ubuntu VM only):"
    echo "  driver              Install NVIDIA driver (auto: desktop/compute)"
    echo "  driver --desktop    Force full driver + Vulkan/OpenGL"
    echo "  driver --compute    Force headless (CUDA/Docker only)"
    echo "  driver --update     Update driver to newest compatible branch"
    echo "  driver --uninstall  Remove NVIDIA driver + container toolkit"
    echo
    echo "Advanced overrides (not needed for normal use):"
    echo "  NVIDIA_DRIVER_VERSION=610      Pin a specific driver branch"
    echo "  GPU_PROFILE=desktop|compute    Override profile auto-detection"
    echo
    echo "Options:"
    echo "  -y, --yes           Non-interactive mode (auto-confirm all prompts)"
    echo
    echo "Examples:"
    echo "  pve-gpu.sh                          # Interactive menu (auto-detects host/VM)"
    echo "  pve-gpu.sh enable                   # Configure host for passthrough"
    echo "  pve-gpu.sh bind 200                 # Bind GPU to VM 200"
    echo "  pve-gpu.sh bind 200 -y              # Non-interactive bind (for Webmin)"
    echo "  pve-gpu.sh bind free -y             # Unbind GPU from all VMs"
    echo "  pve-gpu.sh driver                   # Install NVIDIA driver in VM"
    echo "  pve-gpu.sh driver --uninstall       # Remove NVIDIA driver from VM"
    echo
    echo "The script auto-detects whether it's running on a Proxmox host or VM."
    ;;
  *)
    err "Unknown command: $MODE
Usage: pve-gpu.sh {status|snapshot|enable|bind|revert|driver}
Run with no arguments for interactive menu.
Run with --help for full usage."
    exit 1
    ;;
esac
