#!/usr/bin/env bash
# Run by setup-pve.sh, menu option "PVE Nosub". Not run directly.
# Name: PVE Nosub
# Purpose: Apply Proxmox VE post-install homelab defaults + remove the sub nag
# =============================================================================
# Defaults applied (no prompts):
#   - Correct Proxmox/Debian base sources
#   - Disable pve-enterprise repo
#   - Disable ceph-enterprise repo
#   - Enable pve-no-subscription repo
#   - Add pve-test repo (disabled state)
#   - Disable subscription nag (web + mobile UI)
#   - Disable HA services (pve-ha-lrm, pve-ha-crm)
#   - Disable Corosync
#   - Run apt dist-upgrade (no prompts)
#   - Reboot at the end
# =============================================================================
SCRIPT_VERSION="2026.12.25.1"

set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a
export NEEDRESTART_SUSPEND=1
export APT_LISTCHANGES_FRONTEND=none
export UCF_FORCE_CONFFOLD=1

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

C_GREEN="\e[32m"
C_RED="\e[31m"
C_YELLOW="\e[33m"
C_DIM="\e[90m"
C_RESET="\e[0m"

LOG_FILE="/tmp/pve-postinstall-auto.log"
: > "$LOG_FILE"

# Back-compat wrapper used within this script:
status_message() {
    case "$1" in
        success) ok "$2" ;;
        info)    info "$2" ;;
        *)       fail "$2" ;;   # error → print + exit
    esac
}

function disable_sources_file() {
    local f=$1
    [[ -f "$f" ]] || return 0
    # Every stanza gets its own line, right under Types: (a line after a blank one would be a stanza by itself).
    sed -i -e '/^Enabled:/Id' -e '/^Types:/Ia Enabled: false' "$f"
}

# Removes the .list files that hold only Proxmox or Debian repositories (replaced by .sources files on PVE 9);
# those of other programs (Webmin, Tailscale, ...) stay, so they keep getting updates.
function remove_own_lists() {
    local f
    for f in "$1"/*.list; do
        [[ -f "$f" ]] || continue
        if awk '/^[#[:space:]]*deb(-src)?[[:space:]]/ {
                    if ($0 ~ /:\/\/([^\/[:space:]]*\.)?(proxmox\.com|debian\.org)(\/|[[:space:]])/) own = 1; else other = 1 }
                END { exit !(own && !other) }' "$f"; then rm -f "$f"; fi
    done
}

function disable_list_file() {
    local f=$1
    [[ -f "$f" ]] || return 0
    sed -i 's/^deb/#deb/g' "$f"
}

SPIN_FRAMES=("\xe2\xa0\x8b" "\xe2\xa0\x99" "\xe2\xa0\xb9" "\xe2\xa0\xb8" "\xe2\xa0\xbc" "\xe2\xa0\xb4" "\xe2\xa0\xa6" "\xe2\xa0\xa7" "\xe2\xa0\x87" "\xe2\xa0\x8f")

function run_with_spinner() {
    local msg=$1
    shift

    if [[ ! -t 1 ]]; then
        info "${msg}"
        if "$@" >>"$LOG_FILE" 2>&1; then
            ok "${msg}"
            return 0
        else
            fail "${msg} (see ${LOG_FILE})"
        fi
    fi

    "$@" >>"$LOG_FILE" 2>&1 &
    local pid=$!

    local i=0 start now elapsed mins secs
    start=$(date +%s)
    tput civis 2>/dev/null || true

    while kill -0 "$pid" 2>/dev/null; do
        now=$(date +%s)
        elapsed=$(( now - start ))
        mins=$(( elapsed / 60 ))
        secs=$(( elapsed % 60 ))
        i=$(( (i + 1) % ${#SPIN_FRAMES[@]} ))
        printf "\r${C_YELLOW}${SPIN_FRAMES[$i]}${C_RESET} %s ${C_DIM}(%d:%02d)${C_RESET} " \
            "$msg" "$mins" "$secs"
        sleep 0.2
    done

    local rc=0
    wait "$pid" || rc=$?
    tput cnorm 2>/dev/null || true

    now=$(date +%s)
    elapsed=$(( now - start ))
    mins=$(( elapsed / 60 ))
    secs=$(( elapsed % 60 ))

    if [[ $rc -eq 0 ]]; then
        printf "\r${C_GREEN}\xe2\x9c\x94${C_RESET} %s ${C_DIM}(%d:%02d)${C_RESET}\e[K\n" \
            "$msg" "$mins" "$secs"
        return 0
    else
        printf "\r${C_RED}\xe2\x9c\x98${C_RESET} %s ${C_DIM}(failed, see ${LOG_FILE})${C_RESET}\e[K\n" \
            "$msg"
        exit 1
    fi
}

# --- Preconditions -----------------------------------------------------------
[[ $EUID -eq 0 ]] || status_message "error" "Must be run as root."
need_host

PVE_VERSION="$(pveversion | awk -F'/' '{print $2}' | awk -F'-' '{print $1}')"
PVE_MAJOR="${PVE_VERSION%%.*}"
CODENAME=$(. /etc/os-release && echo "$VERSION_CODENAME")
[[ -n "$CODENAME" ]] || status_message "error" "Could not detect Debian codename."

status_message "info" "Detected Proxmox VE $PVE_VERSION (Debian $CODENAME)"

if [[ "$PVE_MAJOR" != "8" && "$PVE_MAJOR" != "9" ]]; then
    status_message "error" "Unsupported Proxmox VE major version: $PVE_MAJOR (supports 8.x and 9.x)"
fi

banner "Proxmox VE Post-Install (Automated, single-node defaults)"
echo ""
echo "This will:"
echo "  - Correct base Debian/Proxmox sources"
echo "  - Disable enterprise repos (PVE + Ceph)"
echo "  - Enable no-subscription repo"
echo "  - Add pve-test repo (disabled)"
echo "  - Disable subscription nag (web + mobile)"
echo "  - Disable HA + Corosync (single-node)"
echo "  - Run full system upgrade"
echo "  - Reboot when done"
echo ""
read -p "Continue? [y/N]: " confirm </dev/tty
if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
    status_message "info" "Cancelled."
    exit 0
fi
echo ""

# --- Sources -----------------------------------------------------------------
if [[ "$PVE_MAJOR" == "8" ]]; then
    # Bookworm: legacy .list format
    status_message "info" "Correcting base Debian sources (.list)..."
    cat > /etc/apt/sources.list <<EOF
deb http://deb.debian.org/debian ${CODENAME} main contrib
deb http://deb.debian.org/debian ${CODENAME}-updates main contrib
deb http://security.debian.org/debian-security ${CODENAME}-security main contrib
EOF
    echo 'APT::Get::Update::SourceListWarnings::NonFreeFirmware "false";' \
        > /etc/apt/apt.conf.d/no-bookworm-firmware.conf

    status_message "info" "Disabling pve-enterprise repo..."
    cat > /etc/apt/sources.list.d/pve-enterprise.list <<EOF
# deb https://enterprise.proxmox.com/debian/pve ${CODENAME} pve-enterprise
EOF

    status_message "info" "Enabling pve-no-subscription repo..."
    cat > /etc/apt/sources.list.d/pve-install-repo.list <<EOF
deb http://download.proxmox.com/debian/pve ${CODENAME} pve-no-subscription
EOF

    status_message "info" "Disabling ceph-enterprise repo..."
    cat > /etc/apt/sources.list.d/ceph.list <<EOF
# deb https://enterprise.proxmox.com/debian/ceph-reef ${CODENAME} enterprise
# deb http://download.proxmox.com/debian/ceph-reef ${CODENAME} no-subscription
EOF

    status_message "info" "Adding pve-test repo (disabled)..."
    cat > /etc/apt/sources.list.d/pvetest-for-beta.list <<EOF
# deb http://download.proxmox.com/debian/pve ${CODENAME} pvetest
EOF

else
    # Trixie (PVE 9): deb822 .sources format
    status_message "info" "Migrating to deb822 base sources (.sources)..."
    remove_own_lists /etc/apt/sources.list.d
    sed -i '/proxmox/d;/'"${CODENAME}"'/d' /etc/apt/sources.list 2>/dev/null || true
    cat > /etc/apt/sources.list.d/debian.sources <<EOF
Types: deb
URIs: http://deb.debian.org/debian
Suites: ${CODENAME}
Components: main contrib
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: http://security.debian.org/debian-security
Suites: ${CODENAME}-security
Components: main contrib
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: http://deb.debian.org/debian
Suites: ${CODENAME}-updates
Components: main contrib
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF

    status_message "info" "Disabling pve-enterprise repo..."
    disable_sources_file /etc/apt/sources.list.d/pve-enterprise.sources

    status_message "info" "Disabling ceph-enterprise repo..."
    disable_sources_file /etc/apt/sources.list.d/ceph.sources
    disable_sources_file /etc/apt/sources.list.d/ceph-enterprise.sources

    status_message "info" "Enabling pve-no-subscription repo..."
    cat > /etc/apt/sources.list.d/proxmox.sources <<EOF
Types: deb
URIs: http://download.proxmox.com/debian/pve
Suites: ${CODENAME}
Components: pve-no-subscription
Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg
EOF

    status_message "info" "Adding pve-test repo (disabled)..."
    cat > /etc/apt/sources.list.d/pve-test.sources <<EOF
Types: deb
URIs: http://download.proxmox.com/debian/pve
Suites: ${CODENAME}
Components: pve-test
Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg
Enabled: false
EOF
fi

# --- Subscription nag (web + mobile, via Helper-Scripts method) --------------
status_message "info" "Disabling subscription nag..."
mkdir -p /usr/local/bin
cat > /usr/local/bin/pve-remove-nag.sh <<'EOF'
#!/bin/sh
WEB_JS=/usr/share/javascript/proxmox-widget-toolkit/proxmoxlib.js
if [ -s "$WEB_JS" ] && ! grep -q NoMoreNagging "$WEB_JS"; then
    echo "Patching Web UI nag..."
    sed -i -e "/data\.status/ s/!//" -e "/data\.status/ s/active/NoMoreNagging/" "$WEB_JS"
fi

MOBILE_TPL=/usr/share/pve-yew-mobile-gui/index.html.tpl
MARKER="<!-- MANAGED BLOCK FOR MOBILE NAG -->"
if [ -f "$MOBILE_TPL" ] && ! grep -q "$MARKER" "$MOBILE_TPL"; then
    echo "Patching Mobile UI nag..."
    printf "%s\n" \
      "$MARKER" \
      "<script>" \
      "  function removeSubscriptionElements() {" \
      "    const dialogs = document.querySelectorAll('dialog.pwt-outer-dialog');" \
      "    dialogs.forEach(dialog => {" \
      "      const text = (dialog.textContent || '').toLowerCase();" \
      "      if (text.includes('subscription')) { dialog.remove(); }" \
      "    });" \
      "    const cards = document.querySelectorAll('.pwt-card.pwt-p-2.pwt-d-flex.pwt-interactive.pwt-justify-content-center');" \
      "    cards.forEach(card => {" \
      "      const text = (card.textContent || '').toLowerCase();" \
      "      const hasButton = card.querySelector('button');" \
      "      if (!hasButton && text.includes('subscription')) { card.remove(); }" \
      "    });" \
      "  }" \
      "  const observer = new MutationObserver(removeSubscriptionElements);" \
      "  observer.observe(document.body, { childList: true, subtree: true });" \
      "  removeSubscriptionElements();" \
      "  setInterval(removeSubscriptionElements, 300);" \
      "  setTimeout(() => {observer.disconnect();}, 10000);" \
      "</script>" \
      "" >> "$MOBILE_TPL"
fi
EOF
chmod 755 /usr/local/bin/pve-remove-nag.sh

cat > /etc/apt/apt.conf.d/no-nag-script <<'EOF'
DPkg::Post-Invoke { "/usr/local/bin/pve-remove-nag.sh"; };
EOF
chmod 644 /etc/apt/apt.conf.d/no-nag-script

# Reinstall toolkit to trigger the patch immediately
apt --reinstall install -y proxmox-widget-toolkit >>"$LOG_FILE" 2>&1 \
    || status_message "info" "Widget toolkit reinstall deferred to upgrade step"

# --- HA + Corosync (single-node) ---------------------------------------------
status_message "info" "Disabling HA services..."
systemctl disable --now pve-ha-lrm pve-ha-crm 2>/dev/null || true

status_message "info" "Disabling Corosync..."
systemctl disable --now corosync 2>/dev/null || true

# --- Upgrade -----------------------------------------------------------------
run_with_spinner "Refreshing package lists..." \
    apt-get update -qq

run_with_spinner "Running full system upgrade (this takes a few minutes)..." \
    apt-get -y -qq \
    -o Dpkg::Options::="--force-confold" \
    -o Dpkg::Options::="--force-confdef" \
    dist-upgrade

run_with_spinner "Cleaning up unused packages..." \
    apt-get -y -qq autoremove

run_with_spinner "Clearing apt cache..." \
    apt-get -y -qq autoclean

status_message "success" "Post-install complete. Full log: ${LOG_FILE}"

echo ""
echo "Clear your browser cache / hard-reload (Ctrl+Shift+R) after reboot."
echo "Rebooting in 10 seconds. Press Ctrl+C to cancel."
sleep 10
reboot
