#!/usr/bin/env bash
# bash <(wget -qLO- https://github.com/therepos/proxmox/raw/main/apps/setup-filebrowser.sh?$(date +%s))
# Name: Filebrowser
# Purpose: Installs FileBrowser.
# =============================================================================
SCRIPT_VERSION="2027.01.02.3"

set -euo pipefail

# --- Variables ---------------------------------------------------------------
PORT="3105"
FB_ADDRESS="0.0.0.0"
FB_ROOT="/"
FB_CONFIG_DIR="/etc/filebrowser"
FB_DB="${FB_CONFIG_DIR}/fb.db"
FB_USER="admin"
FB_PW_FILE="${FB_CONFIG_DIR}/admin.pw"
FB_BIN="/usr/local/bin/filebrowser"
SERVICE_FILE="/etc/systemd/system/filebrowser.service"
INSTALL_URL="https://raw.githubusercontent.com/filebrowser/get/master/get.sh"

# --- Helpers -----------------------------------------------------------------
# >>> admonition
if [[ -n "${FORCE_COLOR:-}" || -t 1 ]]; then
  _CK=$'\033[92m'; _CI=$'\033[37m'; _CW=$'\033[93m'; _CE=$'\033[91m'; _C0=$'\033[0m'
  _CB=$'\033[96m'; _CT=$'\033[1;96m'; _CH=$'\033[97m'; _CD=$'\033[90m'; _CA=$'\033[95m'
else
  _CK=''; _CI=''; _CW=''; _CE=''; _C0=''; _CB=''; _CT=''; _CH=''; _CD=''; _CA=''
fi
# The tag in front of every question and typed value: read -rp "${_ASK}Port [8080]: "
_ASK="${_CA}[ASK?]${_C0} "
ok() {
  local t="$_WORK_T0"
  busy_done
  if [[ -z "$t" ]]; then _put "$_CK" ' OK ' "$*"; return 0; fi
  t=$(( SECONDS - t ))
  printf '%s[ OK ]%s %-34s %s%d:%02d%s\n' "$_CK" "$_C0" "$*" "$_CD" $(( t / 60 )) $(( t % 60 )) "$_C0"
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

SCRIPT_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-filebrowser.sh"
# >>> root
if [[ $EUID -ne 0 && ! "${1:-}" =~ ^(-h|--help)$ ]]; then
  [[ -n "${SCRIPT_URL:-}" ]] || fail "Run as root."
  command -v sudo >/dev/null 2>&1 || fail "Run as root (sudo is not installed)."
  # shellcheck disable=SC2016  # expanded by the root shell
  exec sudo bash -c 'src=$(wget -qLO- "$0?$(date +%s)") && [ -n "$src" ] || { echo "[FAIL] Could not download $0" >&2; exit 1; }; bash <(printf "%s" "$src") "$@"' "$SCRIPT_URL" "$@"
fi
# <<< root

# Back-compat wrapper used within this script:
status_message() {
    case "$1" in
        success) ok "$2" ;;
        info)    info "$2" ;;
        *)       fail "$2" ;;   # error → print + exit
    esac
}

# --- Uninstall ---------------------------------------------------------------
uninstall_filebrowser() {
    working "Uninstalling FileBrowser..."
    systemctl stop filebrowser 2>/dev/null || true
    systemctl disable filebrowser 2>/dev/null || true
    rm -f "$SERVICE_FILE"
    rm -f "$FB_BIN"
    rm -rf "$FB_CONFIG_DIR"
    systemctl daemon-reload
    status_message "success" "FileBrowser has been uninstalled."
}

# --- Precheck ----------------------------------------------------------------
fb_port() { # the port it listens on, or the saved one while it is stopped (running, it keeps its settings locked)
    local p
    p="$(ss -H -ltnp 2>/dev/null | awk '/"filebrowser"/ { n = split($4, a, ":"); print a[n]; exit }' || true)"
    [[ -n "$p" ]] || p="$(filebrowser config cat -d "$FB_DB" 2>/dev/null | awk '$1 == "Port:" { print $2; exit }' || true)"
    printf '%s' "$p"
}

# The service is the last thing an install makes: without it (and nothing running) the install stopped halfway
if command -v filebrowser &> /dev/null && { systemctl cat filebrowser &> /dev/null || pgrep -x filebrowser &> /dev/null; }; then
    # Older installs listened on 3001; move them to the current port
    if [[ -f "$FB_DB" && "$(fb_port)" == 3001 ]]; then
        systemctl stop filebrowser 2>/dev/null || true
        filebrowser config set -d "$FB_DB" -p "$PORT" 2>&1 >/dev/null | cont >&2
        systemctl start filebrowser 2>/dev/null || true
        ok "FileBrowser moved to port ${PORT}"
    fi
    info "FileBrowser is already installed."
    uninstall_response=""
    if { : </dev/tty; } 2>/dev/null; then
        read -rp "${_ASK}Uninstall it? [y/N]: " uninstall_response </dev/tty || true
    fi
    if [[ "$uninstall_response" =~ ^[Yy]$ ]]; then
        uninstall_filebrowser
    else
        status_message "success" "Existing FileBrowser installation retained."
    fi
    exit 0
fi

# --- Install binary ----------------------------------------------------------
working "Installing FileBrowser..."
curl -fsL "$INSTALL_URL" | bash >/dev/null 2>&1 || fail "FileBrowser was not installed. Check the internet, then try again."
if ! command -v filebrowser &> /dev/null; then
    status_message "error" "FileBrowser binary not found after install. Check network or install URL."
fi
status_message "success" "FileBrowser binary installed."

# --- Configure ---------------------------------------------------------------
mkdir -p "$FB_CONFIG_DIR"
# Settings of an install that stopped halfway: set aside, as a new install makes its own
[[ ! -e "$FB_DB" ]] || mv "$FB_DB" "$FB_DB.$(date +%Y%m%d-%H%M%S)"

# What it writes as an error is its log and the only sign of a failure: shown under the message above
filebrowser config init -d "$FB_DB" 2>&1 >/dev/null | cont >&2
filebrowser config set -d "$FB_DB" -a "$FB_ADDRESS" -p "$PORT" -r "$FB_ROOT" 2>&1 >/dev/null | cont >&2
status_message "success" "Configuration applied (${FB_ADDRESS}:${PORT}, root: ${FB_ROOT})."

FB_PASS="$(head -c 64 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-20)"
[[ ${#FB_PASS} -eq 20 ]] || fail "Could not generate the admin password."
( umask 077; printf '%s\n' "$FB_PASS" > "$FB_PW_FILE" )
chmod 600 "$FB_PW_FILE"
filebrowser users add "$FB_USER" "$FB_PASS" --perm.admin -d "$FB_DB" 2>&1 >/dev/null | cont >&2
ok "Admin user created."

# --- systemd service ---------------------------------------------------------
cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=FileBrowser
After=network.target

[Service]
ExecStart=${FB_BIN} -d ${FB_DB}
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now filebrowser >/dev/null 2>&1

if systemctl is-active --quiet filebrowser; then
    ok "FileBrowser running at http://$(hostname -I | awk '{print $1}'):${PORT}"
    info "Username: ${FB_USER}"
    info "Password: ${FB_PASS}"
    info "Saved in ${FB_PW_FILE}"
else
    status_message "error" "FileBrowser service failed to start. Check: journalctl -u filebrowser"
fi
