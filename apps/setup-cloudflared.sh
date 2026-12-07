#!/usr/bin/env bash
# bash -c "$(wget -qLO- https://github.com/therepos/proxmox/raw/main/apps/setup-cloudflared.sh?$(date +%s))"
# Name: Cloudflared
# Purpose: Installs Cloudflared tunnel LXC on Proxmox.
# =============================================================================

set -euo pipefail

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

[[ $EUID -eq 0 ]] || fail "Run as root."

# Back-compat wrapper used within this script:
status_message() {
    case "$1" in
        success) ok "$2" ;;
        info)    info "$2" ;;
        *)       fail "$2" ;;   # error → print + exit
    esac
}

# --- Config ------------------------------------------------------------------
HOSTNAME="cloudflared"
CTID_DEFAULT=110
MEMORY=256
CORES=1
DISK=2
STORAGE="local-lvm"
TEMPLATE_STORAGE="local"
BRIDGE="vmbr0"

# --- Precheck ----------------------------------------------------------------
if ! command -v pct &> /dev/null; then
    status_message "error" "pct not found. Run this on the Proxmox host."
fi

find_ctid() {
    for id in $(pct list | awk 'NR>1 {print $1}'); do
        if pct config "$id" 2>/dev/null | grep -q "hostname: ${HOSTNAME}"; then
            echo "$id"
            return
        fi
    done
}

EXISTING_CTID=$(find_ctid)

# --- Actions -----------------------------------------------------------------

action_install() {
    if [[ -n "$EXISTING_CTID" ]]; then
        echo "Existing LXC found at CTID $EXISTING_CTID. Will be removed first."
        read -p "Continue? [y/N]: " confirm </dev/tty
        if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
            status_message "info" "Cancelled."
            exit 0
        fi
        action_uninstall_silent
    fi

    # Get token
    local cf_token="${CF_TOKEN:-}"
    if [[ -z "$cf_token" ]]; then
        echo ""
        echo "Get your token: Cloudflare Zero Trust → Networks → Tunnels → Add a connector → copy the 'eyJ...' string"
        echo ""
        read -rsp "CF_TOKEN: " cf_token </dev/tty
        echo ""
    fi
    if [[ -z "$cf_token" ]]; then
        status_message "error" "No token provided."
    fi
    if [[ ! "$cf_token" =~ ^eyJ ]]; then
        status_message "error" "Token doesn't look valid (should start with 'eyJ')."
    fi
    status_message "success" "Token accepted"
    echo ""

    # Pick free CTID
    local ctid=$CTID_DEFAULT
    while pct status "$ctid" &>/dev/null; do
        ctid=$((ctid + 1))
    done
    status_message "info" "Using CTID $ctid"

    # Template
    pveam update >/dev/null
    local template
    template=$(pveam available --section system | awk '/debian-12-standard/ {print $2}' | sort -V | tail -1)
    if [[ -z "$template" ]]; then
        status_message "error" "No Debian 12 template found."
    fi
    if ! pveam list "$TEMPLATE_STORAGE" | grep -q "$template"; then
        status_message "info" "Downloading template..."
        pveam download "$TEMPLATE_STORAGE" "$template" >/dev/null
    fi

    local lxc_password
    lxc_password=$(openssl rand -base64 16)

    status_message "info" "Creating LXC..."
    pct create "$ctid" "${TEMPLATE_STORAGE}:vztmpl/${template}" \
        --timezone host \
        --hostname "$HOSTNAME" \
        --cores "$CORES" --memory "$MEMORY" --swap "$MEMORY" \
        --net0 "name=eth0,bridge=${BRIDGE},ip=dhcp" \
        --rootfs "${STORAGE}:${DISK}" \
        --unprivileged 1 --features nesting=1 --onboot 1 \
        --password "$lxc_password" >/dev/null

    echo "$lxc_password" > "/root/.cloudflared-lxc-${ctid}.pw"
    chmod 600 "/root/.cloudflared-lxc-${ctid}.pw"

    pct start "$ctid"
    sleep 5

    status_message "info" "Installing cloudflared..."
    pct exec "$ctid" -- bash -c "
        export LC_ALL=C
        export LANG=C
        echo 'LC_ALL=C' > /etc/default/locale
        apt update -qq >/dev/null 2>&1
        apt install -y -qq curl >/dev/null 2>&1
        mkdir -p --mode=0755 /usr/share/keyrings
        curl -fsSL https://pkg.cloudflare.com/cloudflare-main.gpg \
            | tee /usr/share/keyrings/cloudflare-main.gpg >/dev/null
        echo 'deb [signed-by=/usr/share/keyrings/cloudflare-main.gpg] https://pkg.cloudflare.com/cloudflared bookworm main' \
            > /etc/apt/sources.list.d/cloudflared.list
        apt update -qq >/dev/null 2>&1
        apt install -y -qq cloudflared >/dev/null 2>&1
    "

    status_message "info" "Registering tunnel..."
    pct exec "$ctid" -- cloudflared service install "$cf_token" >/dev/null 2>&1
    unset cf_token
    unset CF_TOKEN

    sleep 5
    if pct exec "$ctid" -- systemctl is-active --quiet cloudflared; then
        status_message "success" "Tunnel is running."
    else
        echo ""
        pct exec "$ctid" -- journalctl -u cloudflared --no-pager -n 20
        status_message "error" "Cloudflared service failed to start. Check token validity."
    fi

    echo ""
    status_message "success" "Setup complete (CTID $ctid). Add public hostnames in Cloudflare dashboard to expose services."
}

action_update() {
    if [[ -z "$EXISTING_CTID" ]]; then
        status_message "error" "No Cloudflared LXC installed."
    fi
    status_message "info" "Updating cloudflared in CTID $EXISTING_CTID..."
    pct exec "$EXISTING_CTID" -- bash -c "
        export LC_ALL=C
        apt update -qq >/dev/null 2>&1
        apt install -y -qq --only-upgrade cloudflared
    "
    pct exec "$EXISTING_CTID" -- systemctl restart cloudflared
    sleep 3
    if pct exec "$EXISTING_CTID" -- systemctl is-active --quiet cloudflared; then
        local version
        version=$(pct exec "$EXISTING_CTID" -- cloudflared --version | head -1)
        status_message "success" "Updated and restarted. $version"
    else
        status_message "error" "Service failed to restart after update."
    fi
}

action_uninstall_silent() {
    if [[ -n "$EXISTING_CTID" ]]; then
        # Cleanly remove the connector from Cloudflare's side
        pct exec "$EXISTING_CTID" -- cloudflared service uninstall 2>/dev/null || true
        pct stop "$EXISTING_CTID" 2>/dev/null || true
        pct destroy "$EXISTING_CTID" --purge 2>/dev/null
        rm -f "/root/.cloudflared-lxc-${EXISTING_CTID}.pw"
    fi
}

action_uninstall() {
    if [[ -z "$EXISTING_CTID" ]]; then
        status_message "error" "No Cloudflared LXC installed."
    fi
    echo "This will permanently destroy LXC $EXISTING_CTID and unregister the tunnel connector."
    read -p "Type 'yes' to confirm: " confirm </dev/tty
    if [[ "$confirm" != "yes" ]]; then
        status_message "info" "Cancelled."
        exit 0
    fi
    status_message "info" "Removing connector and destroying LXC $EXISTING_CTID..."
    action_uninstall_silent
    status_message "success" "Cloudflared LXC removed."
    echo ""
    echo "  Tunnel itself is still in Cloudflare. Delete from dashboard if no longer needed."
}

action_status() {
    if [[ -z "$EXISTING_CTID" ]]; then
        status_message "info" "Cloudflared LXC: not installed"
        return
    fi
    echo ""
    echo "LXC $EXISTING_CTID status:"
    pct status "$EXISTING_CTID"
    echo ""
    echo "Cloudflared service:"
    pct exec "$EXISTING_CTID" -- systemctl is-active cloudflared 2>/dev/null || echo "  (not running)"
    echo ""
    echo "Cloudflared version:"
    pct exec "$EXISTING_CTID" -- cloudflared --version 2>/dev/null | head -1 || true
    echo ""
    echo "Recent logs:"
    pct exec "$EXISTING_CTID" -- journalctl -u cloudflared --no-pager -n 5 2>/dev/null || true
}

# --- Menu --------------------------------------------------------------------

banner "Cloudflared LXC Manager"
if [[ -n "$EXISTING_CTID" ]]; then
    ok "Installed (CTID $EXISTING_CTID)"
else
    info "Not installed"
fi
menu "Install" "Update" "Status" "Uninstall"
case "$CHOICE" in
    Install)   action_install ;;
    Update)    action_update ;;
    Status)    action_status ;;
    Uninstall) action_uninstall ;;
esac
