#!/usr/bin/env bash
# bash -c "$(wget -qLO- https://github.com/therepos/proxmox/raw/main/apps/setup-cpupower.sh?$(date +%s))"
# Purpose: Turn CPU powersave mode on or off on the Proxmox host (cooler at idle, full turbo under load), kept after reboot
# =============================================================================
# Usage:
#   setup-cpupower.sh          menu
#   setup-cpupower.sh on       powersave on, kept after reboot
#   setup-cpupower.sh off      back to the mode the host had before
#   setup-cpupower.sh status   mode, driver, CPU temperature
# =============================================================================

set -euo pipefail

SCRIPT_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-cpupower.sh"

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

# >>> shortcut
SHORTCUT_RC="${HOME:-/root}/.bashrc"
shortcut_name() { local n="${SCRIPT_URL##*/}"; printf '%s' "${n%.sh}"; }
shortcut_line() {
  # shellcheck disable=SC2016  # expanded when the shortcut runs
  printf '%s() { bash -c "$(wget -qLO- %s?$(date +%%s))" %s "$@"; }' "$(shortcut_name)" "$SCRIPT_URL" "$(shortcut_name)"
}
shortcut_on() { grep -qxF "$(shortcut_line)" "$SHORTCUT_RC" 2>/dev/null; }
shortcut_state() { if shortcut_on; then printf on; else printf off; fi; }
shortcut_toggle() {
  local was=0; shortcut_on && was=1
  [[ -f "$SHORTCUT_RC" ]] && sed -i "/^$(shortcut_name)() /d" "$SHORTCUT_RC"
  if (( was )); then ok "Shortcut removed."; return 0; fi
  printf '%s\n' "$(shortcut_line)" >> "$SHORTCUT_RC"
  ok "Shortcut added. In a new shell, type: $(shortcut_name)"
}
# <<< shortcut

[[ $EUID -eq 0 ]] || fail "Run as root."

CPU_SYS="/sys/devices/system/cpu"
HWMON_SYS="/sys/class/hwmon"
UNIT="/etc/systemd/system/cpupower-powersave.service"
STATE_DIR="/etc/cpupower"
DEFAULT_FILE="$STATE_DIR/default-governor"

# --- Prechecks ---------------------------------------------------------------
precheck() {
    [[ -f /etc/pve/.version ]] || command -v pveversion >/dev/null \
        || fail "Run this on the Proxmox host, not inside a VM or container."
    [[ -r "$CPU_SYS/cpu0/cpufreq/scaling_governor" ]] \
        || fail "This CPU has no frequency scaling here (check BIOS: SpeedStep / P-states)."
    grep -qw powersave "$CPU_SYS/cpu0/cpufreq/scaling_available_governors" 2>/dev/null \
        || fail "Powersave mode is not available on this CPU driver."
}

# --- Helpers -----------------------------------------------------------------
governor() { cat "$CPU_SYS/cpu0/cpufreq/scaling_governor" 2>/dev/null || echo unknown; }
driver()   { cat "$CPU_SYS/cpu0/cpufreq/scaling_driver" 2>/dev/null || echo unknown; }
set_all()  { local g; for g in "$CPU_SYS"/cpu*/cpufreq/scaling_governor; do echo "$1" > "$g"; done; }
at_boot()  { systemctl is-enabled --quiet cpupower-powersave.service 2>/dev/null; }

# Package temperature from the coretemp/k10temp sensor, e.g. "62°C"; empty if none.
cpu_temp() {
    local d n t
    for d in "$HWMON_SYS"/hwmon*; do
        n=$(cat "$d/name" 2>/dev/null || true)
        [[ "$n" == coretemp || "$n" == k10temp ]] || continue
        t=$(cat "$d/temp1_input" 2>/dev/null || true)
        [[ -n "$t" ]] && { printf '%s°C' "$((t / 1000))"; return 0; }
    done
}

unit_text() {
    cat <<UNIT
[Unit]
Description=CPU powersave mode (setup-cpupower.sh)
After=sysinit.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'for g in $CPU_SYS/cpu*/cpufreq/scaling_governor; do echo powersave > "\$\$g"; done'

[Install]
WantedBy=multi-user.target
UNIT
}

# --- Actions -----------------------------------------------------------------
do_on() {
    precheck
    if [[ "$(governor)" == powersave ]] && at_boot && [[ "$(cat "$UNIT" 2>/dev/null)" == "$(unit_text)" ]]; then
        ok "Powersave is already on."
        return 0
    fi
    mkdir -p "$STATE_DIR"
    # Remember the mode before the first switch so Off can restore it.
    if [[ ! -s "$DEFAULT_FILE" ]]; then
        local cur; cur=$(governor)
        [[ "$cur" == powersave ]] && cur=performance
        echo "$cur" > "$DEFAULT_FILE"
    fi
    if [[ "$(cat "$UNIT" 2>/dev/null)" != "$(unit_text)" ]]; then
        unit_text > "$UNIT"
        systemctl daemon-reload
    fi
    systemctl enable --quiet cpupower-powersave.service
    set_all powersave
    ok "Powersave is on and kept after reboot."
    info "The CPU still boosts to full speed under load; idle cores clock down."
}

do_off() {
    precheck
    local def=performance
    [[ -s "$DEFAULT_FILE" ]] && def=$(cat "$DEFAULT_FILE")
    grep -qw "$def" "$CPU_SYS/cpu0/cpufreq/scaling_available_governors" || def=performance
    if [[ ! -f "$UNIT" ]] && [[ "$(governor)" == "$def" ]]; then
        ok "Powersave is already off (mode: $def)."
        return 0
    fi
    if [[ -f "$UNIT" ]]; then
        systemctl disable --quiet cpupower-powersave.service 2>/dev/null || true
        rm -f "$UNIT"
        systemctl daemon-reload
    fi
    set_all "$def"
    rm -rf "$STATE_DIR"
    ok "Powersave is off. Mode: $def."
}

do_status() {
    precheck
    local t; t=$(cpu_temp || true)
    banner "Status"
    row "Mode" "$(governor)"
    if at_boot; then row "After reboot" "enabled (powersave)"; else row "After reboot" "default mode"; fi
    row "Driver" "$(driver)"
    row "CPU temp" "${t:-no sensor found}"
    echo ""
}

# --- Menu --------------------------------------------------------------------
settings_menu() {
    while true; do
        banner "Settings"
        menu "Shortcut|[$(shortcut_state)]  type '$(shortcut_name)' in a new shell" "Back"
        case "$CHOICE" in
            Shortcut) shortcut_toggle ;;
            Back)     return 0 ;;
        esac
    done
}

main_menu() {
    precheck
    while true; do
        banner "CPU Power"
        if [[ "$(governor)" == powersave ]]; then ok "Powersave is on (mode: powersave)."
        else info "Powersave is off (mode: $(governor))."; fi
        menu "On|powersave: cooler at idle, full speed under load" "Off|back to the default mode" \
            "Status|mode, driver, CPU temperature" "Settings"
        case "$CHOICE" in
            On)       do_on ;;
            Off)      do_off ;;
            Status)   do_status ;;
            Settings) settings_menu ;;
        esac
    done
}

case "${1:-}" in
    on)     do_on ;;
    off)    do_off ;;
    status) do_status ;;
    "")     main_menu ;;
    *)      fail "Unknown option '$1'. Use: on, off, status (or no option for the menu)." ;;
esac
