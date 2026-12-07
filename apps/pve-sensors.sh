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
  _CK=$'\033[92m'; _CI=$'\033[37m'; _CW=$'\033[93m'; _CE=$'\033[91m'; _C0=$'\033[0m'
  _CB=$'\033[96m'; _CT=$'\033[1;96m'; _CH=$'\033[97m'; _CD=$'\033[90m'
else
  _CK=''; _CI=''; _CW=''; _CE=''; _C0=''; _CB=''; _CT=''; _CH=''; _CD=''
fi
ok()   { printf '%s[ OK ]%s %s\n' "$_CK" "$_C0" "$*"; }
info() { printf '%s[INFO]%s %s\n' "$_CI" "$_C0" "$*"; }
warn() { printf '%s[WARN]%s %s\n' "$_CW" "$_C0" "$*" >&2; }
fail() { printf '%s[FAIL]%s %s\n' "$_CE" "$_C0" "$*" >&2; exit 1; }
_RULE='================================================='
_banner() { printf '\n%s%s%s\n%s  %s%s\n%s%s%s\n' "$_CB" "$_RULE" "$_C0" "$_CT" "$*" "$_C0" "$_CB" "$_RULE" "$_C0"; }
# With the menu block, a banner after a result first waits for Menu/Exit, then starts a clean screen.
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
# >>> menu
declare -gA _MENU_LAST=()
_MENU_TITLE=""; _MENU_FROM=""; _MENU_PENDING=0; _MENU_BACK=0; _MENU_FIRST=0; _MENU_ROW=""; _ROW=""
# A supporting script run right after a menu choice continues that screen: the caller passes MENU_ROW and
# MENU_FROM (its _MENU_ROW and _MENU_FROM), so the first banner here replaces the "Title > Choice" banner.
if [[ -n "${MENU_ROW:-}" ]]; then _MENU_PENDING=1; _MENU_FIRST=1; _MENU_ROW="$MENU_ROW"; _MENU_FROM="${MENU_FROM:-}"; fi
unset MENU_ROW MENU_FROM
# After a supporting script's Back (exit 20), return to the caller's menu as a Back choice would: no Menu/Exit stop.
menu_back() { _MENU_PENDING=0; _MENU_BACK=1; }
if [[ -n "$_C0" ]]; then _MK=$'\033[30;107m'; _MX=$'\033[97;100m'; else _MK=''; _MX=''; fi
_menu_key() { if [[ -n "$_MK" ]]; then printf '%s %s %s' "${2:-$_MK}" "$1" "$_C0"; else printf '[%s]' "$1"; fi; }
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
}
# One keypress into the named variable: "" for Enter, ESC for arrow and other escape keys
_menu_read() {
  local -n _k="$1"; local _r
  IFS= read -rsn1 _k </dev/tty || exit 0
  if [[ "$_k" == $'\033' ]]; then
    while IFS= read -rsn1 -t 0.05 _r </dev/tty; do :; done
    _k=ESC
  fi
}
# Drop an Enter typed out of habit so it does not reach the next prompt
_menu_drain() { local _r; sleep 0.3; while IFS= read -rsn1 -t 0.01 _r </dev/tty; do :; done; return 0; }
_menu_footer() {
  local k
  printf '%s%s%s\n' "$_CD" "${_RULE//=/-}" "$_C0"
  printf '  %s %sMenu%s   %s %sExit%s\n\n' "$(_menu_key 1)" "$_CH" "$_C0" "$(_menu_key 0 "$_MX")" "$_CD" "$_C0"
  printf '  %sChoose 0-1 [1]:%s ' "$_CH" "$_C0"
  while true; do
    _menu_read k
    case "$k" in
      0) echo 0; exit 0 ;;
      1|"") echo 1; _menu_drain; return 0 ;;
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
# MENU_DEFAULT=<option> on the line before menu: Enter picks that option this once (Done in a checklist).
menu() {
  local o name desc i=1 w=0 n=$# k key def="" defkey="" last range pick=""
  local title="$_MENU_TITLE" keys="123456789abcdefghijklmnopqrstuvwxyz"
  { true </dev/tty; } 2>/dev/null || { warn "No terminal for the menu."; exit 0; }
  (( n <= ${#keys} )) || { warn "Too many options for one-key choice."; exit 1; }
  _MENU_PENDING=0; _MENU_BACK=0
  last="${MENU_DEFAULT:-${_MENU_LAST[$title]:-}}"; MENU_DEFAULT=""
  for o in "$@"; do name="${o%%|*}"; (( ${#name} > w )) && w=${#name}; done
  echo ""
  for o in "$@"; do
    name="${o%%|*}"; desc=""; [[ "$o" == *"|"* ]] && desc="${o#*|}"
    key="${keys:i-1:1}"
    [[ -n "$last" && "$name" == "$last" ]] && { def=$i; defkey="$key"; }
    if [[ "$name" == Back ]]; then
      printf '  %s %s%s%s\n' "$(_menu_key "$key" "$_MX")" "$_CD" "$name" "$_C0"
    elif [[ -n "$desc" ]]; then
      printf '  %s %s%-*s%s  %s%s%s\n' "$(_menu_key "$key")" "$_CH" "$w" "$name" "$_C0" "$_CD" "$desc" "$_C0"
    else
      printf '  %s %s%s%s\n' "$(_menu_key "$key")" "$_CH" "$name" "$_C0"
    fi
    i=$((i + 1))
  done
  printf '  %s %sExit%s\n\n' "$(_menu_key 0 "$_MX")" "$_CD" "$_C0"
  if (( n <= 9 )); then range="0-$n"
  elif (( n == 10 )); then range="0-9, a"
  else range="0-9, a-${keys:n-1:1}"; fi
  printf '  %sChoose %s%s:%s ' "$_CH" "$range" "${defkey:+ [$defkey]}" "$_C0"
  while true; do
    _menu_read k
    if [[ -z "$k" ]]; then
      [[ -n "$def" ]] && { pick="$def"; k="$defkey"; break; }
      continue
    fi
    [[ "$k" == 0 ]] && { echo 0; exit 0; }
    k="${k,,}"
    [[ "$k" == ESC || "$k" == [[:space:]] ]] && continue
    o="${keys%%"$k"*}"
    if [[ "$o" != "$keys" ]] && (( ${#o} < n )); then pick=$(( ${#o} + 1 )); break; fi
  done
  echo "$k"
  _menu_drain
  CHOICE="${!pick}"; CHOICE="${CHOICE%%|*}"
  if [[ "$CHOICE" == Back ]]; then _MENU_BACK=1; return 0; fi
  _MENU_LAST[$title]="$CHOICE"
  _MENU_FROM="$title"; _MENU_PENDING=1; _MENU_FIRST=1
  _menu_clear
  _MENU_TITLE="${title:+$title > }$CHOICE"
  _banner "$_MENU_TITLE"
  _menu_row; _MENU_ROW="$_ROW"
  return 0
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
