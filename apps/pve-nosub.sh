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
SCRIPT_VERSION="2027.01.02.2"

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
step_skip() { busy_done; STEP_N=$(( STEP_N + 1 )); printf '%s[ OK ]%s %-34s %snot needed%s\n' "$_CK" "$_C0" "$1" "$_CD" "$_C0"; }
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
    (( quiet == 1 )) || printf '%s[ OK ]%s %-34s %s%s%s\n' "$_CK" "$_C0" "$label" "$_CD" "$t" "$_C0"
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

LOG_FILE="/tmp/pve-postinstall-auto.log"
steps 5 "$LOG_FILE"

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
cont "This will:"
cont "  - Correct base Debian/Proxmox sources"
cont "  - Disable enterprise repos (PVE + Ceph)"
cont "  - Enable no-subscription repo"
cont "  - Add pve-test repo (disabled)"
cont "  - Disable subscription nag (web + mobile)"
cont "  - Disable HA + Corosync (single-node)"
cont "  - Run full system upgrade"
cont "  - Reboot when done"
echo ""
read -p "${_ASK}Continue? [y/N]: " confirm </dev/tty
if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
    status_message "info" "Cancelled."
    # Started from setup-pve.sh: its menu shows again at once, as after Back
    [[ -z "${MENU_FROM+x}" ]] || exit 20
    exit 0
fi
echo ""

# --- Sources -----------------------------------------------------------------
if [[ "$PVE_MAJOR" == "8" ]]; then
    # Bookworm: legacy .list format
    cat > /etc/apt/sources.list <<EOF
deb http://deb.debian.org/debian ${CODENAME} main contrib
deb http://deb.debian.org/debian ${CODENAME}-updates main contrib
deb http://security.debian.org/debian-security ${CODENAME}-security main contrib
EOF
    echo 'APT::Get::Update::SourceListWarnings::NonFreeFirmware "false";' \
        > /etc/apt/apt.conf.d/no-bookworm-firmware.conf

    cat > /etc/apt/sources.list.d/pve-enterprise.list <<EOF
# deb https://enterprise.proxmox.com/debian/pve ${CODENAME} pve-enterprise
EOF

    cat > /etc/apt/sources.list.d/pve-install-repo.list <<EOF
deb http://download.proxmox.com/debian/pve ${CODENAME} pve-no-subscription
EOF

    cat > /etc/apt/sources.list.d/ceph.list <<EOF
# deb https://enterprise.proxmox.com/debian/ceph-reef ${CODENAME} enterprise
# deb http://download.proxmox.com/debian/ceph-reef ${CODENAME} no-subscription
EOF

    cat > /etc/apt/sources.list.d/pvetest-for-beta.list <<EOF
# deb http://download.proxmox.com/debian/pve ${CODENAME} pvetest
EOF

else
    # Trixie (PVE 9): deb822 .sources format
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

    disable_sources_file /etc/apt/sources.list.d/pve-enterprise.sources

    disable_sources_file /etc/apt/sources.list.d/ceph.sources
    disable_sources_file /etc/apt/sources.list.d/ceph-enterprise.sources

    cat > /etc/apt/sources.list.d/proxmox.sources <<EOF
Types: deb
URIs: http://download.proxmox.com/debian/pve
Suites: ${CODENAME}
Components: pve-no-subscription
Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg
EOF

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
ok "Package sources set to no-subscription"

mkdir -p /usr/local/bin
cat > /usr/local/bin/pve-remove-nag.sh <<'EOF'
#!/bin/sh
WEB_JS=/usr/share/javascript/proxmox-widget-toolkit/proxmoxlib.js
if [ -s "$WEB_JS" ] && ! grep -q NoMoreNagging "$WEB_JS"; then
    echo "[INFO] Patching the web page"
    sed -i -e "/data\.status/ s/!//" -e "/data\.status/ s/active/NoMoreNagging/" "$WEB_JS"
fi

MOBILE_TPL=/usr/share/pve-yew-mobile-gui/index.html.tpl
MARKER="<!-- MANAGED BLOCK FOR MOBILE NAG -->"
if [ -f "$MOBILE_TPL" ] && ! grep -q "$MARKER" "$MOBILE_TPL"; then
    echo "[INFO] Patching the mobile page"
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
step "Reinstalling the widget toolkit" apt-get --reinstall install -y proxmox-widget-toolkit \
    || status_message "info" "Widget toolkit reinstall deferred to upgrade step"

# --- HA + Corosync (single-node) ---------------------------------------------
systemctl disable --now pve-ha-lrm pve-ha-crm 2>/dev/null || true

systemctl disable --now corosync 2>/dev/null || true
ok "HA and Corosync off"

# --- Upgrade -----------------------------------------------------------------
step "Refreshing package lists" \
    apt-get update -qq \
    || exit 1

step "Upgrading the system" \
    apt-get -y -qq \
    -o Dpkg::Options::="--force-confold" \
    -o Dpkg::Options::="--force-confdef" \
    dist-upgrade \
    || exit 1

step "Removing unused packages" \
    apt-get -y -qq autoremove \
    || exit 1

step "Clearing the apt cache" \
    apt-get -y -qq autoclean \
    || exit 1

status_message "success" "Completed: post-install took $(steps_time). Full log: ${LOG_FILE}"

echo ""
info "After the reboot, reload the web page with Ctrl+Shift+R."
warn "Rebooting in 10 seconds. Press Ctrl+C to cancel."
sleep 10
reboot
