#!/usr/bin/env bash
# bash <(wget -qLO- https://github.com/therepos/proxmox/raw/main/apps/setup-filebrowser.sh?$(date +%s))
# Name: Filebrowser
# Purpose: Installs FileBrowser.
# =============================================================================
SCRIPT_VERSION="2026.12.25.1"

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
    echo "Uninstalling FileBrowser..."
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
        filebrowser config set -d "$FB_DB" -p "$PORT" >/dev/null
        systemctl start filebrowser 2>/dev/null || true
        ok "FileBrowser moved to port ${PORT}"
    fi
    echo "FileBrowser is already installed."
    uninstall_response=""
    if { : </dev/tty; } 2>/dev/null; then
        read -rp "Do you want to uninstall it? [y/N]: " uninstall_response </dev/tty || true
    fi
    if [[ "$uninstall_response" =~ ^[Yy]$ ]]; then
        uninstall_filebrowser
    else
        status_message "success" "Existing FileBrowser installation retained."
    fi
    exit 0
fi

# --- Install binary ----------------------------------------------------------
curl -fsSL "$INSTALL_URL" | bash >/dev/null
if ! command -v filebrowser &> /dev/null; then
    status_message "error" "FileBrowser binary not found after install. Check network or install URL."
fi
status_message "success" "FileBrowser binary installed."

# --- Configure ---------------------------------------------------------------
mkdir -p "$FB_CONFIG_DIR"
# Settings of an install that stopped halfway: set aside, as a new install makes its own
[[ ! -e "$FB_DB" ]] || mv "$FB_DB" "$FB_DB.$(date +%Y%m%d-%H%M%S)"

filebrowser config init -d "$FB_DB" >/dev/null
filebrowser config set -d "$FB_DB" -a "$FB_ADDRESS" -p "$PORT" -r "$FB_ROOT" >/dev/null
status_message "success" "Configuration applied (${FB_ADDRESS}:${PORT}, root: ${FB_ROOT})."

FB_PASS="$(head -c 64 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-20)"
[[ ${#FB_PASS} -eq 20 ]] || fail "Could not generate the admin password."
( umask 077; printf '%s\n' "$FB_PASS" > "$FB_PW_FILE" )
chmod 600 "$FB_PW_FILE"
filebrowser users add "$FB_USER" "$FB_PASS" --perm.admin -d "$FB_DB" >/dev/null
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
