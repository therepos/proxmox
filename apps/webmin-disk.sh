#!/usr/bin/env bash
# Run by setup-webmin.sh, menu option "Custom Commands" (Report Storage and Disk Cleanup buttons). Not run directly.
# Name: Webmin Disk
# Purpose: Shows what fills the system disk, and frees space that is safe to free
# =============================================================================
# Usage:
#   webmin-disk.sh report   largest folders, Docker images and media folders, then the checks
#   webmin-disk.sh clean    unused Docker images and build cache, old logs, crash dumps, package cache
# =============================================================================
SCRIPT_VERSION="2027.01.02.6"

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

MEDIA="${MEDIA:-/mnt/sec/media}"
LOG_KEEP="200M"

# Bytes to "12.3 GB".
human() { awk -v b="${1:-0}" 'BEGIN { if (b >= 1073741824) printf "%.1f GB", b / 1073741824; else printf "%.0f MB", b / 1048576 }'; }
# Docker's sizes ("5.109GB", "3.8MB", "0B", "1.53kB") to bytes.
to_bytes() {
    awk -v s="$1" 'BEGIN {
        n = s + 0; u = s; sub(/^[0-9.]+/, "", u); u = toupper(u)
        m = 1
        if (u ~ /^K/) m = 1000; else if (u ~ /^M/) m = 1000^2; else if (u ~ /^G/) m = 1000^3; else if (u ~ /^T/) m = 1000^4
        printf "%.0f", n * m }'
}
disk_free() { df -B1 --output=avail / | tail -1 | tr -d ' '; }
disk_size() { df -B1 --output=size / | tail -1 | tr -d ' '; }
disk_pct()  { df --output=pcent / | tail -1 | tr -dc '0-9'; }
has_docker() { command -v docker &>/dev/null && docker info &>/dev/null; }
# Unused images plus build cache Docker could free, in bytes.
docker_spare() {
    local t=0 v
    while IFS=$'\t' read -r type v; do
        case "$type" in Images|"Build Cache") t=$((t + $(to_bytes "${v%% *}"))) ;; esac
    done < <(docker system df --format '{{.Type}}\t{{.Reclaimable}}' 2>/dev/null || true)
    printf '%s' "$t"
}
journal_bytes() {
    local s
    s=$(journalctl --disk-usage 2>/dev/null | grep -oE '[0-9.]+[KMGT]?i?B?' | head -1 || true)
    [[ -n "$s" ]] || { printf 0; return 0; }
    s="${s//i/}"
    awk -v s="$s" 'BEGIN { n = s + 0; u = s; sub(/^[0-9.]+/, "", u)
        m = 1; if (u ~ /^K/) m = 1024; else if (u ~ /^M/) m = 1024^2; else if (u ~ /^G/) m = 1024^3; else if (u ~ /^T/) m = 1024^4
        printf "%.0f", n * m }'
}
crash_bytes() { du -sb /var/crash 2>/dev/null | cut -f1 || printf 0; }

# --- Checks ------------------------------------------------------------------
PASS=0; WARNS=0; FAILS=0; FIX=()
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

# --- Report ------------------------------------------------------------------
do_report() {
    local pct free size spare logs crash out n=1
    if has_docker; then n=$((n + 1)); fi
    if [[ -d "$MEDIA" ]]; then n=$((n + 1)); fi
    busy "1 of $n  Measuring the system disk..."
    out="$(du -xh --max-depth=2 / 2>/dev/null | sort -rh | sed -n '2,16p' | sed 's/.*/  &/' || true)"
    busy_done
    cont "Largest folders on the system disk:"; cont "$out"
    if has_docker; then
        busy "2 of $n  Measuring Docker..."
        out="$(docker system df 2>/dev/null | sed 's/.*/  &/' || true)"
        busy_done
        echo; cont "Docker:"; cont "$out"
        echo; cont "Largest Docker images:"
        local used
        used=$(docker ps -aq 2>/dev/null | xargs -r docker inspect --format '{{.Image}}' 2>/dev/null | sed 's/^sha256://' | sort -u || true)
        docker image ls --format '{{.Size}}\t{{.ID}}\t{{.Repository}}:{{.Tag}}' 2>/dev/null | sort -rh | head -15 \
            | while IFS=$'\t' read -r sz id name; do
                id="${id#sha256:}"
                if grep -q "^${id}" <<<"$used"; then cont --whole "  $(printf '%-9s %-7s %s' "$sz" "in use" "$name")"
                else cont --whole "  $(printf '%-9s %-7s %s' "$sz" "unused" "$name")"; fi
            done || true
    fi
    if [[ -d "$MEDIA" ]]; then
        busy "$n of $n  Measuring the media folders..."
        out="$(du -sh "$MEDIA"/* 2>/dev/null | sort -rh | sed 's/.*/  &/' || true)"
        busy_done
        echo; cont "Media folders ($MEDIA):"; cont "$out"
    fi
    echo

    pct=$(disk_pct); free=$(human "$(disk_free)"); size=$(human "$(disk_size)")
    if ((pct >= 90)); then broken "System disk: ${pct}% used, ${free} free of ${size}" \
        "Click Disk Cleanup, then remove apps no longer needed (largest images above)"
    elif ((pct >= 80)); then bad "System disk: ${pct}% used, ${free} free of ${size}" \
        "Click Disk Cleanup, then remove apps no longer needed (largest images above)"
    else pass "System disk: ${pct}% used, ${free} free of ${size}"; fi
    if has_docker; then
        spare=$(docker_spare)
        if ((spare >= 2 * 1073741824)); then bad "Docker: $(human "$spare") of unused images and build cache" "Click Disk Cleanup"
        else pass "Docker: $(human "$spare") of unused images and build cache"; fi
    fi
    logs=$(journal_bytes)
    if ((logs >= 1073741824)); then bad "System logs: $(human "$logs")" "Click Disk Cleanup"
    else pass "System logs: $(human "$logs")"; fi
    crash=$(crash_bytes); crash=${crash:-0}
    if ((crash >= 104857600)); then bad "Crash dumps: $(human "$crash")" "Click Disk Cleanup"
    else pass "Crash dumps: $(human "$crash")"; fi
    summary
}

# --- Clean -------------------------------------------------------------------
do_clean() {
    [[ $EUID -eq 0 ]] || fail "Run this as root."
    local before after freed bad=0 pct
    before=$(disk_free)
    if has_docker; then
        busy "1 of 5  Removing unused Docker images..."
        docker image prune -af >/dev/null 2>&1 || { warn "Unused Docker images not removed"; bad=1; }
        busy "2 of 5  Clearing Docker's build cache..."
        docker builder prune -af >/dev/null 2>&1 || { warn "Docker build cache not cleared"; bad=1; }
    fi
    busy "3 of 5  Trimming the system logs..."
    journalctl --vacuum-size="$LOG_KEEP" >/dev/null 2>&1 || { warn "Old system logs not removed"; bad=1; }
    busy "4 of 5  Deleting crash dumps..."
    if [[ -d /var/crash ]]; then find /var/crash -mindepth 1 -delete 2>/dev/null || { warn "Crash dumps not removed"; bad=1; }; fi
    busy "5 of 5  Clearing the package cache..."
    if command -v apt-get &>/dev/null; then apt-get clean >/dev/null 2>&1 || { warn "Package cache not cleared"; bad=1; }; fi
    after=$(disk_free)
    freed=$((after - before)); ((freed > 0)) || freed=0
    ok "Completed: freed $(human "$freed"), $(human "$after") free of $(human "$(disk_size)")"
    pct=$(disk_pct)
    ((pct < 80)) || info "Still ${pct}% used: Report Storage shows what takes the rest"
    return "$bad"
}

case "${1:-}" in
    report)
        # The Report Storage button saves the report too: this script's own log, so the live line stays on the page
        # Guests can write to that folder: a new file replaces what is there, and is never written through a link
        if [[ -n "${REPORT_FILE:-}" ]]; then
            rm -f "$REPORT_FILE"
            set -C; { exec 8>"$REPORT_FILE"; } 2>/dev/null || fail "Report not saved: $REPORT_FILE"; set +C
            log_to /dev/fd/8
        fi
        do_report
        if [[ -n "${REPORT_FILE:-}" ]]; then echo; ok "Report complete: $REPORT_FILE"; fi ;;
    clean)  do_clean ;;
    *)      fail "Usage: webmin-disk.sh report|clean" ;;
esac
