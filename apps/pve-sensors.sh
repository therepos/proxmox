#!/usr/bin/env bash
# Run by setup-pve.sh, menu option "Temperature sensors". Not run directly.
# Name: PVE Sensors
# Purpose: Install/uninstall lm-sensors temperature monitoring on PVE9
# =============================================================================
# Webmin:
#   Tools > System and Server Status > LM Sensor Status > Add monitor of type
#   Sensor to check: Package id 0
#   Failures before reporting: 80
#
# Note: skips I2C/SMBus probe (flagged risky)
# =============================================================================

set -euo pipefail

# --- Helpers -----------------------------------------------------------------
# >>> admonition
if [[ -n "${FORCE_COLOR:-}" || -t 1 ]]; then
  _CK=$'\033[1;32m'; _CI=$'\033[1;36m'; _CW=$'\033[1;33m'; _CE=$'\033[1;31m'; _C0=$'\033[0m'
else
  _CK=''; _CI=''; _CW=''; _CE=''; _C0=''
fi
ok()   { printf '%s[ OK ]%s %s\n' "$_CK" "$_C0" "$*"; }
info() { printf '%s[INFO]%s %s\n' "$_CI" "$_C0" "$*"; }
warn() { printf '%s[WARN]%s %s\n' "$_CW" "$_C0" "$*" >&2; }
fail() { printf '%s[FAIL]%s %s\n' "$_CE" "$_C0" "$*" >&2; exit 1; }
banner() { local l='================================================='; printf '\n%s\n  %s\n%s\n' "$l" "$*" "$l"; }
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
menu() {
  local o name desc i=1 w=0 pick
  { true </dev/tty; } 2>/dev/null || { warn "No terminal for the menu."; exit 0; }
  for o in "$@"; do name="${o%%|*}"; (( ${#name} > w )) && w=${#name}; done
  echo ""
  for o in "$@"; do
    name="${o%%|*}"; desc=""; [[ "$o" == *"|"* ]] && desc="${o#*|}"
    if [[ -n "$desc" ]]; then printf '  %d) %-*s  %s\n' "$i" "$w" "$name" "$desc"
    else printf '  %d) %s\n' "$i" "$name"; fi
    i=$((i + 1))
  done
  echo "  0) Exit"
  echo ""
  while true; do
    read -rp "  Choose [0-$#]: " pick </dev/tty || exit 0
    [[ "$pick" == "0" ]] && exit 0
    if [[ "$pick" =~ ^[0-9]+$ ]] && (( pick >= 1 && pick <= $# )); then
      CHOICE="${!pick}"; CHOICE="${CHOICE%%|*}"; return 0
    fi
    warn "Choose a number from 0 to $#."
  done
}
# <<< menu

[[ $EUID -eq 0 ]] || fail "This script must be run as root (or via sudo)."

# Detect the CPU temperature driver for this host
detect_module() {
    if grep -qi 'GenuineIntel' /proc/cpuinfo; then
        echo "coretemp"
    elif grep -qi 'AuthenticAMD' /proc/cpuinfo; then
        echo "k10temp"
    else
        echo ""
    fi
}

do_install() {
    banner "Install / Update"
    echo ""

    info "Updating package index and upgrading system..."
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get -y -qq dist-upgrade > /dev/null 2>&1 || fail "System upgrade failed."
    ok "System updated."

    info "Installing lm-sensors..."
    apt-get install -y -qq lm-sensors > /dev/null 2>&1 || fail "lm-sensors install failed."
    ok "lm-sensors installed."

    local mod
    mod="$(detect_module)"
    if [[ -n "$mod" ]]; then
        info "Loading CPU temperature driver ($mod)..."
        modprobe "$mod" || fail "Failed to load module: $mod"
        touch /etc/modules
        grep -qxF "$mod" /etc/modules || echo "$mod" >> /etc/modules
        ok "$mod loaded and set to load on boot."
    else
        info "Unknown CPU vendor - skipping CPU driver (NVMe temps will still work)."
    fi

    banner "Detected sensors"
    sensors || fail "'sensors' command failed."

    echo ""
    echo "Done. CPU temp = 'Package id 0' above."
    echo "Webmin: Tools > System and Server Status > add 'LM Sensor Status'."
    echo "If a new kernel was installed during upgrade, reboot."
    echo ""
}

do_uninstall() {
    banner "Uninstall"
    echo ""

    local mod
    mod="$(detect_module)"
    if [[ -n "$mod" ]]; then
        info "Unloading $mod (skipped if in use)..."
        modprobe -r "$mod" 2>/dev/null || true
        [[ -f /etc/modules ]] && sed -i "/^${mod}$/d" /etc/modules
        ok "$mod removed from boot config."
    fi

    info "Removing lm-sensors..."
    export DEBIAN_FRONTEND=noninteractive
    apt-get purge -y -qq lm-sensors > /dev/null 2>&1 || fail "lm-sensors removal failed."
    apt-get autoremove -y -qq > /dev/null 2>&1 || true
    ok "lm-sensors removed."

    echo ""
    echo "Done. Temperature monitoring uninstalled."
    echo "Remove the Webmin monitor manually under System and Server Status."
    echo ""
}

# --- Menu --------------------------------------------------------------------
banner "Temperature sensors"
if command -v sensors >/dev/null 2>&1; then ok "Installed."; else info "Not installed."; fi
menu "Install" "Uninstall" "Back"
case "$CHOICE" in
    Install)   do_install ;;
    Uninstall) do_uninstall ;;
    Back)      exit 0 ;;
esac
