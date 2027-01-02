#!/usr/bin/env bash
# bash <(wget -qLO- https://github.com/therepos/proxmox/raw/main/apps/setup-claudeubuntu.sh?$(date +%s))
# Name: Claude
# Purpose: Installs Claude Desktop in the browser and Claude Code in Ubuntu VM.
# =============================================================================
# Usage:
#   setup-claudeubuntu.sh                                                                    Menu
#   setup-claudeubuntu.sh install                                                            Install Claude Code and Claude Desktop
#   setup-claudeubuntu.sh status                                                             Show services, versions and settings
#   setup-claudeubuntu.sh update                                                             Update Claude Code and Claude Desktop
#   setup-claudeubuntu.sh settings [performance|balanced|quality|kasmvnc-on|kasmvnc-off|ip]  Stream mode, who makes the screen, fixed VM IP
#   setup-claudeubuntu.sh connectors [github|github-off]                                     Connect or disconnect GitHub
#   setup-claudeubuntu.sh logs                                                               Show recent log lines
#   setup-claudeubuntu.sh uninstall                                                          Remove the desktop and Claude Code
#
# Note: bookmark for a weak laptop https://<host-ip>:8444/?kasmvnc_mode_preference=image
# Note: env CLAUDE_USER, CLAUDE_WORKDIR, CLAUDE_DESKTOP_PORT, CLAUDE_SELKIES_PORT
# =============================================================================
SCRIPT_VERSION="2027.01.02.7"

set -euo pipefail

# --- Variables ---------------------------------------------------------------
RC_SERVICE_FILE="/etc/systemd/system/claude-rc.service"   # older versions only
CONF_FILE="/etc/claude-rc.conf"
WEBMIN_CUSTOM="/etc/webmin/custom"
DEFAULT_WORKDIR="/mnt/sec/media/shared"
INSTALL_URL="https://claude.ai/install.sh"
# Desktop bridge (Claude Desktop for Linux, Anthropic apt repo)
DESKTOP_KEY_URL="https://downloads.claude.ai/claude-desktop/key.asc"
DESKTOP_KEY_FILE="/usr/share/keyrings/claude-desktop-archive-keyring.asc"
DESKTOP_KEY_FPR="31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE"
DESKTOP_REPO_FILE="/etc/apt/sources.list.d/claude-desktop.list"
DESKTOP_REPO_LINE="deb [arch=amd64,arm64 signed-by=${DESKTOP_KEY_FILE}] https://downloads.claude.ai/claude-desktop/apt/stable stable main"
# Browser for links the app opens (Brave apt repo; a snap cannot run in the desktop service)
BROWSER_KEY_URL="https://brave-browser-apt-release.s3.brave.com/brave-browser-archive-keyring.gpg"
BROWSER_KEY_FILE="/usr/share/keyrings/brave-browser-archive-keyring.gpg"
BROWSER_KEY_FPR="DBF1A116C220B8C7164F98230686B78420038257"
BROWSER_REPO_FILE="/etc/apt/sources.list.d/brave-browser-release.list"
APT_SOURCES="/etc/apt/sources.list.d"
BROWSER_REPO_LINE="deb [arch=amd64,arm64 signed-by=${BROWSER_KEY_FILE}] https://brave-browser-apt-release.s3.brave.com stable main"
DESKTOP_SERVICE="claude-desktop"
DESKTOP_SERVICE_FILE="/etc/systemd/system/${DESKTOP_SERVICE}.service"
DESKTOP_DISPLAY=":1"
DESKTOP_PORT="${CLAUDE_DESKTOP_PORT:-8444}"
# Selkies shows that same desktop at a second address: video where KasmVNC sends pictures, so it
# stays smooth over a tunnel. KasmVNC's address stays as the fallback.
SELKIES_REPO="https://github.com/selkies-project/selkies"
SELKIES_SERVICE="claude-selkies"
SELKIES_SERVICE_FILE="/etc/systemd/system/${SELKIES_SERVICE}.service"
SELKIES_PW_FILE="/etc/claude-desktop/selkies.pw"
SELKIES_PORT="${CLAUDE_SELKIES_PORT:-8445}"
SELKIES_MAX_KBPS=6000   # the most it sends
# CLAUDE_SCREEN (saved settings) says who makes the screen the desktop runs on: kasmvnc (Selkies shows
# it too, both addresses work) or selkies (Selkies alone; KasmVNC stays installed as the way back).
CONN_LOG="connections.log"   # in ~/.vnc: browser connects and disconnects, kept across restarts
STEPS_FILE="/var/log/setup-claudeubuntu.log"
AUTOLOGIN_FILE="/etc/lightdm/lightdm.conf.d/50-autologin.conf"   # older versions only
SLEEP_TARGETS="sleep.target suspend.target hibernate.target hybrid-sleep.target"
DESKTOP_PKGS="xfce4 xfce4-terminal dbus-x11 gnome-keyring ssl-cert"
# Streaming modes for the browser desktop (menu: Settings):
#   performance  for Cloudflare Tunnel, office proxies, any slow link: 30 fps,
#                picture quality 3-6, the server ignores the browser's settings
#                panel. Default.
#   quality      for LAN or a fast link: KasmVNC's own values (60 fps,
#                quality 5-6, panel allowed).
#   balanced     for a workplace browser where Performance looks blocky: 30 fps,
#                quality 5-7, panel ignored, scroll detection off.
# Scroll detection sends about 24 times less data for a scroll, but shows about
# 4 times fewer frames of it, and a page that moves by itself (an animation)
# is left with stale picture. Balanced is the mode without it.
STREAM_DEFAULT="performance"
stream_label() {
    case "${1:-}" in
        quality)  echo "Quality" ;;
        balanced) echo "Balanced" ;;
        *)        echo "Performance" ;;
    esac
}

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

SCRIPT_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-claudeubuntu.sh"
# >>> root
if [[ $EUID -ne 0 && ! "${1:-}" =~ ^(-h|--help)$ ]]; then
  [[ -n "${SCRIPT_URL:-}" ]] || fail "Run as root."
  command -v sudo >/dev/null 2>&1 || fail "Run as root (sudo is not installed)."
  # shellcheck disable=SC2016  # expanded by the root shell
  exec sudo bash -c 'src=$(wget -qLO- "$0?$(date +%s)") && [ -n "$src" ] || { echo "[FAIL] Could not download $0" >&2; exit 1; }; bash <(printf "%s" "$src") "$@"' "$SCRIPT_URL" "$@"
fi
# <<< root
need_vm Ubuntu
[[ -r /dev/tty ]] || fail "No terminal available. Run from the VM console or SSH."

# ask "Prompt" "default" -> echoes the answer (default when empty); 1 when the user went back
ask() {
    local p="$1" def="${2:-}" in
    if [[ -n "$def" ]]; then
        question in "$p [$def]: " || { (( ! _BACK )) || return 1; in=""; }
    else
        question in "$p: " || { (( ! _BACK )) || return 1; in=""; }
    fi
    echo "${in:-$def}"
}

# confirm "Question" "Y|N" -> 0 for yes; Back is no, with _BACK=1
confirm() {
    local q="$1" def="${2:-N}" in hint="[y/N]"
    [[ "$def" == "Y" ]] && hint="[Y/n]"
    question in "$q $hint: " || { (( ! _BACK )) || return 1; in=""; }
    in="${in:-$def}"
    [[ "$in" =~ ^[Yy]$ ]]
}

# Load settings so status/update/uninstall reuse them. Order: the saved config
# (written by Install), else values read back from an older version's service
# file, else nothing. SETTINGS_SRC records which one won.
load_conf() {
    SETTINGS_SRC="none"
    if [[ -f "$CONF_FILE" ]]; then
        # shellcheck disable=SC1090
        source "$CONF_FILE"
        SETTINGS_SRC="$CONF_FILE"
    elif [[ -f "$RC_SERVICE_FILE" ]]; then
        CLAUDE_USER="$(awk -F= '/^User=/{print $2; exit}' "$RC_SERVICE_FILE")"
        CLAUDE_WORKDIR="$(awk -F= '/^WorkingDirectory=/{print $2; exit}' "$RC_SERVICE_FILE")"
        SETTINGS_SRC="existing service (no ${CONF_FILE})"
    fi
    # The desktop keeps the port it runs on, unless CLAUDE_DESKTOP_PORT asks for another.
    local port
    if [[ -z "${CLAUDE_DESKTOP_PORT:-}" && -n "${CLAUDE_USER:-}" ]]; then
        port="$(awk '/^ *websocket_port:/{print $2; exit}' "$(user_home "$CLAUDE_USER")/.vnc/kasmvnc.yaml" 2>/dev/null || true)"
        [[ ! "$port" =~ ^[0-9]+$ ]] || DESKTOP_PORT="$port"
    fi
    if [[ -z "${CLAUDE_SELKIES_PORT:-}" ]]; then
        port="$(sed -n 's/.*--https-port=\([0-9]*\).*/\1/p' "$SELKIES_SERVICE_FILE" "$DESKTOP_SERVICE_FILE" 2>/dev/null | head -1 || true)"
        [[ ! "$port" =~ ^[0-9]+$ ]] || SELKIES_PORT="$port"
    fi
    return 0
}

user_home()  { getent passwd "$1" | cut -d: -f6; }
claude_bin() { echo "$(user_home "$1")/.local/bin/claude"; }

# Run a command as the target user with their HOME and PATH.
as_user() {
    local u="$1"; shift
    sudo -H -u "$u" env PATH="$(user_home "$u")/.local/bin:/usr/local/bin:/usr/bin:/bin" "$@"
}

# --- Settings ----------------------------------------------------------------
pick_settings() { # 1 when the user went back; nothing is saved then
    local u w
    load_conf
    local def_user="${CLAUDE_USER:-${SUDO_USER:-}}"
    [[ -z "$def_user" || "$def_user" == "root" ]] && \
        def_user="$(getent passwd 1000 | cut -d: -f1 || true)"

    echo ""
    info "Claude runs as a normal user (not root). It works inside one folder."
    u="$(ask "Run as user" "$def_user")" || return 1
    id "$u" &>/dev/null || fail "User '$u' does not exist."
    [[ "$u" != "root" ]] || fail "Pick a normal user, not root."

    w="$(ask "Working folder" "${CLAUDE_WORKDIR:-$DEFAULT_WORKDIR}")" || return 1
    CLAUDE_USER="$u"; CLAUDE_WORKDIR="$w"
    [[ -d "$CLAUDE_WORKDIR" ]] || fail "No folder '$CLAUDE_WORKDIR'. First: setup-vm.sh > Mount VirtIO-FS share"
    as_user "$CLAUDE_USER" test -w "$CLAUDE_WORKDIR" || \
        warn "'$CLAUDE_USER' cannot write to $CLAUDE_WORKDIR: Claude is read-only"

    save_conf
    ok "Settings saved to ${CONF_FILE}."
}

save_conf() {
    cat > "$CONF_FILE" <<EOF
CLAUDE_USER="${CLAUDE_USER}"
CLAUDE_WORKDIR="${CLAUDE_WORKDIR}"
CLAUDE_STREAM="${CLAUDE_STREAM:-$STREAM_DEFAULT}"
CLAUDE_SCREEN="$(screen_by)"
EOF
    chmod 644 "$CONF_FILE"
}

# --- Install -----------------------------------------------------------------
# Steps of the unattended part, counted first so the bar covers all of it.
install_steps() {
    local n=4
    [[ -x "$(claude_bin "$CLAUDE_USER")" ]] || n=$(( n + 1 ))
    [[ -n "$(pkg_ver claude-desktop)" ]]    || n=$(( n + 1 ))
    [[ -n "$(pkg_ver kasmvncserver)" ]]     || n=$(( n + 1 ))
    [[ -n "$(pkg_ver selkies)" ]]           || n=$(( n + 1 ))
    echo "$n"
}

install_packages() {
    export DEBIAN_FRONTEND=noninteractive
    step "Updating package lists" apt-get update -qq || fail "Could not update the package lists."
    step "Installing curl" apt-get install -y -qq curl || fail "Could not install curl."
}

install_claude() {
    local bin; bin="$(claude_bin "$CLAUDE_USER")"
    if [[ -x "$bin" ]]; then
        ok "Claude Code already installed ($(as_user "$CLAUDE_USER" "$bin" --version 2>/dev/null | head -1))."
        return 0
    fi
    step "Installing Claude Code for '${CLAUDE_USER}'" as_user "$CLAUDE_USER" bash -c "curl -fsSL ${INSTALL_URL} | bash" \
        || fail "Claude Code install failed. Check internet access from the VM."
    [[ -x "$bin" ]] || fail "Install finished but $bin is missing."
    ok "Claude Code installed ($(as_user "$CLAUDE_USER" "$bin" --version 2>/dev/null | head -1))."
}

# Older versions ran Remote Control as a service of its own, on Claude Code's
# separate sign-in. The Claude app does it now, on the app's sign-in.
remove_rc() {
    [[ -f "$RC_SERVICE_FILE" ]] || return 0
    [[ -f "$CONF_FILE" ]] || save_conf
    systemctl disable --now claude-rc >/dev/null 2>&1 || true
    rm -f "$RC_SERVICE_FILE"
    systemctl daemon-reload || true
    # Webmin's Update ClaudeUbuntu button looked for that service to find the install.
    grep -lsF "$RC_SERVICE_FILE" "$WEBMIN_CUSTOM"/*.cmd 2>/dev/null \
        | xargs -r sed -i "s#${RC_SERVICE_FILE}#${DESKTOP_SERVICE_FILE}#g" || true
    ok "Old Remote Control service removed. The Claude app does this."
}

# Unattended steps first (packages take minutes), then the browser password,
# then the service.
do_install() {
    banner "Install"
    pick_settings || { cancelled "Nothing installed"; return 0; }
    steps "$(install_steps)" "$STEPS_FILE"
    install_packages
    install_claude
    install_desktop
    set_kasm_password
    if (( _BACK )); then warn "Stopped before the browser login. Choose Install to finish"; return 0; fi
    write_desktop || true
    remove_rc
    print_done
}

print_done() {
    local ip; ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
    banner "Install Complete"
    echo ""
    echo "  Claude Desktop (browser)"
    echo "  Open          https://${ip}:${SELKIES_PORT}   Selkies: smooth, the one for a tunnel"
    [[ "$(screen_by)" == selkies ]] || echo "                https://${ip}:${DESKTOP_PORT}   KasmVNC: the fallback"
    echo "                (self-signed certificate: accept the browser warning)"
    echo "  Login         ${CLAUDE_USER} + the browser password"
    echo "  Remote        Cloudflare tunnel -> https://<host-ip>:${SELKIES_PORT} with No TLS Verify,"
    echo "                behind Cloudflare Access"
    echo "  Keyring       if asked for a new keyring password, leave it BLANK"
    [[ "$(screen_by)" == selkies ]] || echo "  Streaming     $(stream_label "${CLAUDE_STREAM:-$STREAM_DEFAULT}") mode; change it under Settings"
    echo "  Restart       sudo systemctl restart ${DESKTOP_SERVICE}"
    echo ""
    echo "  Remote Control (phone and other devices)"
    echo "  Turn on       in the app: Settings > Code > Remote Control > Continue and start,"
    echo "                then Add folder: ${CLAUDE_WORKDIR}"
    echo "  Use it        Claude app -> Code tab -> tap '$(hostname)' under Devices"
    echo ""
    echo "  Claude Code   run claude in a terminal; it has a sign-in of its own"
    echo ""
    echo "  The desktop starts on every boot."
    echo ""
}

# --- Status ------------------------------------------------------------------
do_status() {
    load_conf
    # No saved settings and no service: still check the usual user for an install.
    local u="${CLAUDE_USER:-}"
    if [[ -z "$u" ]]; then
        u="${SUDO_USER:-}"
        [[ -z "$u" || "$u" == "root" ]] && u="$(getent passwd 1000 | cut -d: -f1 || true)"
    fi

    local bin="" ver="not installed" login="-" gh_txt="-"
    if [[ -n "$u" ]]; then
        bin="$(claude_bin "$u")"
        if [[ -x "$bin" ]]; then
            ver="installed ($(as_user "$u" "$bin" --version 2>/dev/null | awk '{print $1; exit}'))  ${bin}"
            as_user "$u" "$bin" auth status >/dev/null 2>&1 && login="signed in" || login="not signed in (the app has its own sign-in)"
        fi
    fi
    [[ -n "$u" ]] && gh_txt="$(gh_state "$u")"

    banner "Status"
    row "Claude Code"    "$ver"
    row "Code sign-in"        "$login"
    row "GitHub"         "$gh_txt"
    row "Desktop"        "$(desktop_state "$u")"
    row "Selkies"        "$(selkies_state)"
    row "KasmVNC"        "$(kasm_state)"
    row "User"           "${u:--}"
    row "Folder"         "${CLAUDE_WORKDIR:--}"
    row "LAN IP"         "$(hostname -I 2>/dev/null | awk '{print $1}')"
    banner "Settings        ${SETTINGS_SRC}"
    echo ""
}

# --- Update ------------------------------------------------------------------
do_update() {
    load_conf
    [[ -n "${CLAUDE_USER:-}" ]] || fail "Not installed. Run Install first."
    local bin total=1 failed=0 old new brave sk_old sk_new done_in note=""
    bin="$(claude_bin "$CLAUDE_USER")"
    [[ -x "$bin" ]] || fail "Claude Code not found at $bin."
    old="$(pkg_ver claude-desktop)"
    [[ -z "$old" ]] || total=4
    sk_old="$(pkg_ver selkies)"
    [[ -z "$sk_old" ]] || total=$(( total + 1 ))

    export DEBIAN_FRONTEND=noninteractive
    # Where the live line cannot show, apt's output would bury the steps; a failed step still shows its last lines.
    live_on || local STEP_QUIET=1
    steps "$total" "$STEPS_FILE"
    step "Updating Claude Code" as_user "$CLAUDE_USER" "$bin" update || failed=$(( failed + 1 ))
    if [[ -n "$old" ]]; then
        step "Updating package lists" apt-get update -qq || failed=$(( failed + 1 ))
        step "Updating Claude Desktop" apt-get install -y -qq --only-upgrade claude-desktop || failed=$(( failed + 1 ))
        install_browser || failed=$(( failed + 1 ))
    fi
    [[ -z "$sk_old" ]] || step "Updating Selkies" add_selkies || failed=$(( failed + 1 ))
    done_in="$(steps_time)"
    # Without the app, that service is the only remote access: it stays.
    [[ -z "$old" ]] || remove_rc

    new="$(pkg_ver claude-desktop)"; brave="$(pkg_ver brave-browser)"; sk_new="$(pkg_ver selkies)"
    # A new Selkies runs only after its service starts again; the desktop and the app stay up.
    # Alone, Selkies is the desktop: it takes the new version at the next restart of the desktop.
    [[ "$sk_new" == "$sk_old" || ! -f "$SELKIES_SERVICE_FILE" ]] || systemctl restart "$SELKIES_SERVICE" || true
    # Selkies alone, with a service from an older version: the new one runs once the desktop restarts.
    if [[ "$(screen_by)" == selkies && -f "$DESKTOP_SERVICE_FILE" && "$(selkies_screen_unit)" != "$(cat "$DESKTOP_SERVICE_FILE")" ]]; then
        if confirm "Desktop settings changed. Restart it now? Open apps close." "N"; then
            write_selkies_screen || warn "The desktop did not start. See Status."
            old="$(pkg_ver claude-desktop)"   # the app restarted with the desktop
        else
            selkies_screen_unit > "$DESKTOP_SERVICE_FILE"
            systemctl daemon-reload
            note=" Restart the VM for the new desktop settings."
        fi
    fi
    ok "Claude Code $(as_user "$CLAUDE_USER" "$bin" --version 2>/dev/null | awk '{print $1; exit}' || true)${new:+, Desktop ${new}}${brave:+, Brave ${brave}}${sk_new:+, Selkies ${sk_new}}"
    [[ "$new" == "$old" || -n "$note" ]] || note=" Restart Claude Desktop to use it."
    if (( failed == 1 )); then
        warn "Completed: updated in ${done_in}, 1 step failed.${note}"
    elif (( failed )); then
        warn "Completed: updated in ${done_in}, ${failed} steps failed.${note}"
    else
        ok "Completed: updated in ${done_in}.${note}"
    fi
}

# --- Static IP ---------------------------------------------------------------
# Pins the VM's LAN address so tunnel routes survive reboots. Uses 'netplan try',
# which reverts automatically if you do not confirm within 120 seconds.
# Until the new address is confirmed, any way out (a lost SSH session too) puts the old files back.
restore_netplan() { # restore_netplan <backup folder>
    trap - EXIT
    trap '' HUP INT TERM   # a second signal must not stop this halfway
    cp -a "$1/." /etc/netplan/
    [[ -e "$1/01-static.yaml" ]] || rm -f /etc/netplan/01-static.yaml
    netplan apply || true
}

do_static_ip() {
    command -v netplan >/dev/null || fail "netplan not found (not Ubuntu?)."
    local iface cur_cidr cur_ip prefix gw mac new_ip dns nets
    # The new file holds one network card; any other card, VLAN or bridge would be lost.
    nets="$(netplan get 2>/dev/null | grep -v '^    renderer:' | grep -c '^    [^ -]' || true)"
    (( nets < 2 )) || fail "This VM has ${nets} networks set up. Change them in /etc/netplan by hand"
    iface="$(ip route show default | awk '{print $5; exit}')"
    [[ -n "$iface" ]] || fail "No default route found."
    cur_cidr="$(ip -4 -o addr show dev "$iface" | awk '{print $4; exit}')"
    cur_ip="${cur_cidr%/*}"; prefix="${cur_cidr#*/}"
    gw="$(ip route show default | awk '{print $3; exit}')"
    mac="$(cat "/sys/class/net/${iface}/address")"

    banner "Static IP"
    warn "Use the Proxmox console, not SSH/Webmin: the IP change cuts it off"
    cont "Interface  ${iface}"
    cont "Current    ${cur_cidr}  (gateway ${gw})"
    echo ""
    info "Pick a high address (e.g. .200-.250) the router is unlikely to hand out."
    new_ip="$(ask "Static IP" "$cur_ip")" || { cancelled "Cancelled"; return 0; }
    [[ "$new_ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || fail "Invalid IP address."
    prefix="$(ask "Prefix length" "$prefix")" || { cancelled "Cancelled"; return 0; }
    gw="$(ask "Gateway" "$gw")" || { cancelled "Cancelled"; return 0; }
    dns="$(ask "DNS servers (comma separated)" "${gw}, 1.1.1.1")" || { cancelled "Cancelled"; return 0; }

    if [[ "$new_ip" != "$cur_ip" ]] && ping -c 2 -W 1 "$new_ip" >/dev/null 2>&1; then
        fail "${new_ip} answers ping: another device uses it. Pick another."
    fi

    confirm "Apply ${new_ip}/${prefix} via ${gw} on ${iface}?" "N" || { cancelled "Cancelled"; return 0; }

    local bak
    bak="/root/netplan-backup-$(date +%F-%H%M%S)"
    mkdir -p "$bak"
    cp -a /etc/netplan/. "$bak/"
    ok "Backed up /etc/netplan to ${bak}."

    # Stop cloud-init from regenerating network config on boot.
    if [[ -d /etc/cloud/cloud.cfg.d ]]; then
        echo "network: {config: disabled}" > /etc/cloud/cloud.cfg.d/99-disable-network-config.cfg
    fi

    # shellcheck disable=SC2064  # the folder of this run
    trap "restore_netplan '$bak'" EXIT
    find /etc/netplan -maxdepth 1 -name '*.yaml' -delete
    cat > /etc/netplan/01-static.yaml <<EOF
network:
  version: 2
  ethernets:
    ${iface}:
      match:
        macaddress: ${mac}
      set-name: ${iface}
      dhcp4: false
      dhcp6: true
      addresses: [${new_ip}/${prefix}]
      routes:
        - to: default
          via: ${gw}
      nameservers:
        addresses: [${dns}]
EOF
    chmod 600 /etc/netplan/01-static.yaml

    echo ""
    info "From another device run:  ping ${new_ip}"
    info "If it replies, press ENTER below to keep it; otherwise it reverts."
    echo ""
    # Its exit code is 0 after a revert too, so only its own words tell; tee -i lets Ctrl+C reach netplan alone.
    local out
    out="$(mktemp)"
    PYTHONUNBUFFERED=1 netplan try --timeout 120 </dev/tty 2>&1 | tee -i "$out" || true

    if grep -q "Configuration accepted" "$out" && ip -4 -o addr show dev "$iface" | grep " ${new_ip}/" >/dev/null; then
        trap - EXIT
        rm -f "$out"
        ok "Static IP ${new_ip} active and saved."
        info "Update Cloudflare tunnel routes that used the old IP"
    else
        rm -f "$out"
        warn "New IP not confirmed; restoring previous netplan files."
        restore_netplan "$bak"
        fail "Reverted. Nothing changed."
    fi
}

# --- Desktop (Claude Desktop in the browser) ---------------------------------
# Claude Desktop is a GUI app. KasmVNC runs a lean XFCE desktop as a boot
# service and streams it to any browser (same tech as the kasmweb/brave
# container), so the app's Chat, with folders on this VM, is reachable remotely.
pkg_ver()        { dpkg-query -W -f='${Version}' "$1" 2>/dev/null || true; }
autostart_file() { echo "$(user_home "$1")/.config/autostart/claude-desktop.desktop"; }
noblank_file()   { echo "$(user_home "$1")/.config/autostart/no-blank.desktop"; }

# One-line summary for Status.
desktop_state() {
    local u="$1" ver svc masked=0 t
    ver="$(pkg_ver claude-desktop)"
    [[ -n "$ver" ]] || { echo "not installed"; return; }
    svc="$(systemctl is-active "$DESKTOP_SERVICE" 2>/dev/null || true)"
    for t in $SLEEP_TARGETS; do
        [[ "$(systemctl is-enabled "$t" 2>/dev/null || true)" == "masked" ]] && masked=$((masked + 1))
    done
    echo "app ${ver}, ${DESKTOP_SERVICE} ${svc:-inactive}, sleep ${masked}/4 masked"
}

# Earlier versions used LightDM auto-login on the console. KasmVNC replaces it;
# two sessions would start two copies of the app.
remove_autologin() {
    [[ -f "$AUTOLOGIN_FILE" ]] || systemctl is-enabled --quiet lightdm 2>/dev/null || return 0
    working "Switching off the console auto-login (KasmVNC replaces it)..."
    rm -f "$AUTOLOGIN_FILE"
    systemctl disable --now lightdm >/dev/null 2>&1 || true
    systemctl set-default multi-user.target >/dev/null
    ok "Console auto-login removed."
}

add_kasmvnc() {
    local codename arch url tmp assets
    codename="$(. /etc/os-release && echo "${VERSION_CODENAME:-}")"
    arch="$(dpkg --print-architecture)"
    assets="$(curl -fsSL https://api.github.com/repos/kasmtech/KasmVNC/releases/latest \
        | grep -o '"browser_download_url": *"[^"]*\.deb"' | cut -d'"' -f4)" \
        || fail "Cannot reach GitHub to find KasmVNC."
    url="$(grep "/kasmvncserver_[a-z]*_${codename}_[^/]*_${arch}\.deb$" <<<"$assets" | head -1 || true)"
    if [[ -z "$url" ]]; then
        url="$(grep "/kasmvncserver_ubuntu_noble_[^/]*_${arch}\.deb$" <<<"$assets" | head -1 || true)"
        [[ -n "$url" ]] || fail "No KasmVNC package for ${codename}/${arch}."
        warn "No KasmVNC build for ${codename}; using the Ubuntu 24.04 (noble) one."
    fi
    tmp="$(mktemp -d)" || return 1
    curl -fsSLo "${tmp}/${url##*/}" "$url" || fail "KasmVNC download failed."
    apt-get install -y -qq "${tmp}/${url##*/}" || return 1
    rm -rf "$tmp"
}

install_kasmvnc() {
    if [[ -n "$(pkg_ver kasmvncserver)" ]]; then
        ok "KasmVNC already installed ($(pkg_ver kasmvncserver))."
        return 0
    fi
    step "Installing KasmVNC" add_kasmvnc || fail "KasmVNC install failed."
}

# Browser login for both addresses: username = the Linux user, password asked here.
# Selkies needs it in plain text, so an install from before it is asked once more. _BACK is 1 when the user went back.
set_kasm_password() {
    local home pw pw2; home="$(user_home "$CLAUDE_USER")"
    if [[ -f "${home}/.kasmpasswd" && -s "$SELKIES_PW_FILE" ]]; then
        confirm "Browser login already set. Change the password?" "N" || return 0
    elif [[ -f "${home}/.kasmpasswd" ]]; then
        info "Set the browser password again: the new address needs it too."
    fi
    while true; do
        question -s pw "Browser login password for '${CLAUDE_USER}' (min 6 chars): " || { (( _BACK )) || fail "No password given."; return 0; }
        question -s pw2 "Repeat: " || { (( _BACK )) || fail "No password given."; return 0; }
        [[ "$pw" == "$pw2" && ${#pw} -ge 6 ]] && break
        warn "Passwords differ or are too short. Try again."
    done
    printf '%s\n%s\n' "$pw" "$pw" | as_user "$CLAUDE_USER" kasmvncpasswd -u "$CLAUDE_USER" -wo "${home}/.kasmpasswd" >/dev/null \
        || fail "Could not set the browser login."
    chmod 600 "${home}/.kasmpasswd"
    save_selkies_password "$pw"
    ok "Browser login set (user '${CLAUDE_USER}')."
}

save_selkies_password() { # save_selkies_password <password>
    mkdir -p "${SELKIES_PW_FILE%/*}"
    (umask 077; printf '%s\n' "$1" > "$SELKIES_PW_FILE")
    chown "$CLAUDE_USER:" "$SELKIES_PW_FILE"
    chmod 600 "$SELKIES_PW_FILE"
}

write_kasm_config() {
    local home preset fps qmin qmax override scroll=true
    home="$(user_home "$CLAUDE_USER")"
    preset="${CLAUDE_STREAM:-$STREAM_DEFAULT}"
    case "$preset" in
        quality)  fps=60; qmin=5; qmax=6; override=true ;;
        balanced) fps=30; qmin=5; qmax=7; override=false; scroll=false ;;
        *)        fps=30; qmin=3; qmax=6; override=false; preset="performance" ;;
    esac
    mkdir -p "${home}/.vnc"
    cat > "${home}/.vnc/kasmvnc.yaml" <<EOF
# Written by setup-claudeubuntu.sh (streaming mode: ${preset}).
# Change it from the installer menu, not here: Install rewrites this file.
network:
  protocol: http
  interface: 0.0.0.0
  websocket_port: ${DESKTOP_PORT}
  ssl:
    require_ssl: true
desktop:
  resolution:
    width: 1920
    height: 1080
  allow_resize: true
runtime_configuration:
  allow_client_to_override_kasm_server_settings: ${override}
encoding:
  max_frame_rate: ${fps}
  rect_encoding_mode:
    min_quality: ${qmin}
    max_quality: ${qmax}
  video_encoding_mode:
    enter_video_encoding_mode:
      area_threshold: 100%
  scrolling:
    detect_vertical_scrolling: ${scroll}
EOF
    cat > "${home}/.vnc/xstartup" <<'EOF'
#!/bin/sh
unset SESSION_MANAGER DBUS_SESSION_BUS_ADDRESS
exec dbus-launch --exit-with-session startxfce4
EOF
    chmod 755 "${home}/.vnc/xstartup"
    touch "${home}/.vnc/.de-was-selected"
    chown -R "$CLAUDE_USER:" "${home}/.vnc"

    local mount_dep="" mnt
    mnt="$(findmnt -n -o TARGET --target "$CLAUDE_WORKDIR" 2>/dev/null || true)"
    [[ -n "$mnt" && "$mnt" != "/" ]] && mount_dep="RequiresMountsFor=${mnt}"

    cat > "$DESKTOP_SERVICE_FILE" <<EOF
[Unit]
Description=Claude Desktop in the browser (KasmVNC)
After=network-online.target
Wants=network-online.target
${mount_dep}

[Service]
Type=forking
User=${CLAUDE_USER}
SupplementaryGroups=ssl-cert
Environment=HOME=${home}
WorkingDirectory=${home}
ExecStartPre=-/usr/bin/vncserver -kill ${DESKTOP_DISPLAY}
ExecStartPre=-/bin/sh -c 'cd ${home}/.vnc && { cat ${CONN_LOG} 2>/dev/null; grep -h "Connections:" ./*:*.log 2>/dev/null; echo " \$\$(date "+%%F %%T") desktop service started"; } | tail -n 500 > ${CONN_LOG}.tmp && mv ${CONN_LOG}.tmp ${CONN_LOG}'
ExecStart=/usr/bin/vncserver ${DESKTOP_DISPLAY}
ExecStop=/usr/bin/vncserver -kill ${DESKTOP_DISPLAY}
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable "$DESKTOP_SERVICE" >/dev/null 2>&1
    working "Restarting the desktop..."
    systemctl restart "$DESKTOP_SERVICE"
    sleep 5
    systemctl is-active --quiet "$DESKTOP_SERVICE" \
        || fail "KasmVNC failed to start. Run this again and choose Logs to see why."
    ok "Boot service '${DESKTOP_SERVICE}' enabled and running."
    # Selkies shows the screen this service makes: a new screen needs Selkies started again.
    [[ ! -f "$SELKIES_SERVICE_FILE" ]] || systemctl restart "$SELKIES_SERVICE" || true
}

# --- Selkies (the same desktop at a second address) --------------------------
# Newest release, as its own installer finds it: the page /releases/latest redirects to.
add_selkies() {
    local ver arch file tmp
    arch="$(dpkg --print-architecture)"
    ver="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "${SELKIES_REPO}/releases/latest" | sed -n 's|.*/tag/||p' || true)"
    [[ -n "$ver" ]] || { echo "Cannot find the newest Selkies release on GitHub."; return 1; }
    [[ "$(pkg_ver selkies)" != "${ver}-"* ]] || return 0
    tmp="$(mktemp -d)" || return 1
    chmod 755 "$tmp"   # apt reads the package as a user of its own
    curl -fsSLo "${tmp}/SHA256SUMS" "${SELKIES_REPO}/releases/download/${ver}/SHA256SUMS" || return 1
    file="$(awk '{sub(/^\*/, "", $2); print $2}' "${tmp}/SHA256SUMS" | grep -E "^selkies-[0-9][^/]*-${arch}\.deb$" | head -1 || true)"
    [[ -n "$file" ]] || { echo "Selkies ${ver} has no package for ${arch}."; return 1; }
    curl -fsSLo "${tmp}/${file}" "${SELKIES_REPO}/releases/download/${ver}/${file}" || return 1
    (cd "$tmp" && grep -E "[ *]${file}\$" SHA256SUMS | sha256sum -c - >/dev/null 2>&1) \
        || { echo "${file} is not the file the release lists."; rm -rf "$tmp"; return 1; }
    apt-get install -y -qq "${tmp}/${file}" || return 1
    rm -rf "$tmp"
}

install_selkies() {
    if [[ -n "$(pkg_ver selkies)" ]]; then
        ok "Selkies already installed ($(pkg_ver selkies))."
        return 0
    fi
    step "Installing Selkies" add_selkies || fail "Selkies install failed."
}

# The same for both ways Selkies runs. It codes the video on the CPU: the GPU's memory belongs to the local model.
selkies_flags() {
    echo "--public --https-port=${SELKIES_PORT} --https-cert=/etc/ssl/certs/ssl-cert-snakeoil.pem --https-key=/etc/ssl/private/ssl-cert-snakeoil.key --basic-auth-user=${CLAUDE_USER} --basic-auth-password-file=${SELKIES_PW_FILE} --audio-enabled=false --use-cpu=true --video-bitrate=${SELKIES_MAX_KBPS},100-${SELKIES_MAX_KBPS}"
}

# Selkies shows the screen KasmVNC makes. It does not notice a screen that restarted, so its
# service stops and starts with the desktop's.
write_selkies_service() {
    local home; home="$(user_home "$CLAUDE_USER")"
    cat > "$SELKIES_SERVICE_FILE" <<EOF
[Unit]
Description=Claude Desktop in the browser (Selkies)
BindsTo=${DESKTOP_SERVICE}.service
After=${DESKTOP_SERVICE}.service

[Service]
User=${CLAUDE_USER}
SupplementaryGroups=ssl-cert
Environment=HOME=${home}
Environment=DISPLAY=${DESKTOP_DISPLAY}
Environment=XAUTHORITY=${home}/.Xauthority
WorkingDirectory=${home}
ExecStart=/usr/bin/selkies $(selkies_flags)
Restart=always
RestartSec=5

[Install]
WantedBy=${DESKTOP_SERVICE}.service
EOF
    systemctl daemon-reload
    systemctl enable "$SELKIES_SERVICE" >/dev/null 2>&1
    working "Starting Selkies..."
    systemctl restart "$SELKIES_SERVICE"
    sleep 5
    systemctl is-active --quiet "$SELKIES_SERVICE" \
        || fail "Selkies failed to start. Run this again and choose Logs to see why."
    ok "Boot service '${SELKIES_SERVICE}' enabled and running."
}

# The desktop service of Selkies alone. Its desktop keeps the account's own settings (--quarantine-xdg=off):
# with Selkies' separate copy, XFCE loses Ubuntu's defaults, so menus show no icons.
selkies_screen_unit() {
    local home mount_dep="" mnt
    home="$(user_home "$CLAUDE_USER")"
    mnt="$(findmnt -n -o TARGET --target "$CLAUDE_WORKDIR" 2>/dev/null || true)"
    [[ -n "$mnt" && "$mnt" != "/" ]] && mount_dep="RequiresMountsFor=${mnt}"
    cat <<EOF
[Unit]
Description=Claude Desktop in the browser (Selkies)
After=network-online.target
Wants=network-online.target
${mount_dep}

[Service]
User=${CLAUDE_USER}
SupplementaryGroups=ssl-cert
Environment=HOME=${home}
Environment=USER=${CLAUDE_USER}
WorkingDirectory=${home}
ExecStart=/usr/bin/selkies session --session xfce --quarantine-xdg=off $(selkies_flags)
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF
}

# Selkies alone: it makes the screen itself and runs the same XFCE desktop on it, as the desktop
# service. Returns 1 when its address does not answer, so the caller can go back to KasmVNC.
write_selkies_screen() {
    local i
    selkies_screen_unit > "$DESKTOP_SERVICE_FILE"
    systemctl daemon-reload
    systemctl enable "$DESKTOP_SERVICE" >/dev/null 2>&1
    working "Starting the desktop on Selkies..."
    systemctl restart "$DESKTOP_SERVICE" || return 1
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
        sleep 2
        if curl -sk -m 3 -o /dev/null "https://127.0.0.1:${SELKIES_PORT}/" && systemctl is-active --quiet "$DESKTOP_SERVICE"; then
            ok "Boot service '${DESKTOP_SERVICE}' enabled and running."
            return 0
        fi
    done
    return 1
}

screen_by() { if [[ "${CLAUDE_SCREEN:-kasmvnc}" == selkies ]]; then echo selkies; else echo kasmvnc; fi; }

# Writes and starts the desktop the way CLAUDE_SCREEN says. The old screen is stopped first, by
# its own unit, as the new one may be of the other kind.
write_desktop() {
    systemctl stop "$SELKIES_SERVICE" >/dev/null 2>&1 || true
    systemctl stop "$DESKTOP_SERVICE" >/dev/null 2>&1 || true
    if [[ "$(screen_by)" == selkies ]]; then
        systemctl disable "$SELKIES_SERVICE" >/dev/null 2>&1 || true
        rm -f "$SELKIES_SERVICE_FILE"
        write_selkies_screen && return 0
        warn "Selkies did not start alone. Going back to KasmVNC."
        CLAUDE_SCREEN=kasmvnc
        save_conf
        systemctl stop "$DESKTOP_SERVICE" >/dev/null 2>&1 || true
        write_kasm_config
        write_selkies_service
        return 1
    fi
    write_kasm_config
    write_selkies_service
}

# One-line summaries for Status.
selkies_state() {
    local ver svc ip
    ver="$(pkg_ver selkies)"; ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
    if [[ -n "$ver" && "$(screen_by)" == selkies && -f "$DESKTOP_SERVICE_FILE" ]]; then
        echo "${ver}, runs the desktop alone, https://${ip}:${SELKIES_PORT}"
    elif [[ -n "$ver" && -f "$SELKIES_SERVICE_FILE" ]]; then
        svc="$(systemctl is-active "$SELKIES_SERVICE" 2>/dev/null || true)"
        echo "${ver}, ${SELKIES_SERVICE} ${svc:-inactive}, https://${ip}:${SELKIES_PORT}"
    else
        echo "not installed (choose Install to add it)"
    fi
}

kasm_state() {
    if [[ ! -f "$DESKTOP_SERVICE_FILE" ]]; then echo "-"
    elif [[ "$(screen_by)" == selkies ]]; then echo "off (Settings turns it on again)"
    else echo "on, $(stream_label "${CLAUDE_STREAM:-$STREAM_DEFAULT}") mode, https://$(hostname -I 2>/dev/null | awk '{print $1}'):${DESKTOP_PORT}"; fi
}

add_claude_desktop() {
    curl -fsSLo "$DESKTOP_KEY_FILE" "$DESKTOP_KEY_URL" || fail "Key download failed. Check access to downloads.claude.ai."
    gpg --show-keys --with-colons "$DESKTOP_KEY_FILE" 2>/dev/null | grep "^fpr:::::::::${DESKTOP_KEY_FPR}:" >/dev/null \
        || { rm -f "$DESKTOP_KEY_FILE"; fail "Signing key fingerprint mismatch. Not installing."; }
    echo "$DESKTOP_REPO_LINE" > "$DESKTOP_REPO_FILE" || return 1
    apt-get update -qq && apt-get install -y -qq claude-desktop
}

# Packages and files for the browser desktop. Idempotent; the browser password
# and the KasmVNC config are done afterwards by do_install.
install_desktop() {
    local home; home="$(user_home "$CLAUDE_USER")"
    info "Desktop runs as '${CLAUDE_USER}' on port ${SELKIES_PORT}"

    export DEBIAN_FRONTEND=noninteractive
    # shellcheck disable=SC2086
    step "Installing a minimal XFCE desktop" apt-get install -y -qq --no-install-recommends $DESKTOP_PKGS \
        || fail "Desktop package install failed."

    remove_autologin

    # shellcheck disable=SC2086
    systemctl mask $SLEEP_TARGETS >/dev/null 2>&1
    mkdir -p "${home}/.config/autostart"
    cat > "$(noblank_file "$CLAUDE_USER")" <<'EOF'
[Desktop Entry]
Type=Application
Name=Disable screen blanking and compositing
Exec=sh -c "xset s off -dpms s noblank; xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/dpms-enabled -n -t bool -s false; xfconf-query -c xfce4-screensaver -p /saver/enabled -n -t bool -s false; xfconf-query -c xfwm4 -p /general/use_compositing -n -t bool -s false"
EOF
    ok "Sleep/suspend masked, screen blanking off."

    if [[ -z "$(pkg_ver claude-desktop)" ]]; then
        step "Installing Claude Desktop" add_claude_desktop || fail "Claude Desktop install failed."
    fi
    ok "Claude Desktop $(pkg_ver claude-desktop) installed."

    cat > "$(autostart_file "$CLAUDE_USER")" <<'EOF'
[Desktop Entry]
Type=Application
Name=Claude
Exec=claude-desktop
EOF
    chown -R "$CLAUDE_USER:" "${home}/.config"
    ok "Claude Desktop starts with the desktop."

    install_browser || fail "Brave install failed."
    install_kasmvnc
    install_selkies
    usermod -aG ssl-cert "$CLAUDE_USER"
}

# Claude Desktop opens its sign-in and update links in the VM's browser, and the
# minimal desktop has none. Snaps refuse to start inside the desktop service, so
# only the .deb counts as installed.
brave_installed() { [[ "$(dpkg-query -W -f='${db:Status-Status}' brave-browser 2>/dev/null || true)" == installed ]]; }

# Installs Brave, or only updates it when it is there already.
get_brave() {
    if ! grep -rqs 'brave-browser-apt-release' "$APT_SOURCES"; then
        curl -fsSLo "$BROWSER_KEY_FILE" "$BROWSER_KEY_URL" || fail "Key download failed. Check access to brave.com."
        gpg --show-keys --with-colons "$BROWSER_KEY_FILE" 2>/dev/null | grep "^fpr:::::::::${BROWSER_KEY_FPR}:" >/dev/null \
            || { rm -f "$BROWSER_KEY_FILE"; fail "Brave key fingerprint mismatch. Not installing."; }
        echo "$BROWSER_REPO_LINE" > "$BROWSER_REPO_FILE" || return 1
        apt-get update -qq || return 1
    fi
    if brave_installed; then
        apt-get install -y -qq --only-upgrade brave-browser
    else
        apt-get install -y -qq brave-browser xdg-utils
    fi
}

# Links reach the browser through www-browser, xdg-open and Xfce's helper. A
# browser the user chose stays; firefox is what older versions of this script set.
default_browser() {
    local home rc alt cur
    home="$(user_home "$CLAUDE_USER")"; rc="${home}/.config/xfce4/helpers.rc"
    cur="$(sed -n 's/^WebBrowser=//p' "$rc" 2>/dev/null | tail -1 || true)"
    [[ -z "$cur" || "$cur" == firefox ]] || return 0
    for alt in www-browser x-www-browser; do
        update-alternatives --install "/usr/bin/${alt}" "$alt" /usr/bin/brave-browser-stable 201 >/dev/null
        update-alternatives --set "$alt" /usr/bin/brave-browser-stable >/dev/null
    done
    as_user "$CLAUDE_USER" xdg-mime default brave-browser.desktop text/html x-scheme-handler/http x-scheme-handler/https 2>/dev/null || true
    # Xfce's own Brave entry looks for a command named brave, which the .deb does not have.
    mkdir -p "${rc%/*}" "${home}/.local/share/xfce4/helpers"
    cat > "${home}/.local/share/xfce4/helpers/brave-browser.desktop" <<'EOF'
[Desktop Entry]
Version=1.0
Type=X-XFCE-Helper
NoDisplay=true
Name=Brave
Icon=brave-browser
X-XFCE-Category=WebBrowser
X-XFCE-Binaries=brave-browser;
X-XFCE-Commands=%B;
X-XFCE-CommandsWithParameter=%B "%s";
EOF
    touch "$rc"
    sed -i '/^WebBrowser=/d' "$rc"
    echo "WebBrowser=brave-browser" >> "$rc"
    chown -R "$CLAUDE_USER:" "${home}/.config" "${home}/.local/share/xfce4"
    ok "Brave is the default browser."
}

# One step of the caller's bar.
install_browser() {
    local label="Installing Brave"
    export DEBIAN_FRONTEND=noninteractive
    brave_installed && label="Updating Brave"
    step "$label" get_brave || return 1
    default_browser
}

# --- Settings ----------------------------------------------------------------
set_streaming() { # set_streaming performance|balanced|quality
    load_conf
    [[ -n "${CLAUDE_USER:-}" && -f "$DESKTOP_SERVICE_FILE" ]] || fail "Desktop not installed. Run Install first."
    CLAUDE_STREAM="$1"
    save_conf
    if [[ "$(screen_by)" == selkies ]]; then
        info "Saved. It applies once KasmVNC is on again."
        return 0
    fi
    write_kasm_config
    ok "Streaming set to $(stream_label "$1"). Reload the desktop page in the browser."
}

# set_screen kasmvnc|selkies: who makes the screen. Both are kept installed, so either way is one choice back.
set_screen() {
    load_conf
    [[ -n "${CLAUDE_USER:-}" && -f "$DESKTOP_SERVICE_FILE" ]] || fail "Desktop not installed. Run Install first."
    [[ -n "$(pkg_ver selkies)" && -s "$SELKIES_PW_FILE" ]] || fail "Selkies is not set up yet. Run Install first."
    CLAUDE_SCREEN="$1"
    save_conf
    write_desktop || fail "KasmVNC is on again. Choose Logs to see why Selkies stopped."
    if [[ "$1" == selkies ]]; then ok "Selkies runs the desktop alone. Reload the desktop page."
    else ok "KasmVNC is on again: both addresses work. Reload the desktop page."; fi
}

# The KasmVNC row of Settings: asks first, as either way the desktop restarts.
flip_screen() {
    local to=selkies word=off
    if [[ "$(screen_by)" == selkies ]]; then to=kasmvnc; word=on; fi
    if ! confirm "Turn KasmVNC ${word}? The desktop restarts and open apps close." "N"; then
        cancelled "KasmVNC unchanged"
        return 0
    fi
    set_screen "$to"
}

# kasm_on: "on" while KasmVNC makes the screen
kasm_on() { if [[ -f "$DESKTOP_SERVICE_FILE" && "$(screen_by)" == kasmvnc ]]; then echo on; else echo off; fi; }

# stream_on Performance|Balanced|Quality: "on" for the mode in use
stream_on() {
    if [[ -f "$DESKTOP_SERVICE_FILE" && "$(stream_label "${CLAUDE_STREAM:-$STREAM_DEFAULT}")" == "$1" ]]; then echo on; else echo off; fi
}

# do_settings [performance|balanced|quality|ip]; no argument shows the menu.
do_settings() {
    case "${1:-}" in
        performance|balanced|quality) set_streaming "$1"; return 0 ;;
        kasmvnc-on)                   set_screen kasmvnc; return 0 ;;
        kasmvnc-off)                  set_screen selkies; return 0 ;;
        ip)                           do_static_ip; return 0 ;;
        "") ;;
        *) fail "Unknown setting '$1'. See the header of this script for the list." ;;
    esac
    while true; do
        load_conf
        banner "Settings"
        if [[ ! -f "$DESKTOP_SERVICE_FILE" ]]; then info "Streaming: desktop not installed"
        elif [[ "$(screen_by)" == selkies ]]; then info "Selkies runs the desktop alone. KasmVNC brings both addresses back."
        else info "After a stream change, reload the desktop page in the browser."; fi
        MENU_QUICK=1
        # The stream modes are KasmVNC's: they show only while it makes the screen
        if [[ "$(screen_by)" == selkies ]]; then
            menu "KasmVNC|[$(kasm_on)]" "Fix VM IP" "Back"
        else
            menu "Improve stream performance|[$(stream_on Performance)]" "Improve stream quality|[$(stream_on Quality)]" \
                 "Balance stream|[$(stream_on Balanced)]" "KasmVNC|[$(kasm_on)]" "Fix VM IP" "Back"
        fi
        # The mode in use can be picked too: that applies what a newer version of this script changed in it
        case "$CHOICE" in
            "Improve stream performance") set_streaming performance; menu_stay ;;
            "Improve stream quality")     set_streaming quality; menu_stay ;;
            "Balance stream")             set_streaming balanced; menu_stay ;;
            KasmVNC)                      flip_screen; menu_stay ;;
            "Fix VM IP")                  do_static_ip ;;
            Back)                         return 0 ;;
        esac
    done
}

# --- Connectors --------------------------------------------------------------
# External accounts Claude Code on this VM can use. The claude.ai connectors do
# not reach a session that runs here, so each one is logged in on the VM itself.

# The user Claude runs as (saved settings, else the sudo caller, else uid 1000).
claude_user() {
    load_conf
    local u="${CLAUDE_USER:-}"
    if [[ -z "$u" ]]; then
        u="${SUDO_USER:-}"
        [[ -z "$u" || "$u" == "root" ]] && u="$(getent passwd 1000 | cut -d: -f1 || true)"
    fi
    echo "$u"
}

# "logged in as <account>" | "not connected" | "gh not installed"
gh_state() {
    local u="$1" acct
    command -v gh >/dev/null || { echo "not connected (gh not installed)"; return; }
    acct="$(as_user "$u" gh api user --jq .login 2>/dev/null || true)"
    [[ -n "$acct" ]] && echo "logged in as ${acct}" || echo "not connected"
}

connect_github() {
    local u; u="$(claude_user)"
    [[ -n "$u" ]] || fail "Could not work out which user Claude runs as. Run Install first."
    if ! command -v gh >/dev/null; then
        working "Installing the GitHub command-line tool (gh)..."
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -qq
        apt-get install -y -qq gh >/dev/null 2>&1 || fail "Could not install gh."
        ok "GitHub command-line tool installed"
    fi
    echo ""
    info "Logging '${u}' in to GitHub. Open the link below on any device,"
    cont "sign in, enter the one-time code shown, then come back here."
    echo ""
    as_user "$u" gh auth login --hostname github.com --git-protocol https --web </dev/tty         || fail "GitHub login did not complete. Run Connectors again to retry."
    as_user "$u" gh auth setup-git >/dev/null 2>&1 || warn "Could not wire git to gh; 'git push' may still ask for a password."
    ok "GitHub: $(gh_state "$u"). Claude Code on this VM can now read and push repos."
}

disconnect_github() {
    local u; u="$(claude_user)"
    command -v gh >/dev/null || { cancelled "GitHub is not connected"; return 0; }
    confirm "Log '${u}' out of GitHub on this VM?" "N" || { cancelled "Cancelled"; return 0; }
    as_user "$u" gh auth logout --hostname github.com >/dev/null 2>&1 || true
    ok "GitHub disconnected. (The gh tool stays installed; reconnect any time.)"
}

do_connectors() {
    case "${1:-}" in
        github)     connect_github; return 0 ;;
        github-off) disconnect_github; return 0 ;;
        "") ;;
        *) fail "Unknown connector '$1'. Use: github | github-off" ;;
    esac
    local u g=""; u="$(claude_user)"
    while true; do
        banner "Connectors"
        [[ -n "$g" ]] || { busy "Checking GitHub..."; g="$(gh_state "$u")"; busy_done; }
        info "GitHub: ${g}"
        menu "Connect GitHub" "Disconnect GitHub" "Back"
        # The status line shows the result
        case "$CHOICE" in
            "Connect GitHub")    connect_github; g=""; menu_stay ;;
            "Disconnect GitHub") disconnect_github; (( _CANCELLED )) || g=""; menu_stay ;;
            Back)                return 0 ;;
        esac
    done
}

desktop_remove() {
    systemctl disable --now "$SELKIES_SERVICE" >/dev/null 2>&1 || true
    systemctl disable --now "$DESKTOP_SERVICE" >/dev/null 2>&1 || true
    rm -f "$SELKIES_SERVICE_FILE" "$DESKTOP_SERVICE_FILE"
    systemctl daemon-reload
    apt-get remove -y -qq claude-desktop >/dev/null 2>&1 || true
    rm -f "$DESKTOP_REPO_FILE"
    [[ -n "${CLAUDE_USER:-}" ]] && rm -f "$(autostart_file "$CLAUDE_USER")"
    ok "Claude Desktop and its service removed."

    if confirm "Also remove KasmVNC, Selkies, the sleep mask and the XFCE desktop?" "N"; then
        remove_autologin
        if [[ -n "${CLAUDE_USER:-}" ]]; then
            local home; home="$(user_home "$CLAUDE_USER")"
            rm -rf "$(noblank_file "$CLAUDE_USER")" "${home}/.vnc" "${home}/.kasmpasswd"
        fi
        rm -rf "${SELKIES_PW_FILE%/*}"
        # shellcheck disable=SC2086
        systemctl unmask $SLEEP_TARGETS >/dev/null 2>&1 || true
        # shellcheck disable=SC2086
        apt-get remove -y -qq kasmvncserver selkies $DESKTOP_PKGS lightdm lightdm-gtk-greeter >/dev/null 2>&1 || true
        if brave_installed && confirm "Also remove the Brave browser?" "N"; then
            update-alternatives --remove www-browser /usr/bin/brave-browser-stable >/dev/null 2>&1 || true
            apt-get remove -y -qq brave-browser brave-keyring >/dev/null 2>&1 || true
            rm -f "$BROWSER_REPO_FILE" "$BROWSER_KEY_FILE"
        fi
        apt-get autoremove -y -qq >/dev/null 2>&1 || true
        ok "KasmVNC, Selkies and the desktop removed."
    fi
}

# --- Uninstall ---------------------------------------------------------------
do_uninstall() {
    local removed=0
    load_conf
    if [[ -n "$(pkg_ver claude-desktop)" ]] && confirm "Remove Claude Desktop and its browser desktop?" "Y"; then
        desktop_remove; removed=1
    fi
    if [[ -n "${CLAUDE_USER:-}" ]] && confirm "Remove Claude Code and its login for '${CLAUDE_USER}'?" "N"; then
        local home; home="$(user_home "$CLAUDE_USER")"
        remove_rc
        rm -rf "${home}/.local/bin/claude" "${home}/.local/share/claude" "${home}/.claude" "${home}/.claude.json"
        removed=1
        ok "Claude Code removed; the files in ${CLAUDE_WORKDIR:-the folder} stay"
    fi
    [[ -f "$DESKTOP_SERVICE_FILE" || ( -n "${CLAUDE_USER:-}" && -x "$(claude_bin "$CLAUDE_USER")" ) ]] || rm -f "$CONF_FILE"
    (( removed )) || cancelled "Nothing removed"
}

# --- Logs --------------------------------------------------------------------
# Browser connects and disconnects with KasmVNC's reason. KasmVNC empties its
# log at every start, so the service saves these lines to CONN_LOG first.
desktop_connections() { # desktop_connections <lines>
    local u vnc out
    u="$(claude_user)"
    [[ -n "$u" ]] || { echo "(desktop not installed)"; return 0; }
    vnc="$(user_home "$u")/.vnc"
    out="$( { cat "${vnc}/${CONN_LOG}" 2>/dev/null; grep -h "Connections:" "$vnc"/*:*.log 2>/dev/null; } | tail -n "$1" || true)"
    echo "${out:-(none recorded yet; run Install once to start recording)}"
}

# Last lines of the desktop service, so nobody has to remember journalctl.
do_logs() {
    banner "Logs"
    info "${DESKTOP_SERVICE} (latest last)"
    journalctl -u "$DESKTOP_SERVICE" -n 25 --no-pager -o short 2>/dev/null | cont || true
    echo ""
    if [[ -f "$SELKIES_SERVICE_FILE" ]]; then
        info "${SELKIES_SERVICE} (latest last)"
        journalctl -u "$SELKIES_SERVICE" -n 10 --no-pager -o short 2>/dev/null | cont || true
        echo ""
    fi
    info "Browser desktop connections (latest last)"
    desktop_connections 25 | sed 's/^ *//' | cont
}

# Main menu status line: is the desktop, and with it the Claude app, up?
desktop_summary() {
    local ip
    if [[ ! -f "$DESKTOP_SERVICE_FILE" ]]; then
        info "Not installed yet. Choose Install."
    elif systemctl is-active --quiet "$DESKTOP_SERVICE"; then
        load_conf   # for the port in use
        ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
        if [[ "$(screen_by)" == selkies ]] || { [[ -f "$SELKIES_SERVICE_FILE" ]] && systemctl is-active --quiet "$SELKIES_SERVICE"; }; then
            ok "Desktop running: https://${ip}:${SELKIES_PORT}"
        else
            ok "Desktop running: https://${ip}:${DESKTOP_PORT}"
        fi
    else
        warn "Desktop not running. Choose Logs."
    fi
}

# --- Dispatch ----------------------------------------------------------------
# Under `bash -c "$(wget ...)" install` the first word lands in $0: take it when it names an action.
case "$0" in
    install|status|update|settings|connectors|logs|uninstall) set -- "$0" "$@" ;;
esac
case "${1:-}" in
    install)   do_install;    exit 0 ;;
    status)    do_status;     exit 0 ;;
    update)    do_update;     exit 0 ;;
    settings)  do_settings "${2:-}"; exit 0 ;;
    connectors) do_connectors "${2:-}"; exit 0 ;;
    logs)      do_logs;       exit 0 ;;
    uninstall) do_uninstall;  exit 0 ;;
    "")        ;;
    *)         echo "Use: install | status | update | settings [performance|balanced|quality|kasmvnc-on|kasmvnc-off|ip]" >&2
               echo "     connectors [github|github-off] | logs | uninstall" >&2
               fail "Unknown option '$1'" ;;
esac

while true; do
    banner "Claude Ubuntu"
    desktop_summary
    # Main menu
    menu "Install" "Status" "Update" "Settings" "Connectors" "Logs" "Uninstall"
    case "$CHOICE" in
        Install)    do_install ;;
        Status)     do_status ;;
        Update)     do_update ;;
        Settings)   do_settings ;;
        Connectors) do_connectors ;;
        Logs)       do_logs ;;
        Uninstall)  do_uninstall ;;
    esac
done
