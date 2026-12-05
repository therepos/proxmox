#!/usr/bin/env bash
# bash -c "$(wget -qLO- https://github.com/therepos/proxmox/raw/main/apps/setup-pve.sh?$(date +%s))"
# Name: Proxmox
# Purpose: Set up a fresh Proxmox host and add host features
# =============================================================================
# Usage:
#   setup-pve.sh   menu
# =============================================================================

set -euo pipefail

SCRIPT_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-pve.sh"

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
[[ -f /etc/pve/.version ]] || command -v pveversion >/dev/null 2>&1 \
    || fail "Run this on the Proxmox host, not inside a VM or container."

APPS_URL="https://github.com/therepos/proxmox/raw/main/apps"

# Runs the latest copy of a supporting script; returns its exit code.
run_part() {
    local script="$1" src; shift
    src=$(wget -qLO- "${APPS_URL}/${script}?$(date +%s)") && [[ -n "$src" ]] \
        || { warn "Could not download ${script}. Is this host online?"; return 1; }
    bash -c "$src" "$script" "$@"
}

# --- Status line -------------------------------------------------------------
has_nosub() { grep -rqs '^[^#]*pve-no-subscription' /etc/apt/sources.list /etc/apt/sources.list.d/; }
has_powersave() { systemctl is-enabled --quiet cpupower-powersave.service 2>/dev/null; }
has_sensors()  { command -v sensors >/dev/null 2>&1; }
has_sharing()  { [[ -f /etc/samba/smb.conf ]] && systemctl is-active --quiet smbd 2>/dev/null; }
has_gpu()      { [[ -f /var/lib/gpu-setup/state.env ]]; }

status_line() {
    local done="" todo="" pair
    for pair in "PVE Nosub|has_nosub" "CPU power saving|has_powersave" \
                "Temperature sensors|has_sensors" "File sharing|has_sharing" \
                "GPU passthrough|has_gpu"; do
        if "${pair#*|}"; then done+="${done:+, }${pair%%|*}"; else todo+="${todo:+, }${pair%%|*}"; fi
    done
    if [[ -z "$todo" ]]; then ok "Set up: ${done}."
    elif [[ -z "$done" ]]; then info "Not set up yet: ${todo}."
    else info "Set up: ${done}. Not yet: ${todo}."; fi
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

while true; do
    banner "Proxmox Host"
    status_line
    menu "PVE Nosub" "CPU power saving" "Temperature sensors" "Mount a drive" "File sharing" \
        "GPU passthrough" "Settings"
    case "$CHOICE" in
        "PVE Nosub")              run_part pve-nosub.sh      || warn "PVE Nosub did not finish." ;;
        "CPU power saving")       run_part pve-cpupower.sh   || warn "CPU power saving did not finish." ;;
        "Temperature sensors")    run_part pve-sensors.sh    || warn "Temperature sensors did not finish." ;;
        "Mount a drive")          run_part pve-drivemount.sh || warn "Mount a drive did not finish." ;;
        "File sharing")           run_part pve-smb.sh        || warn "File sharing did not finish." ;;
        "GPU passthrough")        run_part pve-gpu.sh        || warn "GPU passthrough did not finish." ;;
        Settings)                 settings_menu ;;
    esac
done
