#!/usr/bin/env bash
# Run by setup-vm.sh, menu options "Create VM", "VM status" and "Remove VM". Not run directly.
# Name: VM Create
# Purpose: Create an Ubuntu VM on the Proxmox host (q35/OVMF + GPU passthrough)
# =============================================================================
# Usage (host only):
#   vm-create.sh create    Interactive create (default when called with no args)
#   vm-create.sh status    Show qm config highlights + whether prereqs pass
#   vm-create.sh remove    Stop + destroy the VM (explicit confirmation)
#
# Note: Creates the VM shell only; install Ubuntu manually via the Proxmox
#   console, then run setup-vm.sh inside the VM. GPU passthrough attaches BOTH
#   PCI functions (.0 video + .1 audio) from one selection.
# Config (env): VMID, VM_NAME, VM_CORES, VM_MEMORY, VM_BALLOON, VM_DISK,
#   VM_BRIDGE, VM_STORAGE, ISO_STORAGE, GPU_PCI, VM_ISO.
# =============================================================================
SCRIPT_VERSION="2027.01.02.5"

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
: "${_TOP:=VM Create}"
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

# Interactive numeric prompt that works under: bash -c "$(wget ...)"
asknum() { # asknum "prompt" min max default: 1 when the user went back
    local p="$1" min="$2" max="$3" def="$4" in
    while true; do
        if [[ -r /dev/tty ]]; then
            question in "$p [$min-$max] (default: $def): " || { (( ! _BACK )) || return 1; in="$def"; }
        else
            read -rp "${_ASK}$p [$min-$max] (default: $def): " in || in="$def"
        fi
        in="${in:-$def}"
        [[ "$in" =~ ^[0-9]+$ ]] || { warn "Enter a number."; continue; }
        (( in>=min && in<=max )) && { echo "$in"; return; }
    done
}

# Interactive text prompt (same /dev/tty handling as asknum). Enter accepts def.
askstr() { # askstr "prompt" default: 1 when the user went back
    local p="$1" def="$2" in
    if [[ -r /dev/tty ]]; then
        question in "$p (default: $def): " || { (( ! _BACK )) || return 1; in="$def"; }
    else
        read -rp "${_ASK}$p (default: $def): " in || in="$def"
    fi
    echo "${in:-$def}"
}

[[ $EUID -eq 0 ]] || fail "This script must be run as root (or via sudo)."


need_host

# Nothing was done: started from setup-vm.sh's menu, exit 20 shows that menu again at once
give_up() { info "$1"; [[ -z "${MENU_FROM:-}" ]] || exit 20; exit 0; }

# --- Config (all overridable by env) -----------------------------------------
VMID="${VMID:-200}"
VM_NAME="${VM_NAME:-ubuntu}"
VM_CORES="${VM_CORES:-16}"             # no more than the host has
VM_MEMORY="${VM_MEMORY:-32768}"        # max
VM_BALLOON="${VM_BALLOON:-16384}"      # guaranteed floor
VM_DISK="${VM_DISK:-256}"              # GiB
VM_BRIDGE="${VM_BRIDGE:-vmbr0}"
VM_STORAGE="${VM_STORAGE:-local-lvm}"
ISO_STORAGE="${ISO_STORAGE:-local}"
GPU_PCI="${GPU_PCI:-}"                 # e.g. "01:00"; empty = autodetect/prompt
VM_ISO="${VM_ISO:-}"                   # empty = prompt from available ISOs

# ============================================================================
# GPU DETECTION
# ============================================================================
# Populates GPU_PCI with a bus:slot like "01:00" (functions are appended later),
# or leaves it empty when the user chooses "none". Skips the emulated QEMU stub.
select_gpu() {
    # Pre-seeded via env: honour it and skip the menu.
    if [[ -n "$GPU_PCI" ]]; then
        info "Using GPU from env: GPU_PCI=${GPU_PCI}"
        return 0
    fi

    local -a slots=() labels=()
    local line slot
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        # Skip the emulated/integrated QEMU display stub.
        [[ "$line" == *"1234:1111"* ]] && continue
        slot="${line%% *}"                       # e.g. 01:00.0
        slot="${slot%.*}"                         # -> 01:00
        # De-dupe (a GPU exposes .0 and .1; we want the bus:slot once).
        local seen=0 s
        for s in "${slots[@]}"; do [[ "$s" == "$slot" ]] && seen=1; done
        (( seen )) && continue
        slots+=("$slot")
        labels+=("$line")
    done < <(lspci -nn | grep -i 'vga\|3d\|display' || true)

    if (( ${#slots[@]} == 0 )); then info "No graphics card found. Plain VM, without passthrough"; return 0; fi
    echo ""
    cont "Detected GPUs:"
    local i
    for i in "${!slots[@]}"; do
        cont "  $((i+1))) ${labels[$i]}"
    done
    cont "  $(( ${#slots[@]} + 1 ))) none (skip GPU passthrough)"
    echo ""

    local choice; choice="$(asknum 'Select GPU' 1 $(( ${#slots[@]} + 1 )) $(( ${#slots[@]} + 1 )))" || give_up "Cancelled"
    if (( choice == ${#slots[@]} + 1 )); then
        GPU_PCI=""
        info "No GPU selected — creating a plain VM (no passthrough)."
    else
        GPU_PCI="${slots[$((choice-1))]}"
        ok "Selected GPU at ${GPU_PCI}"
    fi
}

# ============================================================================
# ISO SELECTION
# ============================================================================
select_iso() {
    if [[ -n "$VM_ISO" ]]; then
        info "Using ISO from env: VM_ISO=${VM_ISO}"
        return 0
    fi

    local -a isos=()
    local volid name
    while IFS= read -r volid; do
        [[ -z "$volid" ]] && continue
        name="${volid##*/}"                      # storage:iso/foo.iso -> foo.iso
        isos+=("$name")
    done < <(pvesm list "$ISO_STORAGE" --content iso 2>/dev/null | awk 'NR>1 {print $1}')

    [[ ${#isos[@]} -gt 0 ]] || fail "No ISOs on '${ISO_STORAGE}'. Upload an Ubuntu ISO or set VM_ISO."

    if (( ${#isos[@]} == 1 )); then VM_ISO="${isos[0]}"; ok "Selected ISO ${VM_ISO}"; return 0; fi
    echo ""
    cont "Available ISOs on '${ISO_STORAGE}':"
    local i
    for i in "${!isos[@]}"; do
        cont "  $((i+1))) ${isos[$i]}"
    done
    echo ""

    local choice; choice="$(asknum 'Select ISO' 1 ${#isos[@]} 1)" || give_up "Cancelled"
    VM_ISO="${isos[$((choice-1))]}"
    ok "Selected ISO ${VM_ISO}"
}

# ============================================================================
# PREREQUISITE CHECKS (GPU passthrough only — abort on failure)
# ============================================================================
check_iommu() {
    if grep -qE 'intel_iommu=on|amd_iommu=on' /proc/cmdline; then
        ok "IOMMU enabled on the kernel command line."
    else
        warn "IOMMU is NOT enabled. Add to /etc/default/grub:"
        warn '  GRUB_CMDLINE_LINUX_DEFAULT="quiet intel_iommu=on iommu=pt"'
        warn "Then: update-grub && reboot"
        fail "IOMMU not enabled — cannot pass through the GPU."
    fi
}

check_blacklist() {
    local vendor="$1"                            # nvidia | (empty = generic)
    local -a mods=(nouveau)
    [[ "$vendor" == "nvidia" ]] && mods+=(nvidia)

    local m missing=0
    for m in "${mods[@]}"; do
        if grep -rqsE "blacklist[[:space:]]+${m}\b" /etc/modprobe.d/ 2>/dev/null; then
            ok "Host driver '${m}' is blacklisted."
        else
            warn "'${m}' is NOT blacklisted. Add to /etc/modprobe.d/blacklist-gpu.conf:"
            warn "  blacklist ${m}"
            missing=1
        fi
        if lsmod | awk '{print $1}' | grep -x "$m" >/dev/null; then
            warn "Host driver '${m}' is LOADED (lsmod). It must not bind the GPU."
            missing=1
        fi
    done
    if (( missing )); then
        warn "After editing the blacklist: update-initramfs -u && reboot"
        fail "Host GPU driver not fully blacklisted/unloaded — passthrough would fail."
    fi
}

check_iommu_group() {
    local slot="$1"                              # bus:slot e.g. 01:00
    local dev="0000:${slot}"                     # match .0 and .1 under it
    local grp="" d
    for d in /sys/kernel/iommu_groups/*/devices/${dev}.*; do
        [[ -e "$d" ]] || continue
        grp="$(basename "$(dirname "$(dirname "$d")")")"
        break
    done
    [[ -n "$grp" ]] || fail "No IOMMU group for ${dev} — is the GPU present and IOMMU on?"

    local -a others=()
    for d in /sys/kernel/iommu_groups/${grp}/devices/*; do
        local pcidev; pcidev="$(basename "$d")"
        [[ "$pcidev" == "${dev}."* ]] && continue    # the GPU's own functions
        others+=("$pcidev")
    done
    if (( ${#others[@]} > 0 )); then
        warn "IOMMU group ${grp} is shared with other devices:"
        for d in /sys/kernel/iommu_groups/${grp}/devices/*; do
            warn "  $(basename "$d")  $(lspci -nns "$(basename "$d" | sed 's/^0000://')" 2>/dev/null | cut -d' ' -f2-)"
        done
        fail "GPU is not alone in its IOMMU group — passthrough will be unreliable."
    fi
    ok "GPU is isolated in IOMMU group ${grp}."
}

check_vmid_free() {
    if qm status "$VMID" &>/dev/null; then
        fail "VMID ${VMID} is in use. Choose another VMID or remove that VM."
    fi
    ok "VMID ${VMID} is free."
}

run_prereqs() {
    local slot="$1" vendor="$2"
    echo ""
    check_iommu
    check_blacklist "$vendor"
    check_iommu_group "$slot"
    check_vmid_free
    ok "All prerequisite checks passed."
}

# ============================================================================
# CREATE
# ============================================================================
do_create() {
    banner "$_TOP"

    # --- Prompts (env pre-seeds the defaults) --------------------------------
    VMID="$(asknum 'VMID' 100 999999 "$VMID")" || give_up "Cancelled"
    VM_NAME="$(askstr 'Hostname' "$VM_NAME")" || give_up "Cancelled"
    # Proxmox does not start a VM with more cores than the host has threads.
    local host_cores; host_cores="$(nproc 2>/dev/null || echo 512)"
    (( VM_CORES <= host_cores )) || VM_CORES="$host_cores"
    VM_CORES="$(asknum 'CPU cores' 1 "$host_cores" "$VM_CORES")" || give_up "Cancelled"
    VM_MEMORY="$(asknum 'Memory max (MiB)' 512 4194304 "$VM_MEMORY")" || give_up "Cancelled"
    VM_BALLOON="$(asknum 'Memory min / balloon (MiB)' 0 "$VM_MEMORY" "$VM_BALLOON")" || give_up "Cancelled"
    VM_DISK="$(asknum 'Disk size (GiB)' 8 65536 "$VM_DISK")" || give_up "Cancelled"
    VM_BRIDGE="$(askstr 'Network bridge' "$VM_BRIDGE")" || give_up "Cancelled"

    # --- GPU + ISO selection -------------------------------------------------
    select_gpu
    select_iso

    # --- GPU vendor + prereqs ------------------------------------------------
    local gpu_vendor="" hostpci0="" hostpci1=""
    if [[ -n "$GPU_PCI" ]]; then
        if lspci -nns "$GPU_PCI" 2>/dev/null | grep -i 'nvidia' >/dev/null; then
            gpu_vendor="nvidia"
        fi
        run_prereqs "$GPU_PCI" "$gpu_vendor"
        hostpci0="${GPU_PCI}.0,pcie=1"
        # Some cards have no audio function; a VM set to use a missing one does not start
        [[ ! -e "/sys/bus/pci/devices/0000:${GPU_PCI}.1" ]] || hostpci1="${GPU_PCI}.1,pcie=1"
        VM_BALLOON=0                             # ballooning does not work with passthrough
    else
        # Still guard against clobbering an existing VM even without a GPU.
        check_vmid_free
    fi

    # --- Review screen -------------------------------------------------------
    banner "$_TOP > Review"
    cont "VMID / name    ${VMID} / ${VM_NAME}"
    cont "Cores / CPU    ${VM_CORES} / host"
    cont "Memory         ${VM_MEMORY} MiB (balloon floor ${VM_BALLOON} MiB)"
    cont "Disk           ${VM_DISK} GiB on ${VM_STORAGE}"
    cont "Network        virtio on ${VM_BRIDGE} (firewall=1)"
    cont "BIOS           ovmf (UEFI) + efidisk0"
    cont "Machine        q35"
    if [[ -n "$GPU_PCI" ]]; then
        cont "GPU            hostpci0=${hostpci0}"
        [[ -z "$hostpci1" ]] || cont "               hostpci1=${hostpci1}"
    else
        cont "GPU            none (no passthrough)"
    fi
    cont "ISO            ${ISO_STORAGE}:iso/${VM_ISO}"
    cont "Autostart      onboot=1"
    echo ""

    local proceed; proceed="$(asknum 'Proceed?' 0 1 1)" || give_up "Cancelled"
    [[ "$proceed" == "1" ]] || give_up "Cancelled"

    # --- Creation ------------------------------------------------------------
    # --efidisk0 MUST be in the same qm create call as --bios ovmf; adding UEFI
    # to an existing VM without an EFI disk leaves it unbootable.
    working "Creating VM ${VMID}..."
    qm create "$VMID" \
        --name "$VM_NAME" \
        --machine q35 \
        --bios ovmf \
        --cpu host \
        --cores "$VM_CORES" \
        --sockets 1 \
        --numa 0 \
        --memory "$VM_MEMORY" \
        --balloon "$VM_BALLOON" \
        --scsihw virtio-scsi-single \
        --scsi0 "${VM_STORAGE}:${VM_DISK},discard=on,iothread=1,ssd=1" \
        --efidisk0 "${VM_STORAGE}:4,efitype=4m" \
        --net0 "virtio,bridge=${VM_BRIDGE},firewall=1" \
        --ide2 "${ISO_STORAGE}:iso/${VM_ISO},media=cdrom" \
        --boot 'order=scsi0;ide2;net0' \
        --ostype l26 \
        --agent 1 \
        --onboot 1 >/dev/null \
        || fail "qm create failed."
    ok "VM ${VMID} created."

    # Attach BOTH GPU functions (.0 video + .1 audio) when the card has both: passing only
    # .0 leaves the audio function on the host and breaks guest driver init.
    if [[ -n "$GPU_PCI" ]]; then
        working "Attaching GPU functions to VM ${VMID}..."
        qm set "$VMID" \
            --hostpci0 "$hostpci0" \
            ${hostpci1:+--hostpci1 "$hostpci1"} >/dev/null \
            || fail "Failed to attach GPU functions."
        ok "GPU functions attached (hostpci0${hostpci1:+ + hostpci1})."
    fi

    working "Starting VM ${VMID}..."
    qm start "$VMID" >/dev/null || fail "Failed to start VM ${VMID}."
    ok "VM ${VMID} started."

    # --- Completion ----------------------------------------------------------
    banner "$_TOP > Next steps"
    echo "  1) Install Ubuntu via the Proxmox console (VM ${VMID} -> Console)"
    echo "  2) After install, run setup-vm.sh INSIDE the VM"
    echo "     (docker / nvidia driver / virtiofs)"
    echo "  3) To share a host folder with it: run this again and choose Share a folder"
    echo ""
}

# ============================================================================
# STATUS
# ============================================================================
do_status() {
    echo ""
    cont "VMID:  ${VMID}"
    if qm status "$VMID" &>/dev/null; then
        cont "State: $(qm status "$VMID" | awk '{print $2}')"
        echo ""
        cont "qm config highlights:"
        qm config "$VMID" 2>/dev/null | grep -E \
            '^(name|cores|cpu|memory|balloon|bios|machine|efidisk0|scsi0|net0|ide2|hostpci[0-9]|onboot|agent):' \
            | sed 's/.*/  &/' | cont
    else
        cont "State: does not exist"
    fi
    echo ""
    cont "Host passthrough prereqs:"
    grep -qE 'intel_iommu=on|amd_iommu=on' /proc/cmdline \
        && cont "  IOMMU:            enabled" || cont "  IOMMU:            NOT enabled"
    grep -rqsE 'blacklist[[:space:]]+nouveau\b' /etc/modprobe.d/ 2>/dev/null \
        && cont "  nouveau blacklist: present" || cont "  nouveau blacklist: MISSING"
    echo ""
}

# ============================================================================
# REMOVE
# ============================================================================
do_remove() {
    echo ""
    if ! qm status "$VMID" &>/dev/null; then
        info "VM ${VMID} does not exist — nothing to remove."
        return 0
    fi
    warn "This will STOP and DESTROY VM ${VMID} and its disks, for good."
    local ans="n"
    if [[ -r /dev/tty ]]; then
        question ans "Type the VMID (${VMID}) to confirm removal: " || ans="n"
    fi
    [[ "$ans" == "$VMID" ]] || give_up "Cancelled"

    if [[ "$(qm status "$VMID" | awk '{print $2}')" == "running" ]]; then
        working "Stopping VM ${VMID}..."
        if grep -q '^hostpci' <<<"$(qm config "$VMID")"; then
            # A forced stop can leave a passed-through GPU unusable until the host restarts
            qm shutdown "$VMID" --timeout 180 >/dev/null 2>&1 || true
            if [[ "$(qm status "$VMID" | awk '{print $2}')" != "stopped" ]]; then
                # A new VM without the guest agent never answers, so without this it could not be removed
                warn "It did not shut down. A forced stop may need a host restart after."
                ans="n"
                if [[ -r /dev/tty ]]; then question ans "Force stop? [y/N]: " || ans="n"; fi
                [[ "$ans" =~ ^[Yy]$ ]] || fail "VM ${VMID} did not shut down; nothing removed."
                working "Stopping VM ${VMID}..."
                qm stop "$VMID" >/dev/null || fail "Failed to stop VM ${VMID}."
            fi
        else
            qm stop "$VMID" >/dev/null || fail "Failed to stop VM ${VMID}."
        fi
    fi
    working "Deleting VM ${VMID}..."
    qm destroy "$VMID" --purge >/dev/null && ok "VM ${VMID} destroyed." || fail "Failed to destroy VM ${VMID}."
    echo ""
}

# ============================================================================
# DISPATCH
# ============================================================================
cmd="${1:-create}"
case "$cmd" in
    create) do_create ;;
    status) do_status ;;
    remove) do_remove ;;
    *) fail "Unknown command '${cmd}' (use: create | status | remove)" ;;
esac
