#!/usr/bin/env bash
# Run by setup-webmin.sh, menu option "Custom Commands" (Report GPU button). Not run directly.
# Name: Webmin GPU
# Purpose: GPU health checks for the Webmin Report GPU button
# =============================================================================
SCRIPT_VERSION="2027.01.02.5"

set -euo pipefail

# --- Helpers -----------------------------------------------------------------
# >>> admonition
if [[ -n "${FORCE_COLOR:-}" || -t 1 ]]; then
  _CK=$'\033[92m'; _CI=$'\033[37m'; _CW=$'\033[93m'; _CE=$'\033[91m'; _C0=$'\033[0m'
  _CB=$'\033[96m'; _CT=$'\033[1;96m'; _CH=$'\033[97m'; _CD=$'\033[90m'; _CA=$'\033[95m'
else
  _CK=''; _CI=''; _CW=''; _CE=''; _C0=''; _CB=''; _CT=''; _CH=''; _CD=''; _CA=''
fi
# The tag in front of every question and typed value; the question block puts it there
_ASK="${_CA}[ASK?]${_C0} "
# The times after done steps and waits line up: the text is padded to _TCOL, wide enough for a web address
# ("Firefly started at http://255.255.255.255:65535"); a longer text has its time one space after it.
_TCOL=50
ok() {
  local t="$_WORK_T0"
  busy_done
  if [[ -z "$t" ]]; then _put "$_CK" ' OK ' "$*"; return 0; fi
  t=$(( SECONDS - t ))
  printf '%s[ OK ]%s %-*s %s%d:%02d%s\n' "$_CK" "$_C0" "$_TCOL" "$*" "$_CD" $(( t / 60 )) $(( t % 60 )) "$_C0"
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
  # Ctrl+C is for the script alone: without tee it would end at its next word, with nothing said and no clean-up
  # (-i: the tee of Ubuntu 26 takes the signal back otherwise)
  exec > >(trap '' INT; tee -i >(sed -u 's/\x1b\[[0-9;?]*[A-Za-z]//g; s/\r*$//; s/.*\r//' >>"$1")) 2>&1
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
# A status line whose result is a list: listed <ok|info|warn|fail> "Skills:" 9 "${items[@]}". The first item stands
# beside the heading, the rest under it; 9 is the longest heading on the screen, so all items start in one column.
listed() {
  local tag=' OK ' c="$_CK" head in out
  case "$1" in info) tag=INFO; c="$_CI" ;; warn) tag=WARN; c="$_CW"; _WARNED=1 ;; fail) tag=FAIL; c="$_CE" ;; esac
  busy_done
  printf -v head '%-*s ' "$3" "$2"; printf -v in '%*s' "${#head}" ''
  out="$(_wrap "$in${4:-none}")"
  printf '%s[%s]%s %s%s\n' "$c" "$tag" "$_C0" "$head" "${out:${#in}}"
  shift $(( $# < 4 ? $# : 4 ))
  for out in "$@"; do cont "$in$out"; done
}
# _TOP: where the titles of this script start. Its own name, set under the blocks (: "${_TOP:=Hermes}"), or the path of
# the screen it was started from (MENU_FROM). Every title is the whole path: banner "$_TOP > Settings". The title that
# is the name alone is the main menu's, and shows SCRIPT_VERSION.
_TOP="${MENU_FROM:-}"
_banner() {
  local v='' t="$*" first rest
  [[ -z "${SCRIPT_VERSION:-}" || "$t" != "$_TOP" || "$t" == *" > "* ]] || v="  ${_C0}${_CD}v$SCRIPT_VERSION"
  _screen
  # Too long for the screen: the steps after the first go, then the end
  first="${t%% > *}"; rest="${t#* > }"
  while (( ${#t} > _COLS - 2 )) && [[ "$rest" == *" > "* ]]; do rest="${rest#* > }"; t="$first > ... > $rest"; done
  (( ${#t} <= _COLS - 2 )) || t="${t:0:_COLS-5}..."
  printf '\n%s%s%s\n%s  %s%s%s\n%s%s%s\n' "$_CB" "$_RULE" "$_C0" "$_CT" "$t" "$v" "$_C0" "$_CB" "$_RULE" "$_C0"
}
# With the menu block, a banner after a result first waits for Back/Exit, then starts a clean screen.
# Without it, the title of the menu choice that started this script is on the screen already, and not drawn again.
_SHOWN="${MENU_FROM:-}"
banner() {
  busy_done
  if declare -F _menu_banner >/dev/null; then _menu_banner "$*"; return; fi
  [[ "$*" == "$_SHOWN" ]] || _banner "$*"
  _SHOWN="$*"
}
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

# On the PVE host a GPU passed through to a VM is invisible: print "<vmid>|<vm name>|<gpu>" for the first one.
passthrough_vm() {
    is_pve_host || return 1
    local dev addr short gpu maps conf vmid
    for dev in /sys/bus/pci/devices/*; do
        [[ "$(cat "$dev/class" 2>/dev/null)" == 0x03* ]] || continue
        case "$(cat "$dev/vendor" 2>/dev/null)" in 0x10de|0x1002) ;; *) continue ;; esac
        addr="${dev##*/}"; short="${addr#0000:}"; short="${short%.*}"
        gpu=$(lspci -s "$addr" 2>/dev/null | sed -e 's/^[^ ]* [^:]*: //' -e 's/.*\[\(.*\)\].*/\1/' || true)
        maps=""
        [[ -f /etc/pve/mapping/pci.cfg ]] && maps=$(awk -v a="$short" '
            /^[^ \t#]/ { m=$1 } /path=/ && (index($0, "path=0000:" a) || index($0, "path=" a)) { print m }' \
            /etc/pve/mapping/pci.cfg | sort -u || true)
        for conf in /etc/pve/qemu-server/*.conf; do
            [[ -f "$conf" ]] || continue
            # Only the live config: snapshot sections start at the first [name] line.
            awk -v a="$short" -v maps="$maps" '
                /^\[/ { exit }
                /^hostpci[0-9]+:/ {
                    v=$0; sub(/^hostpci[0-9]+: */, "", v)
                    if (index(v, "0000:" a) == 1 || index(v, a) == 1) { hit=1; exit }
                    n=split(maps, m, "\n")
                    for (i=1; i<=n; i++) if (m[i] != "" && match(v, "(^|,)mapping=" m[i] "(,|$)")) { hit=1; exit }
                }
                END { exit !hit }' "$conf" || continue
            vmid="${conf##*/}"; vmid="${vmid%.conf}"
            printf '%s|%s|%s\n' "$vmid" "$(awk '/^\[/ { exit } /^name:/ { print $2; exit }' "$conf")" "${gpu:-GPU at $short}"
            return 0
        done
    done
    return 1
}

# --- Checks ------------------------------------------------------------------
PASS=0; WARNS=0; FAILS=0; FIX=()
# One To fix step per problem, even when two checks share it.
need() { local f; for f in "${FIX[@]}"; do [[ "$f" == "$1" ]] && return 0; done; FIX+=("$1"); }
pass() { ok "$1"; PASS=$((PASS + 1)); }
bad()  { printf '%s[WARN]%s %s\n' "$_CW" "$_C0" "$1"; WARNS=$((WARNS + 1)); need "$2"; }
broken() { printf '%s[FAIL]%s %s\n' "$_CE" "$_C0" "$1"; FAILS=$((FAILS + 1)); need "$2"; }
summary() {
    local s="$PASS passed"
    if ((WARNS == 1)); then s+=", 1 warning"; elif ((WARNS > 1)); then s+=", $WARNS warnings"; fi
    if ((FAILS)); then s+=", $FAILS failed"; fi
    echo; cont "$s"
    ((${#FIX[@]})) || return 0
    echo; cont "To fix:"
    local i; for i in "${!FIX[@]}"; do cont "  $((i + 1)). ${FIX[$i]}"; done
}
num() { [[ "$1" =~ ^[0-9]+(\.[0-9]+)?$ ]]; }
# Newer drivers give decimals (45.44), which bash cannot compare; anything but a number stays as it is.
whole() { if num "$1"; then printf '%.0f' "$1"; else printf '%s' "$1"; fi; }
gb()  { awk -v m="$1" 'BEGIN { printf "%.1f", m / 1024 }'; }

if ! command -v nvidia-smi &>/dev/null; then
    if pt=$(passthrough_vm); then
        IFS='|' read -r vm name gpu <<<"$pt"
        info "${gpu} is passed through to VM ${vm} (${name})"
        info "Click Report GPU in the Webmin of that VM."
        exit 0
    fi
    if grep -qiE '(VGA|3D|Display).*nvidia' <<<"$(lspci 2>/dev/null || true)"; then
        if is_pve_host; then fix="Run setup-pve.sh and choose GPU passthrough"
        else fix="Run setup-vm.sh and choose NVIDIA driver"; fi
        broken "NVIDIA driver: not installed" "$fix"
        summary; exit 0
    fi
    info "No NVIDIA GPU on this machine."
    exit 0
fi

if ! out=$(nvidia-smi --query-gpu=index,name,driver_version,temperature.gpu,power.draw,power.limit,memory.used,memory.total \
        --format=csv,noheader,nounits 2>&1); then
    if [[ "$out" == *"version mismatch"* ]]; then
        fix="Restart VM (GPU driver was updated)."; ! is_pve_host || fix="Restart the host (GPU driver was updated)."
        broken "NVIDIA driver: updated, but the old one is still loaded" "$fix"
        summary; exit 0
    fi
    broken "NVIDIA driver: not responding" "Reboot this machine; if it stays, reinstall the NVIDIA driver"
    summary; exit 0
fi

# GPU use over 5 seconds, one reading a second.
declare -A USE=()
for _ in 1 2 3 4 5; do
    while IFS=', ' read -r i u; do u=$(whole "$u"); num "$u" && USE[$i]=$(( ${USE[$i]:-0} + u )); done \
        < <(nvidia-smi --query-gpu=index,utilization.gpu --format=csv,noheader,nounits 2>/dev/null || true)
    sleep 1
done
# Newer drivers say clocks_event_reasons, older ones clocks_throttle_reasons.
slow=$(nvidia-smi --query-gpu=index,clocks_event_reasons.hw_thermal_slowdown,clocks_event_reasons.sw_thermal_slowdown,clocks_event_reasons.hw_power_brake_slowdown \
        --format=csv,noheader 2>/dev/null \
    || nvidia-smi --query-gpu=index,clocks_throttle_reasons.hw_thermal_slowdown,clocks_throttle_reasons.sw_thermal_slowdown,clocks_throttle_reasons.hw_power_brake_slowdown \
        --format=csv,noheader 2>/dev/null || true)

while IFS=',' read -r idx name drv temp pw plim mused mtotal; do
    idx=${idx// /}; name=${name# }; drv=${drv// /}; temp=${temp// /}; pw=${pw// /}; plim=${plim// /}
    mused=${mused// /}; mtotal=${mtotal// /}
    temp=$(whole "$temp"); mused=$(whole "$mused"); mtotal=$(whole "$mtotal")
    [[ -n "$idx" ]] || continue
    ((idx == 0)) || echo
    info "GPU $idx: ${name}, driver ${drv}"
    if ! num "$temp"; then info "Temperature: not reported"
    elif ((temp >= 85)); then bad "Temperature: ${temp} C, too hot" "Check GPU $idx fans and case airflow"
    else pass "Temperature: ${temp} C"; fi
    if num "$pw"; then
        p=$(printf '%.0f' "$pw"); l=""
        num "$plim" && l=" of $(printf '%.0f' "$plim") W limit"
        pass "Power: ${p} W${l}"
    else info "Power: not reported"; fi
    if [[ -n "${USE[$idx]:-}" ]]; then pass "GPU use: $(( USE[$idx] / 5 ))% over 5 seconds"
    else info "GPU use: not reported"; fi
    if num "$mused" && num "$mtotal" && ((mtotal > 0)); then
        pct=$(( mused * 100 / mtotal ))
        pass "Memory: $(gb "$mused") of $(gb "$mtotal") GB used (${pct}%)"
    else info "Memory: not reported"; fi
    hot1=""; hot2=""; brake=""
    IFS="," read -r _ hot1 hot2 brake < <(awk -F", *" -v i="$idx" '$1 == i { print }' <<<"$slow" || true) || true
    if [[ -z "${hot1:-}" ]]; then :
    elif [[ "${hot1# }" == Active || "${hot2# }" == Active ]]; then
        bad "Clock: slowed down, GPU too hot" "Check GPU $idx fans and case airflow"
    elif [[ "${brake# }" == Active ]]; then
        bad "Clock: slowed down, power supply cannot keep up" "Check GPU $idx power cables and the power supply"
    else pass "Clock: full speed"; fi
done <<<"$out"

# Programs on the GPU: neither right nor wrong, so one info line.
apps=$(nvidia-smi --query-compute-apps=process_name,used_memory --format=csv,noheader,nounits 2>/dev/null \
    | awk -F', *' 'NF >= 2 { n = $1; sub(/.*\//, "", n); printf "%s%s %.1f GB", (c++ ? ", " : ""), n, $2 / 1024 }' || true)
echo
if [[ -z "$apps" ]]; then info "Programs on the GPU: none"
elif ((${#apps} > 50)); then info "Programs on the GPU: ${apps:0:47}..."
else info "Programs on the GPU: $apps"; fi
summary
