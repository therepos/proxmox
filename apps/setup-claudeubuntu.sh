#!/usr/bin/env bash
# bash <(wget -qLO- https://github.com/therepos/proxmox/raw/main/apps/setup-claudeubuntu.sh?$(date +%s))
# Name: Claude
# Purpose: Installs Claude Code (Remote Control) and Claude Desktop in Ubuntu VM.
# =============================================================================
# Usage:
#   setup-claudeubuntu.sh                                             Menu
#   setup-claudeubuntu.sh install                                     Install Claude Code and Claude Desktop
#   setup-claudeubuntu.sh status                                      Show services, versions and settings
#   setup-claudeubuntu.sh update                                      Update Claude Code and Claude Desktop
#   setup-claudeubuntu.sh settings [performance|balanced|quality|ip]  Stream mode or fixed VM IP
#   setup-claudeubuntu.sh connectors [github|github-off]              Connect or disconnect GitHub
#   setup-claudeubuntu.sh logs                                        Show recent log lines
#   setup-claudeubuntu.sh uninstall                                   Remove the desktop and the service
#
# Note: bookmark for a weak laptop https://<host-ip>:8444/?kasmvnc_mode_preference=image
# Note: env CLAUDE_USER, CLAUDE_WORKDIR, CLAUDE_RC_NAME, CLAUDE_DESKTOP_PORT
# =============================================================================
SCRIPT_VERSION="2026.12.30.3"

set -euo pipefail

# --- Variables ---------------------------------------------------------------
SERVICE_NAME="claude-rc"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
CONF_FILE="/etc/claude-rc.conf"
TMUX_SESSION="claude"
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
#                quality 5-7, panel ignored, scroll detection off (smooth
#                scrolling in the Claude app rarely matches whole-line moves).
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
  _CB=$'\033[96m'; _CT=$'\033[1;96m'; _CH=$'\033[97m'; _CD=$'\033[90m'
else
  _CK=''; _CI=''; _CW=''; _CE=''; _C0=''; _CB=''; _CT=''; _CH=''; _CD=''
fi
ok()   { printf '%s[ OK ]%s %s\n' "$_CK" "$_C0" "$*"; }
info() { printf '%s[INFO]%s %s\n' "$_CI" "$_C0" "$*"; }
_WARNED=0  # 1 once warn ran since the last menu choice (menu_stay)
warn() { _WARNED=1; printf '%s[WARN]%s %s\n' "$_CW" "$_C0" "$*" >&2; }
fail() { busy_done; printf '%s[FAIL]%s %s\n' "$_CE" "$_C0" "$*" >&2; exit 1; }
# Wrong machine: one FAIL line that says where to run it. need_host for a host-only script, need_vm "Docker" for a VM one.
is_pve_host() { [[ -f /etc/pve/.version ]] || command -v pveversion >/dev/null 2>&1; }
need_host() { is_pve_host || fail "Run this on the Proxmox host, not a VM or container."; }
need_vm() { ! is_pve_host || fail "Run this on the ${1:-Ubuntu} VM, not the Proxmox host."; }
# A live line (spinner, label, time) while a quiet check runs: busy "Checking X..."; ...; busy_done (terminal only).
BUSY_PID=""
busy() {
  busy_done
  [[ -t 1 || -n "${FORCE_COLOR:-}" ]] && { true >/dev/tty; } 2>/dev/null || return 0
  local msg="$1" parent=$$
  ( f=$'|/-\\'; i=0; t0=$SECONDS
    while kill -0 "$parent" 2>/dev/null; do
      t=$(( SECONDS - t0 ))
      printf '\r\033[2K  %s %s  %d:%02d' "${f:i%4:1}" "$msg" $(( t / 60 )) $(( t % 60 ))
      i=$(( i + 1 )); sleep 0.25
    done ) 2>/dev/null >/dev/tty &
  BUSY_PID=$!
}
busy_done() {
  [[ -n "$BUSY_PID" ]] || return 0
  kill "$BUSY_PID" 2>/dev/null || true; wait "$BUSY_PID" 2>/dev/null || true; BUSY_PID=""
  { printf '\r\033[2K' >/dev/tty; } 2>/dev/null || true
}
_RULE='================================================='
# The main menu's title shows SCRIPT_VERSION: the title menu draws without Back (_MENU_MAIN), or before that the
# first title without " > " in a script not started from a menu
_banner() {
  local v=''
  [[ -n "${_MENU_MAIN:-}" || "$*" == *" > "* || -n "${MENU_FROM+x}" ]] || _MENU_MAIN="$*"
  [[ -z "${SCRIPT_VERSION:-}" || "$*" != "${_MENU_MAIN:-}" ]] || v="  ${_C0}${_CD}v$SCRIPT_VERSION"
  printf '\n%s%s%s\n%s  %s%s%s\n%s%s%s\n' "$_CB" "$_RULE" "$_C0" "$_CT" "$*" "$v" "$_C0" "$_CB" "$_RULE" "$_C0"
}
# With the menu block, a banner after a result first waits for Back/Main menu/Exit, then starts a clean screen.
banner() { if declare -F _menu_banner >/dev/null; then _menu_banner "$*"; else _banner "$*"; fi; }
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
_step_tty() { [[ -t 1 ]] && return 0; [[ -n "${FORCE_COLOR:-}" ]] && { true >/dev/tty; } 2>/dev/null; }
_step_line() {
  local f=$'|/-\\' bar='' left='' fill=0 width=30
  if (( STEP_TOTAL > 0 )); then
    fill=$(( (STEP_N - 1) * width / STEP_TOTAL ))
    printf -v bar '%*s' "$fill" ''; bar="${bar// /█}"
    printf -v left '%*s' $(( width - fill )) ''; left="${left// /░}"
    printf '\r  %s%s%s%s%s  %s%d of %d   %s  %s%s\033[K' "$_CB" "$bar" "$_CD" "$left" "$_C0" \
      "$_CH" "$STEP_N" "$STEP_TOTAL" "${f:$1 % 4:1}" "$(_step_mmss "$2")" "$_C0"
  else
    printf '\r  %s%s  %s%s\033[K' "$_CH" "${f:$1 % 4:1}" "$(_step_mmss "$2")" "$_C0"
  fi
}
_step_start() {
  if (( STEP_TOTAL > 0 )); then info "${STEP_N} of ${STEP_TOTAL}  $1"; else info "$1"; fi
}
step() {
  local label="$1" pid rc=0 t0=$SECONDS fr=0 live=0 old t quiet="${STEP_QUIET:-0}" beat=15
  shift
  STEP_N=$(( STEP_N + 1 ))
  printf '\n=== %s (%s) ===\n' "$label" "$(date '+%F %T')" >>"$STEP_LOG"
  _step_tty && live=1
  if (( live )); then
    printf '  %s%s%s\n' "$_CH" "$label" "$_C0" >/dev/tty
  else
    _step_start "$label"
  fi
  if (( live || quiet )); then
    ( "$@" ) >>"$STEP_LOG" 2>&1 </dev/null &
  else
    ( set -o pipefail; { "$@"; } 2>&1 </dev/null | tee -a "$STEP_LOG" ) &
  fi
  pid=$!
  old="$(trap -p INT)"
  # shellcheck disable=SC2064  # pid is fixed now
  trap "kill $pid 2>/dev/null; printf '\n'; exit 130" INT
  while kill -0 "$pid" 2>/dev/null; do
    if (( live )); then _step_line "$fr" $(( SECONDS - t0 )) >/dev/tty
    elif (( SECONDS - t0 >= beat )); then
      printf '       still working  %s\n' "$(_step_mmss "$beat")"; beat=$(( beat + 15 ))
    fi
    fr=$(( fr + 1 )); sleep 0.25
  done
  wait "$pid" || rc=$?
  if [[ -n "$old" ]]; then eval "$old"; else trap - INT; fi
  t="$(_step_mmss $(( SECONDS - t0 )))"
  (( live )) && printf '\r\033[K\033[1A\033[K' >/dev/tty
  if (( rc == 0 )); then
    (( quiet )) || printf '%s[ OK ]%s %-34s %s%s%s\n' "$_CK" "$_C0" "$label" "$_CD" "$t" "$_C0"
    return 0
  fi
  printf '%s[FAIL]%s %-34s %s%s%s\n' "$_CE" "$_C0" "$label" "$_CD" "$t" "$_C0" >&2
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
    IFS= read -rsn1 -t 0.2 _k </dev/tty && break
    _rc=$?
    (( ! _MENU_SIG )) || _menu_echo_on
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
_MENU_GL=(); _MENU_HASBACK=0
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
  local cur="$1" anc="$2" p="$3" w="$4" range="$5" eol="$6" i=0 o name desc lead kc nc pk="" cols v lo hi
  shift 6
  lo=$(( anc && anc < cur ? anc : cur )); hi=$(( anc > cur ? anc : cur ))
  (( p )) && pk=" [$(_menu_glyph "$p")]"
  cols="$(stty size </dev/tty 2>/dev/null || true)"; cols="${cols#* }"; [[ "$cols" =~ ^[0-9]+$ ]] || cols=0
  _MENU_LINES=0
  for o in "$@"; do
    i=$((i + 1)); name="${o%%|*}"; desc=""; [[ "$o" == *"|"* ]] && desc="${o#*|}"
    lead="$_ML"; kc="$_MX"; nc="$_CH"; [[ "$name" == Back || "$name" == More ]] && nc="$_CD"
    if (( cur && i >= lo && i <= hi )); then if [[ -n "$_MK" ]]; then kc="$_MK"; else lead="> "; fi; fi
    printf '%s%s %s' "$lead" "$(_menu_key "$(_menu_glyph "$i")" "$kc")" "$nc"
    if [[ -n "$desc" ]]; then                # a toggle's [on] in green, the rest dimmed
      if [[ "$desc" == "[on]"* ]]; then printf '%-*s%s  %s[on]%s%s' "$w" "$name" "$_C0" "$_CK" "$_CD" "${desc:4}"
      else printf '%-*s%s  %s%s' "$w" "$name" "$_C0" "$_CD" "$desc"; fi
    else printf '%s' "$name"; fi
    printf '%s%s\n' "$_C0" "$eol"
    v=$(( 6 + (${#desc} ? w + 2 + ${#desc} : ${#name}) ))   # visible width; a wider row wraps
    _MENU_LINES=$(( _MENU_LINES + (cols ? (v - 1) / cols + 1 : 1) ))
  done
  if (( _MENU_HASBACK )); then           # its own row above Exit, counted so an arrow redraws it too
    printf '%s %sMain menu%s%s\n' "$(_menu_key Esc "$_MX")" "$_CD" "$_C0" "$eol"; _MENU_LINES=$((_MENU_LINES + 1))
  fi
  printf '%s%s %sExit%s' "$_ML" "$(_menu_key 0 "$_MX")" "$_CD" "$_C0"
  printf '%s\n%s\n' "$eol" "$eol"
  printf '  %sChoose %s%s:%s %s' "$_CH" "$range" "$pk" "$_C0" "$eol"
}
# MENU_DEFAULT=<option> on the line before menu: Enter picks that option this once (Done in a checklist),
# while Space picks the highlighted row. MENU_MULTI=1 on the line before menu allows a Shift range.
# MENU_QUICK=1: on/off rows flip without the short wait, for a list of switches that ask nothing (a checklist has it).
# _MENU_VIA says how the row was picked (key, space or enter), for a list where a key opens and Space marks.
menu() {
  local o i=0 w=0 n m=0 k cur=0 anc=0 dflt=0 pick=0 rng=0 range multi="${MENU_MULTI:-}" quick="${MENU_QUICK:-}${MENU_MULTI:-}${MENU_DEFAULT:-}" t _mr=() _mm=() _mb=()
  # More and Back always come last, More above Back, whatever order the caller gives
  for o in "$@"; do case "${o%%|*}" in More) _mm+=("$o") ;; Back) _mb+=("$o") ;; *) _mr+=("$o") ;; esac; done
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
  (( n <= ${#keys} )) || { warn "Too many options for one-key choice."; exit 1; }
  _MENU_PENDING=0; _MENU_BACK=0
  for o in "$@"; do
    i=$((i + 1)); o="${o%%|*}"; (( ${#o} > w )) && w=${#o}
    case "$o" in Back) _MENU_GL[i]='<' ;; More) _MENU_GL[i]='>' ;; *) m=$((m + 1)); _MENU_GL[i]="${keys:m-1:1}" ;; esac
    [[ -n "$last" && "$o" == "$last" ]] && cur=$i
    [[ -n "$alast" && "$o" == "$alast" ]] && anc=$i
    [[ -n "${MENU_DEFAULT:-}" && "$o" == "$MENU_DEFAULT" ]] && dflt=$i
  done
  MENU_DEFAULT=""; MENU_MULTI=""; MENU_QUICK=""
  # A range picked last time stays highlighted when the caller shows the menu again
  [[ -n "$multi" ]] && (( cur && anc != cur )) || anc=0
  # A checklist starts on row 1, so Space works at once; Enter there is MENU_DEFAULT, never the highlight
  (( cur || ! dflt )) || cur=1
  # The range leaves out Back and More (shown as < and >)
  if (( m == 0 )); then range="0"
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
# banner, status line and prompt stay on screen: 5 to 30, 30 without a terminal
menu_per(){
  local s; s="$(stty size </dev/tty 2>/dev/null || true)"; s="${s%% *}"
  if [[ ! "$s" =~ ^[0-9]+$ ]] || (( s == 0 )); then echo 30; return 0; fi
  s=$(( s - 10 - ${1:-0} ))
  if (( s < 5 )); then s=5; elif (( s > 30 )); then s=30; fi
  echo "$s"
}
# choose_long <status> <option>...: like menu … "Back" for a list of any length: a page fits the terminal
# (menu_per), More for the next, Back to the previous page; the status line shows the page. Menus hold at most 35 options.
choose_long(){
  local _cs="$1" _ct="$_MENU_TITLE" _cn _cp=0 _cq _co=(); shift
  _cn=$(menu_per 2)
  local _ca=("$@"); _cq=$(( (${#_ca[@]} + _cn - 1) / _cn ))
  while true; do
    _co=("${_ca[@]:_cp*_cn:_cn}"); if (( _cp + 1 < _cq )); then _co+=("More"); fi
    menu_back; banner "$_ct"
    if (( _cq > 1 )); then info "$_cs. Page $((_cp + 1)) of $_cq"; else info "$_cs"; fi
    menu "${_co[@]}" "Back"
    case "$CHOICE" in
      "More") _cp=$((_cp + 1)) ;;
      "Back") if (( _cp && ! _MENU_HOME )); then _cp=$((_cp - 1)); else return 0; fi ;;
      *)      return 0 ;;
    esac
  done
}
# <<< menu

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

# ask "Prompt" "default" -> echoes the answer (default when empty)
ask() {
    local p="$1" def="${2:-}" in
    if [[ -n "$def" ]]; then
        read -rp "  $p [$def]: " in </dev/tty || in=""
    else
        read -rp "  $p: " in </dev/tty || in=""
    fi
    echo "${in:-$def}"
}

# confirm "Question" "Y|N" -> 0 for yes
confirm() {
    local q="$1" def="${2:-N}" in hint="[y/N]"
    [[ "$def" == "Y" ]] && hint="[Y/n]"
    read -rp "  $q $hint: " in </dev/tty || in=""
    in="${in:-$def}"
    [[ "$in" =~ ^[Yy]$ ]]
}

# Load settings so status/update/uninstall reuse them. Order: the saved config
# (written by Install), else values read back from an existing service file
# (a setup done by hand), else nothing. SETTINGS_SRC records which one won.
load_conf() {
    SETTINGS_SRC="none"
    if [[ -f "$CONF_FILE" ]]; then
        # shellcheck disable=SC1090
        source "$CONF_FILE"
        SETTINGS_SRC="$CONF_FILE"
    elif [[ -f "$SERVICE_FILE" ]]; then
        CLAUDE_USER="$(awk -F= '/^User=/{print $2; exit}' "$SERVICE_FILE")"
        CLAUDE_WORKDIR="$(awk -F= '/^WorkingDirectory=/{print $2; exit}' "$SERVICE_FILE")"
        CLAUDE_RC_NAME="$(grep -o -- '--name [^ '\'']*' "$SERVICE_FILE" | head -1 | cut -d' ' -f2)"
        SETTINGS_SRC="existing service (no ${CONF_FILE})"
    fi
    return 0
}

# Remote Control state, read from the live tmux screen of the service.
# Echoes: connected | not-connected | not-running
rc_state() {
    local u="$1" pane last
    as_user "$u" tmux has-session -t "$TMUX_SESSION" 2>/dev/null || { echo "not-running"; return; }
    pane="$(as_user "$u" tmux capture-pane -p -t "$TMUX_SESSION" -S -300 2>/dev/null || true)"
    last="$(grep -iE 'connected|reconnecting|failed|error|log ?in' <<<"$pane" | tail -1)"
    if grep -qiE '(^|[^a-z])connected' <<<"$last" && ! grep -qiE 'not connected|disconnected|failed' <<<"$last"; then
        echo "connected"
    else
        echo "not-connected"
    fi
}

user_home()  { getent passwd "$1" | cut -d: -f6; }
claude_bin() { echo "$(user_home "$1")/.local/bin/claude"; }

# Run a command as the target user with their HOME and PATH.
as_user() {
    local u="$1"; shift
    sudo -H -u "$u" env PATH="$(user_home "$u")/.local/bin:/usr/local/bin:/usr/bin:/bin" "$@"
}

# --- Settings ----------------------------------------------------------------
pick_settings() {
    load_conf
    local def_user="${CLAUDE_USER:-${SUDO_USER:-}}"
    [[ -z "$def_user" || "$def_user" == "root" ]] && \
        def_user="$(getent passwd 1000 | cut -d: -f1)"

    echo ""
    info "Claude runs as a normal user (not root). It works inside one folder."
    CLAUDE_USER="$(ask "Run as user" "$def_user")"
    id "$CLAUDE_USER" &>/dev/null || fail "User '$CLAUDE_USER' does not exist."
    [[ "$CLAUDE_USER" != "root" ]] || fail "Pick a normal user, not root."

    CLAUDE_WORKDIR="$(ask "Working folder" "${CLAUDE_WORKDIR:-$DEFAULT_WORKDIR}")"
    [[ -d "$CLAUDE_WORKDIR" ]] || fail "No folder '$CLAUDE_WORKDIR'. First: setup-vm.sh > Mount VirtIO-FS share"
    as_user "$CLAUDE_USER" test -w "$CLAUDE_WORKDIR" || \
        warn "'$CLAUDE_USER' cannot write to $CLAUDE_WORKDIR: Claude is read-only"

    CLAUDE_RC_NAME="$(ask "Session name shown in the Claude app" "${CLAUDE_RC_NAME:-Server}")"
    [[ "$CLAUDE_RC_NAME" =~ ^[A-Za-z0-9._-]+$ ]] || fail "Use letters, digits, dot, dash or underscore only."

    save_conf
    ok "Settings saved to ${CONF_FILE}."
}

save_conf() {
    cat > "$CONF_FILE" <<EOF
CLAUDE_USER="${CLAUDE_USER}"
CLAUDE_WORKDIR="${CLAUDE_WORKDIR}"
CLAUDE_RC_NAME="${CLAUDE_RC_NAME}"
CLAUDE_STREAM="${CLAUDE_STREAM:-$STREAM_DEFAULT}"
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
    echo "$n"
}

install_packages() {
    export DEBIAN_FRONTEND=noninteractive
    step "Updating package lists" apt-get update -qq || fail "Could not update the package lists."
    step "Installing tmux and curl" apt-get install -y -qq tmux curl || fail "Could not install tmux and curl."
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

# Login and the two one-time questions (trust folder, enable Remote Control)
# need a human, so this step runs Remote Control once in the foreground.
first_run() {
    local bin home prev_dir=""
    bin="$(claude_bin "$CLAUDE_USER")"; home="$(user_home "$CLAUDE_USER")"

    # Set up before for this folder: the login and both answers are saved, so
    # the foreground check has nothing to ask. Asking again is the repair path.
    [[ -f "$SERVICE_FILE" ]] && prev_dir="$(awk -F= '/^WorkingDirectory=/{print $2; exit}' "$SERVICE_FILE")"
    local relogin=1
    if [[ -f "${home}/.claude/.credentials.json" ]]; then
        if [[ "$prev_dir" == "$CLAUDE_WORKDIR" ]]; then
            if ! confirm "Remote Control is already set up. Set it up again?" "N"; then
                ok "Keeping the existing login and Remote Control setup."
                return 0
            fi
        elif ! confirm "Already logged in. Log in again?" "N"; then
            ok "Using the existing login."
            relogin=0
        fi
    fi
    if (( relogin )); then
        echo ""
        info "Log in with your Claude account (Pro/Max). Choose the claude.ai option."
        info "The VM has no browser: open the link it shows on your phone or laptop,"
        info "sign in, then paste the code back here."
        echo ""
        as_user "$CLAUDE_USER" "$bin" auth login </dev/tty || fail "Login failed. Re-run Install to try again."
        ok "Logged in."
    fi

    echo ""
    info "One-time check: Remote Control starts in the foreground now."
    info "  - If asked 'Trust ${CLAUDE_WORKDIR}?' answer y"
    info "  - If asked 'Enable Remote Control?' answer y"
    info "  - When it shows 'Connected', press Ctrl+C. Setup then continues."
    echo ""
    confirm "Ready?" "Y" || fail "Cancelled."

    # A running service already serves the folder and the check would refuse
    # to start; stop it for now. write_service starts it again afterwards.
    if systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
        info "Stopping the running '${SERVICE_NAME}' service for the check..."
        systemctl stop "$SERVICE_NAME" 2>/dev/null || true
    fi
    as_user "$CLAUDE_USER" tmux kill-session -t "$TMUX_SESSION" 2>/dev/null || true

    # Let Ctrl+C stop only the child, not this script.
    trap ':' INT
    (cd "$CLAUDE_WORKDIR" && as_user "$CLAUDE_USER" "$bin" remote-control --name "$CLAUDE_RC_NAME" </dev/tty) || true
    trap - INT
    echo ""
    ok "One-time check done."
}

# Up for 5 seconds in a row. The service starts again by itself 30 seconds after
# a failed start, so wait for that second try too.
rc_stays_up() {
    local up=0 _
    for _ in $(seq 1 45); do
        sleep 1
        if systemctl is-active --quiet "$SERVICE_NAME"; then up=$(( up + 1 )); else up=0; fi
        (( up < 5 )) || return 0
    done
    return 1
}

# Claude's own last lines (the service logs them when it quits), else systemd's.
rc_reason() { # rc_reason <since, in epoch seconds>
    local out
    out="$(journalctl -t "$SERVICE_NAME" --since "@$1" -o cat --no-pager 2>/dev/null | grep '[[:alnum:]]' | tail -n 6 || true)"
    [[ -n "$out" ]] || out="$(journalctl -u "$SERVICE_NAME" --since "@$1" -o cat --no-pager 2>/dev/null | grep '[[:alnum:]]' | tail -n 6 || true)"
    printf '%s\n' "${out:-No reason in the system log.}" | sed 's/^[[:space:]]*/       /'
}

write_service() {
    local home tmux_bin; home="$(user_home "$CLAUDE_USER")"
    tmux_bin="$(command -v tmux)" || fail "tmux not found."

    # Wait for the shared folder only if it lives on a separate mount.
    local mount_dep=""
    local mnt; mnt="$(findmnt -n -o TARGET --target "$CLAUDE_WORKDIR" 2>/dev/null || true)"
    [[ -n "$mnt" && "$mnt" != "/" ]] && mount_dep="RequiresMountsFor=${mnt}"

    cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=Claude Code Remote Control
After=network-online.target
Wants=network-online.target
${mount_dep}

[Service]
Type=forking
User=${CLAUDE_USER}
Environment=HOME=${home}
Environment=PATH=${home}/.local/bin:/usr/local/bin:/usr/bin:/bin
WorkingDirectory=${CLAUDE_WORKDIR}
ExecStart=${tmux_bin} new-session -d -s ${TMUX_SESSION} -c ${CLAUDE_WORKDIR} 'claude remote-control --name ${CLAUDE_RC_NAME}; tmux capture-pane -p -S -40 | grep . | logger -t ${SERVICE_NAME}'
ExecStop=-${tmux_bin} kill-session -t ${TMUX_SESSION}
Restart=always
RestartSec=30

[Install]
WantedBy=multi-user.target
EOF

    # A leftover manual session would block the service from starting.
    as_user "$CLAUDE_USER" "$tmux_bin" kill-session -t "$TMUX_SESSION" 2>/dev/null || true

    systemctl daemon-reload
    systemctl enable "$SERVICE_NAME" >/dev/null 2>&1
    local since; since="$(date +%s)"
    systemctl restart "$SERVICE_NAME" || true
    rc_stays_up || { rc_reason "$since"; fail "Remote Control quits at start."; }
    ok "Boot service '${SERVICE_NAME}' enabled and running."
}

# Unattended steps first (packages take minutes), then the two steps that need
# a human (Claude login, browser password), then the services.
do_install() {
    banner "Install"
    pick_settings
    steps "$(install_steps)" "$STEPS_FILE"
    install_packages
    install_claude
    install_desktop
    first_run
    write_service
    set_kasm_password
    write_kasm_config
    print_done
}

print_done() {
    banner "Install Complete"
    echo ""
    echo "  Claude Code"
    echo "  Use it        Claude app -> Code tab -> tap '$(hostname)' under Devices"
    echo "                or https://claude.ai/code in any browser"
    echo "  Folder        ${CLAUDE_WORKDIR}"
    echo "  Live view     sudo -u ${CLAUDE_USER} tmux attach -t ${TMUX_SESSION}"
    echo "                (detach with Ctrl+B then D, never Ctrl+C)"
    echo "  Restart       sudo systemctl restart ${SERVICE_NAME}"
    echo ""
    echo "  Claude Desktop (browser)"
    echo "  Open          https://$(hostname -I 2>/dev/null | awk '{print $1}'):${DESKTOP_PORT}"
    echo "                (self-signed certificate: accept the browser warning)"
    echo "  Login         ${CLAUDE_USER} + the browser password you set"
    echo "  Remote        Cloudflare tunnel -> https://<host-ip>:${DESKTOP_PORT} with No TLS Verify,"
    echo "                behind Cloudflare Access"
    echo "  Keyring       if asked for a new keyring password, leave it BLANK"
    echo "  Streaming     $(stream_label "${CLAUDE_STREAM:-$STREAM_DEFAULT}") mode; change it under Settings"
    echo "  Restart       sudo systemctl restart ${DESKTOP_SERVICE}"
    echo ""
    echo "  Both start automatically on every boot."
    echo ""
}

# --- Status ------------------------------------------------------------------
do_status() {
    load_conf
    # No saved settings and no service: still check the usual user for an install.
    local u="${CLAUDE_USER:-}"
    if [[ -z "$u" ]]; then
        u="${SUDO_USER:-}"
        [[ -z "$u" || "$u" == "root" ]] && u="$(getent passwd 1000 | cut -d: -f1)"
    fi

    local bin="" ver="not installed" login="-" svc rc rc_txt tmux_txt gh_txt="-"
    if [[ -n "$u" ]]; then
        bin="$(claude_bin "$u")"
        if [[ -x "$bin" ]]; then
            ver="installed ($(as_user "$u" "$bin" --version 2>/dev/null | awk '{print $1; exit}'))  ${bin}"
            [[ -f "$(user_home "$u")/.claude/.credentials.json" ]] && login="logged in" || login="NOT logged in"
        fi
    fi
    tmux_txt="$(command -v tmux >/dev/null && echo installed || echo 'not installed')"
    [[ -n "$u" ]] && gh_txt="$(gh_state "$u")"

    if [[ -f "$SERVICE_FILE" ]]; then
        local act ena
        act="$(systemctl is-active "$SERVICE_NAME" 2>/dev/null || true)"
        ena="$(systemctl is-enabled "$SERVICE_NAME" 2>/dev/null || true)"
        svc="${SERVICE_NAME}  ${act:-unknown} / ${ena:-unknown}"
        [[ "$ena" == "enabled" ]] && svc+=" (starts on boot)"
    else
        svc="not set up"
    fi

    rc="$( [[ -n "$u" ]] && command -v tmux >/dev/null && rc_state "$u" || echo not-running )"
    case "$rc" in
        connected)     rc_txt="Connected  (name: ${CLAUDE_RC_NAME:-?})" ;;
        not-connected) rc_txt="Running, NOT connected  -> attach to see why, or re-run Install to log in" ;;
        *)             rc_txt="Not running"
                       if [[ "${act:-}" == activating || "${act:-}" == failed ]]; then
                           rc_txt+="  -> it quits at start; choose Logs to see why"
                       fi ;;
    esac

    banner "Status"
    row "Claude Code"    "$ver"
    row "Login"          "$login"
    row "GitHub"         "$gh_txt"
    row "tmux"           "$tmux_txt"
    row "Service"        "$svc"
    row "Remote Control" "$rc_txt"
    row "Desktop"        "$(desktop_state "$u")"
    row "Streaming"      "$( [[ -f "$DESKTOP_SERVICE_FILE" ]] && stream_label "${CLAUDE_STREAM:-$STREAM_DEFAULT}" || echo - )"
    row "User"           "${u:--}"
    row "Folder"         "${CLAUDE_WORKDIR:--}"
    row "LAN IP"         "$(hostname -I 2>/dev/null | awk '{print $1}')"
    banner "Settings        ${SETTINGS_SRC}"
    echo ""
}

# --- Update ------------------------------------------------------------------
restart_remote() {
    if [[ -f "$SERVICE_FILE" && -n "${CLAUDE_WORKDIR:-}" && -n "${CLAUDE_RC_NAME:-}" ]]; then
        write_service
    else
        systemctl restart "$SERVICE_NAME"
    fi
}

do_update() {
    load_conf
    [[ -n "${CLAUDE_USER:-}" ]] || fail "Not installed. Run Install first."
    local bin total=2 failed=0 old new brave done_in note=""
    bin="$(claude_bin "$CLAUDE_USER")"
    [[ -x "$bin" ]] || fail "Claude Code not found at $bin."
    old="$(pkg_ver claude-desktop)"
    [[ -z "$old" ]] || total=5

    export DEBIAN_FRONTEND=noninteractive
    # In Webmin apt's output would bury the steps; it goes to the log, and a failed step still shows its last lines.
    _step_tty || local STEP_QUIET=1
    steps "$total" "$STEPS_FILE"
    step "Updating Claude Code" as_user "$CLAUDE_USER" "$bin" update || failed=$(( failed + 1 ))
    step "Restarting Remote Control" restart_remote || failed=$(( failed + 1 ))
    if [[ -n "$old" ]]; then
        step "Updating package lists" apt-get update -qq || failed=$(( failed + 1 ))
        step "Updating Claude Desktop" apt-get install -y -qq --only-upgrade claude-desktop || failed=$(( failed + 1 ))
        install_browser || failed=$(( failed + 1 ))
    fi
    done_in="$(steps_time)"

    new="$(pkg_ver claude-desktop)"; brave="$(pkg_ver brave-browser)"
    ok "Claude Code $(as_user "$CLAUDE_USER" "$bin" --version 2>/dev/null | awk '{print $1; exit}' || true)${new:+, Claude Desktop ${new}}${brave:+, Brave ${brave}}"
    [[ "$new" == "$old" ]] || note=" Restart Claude Desktop to use it."
    if (( failed )); then
        warn "Update finished in ${done_in}, failed steps: ${failed}.${note}"
    else
        ok "Update finished in ${done_in}.${note}"
    fi
}

# --- Static IP ---------------------------------------------------------------
# Pins the VM's LAN address so tunnel routes survive reboots. Uses 'netplan try',
# which reverts automatically if you do not confirm within 120 seconds.
do_static_ip() {
    command -v netplan >/dev/null || fail "netplan not found (not Ubuntu?)."
    local iface cur_cidr cur_ip prefix gw mac new_ip dns
    iface="$(ip route show default | awk '{print $5; exit}')"
    [[ -n "$iface" ]] || fail "No default route found."
    cur_cidr="$(ip -4 -o addr show dev "$iface" | awk '{print $4; exit}')"
    cur_ip="${cur_cidr%/*}"; prefix="${cur_cidr#*/}"
    gw="$(ip route show default | awk '{print $3; exit}')"
    mac="$(cat "/sys/class/net/${iface}/address")"

    banner "Static IP"
    warn "Use the Proxmox console, not SSH/Webmin: the IP change cuts it off"
    echo "  Interface  ${iface}"
    echo "  Current    ${cur_cidr}  (gateway ${gw})"
    echo ""
    info "Pick a high address (e.g. .200-.250) the router is unlikely to hand out."
    new_ip="$(ask "Static IP" "$cur_ip")"
    [[ "$new_ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || fail "Invalid IP address."
    prefix="$(ask "Prefix length" "$prefix")"
    gw="$(ask "Gateway" "$gw")"
    dns="$(ask "DNS servers (comma separated)" "${gw}, 1.1.1.1")"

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
    netplan try --timeout 120 </dev/tty || true

    if ip -4 -o addr show dev "$iface" | grep -q " ${new_ip}/"; then
        ok "Static IP ${new_ip} active and saved."
        info "Update Cloudflare tunnel routes that used the old IP"
    else
        warn "New IP not active; restoring previous netplan files."
        find /etc/netplan -maxdepth 1 -name '*.yaml' -delete
        cp -a "$bak/." /etc/netplan/
        netplan apply || true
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
    echo "app ${ver}, ${DESKTOP_SERVICE} ${svc:-inactive}, https://$(hostname -I 2>/dev/null | awk '{print $1}'):${DESKTOP_PORT}, sleep ${masked}/4 masked"
}

# Earlier versions used LightDM auto-login on the console. KasmVNC replaces it;
# two sessions would start two copies of the app.
remove_autologin() {
    [[ -f "$AUTOLOGIN_FILE" ]] || systemctl is-enabled --quiet lightdm 2>/dev/null || return 0
    info "Switching off the console auto-login (KasmVNC replaces it)..."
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

# Browser login for KasmVNC: username = the Linux user, password asked here.
set_kasm_password() {
    local home pw pw2; home="$(user_home "$CLAUDE_USER")"
    if [[ -f "${home}/.kasmpasswd" ]] && ! confirm "Browser login already set. Change the password?" "N"; then
        return 0
    fi
    while true; do
        read -rsp "  Browser login password for '${CLAUDE_USER}' (min 6 chars): " pw </dev/tty; echo ""
        read -rsp "  Repeat: " pw2 </dev/tty; echo ""
        [[ "$pw" == "$pw2" && ${#pw} -ge 6 ]] && break
        warn "Passwords differ or are too short. Try again."
    done
    printf '%s\n%s\n' "$pw" "$pw" | as_user "$CLAUDE_USER" kasmvncpasswd -u "$CLAUDE_USER" -wo "${home}/.kasmpasswd" >/dev/null \
        || fail "Could not set the browser login."
    chmod 600 "${home}/.kasmpasswd"
    ok "Browser login set (user '${CLAUDE_USER}')."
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
    systemctl restart "$DESKTOP_SERVICE"
    sleep 5
    systemctl is-active --quiet "$DESKTOP_SERVICE" \
        || fail "KasmVNC failed to start. Run this again and choose Logs to see why."
    ok "Boot service '${DESKTOP_SERVICE}' enabled and running."
}

add_claude_desktop() {
    curl -fsSLo "$DESKTOP_KEY_FILE" "$DESKTOP_KEY_URL" || fail "Key download failed. Check access to downloads.claude.ai."
    gpg --show-keys --with-colons "$DESKTOP_KEY_FILE" 2>/dev/null | grep -q "^fpr:::::::::${DESKTOP_KEY_FPR}:" \
        || { rm -f "$DESKTOP_KEY_FILE"; fail "Signing key fingerprint mismatch. Not installing."; }
    echo "$DESKTOP_REPO_LINE" > "$DESKTOP_REPO_FILE" || return 1
    apt-get update -qq && apt-get install -y -qq claude-desktop
}

# Packages and files for the browser desktop. Idempotent; the browser password
# and the KasmVNC config are done afterwards by do_install.
install_desktop() {
    local home; home="$(user_home "$CLAUDE_USER")"
    info "Desktop runs as '${CLAUDE_USER}' via KasmVNC on port ${DESKTOP_PORT}"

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
        gpg --show-keys --with-colons "$BROWSER_KEY_FILE" 2>/dev/null | grep -q "^fpr:::::::::${BROWSER_KEY_FPR}:" \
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
    write_kasm_config
    ok "Streaming set to $(stream_label "$1"). Reload the desktop page in the browser."
}

# do_settings [performance|balanced|quality|ip]; no argument shows the menu.
do_settings() {
    local pick="${1:-}"
    if [[ -z "$pick" ]]; then
        load_conf
        banner "Settings"
        info "Streaming: $( [[ -f "$DESKTOP_SERVICE_FILE" ]] && stream_label "${CLAUDE_STREAM:-$STREAM_DEFAULT}" || echo 'desktop not installed' )"
        menu "Improve stream performance" "Improve stream quality" \
             "Balance stream" "Fix VM IP" "Back"
        case "$CHOICE" in
            "Improve stream performance") pick=performance ;;
            "Improve stream quality")     pick=quality ;;
            "Balance stream")             pick=balanced ;;
            "Fix VM IP")                  pick=ip ;;
            Back)                         return 0 ;;
        esac
    fi
    case "$pick" in
        performance|balanced|quality) set_streaming "$pick" ;;
        ip)                           do_static_ip ;;
        *) fail "Unknown setting '${pick}'. Use: performance | balanced | quality | ip" ;;
    esac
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
        [[ -z "$u" || "$u" == "root" ]] && u="$(getent passwd 1000 | cut -d: -f1)"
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
        info "Installing the GitHub command-line tool (gh)..."
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -qq
        apt-get install -y -qq gh >/dev/null 2>&1 || fail "Could not install gh."
    fi
    echo ""
    info "Logging '${u}' in to GitHub. Open the link below on any device,"
    echo "       sign in, enter the one-time code shown, then come back here."
    echo ""
    as_user "$u" gh auth login --hostname github.com --git-protocol https --web </dev/tty         || fail "GitHub login did not complete. Run Connectors again to retry."
    as_user "$u" gh auth setup-git >/dev/null 2>&1 || warn "Could not wire git to gh; 'git push' may still ask for a password."
    ok "GitHub: $(gh_state "$u"). Claude Code on this VM can now read and push your repos."
}

disconnect_github() {
    local u; u="$(claude_user)"
    command -v gh >/dev/null || { info "GitHub is not connected."; return 0; }
    confirm "Log '${u}' out of GitHub on this VM?" "N" || { cancelled "Cancelled"; return 0; }
    as_user "$u" gh auth logout --hostname github.com >/dev/null 2>&1 || true
    ok "GitHub disconnected. (The gh tool stays installed; reconnect any time.)"
}

do_connectors() {
    local pick="${1:-}"
    if [[ -z "$pick" ]]; then
        local u g; u="$(claude_user)"
        banner "Connectors"
        busy "Checking GitHub..."; g="$(gh_state "$u")"; busy_done
        info "GitHub: ${g}"
        menu "Connect GitHub" "Disconnect GitHub" "Back"
        case "$CHOICE" in
            "Connect GitHub")    pick=github ;;
            "Disconnect GitHub") pick=github-off ;;
            Back)                return 0 ;;
        esac
    fi
    case "$pick" in
        github)     connect_github ;;
        github-off) disconnect_github ;;
        *) fail "Unknown connector '${pick}'. Use: github | github-off" ;;
    esac
}

desktop_remove() {
    systemctl disable --now "$DESKTOP_SERVICE" >/dev/null 2>&1 || true
    rm -f "$DESKTOP_SERVICE_FILE"
    systemctl daemon-reload
    apt-get remove -y -qq claude-desktop >/dev/null 2>&1 || true
    rm -f "$DESKTOP_REPO_FILE"
    [[ -n "${CLAUDE_USER:-}" ]] && rm -f "$(autostart_file "$CLAUDE_USER")"
    ok "Claude Desktop and its service removed."

    if confirm "Also remove KasmVNC, the sleep mask and the XFCE desktop?" "N"; then
        remove_autologin
        if [[ -n "${CLAUDE_USER:-}" ]]; then
            local home; home="$(user_home "$CLAUDE_USER")"
            rm -rf "$(noblank_file "$CLAUDE_USER")" "${home}/.vnc" "${home}/.kasmpasswd"
        fi
        # shellcheck disable=SC2086
        systemctl unmask $SLEEP_TARGETS >/dev/null 2>&1 || true
        # shellcheck disable=SC2086
        apt-get remove -y -qq kasmvncserver $DESKTOP_PKGS lightdm lightdm-gtk-greeter >/dev/null 2>&1 || true
        if brave_installed && confirm "Also remove the Brave browser?" "N"; then
            update-alternatives --remove www-browser /usr/bin/brave-browser-stable >/dev/null 2>&1 || true
            apt-get remove -y -qq brave-browser brave-keyring >/dev/null 2>&1 || true
            rm -f "$BROWSER_REPO_FILE" "$BROWSER_KEY_FILE"
        fi
        apt-get autoremove -y -qq >/dev/null 2>&1 || true
        ok "KasmVNC and the desktop removed."
    fi
}

# --- Uninstall ---------------------------------------------------------------
do_uninstall() {
    load_conf
    if [[ -n "$(pkg_ver claude-desktop)" ]] && confirm "Remove Claude Desktop and its browser desktop?" "Y"; then
        desktop_remove
    fi
    confirm "Remove the '${SERVICE_NAME}' boot service?" "N" || { info "Boot service kept"; return 0; }
    systemctl disable --now "$SERVICE_NAME" 2>/dev/null || true
    rm -f "$SERVICE_FILE"
    systemctl daemon-reload
    [[ -n "${CLAUDE_USER:-}" ]] && as_user "$CLAUDE_USER" tmux kill-session -t "$TMUX_SESSION" 2>/dev/null || true
    ok "Service removed."

    if [[ -n "${CLAUDE_USER:-}" ]] && confirm "Also remove Claude Code and its login for '${CLAUDE_USER}'?" "N"; then
        local home; home="$(user_home "$CLAUDE_USER")"
        rm -rf "${home}/.local/bin/claude" "${home}/.local/share/claude" "${home}/.claude" "${home}/.claude.json"
        ok "Claude Code removed; your files in ${CLAUDE_WORKDIR:-the folder} stay"
    fi
    rm -f "$CONF_FILE"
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

# Last lines of both services, so nobody has to remember journalctl.
do_logs() {
    banner "Logs"
    local svc
    for svc in "$SERVICE_NAME" "$DESKTOP_SERVICE"; do
        echo ""
        info "${svc} (latest last)"
        journalctl -u "$svc" -n 25 --no-pager -o short 2>/dev/null | sed 's/^/       /' || true
    done
    echo ""
    info "Browser desktop connections (latest last)"
    desktop_connections 25 | sed 's/^ */       /'
    echo ""
    info "Lines tagged '${SERVICE_NAME}:' show Remote Control's last screen"
    info "Usual fix: Install, keep the defaults, answer y to 'Set it up again?'"
}

# Main menu status line: is Remote Control connected?
rc_summary() {
    local u; u="$(claude_user)"
    if [[ -n "$u" ]] && command -v tmux >/dev/null && [[ "$(rc_state "$u")" == connected ]]; then
        ok "Remote Control connected."
    elif [[ -f "$SERVICE_FILE" ]]; then
        info "Remote Control not connected. Choose Status, then Logs."
    else
        info "Not installed yet. Choose Install."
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
    *)         echo "Use: install | status | update | settings [performance|balanced|quality|ip]" >&2
               echo "     connectors [github|github-off] | logs | uninstall" >&2
               fail "Unknown option '$1'" ;;
esac

while true; do
    banner "Claude Ubuntu"
    rc_summary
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
