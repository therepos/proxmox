#!/usr/bin/env bash
# bash <(wget -qLO- https://github.com/therepos/proxmox/raw/main/apps/report-pve.sh?$(date +%s))
# Name: Report System
# Purpose: Dump a full Proxmox VE configuration/health report
# =============================================================================
# Usage:
#   report-pve.sh [output-file]        # default: report-<hostname>-<yyyymmdd-hhmm>.txt in REPORT_DIR, host and every running guest
#   report-pve.sh guest [output-file]  # default: report-<hostname>-<yyyymmdd-hhmm>.txt in REPORT_DIR, inside one VM/LXC: that guest only
#
#   find / -name 'report-*.txt' 2>/dev/null
# Environment:
#   SECTION_TIMEOUT=90   seconds any single section may run before it is
#                        abandoned (an unreachable NFS/CIFS storage otherwise
#                        hangs pvesm/df indefinitely)
#   GUEST_REPORTS=0      skip the guest sections
#   REPORT_DIR=<dir>     where the report goes (default: /mnt/sec/media/shared,
#                        or the current directory when that does not exist)
#
# Each run writes a new report; the newest 5 stay.
# Progress is shown on the terminal; the full report is written to the file.
#
# The report aims for signal over volume: package lists, PCI bridges, CPU flag
# strings, device-mapper duplicates and repeated log lines are filtered out.
# =============================================================================
SCRIPT_VERSION="2027.01.02.8"

set -euo pipefail

# Parsing below greps for English keywords ("overall-health", "active",
# "Not affected"), so pin the locale rather than trusting the caller's.
export LC_ALL=C
# The QEMU guest agent runs commands without HOME.
export HOME="${HOME:-/root}"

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

has() { command -v "$1" &>/dev/null; }

# Print "$body" or a placeholder when empty.
show() { local body="$1" empty="$2"; echo "${body:-$empty}"; }

# Masks secrets in everything written to the report: "key: value" and key=value anywhere in a line, JSON, YAML and
# Python values, command-line arguments, private keys, URL logins and well-known token formats.
# Names of secret settings, any case: LONG may end a longer name (DB_PASSWORD), SHORT must be a word of its own.
# awk reads them too: no backslashes and no {n}, which old mawk lacks.
_SECRET_LONG='(api|access|secret|private|encryption|encrypt|signing|auth|app|master|pre[_-]?shared|shared|license)[ _-]?key([_-]?(base|[0-9]+))?|api[ _-]?keys|secret([_-]?(base|[0-9]+))?|token([_-]?[0-9]+)?|(api|access|auth|bot|bearer)[_-]?tokens|passw(or)?d([_-]?(hash|[0-9]+))?|passwords|passphrase|passcode|(db|user|root|admin|smtp|mail|my|sql|ftp)pass|(db|user|root|admin|bind)pw|[_;-]pwd|bearer|cookie|credentials?|authorization|basicauth[.]users'
_SECRET_SHORT='(pass|pw|psk)([_-]?[0-9]+)?'
_SECRET_KEYS="${_SECRET_LONG}|(^|[^A-Za-z0-9])${_SECRET_SHORT}"

# Values that span lines: private keys, YAML blocks and lists under a secret name, "- --token" / "- value" pairs.
_redact_lines() {
    awk -v keys="$_SECRET_KEYS" '
        BEGIN {
            q = "[\"\047]?"; end = "(" keys ")" q "[ \t]*"
            for (i = 0; i < 16; i++) run = run "[A-Za-z0-9+/=]"
            run = run "[A-Za-z0-9+/=]*"
        }
        function flush(  i) {   # a key that never ended (cut off): mask only what looks like its body
            for (i = 1; i <= n; i++) { gsub(run, "<redacted>", held[i]); print held[i] }
            n = 0; pem = 0
        }
        function lead(s) { return match(s, /[^ \t]/) ? RSTART - 1 : -1 }
        pem {
            if (i = index($0, "-----END")) {
                rest = substr($0, i); sub(/^-----END[A-Z0-9 ]*-----/, "", rest)
                n = 0; pem = 0
                if (rest ~ /[^ \t\r]/) print rest
            } else { held[++n] = $0; if (n > 200) flush() }
            next
        }
        {
            while (match($0, /-----BEGIN [A-Z0-9 ]*PRIVATE KEY[A-Z ]*-----/)) {
                pre = substr($0, 1, RSTART - 1) "<redacted private key>"; rest = substr($0, RSTART + RLENGTH)
                if (i = index(rest, "-----END")) {
                    rest = substr(rest, i); sub(/^-----END[A-Z0-9 ]*-----/, "", rest); $0 = pre rest
                } else { $0 = pre; pem = (rest !~ /[^ \t\r]/ || rest ~ run) }   # "\n" and the body may follow at once
            }
            l = tolower($0); in_ = col = lead($0)
            if (match($0, /^[ \t]*- +/)) col = RLENGTH   # "- name:" starts after its dash
        }
        block { if (in_ > at || in_ < 0) next; block = 0 }
        list {
            if ((in_ > at || (in_ == at && l ~ /^[ \t]*- /)) && l !~ /^[ \t]*(- +)?["\047]?[a-z0-9_.-]+["\047]?[ \t]*:([ \t]|$)/) {
                match($0, /^[ \t]*(- +)?/); print substr($0, 1, RLENGTH) "<redacted>"; next
            }
            list = 0
        }
        arg { arg = 0; if (l ~ /[^ \t]/ && l !~ /^[ \t]*(- +)?["\047]?--?[a-z]/) { match($0, /^[ \t]*(- +)?/); print substr($0, 1, RLENGTH) "<redacted>"; next } }
        named { named = 0; if (match(l, /^[ \t]*["\047]?value["\047]?[ \t]*:[ \t]*/)) { print substr($0, 1, RLENGTH) "<redacted>"; next } }
        l ~ (end ":[ \t]*[|>][-+0-9]*[ \t]*(#.*)?$") || l ~ (end ":[ \t]*(\"[^\"]*|\047[^\047]*)$") { block = 1; at = col }
        l ~ (end ":[ \t]*(#.*)?$") { list = 1; at = col }
        l ~ /^[ \t]*(- +)?["\047]?--?[a-z]/ && l ~ (end ",?[ \t]*$") { arg = 1 }
        l ~ (q "name" q "[ \t]*:[ \t]*" q "[a-z0-9_.-]*" end ",?[ \t]*$") { named = 1 }
        { print }
        END { if (pem) flush() }'
}

_redact() {
    local s='[[:space:]]' k="$_SECRET_KEYS" word quoted eq colon b='[A-Za-z0-9._~+\/=-]' r='<redacted>'
    # one value: quoted (\"x\", "x", '"'x'"', also cut off), else up to a space; brackets and quotes only when more follows
    word="[^][(){}[:space:],;&\"']"
    quoted="\\\\\"([^\"\\\\]|\\\\\\\\\\\\\"|\\\\[^\"])*\\\\\"|\"([^\"\\\\]|\\\\.)*(\"|\$)|'([^'\\\\]|\\\\.|'')*('|\$)"
    eq="(${quoted}|(${word}|[][(){}]+${word}|[\"'][^][(){}[:space:],;&\"':=])+)"
    colon="(${quoted}|((Basic|Bearer|Digest|Token|ApiKey)${s}+)?(${word}|[][(){},;&]+${word}|[\"'][^][(){}[:space:],;&\"':=])+)"
    _redact_lines | sed -E \
        -e "s/^(${s}*(export${s}*)?-?${s}*[\"']?[A-Za-z0-9_.-]*(${k})[\"']?${s}*[:=]${s}*).+\$/\1$r/I" \
        -e "s/((${k})\\\\*[\"']?${s}*[:=]${s}*)\[[^]]*\]/\1[$r]/Ig" \
        -e "s/((set-)?cookie\\\\*[\"']?${s}*:${s}*\\\\*[\"']?)[^\"']+/\1$r/Ig" \
        -e "s/([?&][A-Za-z_-]*(key|sig|signature|code|token|secret|pass|password)=)[^&[:space:]\"']+/\1$r/Ig" \
        -e "s/((${k})[\"']?(=|${s}+=${s}*))${eq}/\1$r/Ig" \
        -e "s#((^|[^A-Za-z0-9_./-])([A-Za-z0-9_.-]*(${_SECRET_LONG})|([A-Za-z0-9_.-]*[_.-])?${_SECRET_SHORT})\\\\*[\"']?${s}*:${s}*)${colon}#\1$r#Ig" \
        -e "s/([_-]auth=)${eq}/\1$r/Ig; s/(\"auth\\\\*\"${s}*:${s}*\\\\*\")[^\"\\\\]+/\1$r/Ig" \
        -e "s/([A-Z0-9]_KEY(_?[0-9]+)?[\"']?${s}*[:=]${s}*)${eq}/\1$r/g" \
        -e "s/((^|[[:space:]\"'[,])-([A-Za-z0-9_-]*(${_SECRET_LONG})|([A-Za-z0-9_-]*[_-])?${_SECRET_SHORT})(${s}+|[\"'],${s}*))(${quoted}|[^][(){}[:space:],;&\"'-][^[:space:]\"']*)/\1$r/Ig" \
        -e "s/(--api-key-file[= ]+)[^ ]+/\1$r/g" \
        -e "s/((header|secret)${s}+name=[^,[:space:]]*,value=)[^[:space:]]+/\1$r/g" \
        -e "s/((name|key)\\\\*[\"']?${s}*[:=]${s}*\\\\*[\"']?[A-Za-z0-9_.-]*(${k})\\\\*[\"']?${s}*,${s}*\\\\*[\"']?value\\\\*[\"']?${s}*[:=]${s}*)${eq}/\1$r/Ig" \
        -e "s/^(${s}*(wpa-psk|wpa-password|wpa-wep-key[0-9]|wireless-key[0-9]*)${s}+).+\$/\1$r/" \
        -e "s/^(${s}*(password|passwd|passphrase|requirepass|masterauth)${s}+)[^[:space:]]+${s}*\$/\1$r/" \
        -e "s/(sshpass${s}+-p${s}*|(mysql|mysqldump|mariadb|mariadb-dump)${s}([^|;]*${s})?-p)${eq}/\1$r/g" \
        -e "s/((^|[,[:space:]])user(name)?=[^%,[:space:]]+%)[^,[:space:]]+/\1$r/g" \
        -e "s/(curl${s}([^|;]*${s})?(-u|--user)[ =]*[\"']?[^:[:space:]\"']+:)[^[:space:]\"']+/\1$r/g" \
        -e "s#://[^/:@[:space:]\"']{20,}(:[^@/[:space:]\"']*)?@#://$r@#g" \
        -e "s#(://[^/:@[:space:]\"']*:)([^0-9[:space:]\"'][^[:space:]\"']*|[0-9]+[^0-9/?,[:space:]\"'][^[:space:]\"']*|[0-9]+)@#\1$r@#g" \
        -e "s#(hooks\.slack\.com/[a-z]+/|://[^[:space:]\"']*/webhook[a-z0-9]*/)[^[:space:]\"']+#\1$r#Ig" \
        -e "s/(Bearer )${b}{8,}/\1$r/g; s/(bearer )(${b}*[0-9]${b}{7,}|${b}{7,}[0-9]${b}*)/\1$r/Ig" \
        -e "s/([Bb]asic )[A-Za-z0-9+\/]{2,}([0-9=]|[a-z][A-Z])[A-Za-z0-9+\/=]{2,}/\1$r/g" \
        -e "s/\\\$+(apr1|2[abxy]?|[156]|y|argon2[id]+|scrypt)\\\$+[^[:space:]\"',:]{8,}/$r/g" \
        -e "s/([0-9]{6,12}|\bN)(:|%3A)AA[A-Za-z0-9_-]{30,}/$r/g; s/\b[0-9]{8,10}:[A-Za-z0-9_-]{35}\b/$r/g" \
        -e "s/eyJ[A-Za-z0-9_+\/=-]{10,}(\.[A-Za-z0-9_-]+)*/$r/g" \
        -e "s/(^|[^A-Za-z0-9])(sk-[A-Za-z0-9_-]{16,}|(sk|rk)_live_[A-Za-z0-9]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|gl(pat|dt|rt|ptt|ft|cbt)-[A-Za-z0-9_.-]{16,}|tskey-[A-Za-z0-9-]{8,}|xox[a-z]-[A-Za-z0-9-]{10,}|xapp-[A-Za-z0-9-]{10,}|(nvapi|tvly|pplx)-[A-Za-z0-9_-]{16,}|(lin_api|ntn|whsec|r8)_[A-Za-z0-9]{24,}|AIza[A-Za-z0-9_-]{30,}|AKIA[A-Z0-9]{16}|AGE-SECRET-KEY-[A-Z0-9]{16,}|ya29\.[A-Za-z0-9_-]{20,}|1\/\/0[A-Za-z0-9_-]{20,}|GOCSPX-[A-Za-z0-9_-]{16,}|hf_[A-Za-z0-9]{20,}|gsk_[A-Za-z0-9]{20,}|xai-[A-Za-z0-9]{20,}|npm_[A-Za-z0-9]{30,}|dckr_pat_[A-Za-z0-9_-]{16,}|SG\.[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{16,})/\1$r/g"
}

SECTION_TIMEOUT="${SECTION_TIMEOUT:-90}"

# Wait for a pid, giving up after N seconds. Returns the child's exit status,
# or 124 (the timeout(1) convention) if it had to be killed.
_await() {
    local pid="$1" limit="$2" ticks=0
    while kill -0 "$pid" 2>/dev/null; do
        if (( ticks >= limit * 5 )); then
            kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
            sleep 1
            kill -KILL -- "-$pid" 2>/dev/null || true   # what ignores TERM, or waits on /etc/pve
            return 124
        fi
        sleep 0.2
        ticks=$(( ticks + 1 ))
    done
    wait "$pid"
}

# Several sections ask for the same lists (Proxmox guests and configs, Docker containers, upgradable packages) and
# each call takes up to a second: _memo keeps the first answer for the run. Status calls stay live. A command (not a
# function) that hangs is given up after SECTION_TIMEOUT: the guest phase calls some outside any section.
_memo() {
    [[ -n "${_WORKDIR:-}" ]] || { "$@"; return; }
    local f rc=0 limit=()
    f="$_WORKDIR/memo.$(printf '%s\0' "$@" | md5sum | cut -c1-32)"
    if [[ ! -f "$f.rc" ]]; then
        [[ "$(type -t "$1")" != file ]] || limit=(timeout -k 5 "$SECTION_TIMEOUT")
        ${limit[@]+"${limit[@]}"} "$@" >"$f" 2>"$f.err" || rc=$?
        echo "$rc" >"$f.rc"
    fi
    cat "$f"; cat "$f.err" >&2
    return "$(cat "$f.rc")"
}

# Write a section banner into the report, then run a command/function and append
# its output. Tolerant by construction: the work runs in a background subshell
# with errexit off, so a failing or missing command is noted, not fatal, and a
# section that wedges on dead storage is abandoned rather than hanging the run.
# Output is staged in a temp file so a killed section cannot interleave itself
# into a later one. The section has its own process group, so a timeout ends all of it, and nothing it leaves behind
# holds this script's output open (a run read through a pipe would wait for it).
section() { { echo ""; echo "========== $* =========="; } >>"$OUT"; }
_SEC_N=0; SECTIONS=26   # the number of collect calls below; guest_report has its own (lint checks both)
collect() {
    local label="$1"; shift
    local tmp rc=0 pid
    section "$label"
    _SEC_N=$(( _SEC_N + 1 ))
    busy "${_SEC_N} of ${SECTIONS}  ${label}..."
    tmp=$(mktemp "$_WORKDIR/section.XXXXXX")
    set -m
    { set +e +m; "$@"; } >"$tmp" 2>&1 </dev/null &
    pid=$!
    set +m
    _await "$pid" "$SECTION_TIMEOUT" || rc=$?
    _redact <"$tmp" >>"$OUT" || echo "(masking failed — the rest of this section is left out)" >>"$OUT"
    case "$rc" in
        0)   ok "$label" ;;
        124) echo "(timed out after ${SECTION_TIMEOUT}s — output above may be partial)" >>"$OUT"
             warn "$label — timed out after ${SECTION_TIMEOUT}s" ;;
        *)   echo "(unavailable or command failed)" >>"$OUT"
             warn "$label — unavailable, skipped" ;;
    esac
}

# Real disks only, from the kernel's own view: globbing /dev/sd? and
# /dev/nvme?n1 misses sdaa+, second namespaces, virtio and mmc devices.
list_disks() {
    lsblk -dno NAME,TYPE 2>/dev/null |
        awk '$2 == "disk" && $1 !~ /^(zram|loop|ram|sr|fd|dm-)/ { print "/dev/" $1 }'
}

# Days until a certificate expires, or nothing if it cannot be determined.
cert_days() {
    local pem="$1" end
    [[ -r "$pem" ]] || return 1
    command -v openssl >/dev/null || return 1
    end=$(openssl x509 -enddate -noout -in "$pem" 2>/dev/null | cut -d= -f2-) || return 1
    [[ -n "$end" ]] || return 1
    local until_ts now_ts
    until_ts=$(date -d "$end" +%s 2>/dev/null) || return 1
    now_ts=$(date +%s)
    echo $(( (until_ts - now_ts) / 86400 ))
}

# Newest installed kernel vs the running one.
pending_reboot() {
    if [[ -f /var/run/reboot-required ]]; then
        echo "reboot-required flag set$( [[ -f /var/run/reboot-required.pkgs ]] && printf ' (%s)' "$(paste -sd, /var/run/reboot-required.pkgs)" )"
        return 0
    fi
    local running newest
    running=$(uname -r)
    newest=$(ls -1 /boot/vmlinuz-* 2>/dev/null | sed 's|.*/vmlinuz-||' | sort -V | tail -1)
    [[ -n "$newest" && "$newest" != "$running" ]] || return 1
    echo "running $running, newest installed $newest"
}

# --- Secret locations --------------------------------------------------------
# Where the masked values live on this machine: paths and setting names, never values.
_PRUNE=(-name node_modules -o -name .git -o -name site-packages -o -name .venv -o -name venv -o -name releases
        -o -name models -o -name .cache -o -name .npm -o -name .local -o -name .cargo -o -name .ssh)

_secret_names_in() { # file -> names of secret-looking settings that hold a real value
    sed -nE "s/^[[:space:]]*(export[[:space:]]+)?-?[[:space:]]*[\"']?([A-Za-z0-9_.-]*(${_SECRET_KEYS}))[\"']?[[:space:]]*[:=][[:space:]]*[\"']?/\2\t/Ip" "$1" 2>/dev/null |
        awk -F'\t' '{ gsub(/^[ "\047]+/, "", $1); sub(/^[Ee][Xx][Pp][Oo][Rr][Tt] +/, "", $1); gsub(/ /, "_", $1); sub(/["\047 ].*/, "", $2) }
            $2 != "" && tolower($2) !~ /^(true|false|yes|no|on|off|none|null|~|[0-9]+|\*+|<.*>|\$.*)$/ && !seen[$1]++ { printf "%s%s", n++ ? " " : "", $1 }'
}

_secret_row() { # path what
    local mode note=""
    mode=$(stat -c '%a' "$1" 2>/dev/null || echo '?')
    [[ "$mode" =~ ^[0-7]+$ ]] && (( 8#$mode & 4 )) && note="  (readable by every user)"
    printf '%-46s %-5s %-9s %s%s\n' "$1" "$mode" "$(stat -c '%U' "$1" 2>/dev/null || echo '?')" "$2" "$note"
}

_secret_files() {
    local f what
    # files that are a secret as a whole
    find /root /etc -xdev -maxdepth 3 -path /etc/pve -prune -o -type f \
        \( -name '*.pw' -o -name .smbcreds -o -name rclone.conf -o -name initial_root_password \) -print 2>/dev/null | sort |
        while IFS= read -r f; do
            case "${f##*/}" in
                .*-lxc-*.pw)           what=${f##*/.}; what="root password of LXC ${what##*-lxc-}"; what="${what%.pw}" ;;
                *.pw)                  what="password" ;;
                .smbcreds)             what="SMB share login" ;;
                rclone.conf)           what="cloud storage login (rclone)" ;;
                initial_root_password) what="GitLab first root password" ;;
            esac
            _secret_row "$f" "$what"
        done
    # apps' own token and key files: Hermes (Google, GitHub), Firefly, and any "secrets" folder
    find /root /opt /srv /home /mnt/sec/apps -maxdepth 4 \( "${_PRUNE[@]}" \) -prune -o -type f \
        \( -name google_token.json -o -name google_client_secret.json -o -path '*/google_accounts/*.json' -o -name firefly-token \
           -o -path '*/secrets/*' ! -name github_app_on \( ! -name 'github_app*.json' -o -name '*_token.json' \) \) -print 2>/dev/null | sort |
        while IFS= read -r f; do
            case "$f" in
                */google_client_secret.json) what="Google app secret" ;;
                */google_token.json)         what="Google sign-in" ;;
                */google_accounts/*)         what="Google sign-in" ;;
                */github_app*.pem)           what="GitHub App private key" ;;
                */github_app*_token.json)    what="GitHub token" ;;
                */firefly-token)             what="Firefly access token" ;;
                */app_key)                   what="app encryption key" ;;
                *)                           what="secret file" ;;
            esac
            _secret_row "$f" "$what"
        done
    grep -lIs 'PRIVATE KEY' /root/.ssh/* /home/*/.ssh/* 2>/dev/null | while IFS= read -r f; do _secret_row "$f" "SSH private key"; done
    # Proxmox keeps its own under /etc/pve/priv
    find /etc/pve/priv -maxdepth 2 -type f 2>/dev/null | sort | while IFS= read -r f; do
        case "$f" in
            */token.cfg)         what="API token secrets" ;;
            */shadow.cfg)        what="password hashes of Proxmox-realm users" ;;
            */tfa.cfg)           what="two-factor secrets" ;;
            */notifications.cfg) what="notification target secrets" ;;
            */storage/*)         what="storage password or key" ;;
            *.key)               what="private key" ;;
            *)                   continue ;;
        esac
        _secret_row "$f" "$what"
    done
    # settings files that hold a secret-looking key
    {
        find /etc -xdev \( -path /etc/pve -o -path /etc/ssl -o -path /etc/alternatives -o -path /etc/ca-certificates \) -prune \
            -o -type f -size -256k ! -name nsswitch.conf -print
        find /root -maxdepth 2 \( "${_PRUNE[@]}" \) -prune -o -type f -size -256k -print
        find /opt /srv /home /mnt/sec/apps -maxdepth 4 \( "${_PRUNE[@]}" \) -prune -o -type f -size -256k \
            \( -name .env -o -name '*.env' -o -name env -o -name config.yaml -o -name config.yml -o -name '*.conf' \
               -o -name '*.ini' -o -name '*.toml' -o -name auth.json -o -name 'credentials*.json' \) -print
    } 2>/dev/null | sort -u | while IFS= read -r f; do
        what=$(_secret_names_in "$f")
        [[ -n "$what" ]] && _secret_row "$f" "$what"
    done
}

sec_secrets() {
    local body c what
    echo "Values are never written to this report. Read them on this machine, as root."
    echo ""
    echo "---- Files (path, mode, owner, what it holds) ----"
    body=$(_secret_files | awk '!seen[$1]++' | sort)
    echo "${body:-(none found)}"
    has docker && _memo docker info &>/dev/null || return 0
    echo ""
    echo "---- Docker containers (read with: docker inspect <name>) ----"
    body=$(_memo docker ps -a --format '{{.Names}}' 2>/dev/null | sort | while IFS= read -r c; do
        what=$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$c" 2>/dev/null |
            sed -nE "s/^([A-Za-z0-9_.-]*(${_SECRET_KEYS}))=.+$/\1/Ip" | sort -u | paste -sd' ' -)
        [[ -n "$what" ]] && printf '%-24s %s\n' "$c" "$what"
    done)
    echo "${body:-(no container has a secret in its environment)}"
}

# --- System map --------------------------------------------------------------
# One screen a new session can read first: guests with IPs, what runs inside them,
# snapshots, firewall and storage. Every probe is time-boxed and optional.

# Field "key=value" from a comma-separated config value.
_kv() { tr ',' '\n' <<<"$1" | sed -n "s/^$2=//p" | head -1; }
_gb() { awk -v m="$1" 'BEGIN { if (m >= 1024) printf "%gG", m / 1024; else printf "%sM", m }'; }

# First global IPv4 that is not a container bridge, from `ip -4 -o addr` output on stdin.
_pick_ip() { awk '$2 !~ /^(docker|br-|veth|lo|virbr|tailscale|cni|flannel)/ { split($4, a, "/"); print a[1]; exit }'; }

_ct_ip() {
    timeout 8 pct exec "$1" -- ip -4 -o addr show scope global 2>/dev/null | _pick_ip || true
}
_vm_ip() {
    timeout 8 qm guest cmd "$1" network-get-interfaces 2>/dev/null | python3 -c '
import json, sys
try: ifs = json.load(sys.stdin)
except Exception: sys.exit()
skip = ("lo", "docker", "br-", "veth", "virbr", "tailscale", "cni")
for i in ifs:
    if i.get("name", "").startswith(skip): continue
    for a in i.get("ip-addresses", []):
        if a.get("ip-address-type") == "ipv4": print(a["ip-address"]); sys.exit()
' 2>/dev/null || true
}

# "name|image|status" lines for Docker containers inside a running guest.
_docker_cmd='command -v docker >/dev/null 2>&1 && docker ps --format "{{.Names}}|{{.Image}}|{{.Status}}" 2>/dev/null'
_ct_docker() { timeout 10 pct exec "$1" -- sh -c "$_docker_cmd" 2>/dev/null || true; }
_vm_docker() {
    timeout 15 qm guest exec "$1" --timeout 10 -- sh -c "$_docker_cmd" 2>/dev/null | python3 -c '
import json, sys
try: print(json.load(sys.stdin).get("out-data", ""), end="")
except Exception: pass
' 2>/dev/null || true
}

# "name (date)" for each snapshot, comma-separated.
_snaps() {
    "$1" listsnapshot "$2" 2>/dev/null | awk '
        { for (i = 1; i <= NF; i++) if ($i ~ /->$/) { n = $(i + 1); d = $(i + 2); break } }
        n && n != "current" { out = out (out ? ", " : "") n (d ~ /^[0-9]{4}-/ ? " (" d ")" : ""); n = "" }
        END { print out }' || true
}

_fw() { # firewall summary for guest $1 with NIC line $2
    local f="/etc/pve/firewall/$1.fw" n
    [[ -f "$f" ]] && grep -qx 'enable: 1' "$f" || return 0
    n=$(grep -cE '^(IN|OUT|GROUP) ' "$f" || true)
    if [[ "$2" == *"firewall=1"* ]]; then echo "on, ${n} rules$(grep -qx 'ipfilter: 1' "$f" && echo ', ipfilter')"
    else echo "rules defined but NIC firewall=0 (inactive)"; fi
}

_guest_line() { # type id
    local t="$1" id="$2" cfg name state cores mem disk net0 ip mode extra=() kids=() fw sn d
    if [[ "$t" == CT ]]; then
        cfg=$(_memo pct config "$id" 2>/dev/null) || return 0
        name=$(sed -n 's/^hostname: //p' <<<"$cfg")
        state=$(timeout -k 5 15 pct status "$id" 2>/dev/null | awk '{print $2}')
        disk=$(_kv "$(sed -n 's/^rootfs: //p' <<<"$cfg")" size)
        net0=$(sed -n 's/^net0: //p' <<<"$cfg")
        mode=$(_kv "$net0" ip); [[ "$mode" == dhcp ]] || mode=fixed
        [[ "$state" == running ]] && ip=$(_ct_ip "$id")
        [[ -z "${ip:-}" ]] && ip=$(_kv "$net0" ip | cut -d/ -f1)
        [[ "$ip" == dhcp ]] && ip=""
        grep -q '^unprivileged: 1' <<<"$cfg" || extra+=(privileged)
        [[ "$state" == running ]] && while IFS='|' read -r d img st; do
            [[ -n "$d" ]] && kids+=("docker: $d  $img  $st")
        done < <(_ct_docker "$id")
    else
        cfg=$(_memo qm config "$id" 2>/dev/null) || return 0
        name=$(sed -n 's/^name: //p' <<<"$cfg")
        state=$(timeout -k 5 15 qm status "$id" 2>/dev/null | awk '{print $2}')
        disk=$(awk -F': ' '/^(scsi|virtio|sata|ide)[0-9]+: / && $2 !~ /media=cdrom|cloudinit/ { print $2; exit }' <<<"$cfg")
        disk=$(_kv "$disk" size)
        net0=$(sed -n 's/^net0: //p' <<<"$cfg")
        ip=$(_kv "$(sed -n 's/^ipconfig0: //p' <<<"$cfg")" ip | cut -d/ -f1)
        if [[ -n "$ip" && "$ip" != dhcp ]]; then mode=fixed; else mode=""; ip=""; fi
        [[ -z "$ip" && "$state" == running ]] && ip=$(_vm_ip "$id")
        grep -q '^hostpci' <<<"$cfg" && extra+=("GPU passthrough")
        [[ "$state" == running ]] && while IFS='|' read -r d img st; do
            [[ -n "$d" ]] && kids+=("docker: $d  $img  $st")
        done < <(_vm_docker "$id")
    fi
    cores=$(sed -n 's/^cores: //p' <<<"$cfg"); mem=$(sed -n 's/^memory: //p' <<<"$cfg")
    grep -q '^onboot: 1' <<<"$cfg" && extra+=(onboot)
    printf '├── %-3s %-5s %-16s %-8s %-15s %-6s %s\n' "$([[ $t == CT ]] && echo LXC || echo VM)" "$id" "${name:-?}" "${state:-?}" "${ip:--}" "${mode:-}" \
        "${cores:-1}c $(_gb "${mem:-512}") ${disk:--}${extra:+  ${extra[*]}}"
    fw=$(_fw "$id" "$net0"); [[ -n "$fw" ]] && kids+=("firewall: $fw")
    sn=$(_snaps "$([[ $t == CT ]] && echo pct || echo qm)" "$id"); [[ -n "$sn" ]] && kids+=("snapshots: $sn")
    local i
    for (( i = 0; i < ${#kids[@]}; i++ )); do
        if (( i == ${#kids[@]} - 1 )); then printf '│   └── %s\n' "${kids[i]}"; else printf '│   ├── %s\n' "${kids[i]}"; fi
    done
}

sec_map() {
    local cidr gw ver cfw="off" id
    cidr=$(ip -4 -o addr show 2>/dev/null | awk '$2 ~ /^vmbr/ { print $2 " " $4; exit }' || true)
    gw=$(ip -4 route show default 2>/dev/null | awk '{print $3; exit}' || true)
    ver=$(pveversion 2>/dev/null | head -1 | cut -d' ' -f1 || true)
    if grep -qsx 'enable: 1' /etc/pve/firewall/cluster.fw; then
        cfw="on (incoming default $(sed -n 's/^policy_in: *//p' /etc/pve/firewall/cluster.fw | head -1))"
        [[ "$cfw" == *"default )" ]] && cfw="on (incoming default DROP)"
    fi
    echo "$(hostname)  host ${cidr:-?}  gw ${gw:-?}  ${ver:-}"
    echo "│   datacenter firewall: $cfw"
    for id in $( { _memo pct list 2>/dev/null | awk 'NR>1 {print $1 " CT"}'; _memo qm list 2>/dev/null | awk 'NR>1 {print $1 " VM"}'; } | sort -n | tr ' ' ':'); do
        _guest_line "${id#*:}" "${id%%:*}"
    done
    _memo pvesm status 2>/dev/null | awk 'NR>1 {
        u = $5 / 1048576; t = $4 / 1048576
        rows[++n] = sprintf("storage %-12s %-8s %s  %.0fG/%.0fG (%s)", $1, $2, $3, u, t, $7) }
        END { for (i = 1; i <= n; i++) print (i == n ? "└── " : "├── ") rows[i] }'
}

# --- Health summary ----------------------------------------------------------
# Cheap best-effort probes so the top of the report answers "is anything wrong?"
# without reading the other 200 lines. A missing tool skips its check silently —
# it never turns into a false clean bill of health.
sec_summary() {
    local issues=() line d h z days info_line pvever up vms cts

    # Query the guest lists once each: on a busy node `qm list` is not free.
    pvever=$(pveversion 2>/dev/null | head -1 || true)
    up=$(uptime -p 2>/dev/null || uptime || true)
    vms=$(_memo qm list 2>/dev/null | awk 'NR>1' || true)
    cts=$(_memo pct list 2>/dev/null | awk 'NR>1' || true)

    echo "---- At a glance ----"
    printf '%-24s %s\n' "PVE version:" "${pvever:-(unknown)}"
    printf '%-24s %s\n' "Kernel:"      "$(uname -r)"
    printf '%-24s %s\n' "Uptime:"      "${up:-(unknown)}"
    printf '%-24s %s/%s\n' "VMs running/total:" \
        "$(awk '$3=="running"{n++} END{print n+0}' <<<"$vms")" \
        "$(awk 'NF{n++} END{print n+0}' <<<"$vms")"
    printf '%-24s %s/%s\n' "CTs running/total:" \
        "$(awk '$2=="running"{n++} END{print n+0}' <<<"$cts")" \
        "$(awk 'NF{n++} END{print n+0}' <<<"$cts")"

    # Failed systemd units
    line=$(systemctl list-units --failed --no-legend --no-pager 2>/dev/null | wc -l)
    (( ${line:-0} > 0 )) && issues+=("$line failed systemd unit(s) — see SERVICES")

    # Filesystems at 85% or above
    while read -r line; do
        [[ -n "$line" ]] && issues+=("Filesystem $line — see FILESYSTEM USAGE")
    done < <(df -P -x tmpfs -x devtmpfs -x efivarfs -x overlay 2>/dev/null |
             awk 'NR>1 && $5+0 >= 85 { print $6 " at " $5 }' || true)

    # LVM thin pools at 85% or above (data or metadata)
    while read -r line; do
        [[ -n "$line" ]] && issues+=("Thin pool $line — see LVM")
    done < <(lvs --noheadings -o lv_name,lv_attr,data_percent,metadata_percent 2>/dev/null |
             awk '$2 ~ /^t/ && ($3+0 >= 85 || $4+0 >= 85) { print $1 " at " $3 "% data / " $4 "% metadata" }' || true)

    # SMART overall health
    for d in $(list_disks); do
        command -v smartctl >/dev/null || break
        h=$(smartctl -H "$d" 2>/dev/null | grep -Ei 'overall-health|SMART Health Status' || true)
        [[ -n "$h" && "$h" != *PASSED* && "$h" != *OK* ]] && issues+=("SMART on $d: ${h#*: }")
    done

    # ZFS pool health
    if command -v zpool >/dev/null; then
        z=$(zpool status -x 2>/dev/null || true)
        [[ -n "$z" && "$z" != *"all pools are healthy"* && "$z" != *"no pools available"* ]] &&
            issues+=("ZFS pool(s) not healthy — see DISKS")
    fi

    # Kernel newer than the running one
    info_line=$(pending_reboot) && issues+=("Reboot pending: $info_line")

    # No backup job, or none that is on
    if ! grep -qs '^vzdump:' /etc/pve/jobs.cfg; then
        issues+=("No vzdump backup job configured — see BACKUP & REPLICATION")
    elif ! awk '/^[^ \t#]/ { if (job) on = 1; job = /^vzdump:/ } job && $1 == "enabled" && $2 == "0" { job = 0 }
                END { exit !(on || job) }' /etc/pve/jobs.cfg; then
        issues+=("Every vzdump backup job is turned off — see BACKUP & REPLICATION")
    fi

    # Certificate about to expire
    days=$(cert_days /etc/pve/local/pveproxy-ssl.pem || cert_days /etc/pve/local/pve-ssl.pem || true)
    if [[ -n "$days" ]]; then
        (( days < 0 ))  && issues+=("API/web certificate EXPIRED $(( -days )) day(s) ago")
        (( days >= 0 && days < 30 )) && issues+=("API/web certificate expires in $days day(s)")
    fi

    echo ""
    echo "---- Checks ----"
    if (( ${#issues[@]} == 0 )); then
        echo "No issues detected by the automated checks."
    else
        printf '!! %s\n' "${issues[@]}"
    fi
}

# --- Compound sections -------------------------------------------------------
sec_cluster()     { pvecm status 2>/dev/null || echo "Standalone (no cluster)"; }
sec_storage_cfg() { cat /etc/pve/storage.cfg 2>/dev/null || echo "(no /etc/pve/storage.cfg)"; }
sec_corosync()    { cat /etc/pve/corosync.conf 2>/dev/null || echo "(standalone — no corosync.conf)"; }

# pveversion -v lists ~60 packages; only the ones that shape guest, storage and
# network behaviour are worth reporting.
sec_versions() {
    pveversion -v 2>/dev/null | grep -E '^(proxmox-ve|pve-manager|proxmox-kernel-[0-9][^:]*|pve-qemu-kvm|qemu-server|pve-container|lxc-pve|zfsutils-linux|ceph-fuse|corosync|ifupdown2|libpve-storage-perl|proxmox-backup-client|proxmox-firewall|smartmontools):' ||
        echo "(pveversion unavailable)"
}

sec_host() {
    # Machine/Boot ID and Product UUID identify the host without explaining
    # anything about it; drop them from a file meant to be shared.
    hostnamectl 2>/dev/null | grep -vE 'Icon name|Machine ID|Boot ID|Product UUID|Hardware Serial' ||
        echo "(hostnamectl unavailable)"
    echo ""
    echo "---- Uptime / load ----"
    uptime
    echo ""
    echo "---- Kernel cmdline ----"
    cat /proc/cmdline
    echo ""
    echo "---- Boot mode ----"
    [[ -d /sys/firmware/efi ]] && echo "UEFI" || echo "Legacy BIOS"
    echo ""
    echo "---- Reboot status ----"
    local pend
    if pend=$(pending_reboot); then
        echo "Reboot pending ($pend)"
    else
        echo "Running the newest installed kernel"
    fi
    echo ""
    echo "---- IOMMU ----"
    if [[ -d /sys/kernel/iommu_groups ]] && [[ -n "$(ls -A /sys/kernel/iommu_groups 2>/dev/null)" ]]; then
        echo "IOMMU enabled ($(ls /sys/kernel/iommu_groups | wc -l) groups)"
    else
        echo "IOMMU not enabled"
    fi
    echo ""
    echo "---- Module configuration (blacklists, vfio options) ----"
    local body
    body=$(grep -Ehv '^[[:space:]]*(#|$)' \
              /etc/modules /etc/modules-load.d/*.conf /etc/modprobe.d/*.conf 2>/dev/null || true)
    echo "${body:-(no custom module configuration)}"
    echo ""
    echo "---- Loaded passthrough modules ----"
    body=$(lsmod 2>/dev/null | awk '$1 ~ /^(vfio|kvm|nvidia|i915|xe)/ { print $1 }' | sort | paste -sd' ' - || true)
    echo "${body:-(none)}"
}

# A guest's Notes are free text and often hold its login, so only that there are notes is shown.
_guest_config() { _memo "$1" config "$2" 2>&1 | sed 's/^description: .*/description: (notes left out)/'; }

sec_guest_configs() {
    local ids i
    echo "---- VIRTUAL MACHINES ----"
    if ! ids=$(_memo qm list 2>/dev/null | awk 'NR>1{print $1}'); then
        echo "(qm unavailable)"
    elif [[ -z "$ids" ]]; then
        echo "(no VMs)"
    else
        for i in $ids; do
            echo ""
            echo "=== VM $i ==="
            _guest_config qm "$i" || echo "(config unavailable)"
        done
    fi

    echo ""
    echo "---- LXC CONTAINERS ----"
    if ! ids=$(_memo pct list 2>/dev/null | awk 'NR>1{print $1}'); then
        echo "(pct unavailable)"
    elif [[ -z "$ids" ]]; then
        echo "(no containers)"
    else
        for i in $ids; do
            echo ""
            echo "=== CT $i ==="
            _guest_config pct "$i" || echo "(config unavailable)"
        done
    fi
}

sec_filesystems() {
    df -hT -x tmpfs -x devtmpfs -x efivarfs
    echo ""
    echo "---- /etc/fstab (non-default mounts) ----"
    local body
    body=$(grep -Ev '^[[:space:]]*(#|$)' /etc/fstab 2>/dev/null || true)
    echo "${body:-(empty)}"
}

sec_disks() {
    # Flat listing with TYPE first: the tree form repeats a thin pool's entire
    # child list twice (under _tmeta and again under _tdata), and TYPE is the
    # only column guaranteed non-empty, so it is the only safe one to filter on.
    # Logical volumes are reported with their real usage in the LVM section.
    lsblk -l -o TYPE,NAME,SIZE,FSTYPE,MOUNTPOINT,MODEL,SERIAL | awk 'NR == 1 || $1 != "lvm"'
    echo ""
    echo "---- SMART summary ----"
    if command -v smartctl &>/dev/null; then
        local d
        for d in $(list_disks); do
            echo "== $d =="
            smartctl -i "$d" 2>/dev/null |
                grep -Ei '^(Model Number|Device Model|Serial Number|User Capacity|Total NVM Capacity|Rotation Rate)' || true
            smartctl -H "$d" 2>/dev/null |
                grep -Ei 'overall-health|SMART Health Status' || echo "(health unavailable)"
            smartctl -A "$d" 2>/dev/null |
                grep -Ei 'Percentage Used|Power On Hours|Power_On_Hours|Media and Data Integrity Errors|Available Spare|Reallocated_Sector|Wear_Leveling|^Temperature:' || true
        done
    else
        echo "(smartctl not installed — apt install smartmontools)"
    fi
    echo ""
    echo "---- ZFS ----"
    if command -v zpool &>/dev/null; then
        zpool list 2>/dev/null || echo "(no zpools)"
        echo ""
        zpool status 2>/dev/null || true
        echo ""
        zfs list 2>/dev/null || echo "(no zfs datasets)"
    else
        echo "(zfs tools not installed)"
    fi
}

sec_lvm() {
    echo "---- Physical volumes ----"
    pvs 2>/dev/null || echo "(none)"
    echo ""
    echo "---- Volume groups ----"
    vgs 2>/dev/null || echo "(none)"
    echo ""
    echo "---- Logical volumes ----"
    lvs -a 2>/dev/null || echo "(none)"
}

# The full `ip a` dump repeats `ip -br a` line for line; only the MAC addresses
# it adds are worth keeping, and guest-side veth/tap/fw* interfaces are listed
# separately so they do not bury the host's own NICs.
GUEST_IF_RE='^(tap|veth|fwbr|fwpr|fwln)'
sec_network() {
    local body
    echo "---- Host interfaces ----"
    ip -br a 2>/dev/null | grep -vE "$GUEST_IF_RE" || echo "(ip unavailable)"
    echo ""
    echo "---- MAC addresses ----"
    ip -br link 2>/dev/null | grep -vE "$GUEST_IF_RE" | awk '{ printf "%-20s %s\n", $1, $3 }' || true
    echo ""
    echo "---- Guest interfaces ----"
    body=$(ip -br link 2>/dev/null | grep -E "$GUEST_IF_RE" | awk '{ printf "%-20s %s\n", $1, $2 }' || true)
    echo "${body:-(none)}"
    echo ""
    echo "---- Routes ----"
    ip r 2>/dev/null || echo "(ip unavailable)"
    echo ""
    echo "---- /etc/network/interfaces ----"
    cat /etc/network/interfaces 2>/dev/null || echo "(missing)"
    echo ""
    echo "---- interfaces.d ----"
    cat /etc/network/interfaces.d/* 2>/dev/null || echo "(none)"
    echo ""
    echo "---- DNS ----"
    cat /etc/resolv.conf 2>/dev/null || echo "(missing)"
    echo ""
    echo "---- Firewall ----"
    cat /etc/pve/firewall/cluster.fw 2>/dev/null || echo "(no cluster firewall config)"
}

# The CPU flag string is ~900 characters and the vulnerability list is mostly
# "Not affected"; report the topology in full but only the live mitigations.
sec_cpu() {
    lscpu | grep -vE '^(Flags|Vulnerability)'
    echo ""
    echo "---- Scaling governor ----"
    local gov
    gov=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || true)
    echo "${gov:-(not exposed by this platform)}"
    echo ""
    echo "---- Active mitigations ----"
    lscpu | grep '^Vulnerability' | grep -v 'Not affected' || echo "(none applied)"
}

# lspci -nnk is ~140 lines, most of it PCI bridges and per-device module lists.
# Keep real devices plus the driver actually bound, which is what matters for
# passthrough: vfio-pci means the host released the device, anything else means
# the host is still holding it.
sec_pci() {
    lspci -nnk | awk '
        /^[0-9a-f]+:[0-9a-f]+\.[0-9a-f]+ / {
            skip = ($0 ~ /PCI bridge|ISA bridge|SMBus|RAM memory|Signal processing controller|Serial controller|System peripheral/)
            if (!skip) print
            next
        }
        skip { next }
        /(Subsystem|DeviceName|Kernel modules):/ { next }
        { print }
    '
}

sec_backup() {
    local body
    echo "---- Backup jobs (/etc/pve/jobs.cfg) ----"
    cat /etc/pve/jobs.cfg 2>/dev/null || echo "(no jobs.cfg — no scheduled backups)"
    echo ""
    echo "---- Recent vzdump tasks ----"
    body=$(grep -E ':vzdump:' /var/log/pve/tasks/index 2>/dev/null | tail -5 || true)
    echo "${body:-(no vzdump runs in the recent task index)}"
    echo ""
    echo "---- vzdump overrides ----"
    body=$(grep -Ev '^[[:space:]]*(#|$)' /etc/vzdump.conf 2>/dev/null || true)
    echo "${body:-(none — all vzdump settings at default)}"
    echo ""
    # notifications.cfg holds targets and matchers; the credentials live in
    # notifications.priv, which is deliberately not read.
    echo "---- Notification targets ----"
    body=$(grep -Ev '^[[:space:]]*(#|$)' /etc/pve/notifications.cfg 2>/dev/null || true)
    echo "${body:-(default target only — root@pam mail)}"
    echo ""
    echo "---- Replication ----"
    pvesr status 2>/dev/null || echo "(no replication configured)"
}

_apt_upgrades() {
    local body
    has apt || { echo "(apt not installed)"; return 0; }
    compgen -G '/var/lib/apt/lists/*Packages*' >/dev/null || { echo "(unknown — no package lists, apt update has not run)"; return 0; }
    body=$(_memo apt list --upgradable 2>/dev/null) || { echo "(unknown — apt list failed)"; return 0; }
    show "$(tail -n +2 <<<"$body")" "(none — system up to date)"
}

sec_repos() {
    local f body
    for f in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
        [[ -f "$f" ]] || continue
        body=$(grep -Ev '^[[:space:]]*(#|$)' "$f" || true)
        echo "---- $f ----"
        echo "${body:-(empty / fully commented out)}"
        echo ""
    done
    echo "---- Subscription ----"
    pvesubscription get 2>/dev/null | grep -Ei 'status|level' || echo "(unavailable)"
    echo ""
    echo "---- Pending upgrades ----"
    _apt_upgrades
}

sec_services() {
    local s st c
    echo "---- Failed units ----"
    systemctl --failed --no-pager || true
    echo ""
    echo "---- Key PVE services ----"
    for s in pve-cluster pvedaemon pveproxy pvestatd pve-firewall corosync zfs-zed smartd; do
        # is-active exits non-zero for anything not running, so keep the word it
        # prints rather than appending a second line via `|| echo`.
        st=$(systemctl is-active "$s" 2>/dev/null || true)
        printf '%-16s %s\n' "$s" "${st:-n/a}"
    done
    echo ""
    echo "---- Certificate expiry ----"
    for c in /etc/pve/local/pve-ssl.pem /etc/pve/local/pveproxy-ssl.pem; do
        [[ -r "$c" ]] || continue
        printf '%-22s %s\n' "$(basename "$c")" \
            "$(openssl x509 -enddate -noout -in "$c" 2>/dev/null | cut -d= -f2- || echo '(unreadable)')"
    done
}

# A boot's worth of errors is usually one or two messages repeated dozens of
# times. Collapse them by message, then show the raw tail for recency.
sec_logs() {
    local dedup recent
    # Only 0x-prefixed and free-standing numbers are normalised: \b keeps the
    # trailing digit of a device name, so nvme0 and nvme1 stay distinct and the
    # counts still say which disk is complaining.
    # journalctl writes its own decoration ("-- No entries --", "-- Boot ... --")
    # to stdout, so strip it or a quiet host reports a phantom error line.
    # Secrets are masked first: a token with its digits replaced no longer looks like one.
    dedup=$(journalctl -p 3 -b --no-pager -o short-iso 2>/dev/null | _redact |
        grep -v '^-- ' |
        cut -d' ' -f3- |
        sed -E 's/\[[0-9]+\]:/:/; s/0x[0-9a-f]+/0xN/g; s/\b[0-9]+\b/N/g' |
        sort | uniq -c | sort -rn | head -20 || true)
    echo "---- Errors since boot (count × message, numbers normalised) ----"
    echo "${dedup:-(no errors logged this boot)}"
    echo ""
    echo "---- Most recent errors (last 10, verbatim) ----"
    recent=$(journalctl -p 3 -b --no-pager 2>/dev/null | grep -v '^-- ' | tail -10 || true)
    echo "${recent:-(none)}"
    echo ""
    echo "---- Recent non-OK tasks ----"
    recent=$(grep -vE ' OK$' /var/log/pve/tasks/index 2>/dev/null | tail -25 || true)
    echo "${recent:-(none)}"
}

sec_users() {
    grep -Ev '^[[:space:]]*$' /etc/pve/user.cfg 2>/dev/null || echo "(unavailable)"
}

# --- Guest: helpers ----------------------------------------------------------
virt_type() { systemd-detect-virt 2>/dev/null || echo "unknown"; }
is_container() { local c; c=$(systemd-detect-virt -c 2>/dev/null || true); [[ -n "$c" && "$c" != none ]]; }
gpu_present() { lspci 2>/dev/null | grep -iE 'VGA|3D controller|Display controller' >/dev/null; }
_fetch() {
    if has curl; then curl -fsS -m 8 "$1" 2>&1
    elif has wget; then wget -qO- -T 8 "$1" 2>&1
    else echo "(no curl/wget)"; fi
}

# llama.cpp as installed by setup-llama.sh; Hermes as installed by setup-hermes.sh.
LLAMA_ENV=/etc/llama/env
LLAMA_APP=/opt/llama
HERMES_DATA=/opt/hermes/data
_llama_val() { sed -n "s/^$1=//p" "$LLAMA_ENV" 2>/dev/null | tr -d "'\"" | head -1; }
_llama_get() { # path; the API key reaches curl on stdin, never on a command line
    local port; port=$(_llama_val PORT)
    has curl || { echo "(curl not installed)"; return 0; }
    printf 'header = "Authorization: Bearer %s"\n' "$(_llama_val LLAMA_API_KEY)" |
        curl -fsS -m 8 -K - "http://127.0.0.1:${port:-8080}$1" 2>&1 || true
}
_yaml_block() { awk -v k="$1:" '$0 ~ "^"k {f=1; print; next} f && /^[^[:space:]#]/ {f=0} f' "$2" 2>/dev/null; }
_hermes_route() { # "provider<TAB>model<TAB>base_url"; base_url from providers.<provider> when model: has none
    awk '/^[^[:space:]#]/ {t=$1; s=""}
        t == "model:" && $1 == "provider:" {p=$2} t == "model:" && $1 == "default:" {m=$2}
        t == "model:" && $1 == "base_url:" {b=$2}
        t == "providers:" && /^  [^[:space:]#]/ {s=$1; sub(/:$/, "", s)}
        t == "providers:" && s != "" && $1 == "base_url:" {pb[s]=$2}
        END { if (b == "" && (p in pb)) b = pb[p]; if (p m b != "") printf "%s\t%s\t%s\n", p, m, b }' \
        "$HERMES_DATA/config.yaml" 2>/dev/null | tr -d "'\""
}
_hermes_uid() { stat -L -c %u "$HERMES_DATA" 2>/dev/null || echo 10000; }
_hermes_py() { # python inside the Hermes container, as the Hermes user; code on stdin
    timeout 25 docker exec -i -u "$(_hermes_uid)" hermes sh -c \
        'p=/opt/hermes/.venv/bin/python; [ -x "$p" ] || p=python3; exec "$p" - "$@"' _ "$@" 2>&1
}
_hermes_shared() { # rw / ro / off: setup-hermes > Settings > Shared folder, as Hermes sees it
    mountpoint -q /mnt/shared 2>/dev/null || { echo off; return 0; }
    timeout 10 docker exec -u "$(_hermes_uid)" hermes sh -c \
        'test -w /mnt/shared && echo rw || { test -r /mnt/shared && echo ro || echo "not in container"; }' 2>/dev/null || echo "?"
}
_hermes_jobs() { # one line per scheduled job; "brief" prints only the totals
    [[ -f "$HERMES_DATA/cron/jobs.json" ]] || { echo "(no scheduled jobs)"; return 0; }
    _hermes_py "${1:-full}" <<'PY_JOBS'
import json, sys
jobs = json.load(open("/opt/data/cron/jobs.json")).get("jobs", [])
bad = [j for j in jobs if j.get("enabled") and (j.get("last_status") not in (None, "ok") or j.get("failure_streak"))]
if sys.argv[1] == "brief":
    print(f"{len(jobs)} jobs, {len(bad)} failing")
    raise SystemExit
for j in jobs:
    s = j.get("schedule", {}).get("display") or j.get("schedule_display") or "?"
    run = f"script {j['script']}" if j.get("script") else "agent"
    run += " only" if j.get("no_agent") else (f" + agent ({j.get('model') or 'main model'})" if j.get("script") else f" ({j.get('model') or 'main model'})")
    state = "on" if j.get("enabled") else "off"
    if j.get("state") not in (None, "scheduled"):
        state += f"/{j['state']}"
    last = f"{j.get('last_status') or 'never run'} {str(j.get('last_run_at') or '')[:16]}".strip()
    fail = j.get("last_failure") or {}
    extra = f"  last failure {str(fail.get('at', ''))[:16]}: {str(fail.get('detail', ''))[:80]}" if fail else ""
    print(f"{j.get('name', j.get('id'))}: {s}  {state}  {run}  last {last}  streak {j.get('failure_streak', 0)}{extra}")
PY_JOBS
}
_hermes_model() { # "provider / model / base_url" from config.yaml
    _hermes_route | awk -F'\t' '{ printf "%s / %s%s\n", $1 ? $1 : "?", $2 ? $2 : "?", $3 ? " / " $3 : "" }'
}

# --- Guest: health summary ---------------------------------------------------
guest_summary() {
    local issues=() line n up os

    os=$(. /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-unknown}")
    up=$(uptime -p 2>/dev/null || uptime || true)

    echo "---- At a glance ----"
    printf '%-24s %s\n' "OS:"             "${os:-(unknown)}"
    printf '%-24s %s\n' "Kernel:"         "$(uname -r)"
    printf '%-24s %s\n' "Virtualisation:" "$(virt_type)"
    printf '%-24s %s\n' "Uptime:"         "${up:-(unknown)}"
    printf '%-24s %s\n' "CPUs:"           "$(nproc 2>/dev/null || echo '?')"
    printf '%-24s %s\n' "Memory:"         "$(free -h 2>/dev/null | awk '/^Mem:/ { print $2 " total, " $7 " available" }')"
    printf '%-24s %s\n' "Root disk:"      "$(df -h / 2>/dev/null | awk 'NR==2 { print $2 " total, " $4 " free (" $5 " used)" }')"
    printf '%-24s %s\n' "Primary IP:"     "$(hostname -I 2>/dev/null | awk '{print $1}' || echo '?')"
    if has nvidia-smi; then
        printf '%-24s %s\n' "GPU:" "$(nvidia-smi --query-gpu=name,memory.total --format=csv,noheader 2>/dev/null | head -1 || echo '(nvidia-smi failed)')"
    elif gpu_present; then
        printf '%-24s %s\n' "GPU:" "$(lspci 2>/dev/null | grep -iE 'VGA|3D controller' | head -1 | cut -d: -f3- | sed 's/^ //')"
    fi
    if has docker; then
        if _memo docker info &>/dev/null; then
            printf '%-24s %s\n' "Docker containers:" "$(docker ps -q | wc -l) running / $(docker ps -aq | wc -l) total"
        else
            printf '%-24s %s\n' "Docker containers:" "(daemon not reachable)"
        fi
    fi
    if has ollama; then
        n=$( { ollama list 2>/dev/null || true; } | awk 'NR>1' | wc -l)
        printf '%-24s %s\n' "Ollama models:" "$n installed"
    fi

    # Failed units
    line=$(systemctl list-units --failed --no-legend --no-pager 2>/dev/null | wc -l)
    (( ${line:-0} > 0 )) && issues+=("$line failed systemd unit(s) — see SERVICES")

    # Filesystems at 85% or above
    while read -r line; do
        [[ -n "$line" ]] && issues+=("Filesystem $line — see FILESYSTEMS")
    done < <(df -P -x tmpfs -x devtmpfs -x efivarfs -x overlay -x squashfs 2>/dev/null |
             awk 'NR>1 && $5+0 >= 85 { print $6 " at " $5 }' || true)

    # Swap under pressure
    line=$(free 2>/dev/null | awk '/^Swap:/ && $2 > 0 { printf "%d", $3 * 100 / $2 }')
    [[ -n "$line" ]] && (( line >= 50 )) && issues+=("Swap ${line}% used — memory pressure, see MEMORY")

    # Memory nearly exhausted
    line=$(free 2>/dev/null | awk '/^Mem:/ { printf "%d", $7 * 100 / $2 }')
    [[ -n "$line" ]] && (( line < 10 )) && issues+=("Only ${line}% of memory available — see MEMORY")

    # Reboot pending
    line=$(pending_reboot) && issues+=("Reboot pending: $line")

    # Pending upgrades
    n=$(_memo apt list --upgradable 2>/dev/null | grep -c '/' || true)
    (( ${n:-0} > 0 )) && issues+=("$n package upgrade(s) pending — see APT")

    # GPU passed through but no driver
    if gpu_present && ! is_container; then
        # every card counts, except the emulated display Proxmox gives a VM
        lspci -k 2>/dev/null | awk '
            /^[0-9a-f]/ { if (gpu) bad = 1; l = tolower($0)
                gpu = l ~ /vga|3d controller|display controller/ && l !~ /virtio|qxl|bochs|cirrus|vmware|1234:1111/ }
            /Kernel driver in use/ { gpu = 0 }
            END { exit !(gpu || bad) }' && issues+=("GPU present but no kernel driver bound — see GPU")
        lspci 2>/dev/null | grep -i nvidia >/dev/null && ! has nvidia-smi && issues+=("NVIDIA GPU present but nvidia-smi missing — see GPU")
    fi

    has nvidia-smi && lspci 2>/dev/null | grep -i nvidia >/dev/null && ! timeout 20 nvidia-smi -L &>/dev/null &&
        issues+=("NVIDIA driver not working (nvidia-smi fails) — see GPU")

    # Guest agent (VMs only)
    if ! is_container && [[ "$(virt_type)" == "kvm" ]]; then
        systemctl is-active qemu-guest-agent &>/dev/null || issues+=("qemu-guest-agent not running — host cannot query IP/shutdown cleanly")
    fi

    # Time sync
    if has timedatectl; then
        timedatectl show -p NTPSynchronized --value 2>/dev/null | grep yes >/dev/null || issues+=("Clock not NTP-synchronised — see OS")
    fi

    # Docker down, or containers not healthy
    if has docker && ! _memo docker info &>/dev/null; then
        issues+=("Docker is installed but not running — see SERVICES")
    elif has docker; then
        while read -r line; do
            [[ -n "$line" ]] && issues+=("Docker container $line — see DOCKER")
        done < <(docker ps -a --format '{{.Names}} {{.Status}}' 2>/dev/null |
                 awk '$2 != "Up" || /\(unhealthy\)/ { print $1 " is " $2 " " $3 }' || true)
    fi

    # SSH hardening
    if [[ -r /etc/ssh/sshd_config ]]; then
        sshd -T 2>/dev/null | grep -iE '^permitrootlogin yes' >/dev/null && issues+=("sshd permits root login with password — see USERS & SSH")
    fi

    echo ""
    echo "---- Checks ----"
    if (( ${#issues[@]} == 0 )); then
        echo "No issues detected by the automated checks."
    else
        printf '!! %s\n' "${issues[@]}"
    fi
}

# --- Guest: sections ---------------------------------------------------------
guest_os() {
    hostnamectl 2>/dev/null | grep -vE 'Icon name|Machine ID|Boot ID|Product UUID|Hardware Serial' || echo "(hostnamectl unavailable)"
    echo ""
    echo "---- Uptime / load ----"
    uptime
    echo ""
    echo "---- Kernel cmdline ----"
    cat /proc/cmdline 2>/dev/null || echo "(unavailable)"
    echo ""
    echo "---- Boot mode ----"
    if is_container; then echo "container (no bootloader)"
    elif [[ -d /sys/firmware/efi ]]; then echo "UEFI"; else echo "Legacy BIOS"; fi
    echo ""
    echo "---- Reboot status ----"
    local pend
    if pend=$(pending_reboot); then echo "Reboot pending ($pend)"; else echo "No reboot pending"; fi
    echo ""
    echo "---- Time ----"
    timedatectl 2>/dev/null | grep -E 'Local time|Time zone|synchronized|NTP service' || date
    echo ""
    echo "---- Locale ----"
    show "$(grep -Ev '^\s*(#|$)' /etc/default/locale 2>/dev/null | paste -sd' ' -)" "(default)"
}

guest_virt() {
    echo "---- Detected ----"
    printf '%-14s %s\n' "type:"      "$(virt_type)"
    printf '%-14s %s\n' "container:" "$(systemd-detect-virt -c 2>/dev/null || true)"
    printf '%-14s %s\n' "vm:"        "$(systemd-detect-virt -v 2>/dev/null || true)"
    echo ""
    echo "---- DMI (what the hypervisor presents) ----"
    local f
    for f in sys_vendor product_name product_version bios_vendor bios_version chassis_type; do
        [[ -r /sys/class/dmi/id/$f ]] && printf '%-18s %s\n' "$f:" "$(cat /sys/class/dmi/id/$f)"
    done
    [[ -d /sys/class/dmi/id ]] || echo "(no DMI — container)"
    echo ""
    echo "---- Guest agent ----"
    if is_container; then
        echo "(n/a in a container)"
    else
        printf '%-18s %s\n' "qemu-guest-agent:" "$(systemctl is-active qemu-guest-agent 2>/dev/null || echo 'not installed')"
    fi
    echo ""
    echo "---- Paravirt modules loaded ----"
    show "$(lsmod 2>/dev/null | awk '$1 ~ /^(virtio|vfio|kvm|9p|fuse|virtiofs)/ { print $1 }' | sort | paste -sd' ' -)" "(none)"
    echo ""
    echo "---- Shared / network mounts (virtiofs, 9p, nfs, cifs) ----"
    show "$(findmnt -rno TARGET,SOURCE,FSTYPE,OPTIONS -t virtiofs,9p,nfs,nfs4,cifs 2>/dev/null)" "(none)"
    echo ""
    echo "---- CPU flags relevant to guests ----"
    local flags
    flags=$(grep -m1 '^flags' /proc/cpuinfo 2>/dev/null | tr ' ' '\n' | grep -E '^(hypervisor|vmx|svm|avx2|avx512f|aes|sse4_2)$' | paste -sd' ' -)
    show "$flags" "(none of hypervisor/vmx/svm/avx2/avx512f/aes/sse4_2)"
    echo "  hypervisor = running under a VMM; vmx/svm = nested virt possible; avx* = matters for llama.cpp/CPU inference"
}

guest_cpu() {
    lscpu | grep -vE '^(Flags|Vulnerability)'
    echo ""
    echo "---- Active mitigations ----"
    lscpu | grep '^Vulnerability' | grep -v 'Not affected' || echo "(none applied)"
}

guest_memory() {
    free -h
    echo ""
    echo "---- Swap devices ----"
    show "$(swapon --show 2>/dev/null)" "(no swap)"
    echo ""
    echo "---- Top memory consumers ----"
    ps -eo rss,comm --sort=-rss 2>/dev/null | awk 'NR==1 { print "  RSS(MiB) COMMAND"; next } NR<=11 { printf "%10.0f %s\n", $1/1024, $2 }'
    echo ""
    echo "---- Ballooning ----"
    if compgen -G '/sys/bus/virtio/drivers/virtio_balloon/virtio*' >/dev/null; then
        echo "virtio_balloon driver active (host may reclaim memory)"
    else
        echo "no balloon device (memory fixed)"
    fi
}

guest_gpu() {
    echo "---- PCI display devices ----"
    show "$(lspci -nnk 2>/dev/null | grep -A3 -iE 'VGA|3D controller|Display controller' | grep -vE 'Subsystem|Kernel modules')" "(no GPU visible)"
    echo ""
    if has nvidia-smi; then
        echo "---- nvidia-smi ----"
        nvidia-smi --query-gpu=name,driver_version,memory.total,memory.used,utilization.gpu,temperature.gpu,power.draw,pstate --format=csv 2>&1 || true
        echo ""
        echo "---- Processes on GPU ----"
        show "$(nvidia-smi --query-compute-apps=pid,process_name,used_memory --format=csv,noheader 2>/dev/null)" "(none)"
        echo ""
        echo "---- CUDA / toolkit ----"
        printf '%-22s %s\n' "nvidia-smi CUDA:" "$(nvidia-smi -q 2>/dev/null | awk -F': ' '/CUDA Version/ { print $2; exit }' || echo '?')"
        printf '%-22s %s\n' "nvcc:"            "$(nvcc --version 2>/dev/null | grep -oE 'release [0-9.]+' | cut -d' ' -f2 || echo 'not installed')"
        printf '%-22s %s\n' "container toolkit:" "$(nvidia-ctk --version 2>/dev/null | head -1 || echo 'not installed')"
        printf '%-22s %s\n' "persistenced:"    "$(systemctl is-active nvidia-persistenced 2>/dev/null || echo 'inactive')"
    elif lspci 2>/dev/null | grep -i nvidia >/dev/null; then
        echo "---- NVIDIA ----"
        echo "NVIDIA device present but nvidia-smi not installed (driver missing?)"
        echo ""
    fi
    echo "---- GPU kernel modules ----"
    show "$(lsmod 2>/dev/null | awk '$1 ~ /^(nvidia|nouveau|i915|xe|amdgpu|radeon)/ { print $1 }' | sort | paste -sd' ' -)" "(none)"
    echo ""
    echo "---- /dev nodes ----"
    show "$(ls -ld /dev/nvidia* /dev/dri/card* /dev/dri/renderD* 2>/dev/null)" "(none)"
}

guest_filesystems() {
    df -hT -x tmpfs -x devtmpfs -x efivarfs -x squashfs -x overlay
    echo ""
    echo "---- Block devices ----"
    show "$(lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT,MODEL 2>/dev/null)" "(lsblk unavailable — container)"
    echo ""
    echo "---- /etc/fstab (non-default mounts) ----"
    show "$(grep -Ev '^[[:space:]]*(#|$)' /etc/fstab 2>/dev/null)" "(empty)"
    echo ""
    echo "---- Largest directories under / (top 10, excluding mounts) ----"
    du -xhd1 / 2>/dev/null | sort -rh | head -11 | awk 'NR>1'
    echo ""
    echo "---- Discard / TRIM ----"
    printf '%-18s %s\n' "fstrim.timer:" "$(systemctl is-enabled fstrim.timer 2>/dev/null || echo 'n/a')"
}

guest_lvm() {
    has lvs || { echo "(LVM tools not installed)"; return; }
    echo "---- Physical volumes ----"; show "$(pvs 2>/dev/null)" "(none)"
    echo ""
    echo "---- Volume groups ----";    show "$(vgs 2>/dev/null)" "(none)"
    echo ""
    echo "---- Logical volumes ----";  show "$(lvs 2>/dev/null)" "(none)"
}

guest_smart() {
    is_container && { echo "(n/a in a container)"; return; }
    has smartctl || { echo "(smartctl not installed — virtual disks rarely expose SMART anyway)"; return; }
    local d any=0
    for d in $(list_disks); do
        any=1
        echo "== $d =="
        smartctl -i "$d" 2>/dev/null | grep -Ei '^(Model Number|Device Model|Serial Number|User Capacity)' || echo "(no SMART data — virtual disk)"
        smartctl -H "$d" 2>/dev/null | grep -Ei 'overall-health|SMART Health Status' || true
    done
    (( any )) || echo "(no disks)"
}

OVERLAY_IF_RE='^(veth|docker|br-|tailscale|cni|flannel|virbr)'
guest_network() {
    echo "---- Interfaces ----"
    ip -br a 2>/dev/null | grep -vE "$OVERLAY_IF_RE" || echo "(ip unavailable)"
    echo ""
    echo "---- Overlay / container interfaces ----"
    show "$(ip -br a 2>/dev/null | grep -E "$OVERLAY_IF_RE")" "(none)"
    echo ""
    echo "---- MAC addresses ----"
    ip -br link 2>/dev/null | grep -vE "$OVERLAY_IF_RE" | awk '{ printf "%-20s %s\n", $1, $3 }' || true
    echo ""
    echo "---- Routes ----"
    ip r 2>/dev/null || echo "(ip unavailable)"
    echo ""
    echo "---- DNS ----"
    if has resolvectl; then
        resolvectl status 2>/dev/null | grep -E 'DNS Servers|DNS Domain|Current DNS' | sort -u
    else
        cat /etc/resolv.conf 2>/dev/null
    fi
    echo ""
    echo "---- Netplan / interfaces config ----"
    local body
    body=$(cat /etc/netplan/*.yaml 2>/dev/null | grep -Ev '^\s*(#|$)')
    [[ -n "$body" ]] || body=$(grep -Ev '^\s*(#|$)' /etc/network/interfaces 2>/dev/null)
    show "$body" "(DHCP / no static config found)"
    echo ""
    echo "---- Listening ports ----"
    show "$(ss -tulpnH 2>/dev/null | awk '{ printf "%-6s %-28s %s\n", $1, $5, $7 }' | sort -u)" "(ss unavailable)"
    echo ""
    echo "---- Firewall ----"
    if has ufw; then ufw status verbose 2>/dev/null | head -20
    elif has nft; then show "$(nft list ruleset 2>/dev/null | head -40)" "(nftables empty)"
    else echo "(no ufw/nft)"; fi
    echo ""
    echo "---- Tailscale ----"
    if has tailscale; then tailscale status --self --peers=false 2>/dev/null || tailscale status 2>&1 | head -3
    else echo "(not installed)"; fi
}

guest_docker() {
    has docker || { echo "(docker not installed)"; return 0; }
    _memo docker info &>/dev/null || { echo "(docker daemon not reachable)"; return 0; }
    docker version --format 'Docker {{.Server.Version}} (API {{.Server.APIVersion}}), {{.Server.Platform.Name}}' 2>/dev/null || true
    echo ""
    echo "---- Containers ----"
    show "$(docker ps -a --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}' 2>/dev/null)" "(none)"
    echo ""
    echo "---- Compose projects ----"
    show "$(docker ps -a --filter label=com.docker.compose.project --format '{{.Label "com.docker.compose.project"}}\t{{.Label "com.docker.compose.project.working_dir"}}' 2>/dev/null | sort -u)" "(none)"
    echo ""
    echo "---- Disk usage ----"
    docker system df 2>/dev/null || true
    echo ""
    echo "---- GPU runtime ----"
    docker info --format '{{range $k,$v := .Runtimes}}{{$k}} {{end}}' 2>/dev/null | grep nvidia >/dev/null && echo "nvidia runtime registered" || echo "no nvidia runtime (install nvidia-container-toolkit for GPU containers)"
    echo ""
    echo "---- Restart policies not 'always/unless-stopped' ----"
    show "$(_memo docker ps -a --format '{{.Names}}' 2>/dev/null | while read -r c; do
        p=$(docker inspect -f '{{.HostConfig.RestartPolicy.Name}}' "$c" 2>/dev/null)
        [[ "$p" == "always" || "$p" == "unless-stopped" ]] || echo "$c: ${p:-no}"
    done)" "(all containers restart automatically)"
}

guest_llm() {
    echo "---- Ollama ----"
    if ! has ollama && has docker && docker ps --format '{{.Names}}' 2>/dev/null | grep -x ollama >/dev/null; then
        echo "running as Docker container 'ollama':"
        docker exec ollama ollama list 2>/dev/null | awk 'NR>1 { print "  " $0 }' || true
        echo "loaded now:"
        show "$(docker exec ollama ollama ps 2>/dev/null | awk 'NR>1 { print "  " $0 }')" "  (none)"
    elif has ollama; then
        printf '%-14s %s\n' "version:" "$(ollama --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
        printf '%-14s %s\n' "service:" "$(systemctl is-active ollama 2>/dev/null || echo 'not a service')"
        printf '%-14s %s\n' "listening:" "$(ss -tlnH 2>/dev/null | awk '$4 ~ /:11434$/ { print $4 }' | paste -sd' ' - || true)"
        printf '%-14s %s\n' "OLLAMA_HOST:" "$(systemctl show ollama -p Environment --value 2>/dev/null | tr ' ' '\n' | grep OLLAMA_ | paste -sd' ' - || echo '(default, localhost only)')"
        echo ""
        echo "installed models:"
        show "$(ollama list 2>/dev/null | awk 'NR>1')" "  (none)"
        echo ""
        echo "loaded now:"
        show "$(ollama ps 2>/dev/null | awk 'NR>1')" "  (none)"
    else
        echo "(not installed)"
    fi
    echo ""
    echo "---- Other runtimes / tooling ----"
    local t
    for t in python3 uv uvx pip3 node npm llama-server llama-cli vllm docker nvidia-ctk; do
        has "$t" && printf '%-14s %s\n' "$t:" "$("$t" --version 2>&1 | head -1)"
    done
    echo ""
    echo "---- Model storage ----"
    local d
    local found=0
    for d in /usr/share/ollama/.ollama/models "$HOME/.ollama/models" /root/.ollama/models "$HOME/.cache/huggingface" /var/lib/ollama /mnt/sec/apps/ollama; do
        [[ -d "$d" ]] || continue
        found=1
        printf '%-40s %s\n' "$d" "$(du -sh "$d" 2>/dev/null | cut -f1)"
    done
    (( found )) || echo "(no model directories found)"
    return 0
}

guest_llama() {
    if [[ ! -f "$LLAMA_ENV" ]] && ! systemctl cat llama &>/dev/null && ! pgrep -x llama-server &>/dev/null; then
        echo "(llama.cpp not installed)"; return 0
    fi
    local bin pid
    echo "---- Service ----"
    printf '%-14s %s\n' "service:"  "$(systemctl is-active llama 2>/dev/null || true), $(systemctl is-enabled llama 2>/dev/null || true)"
    printf '%-14s %s\n' "since:"    "$(systemctl show llama -p ActiveEnterTimestamp --value 2>/dev/null || true)"
    printf '%-14s %s\n' "restarts:" "$(systemctl show llama -p NRestarts --value 2>/dev/null || true)"
    bin=$(readlink -f "$LLAMA_APP/current/llama-server" 2>/dev/null || true)
    printf '%-14s %s\n' "binary:"   "${bin:-(not found)}"
    [[ -x "$bin" ]] && printf '%-14s %s\n' "build:" "$("$bin" --version 2>&1 | grep -m1 -i 'version' || true)"
    printf '%-14s %s\n' "releases:" "$(ls -1 "$LLAMA_APP/releases" 2>/dev/null | paste -sd' ' - || true)"
    echo ""
    echo "---- Settings ($LLAMA_ENV) ----"
    show "$(grep -Ev '^[[:space:]]*(#|$)' "$LLAMA_ENV" 2>/dev/null)" "(no settings file)"
    echo ""
    echo "---- Running command line ----"
    pid=$(pgrep -o -x llama-server || true)
    if [[ -n "$pid" ]]; then tr '\0' ' ' <"/proc/$pid/cmdline"; echo
    else echo "(not running)"; fi
    echo ""
    echo "---- Server state ----"
    printf '%-14s %s\n' "health:" "$(_llama_get /health | head -c 200)"
    _llama_get /props | python3 -c '
import json, sys
try: p = json.load(sys.stdin)
except Exception: print("props:         (not answering)"); sys.exit()
g = p.get("default_generation_settings") or {}
for k, v in (("model_path", p.get("model_path")), ("model_alias", p.get("model_alias")),
             ("n_ctx", g.get("n_ctx", p.get("n_ctx"))), ("slots", p.get("total_slots")),
             ("modalities", p.get("modalities")), ("asleep", p.get("is_sleeping")), ("build_info", p.get("build_info"))):
    if v is not None: print((k + ":").ljust(14), v)
' 2>&1
    if has nvidia-smi && [[ -n "$pid" ]]; then
        local gmem; gmem=$(nvidia-smi --query-gpu=memory.total,memory.free --format=csv,noheader 2>/dev/null | head -1 || true)
        printf '%-14s %s of %s (GPU free: %s)\n' "vram:" \
            "$(nvidia-smi --query-compute-apps=pid,used_memory --format=csv,noheader 2>/dev/null | awk -F', ' -v p="$pid" '$1 == p { print $2 }' | grep . || echo '?')" \
            "${gmem%%, *}" "${gmem#*, }"
    fi
    echo ""
    echo "---- Measured speed (last requests) ----"
    show "$(journalctl -u llama -n 3000 --no-pager -o cat 2>/dev/null | grep 'tokens per second' | tail -4 | sed 's/^[[:space:]]*//')" "(no requests logged)"
    echo ""
    echo "---- Model files ----"
    show "$(find /mnt/sec/models "$LLAMA_APP/models" -maxdepth 3 -type f -name '*.gguf' -printf '%s\t%p\n' 2>/dev/null |
        sort -k2 | awk -F'\t' '{ printf "%7.1f GB  %s\n", $1 / 1e9, $2 }')" "(no GGUF files found)"
    echo ""
    echo "---- Last 20 log lines ----"
    show "$(journalctl -u llama -n 20 --no-pager -o short-iso 2>/dev/null | grep -v '^-- ')" "(no log)"
}

guest_hermes() {
    local cfg="$HERMES_DATA/config.yaml" base d
    if [[ ! -f "$cfg" ]] && ! { has docker && _memo docker ps -a --format '{{.Names}}' 2>/dev/null | grep -x hermes >/dev/null; }; then
        echo "(Hermes not installed)"; return 0
    fi
    echo "---- Container ----"
    if has docker && _memo docker inspect hermes &>/dev/null; then
        docker inspect -f 'status={{.State.Status}}  started={{.State.StartedAt}}  image={{.Config.Image}}' hermes 2>/dev/null || true
        docker image inspect -f 'built={{.Created}}  version={{index .Config.Labels "org.opencontainers.image.version"}}' \
            "$(docker inspect -f '{{.Image}}' hermes 2>/dev/null)" 2>/dev/null || true
        timeout 10 docker exec hermes hermes --version 2>/dev/null | head -2 || true
    else
        echo "(no container named hermes)"
    fi
    echo ""
    echo "---- Main model (provider / model / base_url) ----"
    show "$(_hermes_model)" "(no model block in config.yaml)"
    base=$(_hermes_route | cut -f3 || true)
    if [[ -n "$base" ]]; then
        printf '%-14s %s\n' "endpoint:" "$(_fetch "${base%/v1}/health" | head -c 200)"
    fi
    echo ""
    echo "---- config.yaml (secrets redacted) ----"
    show "$(grep -Ev '^[[:space:]]*(#|$)' "$cfg" 2>/dev/null | head -600)" "(no config.yaml)"
    echo ""
    echo "---- docker-compose.yml (secrets redacted) ----"
    show "$(grep -Ev '^[[:space:]]*(#|$)' "${HERMES_DATA%/data}/docker-compose.yml" 2>/dev/null)" "(no compose file)"
    echo ""
    echo "---- .env (names only) ----"
    show "$(sed -nE 's/^([A-Za-z_][A-Za-z0-9_]*)=.*/\1/p' "$HERMES_DATA/.env" 2>/dev/null | paste -sd' ' -)" "(no .env)"
    echo ""
    echo "---- Shared folder ----"
    d=$(_memo _hermes_shared)
    case "$d" in
        off) echo "off (setup-hermes > Settings > Shared folder)" ;;
        *)   echo "$(findmnt -rn -o SOURCE /mnt/shared 2>/dev/null | head -1) -> /mnt/shared, Hermes: $d" ;;
    esac
    [[ -f "$HERMES_DATA/skills/productivity/shared-folder/SKILL.md" ]] && echo "skill: shared-folder present"
    echo ""
    echo "---- Scheduled jobs (prompts left out) ----"
    show "$(_hermes_jobs)" "(none)"
    echo ""
    echo "---- Connected accounts ----"
    if has docker && _memo docker inspect hermes &>/dev/null; then
        _hermes_py <<'PY_ACCOUNTS'
import os, subprocess
def run(*a):  # all output lines; [0] is the status line
    try:
        r = subprocess.run(list(a), capture_output=True, text=True, timeout=20)
        return (r.stdout.strip() or r.stderr.strip()).splitlines() or ["?"]
    except Exception as e:
        return [f"ERROR {e.__class__.__name__}"]
import re
def names(out):  # account names, or none when the command printed a status such as NO_APP or ERROR
    if out and out[0].split() and re.match(r"^[A-Z_]+:?$", out[0].split()[0]):
        return []
    first = [x.replace(",", " ").split()[0] for x in out if x.split()]  # first word of each line is the name
    return [x for x in first if re.fullmatch(r"[a-z0-9_-]{1,32}", x)]
py, d = "/opt/hermes/.venv/bin/python", "/opt/data"
py = py if os.path.exists(py) else "python3"
hg, ol, gh = f"{d}/bin/hermes-google", f"{d}/scripts/outlook_auth.py", f"{d}/bin/hermes-github"
print("google (owner):", "sign-in saved" if os.path.exists(f"{d}/google_token.json") else "not connected",
      "|", run(py, hg, "status", "--account", "you")[0] if os.path.exists(hg) else "helper not installed")
if os.path.exists(hg):
    for n in names(run(py, hg, "accounts")):
        print(f"google ({n}):", run(py, hg, "status", "--account", n)[0])
    rd = f"{d}/google_accounts"
    for f in sorted(os.listdir(rd)) if os.path.isdir(rd) else []:
        if f.endswith(".rules"):
            import json
            try:
                print(f"rules ({f[:-6]}):", len(json.load(open(f"{rd}/{f}")).get("rules", [])), "rules")
            except Exception as e:
                print(f"rules ({f[:-6]}): unreadable ({e.__class__.__name__})")
if os.path.exists(ol):
    for n in names(run(py, ol, "accounts")):
        print(f"outlook ({n}):", run(py, ol, "status", "--account", n)[0])
else:
    print("outlook: not set up")
if os.path.exists(gh):  # an older helper has no "accounts": its one account is the one that is on
    bots = [x.split()[:2] for x in run(py, gh, "accounts") if re.fullmatch(r"[a-z0-9-]+ (on|off) (ready|empty) \S+", x)]
    for n, on in bots or [("", "on")]:
        print(f"github ({on}):", run(py, gh, "status", *([n] if n else []))[0])
else:
    print("github: not set up")
PY_ACCOUNTS
    fi
    echo ""
    echo "---- Memory (sizes only) ----"
    for d in MEMORY USER; do
        [[ -f "$HERMES_DATA/memories/$d.md" ]] && printf '%-10s %s chars\n' "$d.md" "$(wc -m < "$HERMES_DATA/memories/$d.md")"
    done
    printf '%-10s %s\n' "limits:" "$(sed -nE 's/^[[:space:]]+(memory_char_limit|user_char_limit):[[:space:]]*/\1=/p' "$cfg" | paste -sd' ' - | grep . || echo 'default (2200 / 1375)')"
    [[ -d "$HERMES_DATA/pending/memory" ]] && printf '%-10s %s\n' "queued:" "$(find "$HERMES_DATA/pending/memory" -type f | wc -l) memory updates waiting"
    echo ""
    echo "---- Skills (category: names) ----"
    show "$(find "$HERMES_DATA/skills" -mindepth 2 -maxdepth 3 -name SKILL.md -printf '%P\n' 2>/dev/null \
        | sed 's|/SKILL.md$||' | awk -F/ '{ c = NF > 1 ? $1 : "-"; n = $NF; a[c] = a[c] " " n } END { for (c in a) print c ":" a[c] }' | sort)" "(none)"
    echo ""
    echo "---- Scripts, helpers, plugins ----"
    for d in scripts bin plugins; do
        [[ -d "$HERMES_DATA/$d" ]] && printf '%-10s %s\n' "$d:" "$(ls -1 "$HERMES_DATA/$d" 2>/dev/null | paste -sd' ' -)"
    done
    echo ""
    echo "---- Warnings and errors (last 500 log lines) ----"
    has docker && show "$(docker logs --tail 500 hermes 2>&1 | grep -iE 'error|warn|fail|exception|traceback|critical' | tail -20)" "(none)"
    return 0
}

guest_services() {
    echo "---- Failed units ----"
    systemctl --failed --no-pager 2>/dev/null || true
    echo ""
    echo "---- Key services ----"
    local s st
    for s in ssh sshd docker containerd ollama qemu-guest-agent tailscaled cloudflared nvidia-persistenced unattended-upgrades cron fail2ban; do
        st=$(systemctl is-active "$s" 2>/dev/null || true)
        # Ubuntu 22.10+ starts sshd on demand via ssh.socket; report that as active.
        [[ "$s" == ssh && "$st" == inactive ]] && systemctl is-active ssh.socket &>/dev/null && st="active (socket)"
        [[ "$s" == sshd && "$st" == inactive ]] && continue
        [[ "$st" == "inactive" && "$(systemctl is-enabled "$s" 2>/dev/null || true)" == "" ]] && continue
        [[ -n "$st" ]] && printf '%-22s %s\n' "$s" "$st"
    done
    true
    echo ""
    echo "---- Enabled services (non-distro) ----"
    show "$(systemctl list-unit-files --type=service --state=enabled --no-legend --no-pager 2>/dev/null |
        awk '{print $1}' | grep -vE '^(systemd|dbus|getty|serial-getty|networkd|resolved|cron|rsyslog|ssh|sshd|apparmor|e2scrub|snapd|ufw|lvm2|multipathd|open-iscsi|iscsid|blk-availability|console-setup|keyboard-setup|setvtrgb|finalrd|thermald|udisks2|polkit|ModemManager|unattended-upgrades|apport|cloud-|pollinate|fwupd|irqbalance|plymouth|secureboot|ua-|ubuntu-|dmesg|grub|open-vm|qemu-guest|apt-)' |
        paste -sd' ' -)" "(none beyond distro defaults)"
    echo ""
    echo "---- Timers ----"
    show "$(systemctl list-timers --no-pager --no-legend 2>/dev/null | awk '{ printf "%-32s next %s %s\n", $NF, $1, $2 }' | head -15)" "(unavailable)"
}

guest_apt() {
    local f body
    for f in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
        [[ -f "$f" ]] || continue
        # Inline Signed-By keys in .sources files are 100+ lines of base64.
        body=$(grep -Ev '^[[:space:]]*(#|$)' "$f" | awk '
            /^Signed-By:[[:space:]]*$/ { print "Signed-By: (inline key omitted)"; inkey=1; next }
            inkey && /^[[:space:]]/ { next }
            { inkey=0; print }' || true)
        [[ -n "$body" ]] || continue
        echo "---- $f ----"
        echo "$body"
        echo ""
    done
    echo "---- Unattended upgrades ----"
    show "$(grep -Ehv '^\s*(//|$)' /etc/apt/apt.conf.d/20auto-upgrades 2>/dev/null)" "(not configured)"
    echo ""
    echo "---- Pending upgrades ----"
    _apt_upgrades
    echo ""
    echo "---- Last apt activity ----"
    show "$(grep -hE '^(Start-Date|Commandline)' /var/log/apt/history.log 2>/dev/null | tail -4)" "(no history)"
}

guest_users() {
    echo "---- Login-capable users ----"
    awk -F: '$7 !~ /(nologin|false|sync)$/ && ($3 == 0 || $3 >= 1000) { printf "%-16s uid=%-6s shell=%s\n", $1, $3, $7 }' /etc/passwd
    echo ""
    echo "---- sudo / admin group ----"
    show "$(getent group sudo wheel admin 2>/dev/null | awk -F: '$4 != "" { print $1 ": " $4 }')" "(no members)"
    echo ""
    echo "---- SSH authorized keys ----"
    local h u
    for h in /root $(awk -F: '$3 >= 1000 && $7 !~ /nologin|false/ { print $6 }' /etc/passwd); do
        [[ -r "$h/.ssh/authorized_keys" ]] || continue
        u=$(basename "$h"); [[ "$h" == /root ]] && u=root
        printf '%-16s %s key(s)\n' "$u" "$(grep -cE '^(ssh-|ecdsa-|sk-)' "$h/.ssh/authorized_keys" || true)"
    done
    echo ""
    echo "---- sshd effective settings ----"
    show "$(sshd -T 2>/dev/null | grep -iE '^(port|permitrootlogin|passwordauthentication|pubkeyauthentication|kbdinteractiveauthentication|allowusers|x11forwarding) ')" "(sshd not available)"
    echo ""
    echo "---- Recent logins ----"
    show "$(last -n 8 -w 2>/dev/null | grep -vE '^(reboot|wtmp|$)')" "(none)"
}

guest_logs() {
    local dedup recent
    dedup=$(journalctl -p 3 -b --no-pager -o short-iso 2>/dev/null | _redact |
        grep -v '^-- ' |
        cut -d' ' -f3- |
        sed -E 's/\[[0-9]+\]:/:/; s/0x[0-9a-f]+/0xN/g; s/\b[0-9]+\b/N/g' |
        sort | uniq -c | sort -rn | head -20 || true)
    echo "---- Errors since boot (count × message, numbers normalised) ----"
    show "$dedup" "(no errors logged this boot)"
    echo ""
    echo "---- Most recent errors (last 10, verbatim) ----"
    recent=$(journalctl -p 3 -b --no-pager 2>/dev/null | grep -v '^-- ' | tail -10 || true)
    show "$recent" "(none)"
    echo ""
    echo "---- OOM kills this boot ----"
    show "$(journalctl -k -b --no-pager 2>/dev/null | grep -iE 'out of memory|oom-kill|Killed process' | tail -5)" "(none)"
    echo ""
    echo "---- Last boot reason ----"
    show "$(journalctl --list-boots --no-pager 2>/dev/null | tail -3)" "(unavailable)"
}

guest_perf() {
    echo "---- Load ----"
    cat /proc/loadavg
    echo ""
    echo "---- Top CPU consumers ----"
    ps -eo pcpu,comm --sort=-pcpu 2>/dev/null | awk 'NR==1 { print "  %CPU COMMAND"; next } NR<=8 { printf "%6.1f %s\n", $1, $2 }'
    echo ""
    echo "---- Root disk buffered read (quick, 512 MiB) ----"
    local dev
    dev=$(findmnt -no SOURCE / 2>/dev/null || true)
    if has dd && [[ -n "$dev" && -b "$dev" && -r "$dev" ]]; then
        dd if="$dev" of=/dev/null bs=1M count=512 iflag=direct 2>&1 | tail -1 || echo "(read failed)"
    else
        echo "(skipped — root device not directly readable)"
    fi
}

# --- Guest: system map -------------------------------------------------------
# One screen a new session can read first: identity, resources, network, what runs here.
_tree() { # print lines from stdin as tree children
    local lines=() i
    mapfile -t lines
    for (( i = 0; i < ${#lines[@]}; i++ )); do
        [[ -n "${lines[i]}" ]] || continue
        if (( i == ${#lines[@]} - 1 )); then printf '└── %s\n' "${lines[i]}"; else printf '├── %s\n' "${lines[i]}"; fi
    done
}

guest_map() {
    local os kind cores mem root gw dns
    os=$(. /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-unknown}")
    if is_container; then kind="LXC"; else kind="VM"; fi
    cores=$(nproc 2>/dev/null || echo "?")
    mem=$(free -g 2>/dev/null | awk '/^Mem:/ {print $2 "G"}' || true)
    root=$(df -hP / 2>/dev/null | awk 'NR==2 {print $2 " (" $5 " used)"}' || true)
    gw=$(ip -4 route show default 2>/dev/null | awk '{print $3; exit}' || true)
    dns=$(awk '/^nameserver/ {print $2}' /etc/resolv.conf 2>/dev/null | paste -sd, || true)
    [[ "$dns" == 127.0.0.53 ]] && dns=$(resolvectl dns 2>/dev/null | awk -F': ' 'NF > 1 && $2 != "" {print $2; exit}' || echo "$dns")
    echo "$(hostname)  $kind ($(virt_type))  ${os}  ${cores}c ${mem:-?}  root ${root:-?}"
    {
        ip -4 -o addr show scope global 2>/dev/null \
            | awk '$2 !~ /^(docker|br-|veth|virbr|cni|flannel)/ { printf "ip: %s %s\n", $2, $4 }' || true
        echo "gateway ${gw:--}  dns ${dns:--}"
        if gpu_present; then
            if has nvidia-smi; then
                nvidia-smi --query-gpu=name,driver_version,memory.used,memory.total --format=csv,noheader 2>/dev/null \
                    | sed 's/^/gpu: /' || echo "gpu: present, nvidia-smi failed"
            else
                lspci 2>/dev/null | grep -iE 'VGA|3D controller' | grep -viE 'virtio|qxl|bochs|cirrus|vmware' \
                    | sed 's/^[^ ]* [^:]*: /gpu: /' | head -2 || true
            fi
        fi
        findmnt -rn -t virtiofs,9p,nfs,nfs4,cifs -o TARGET,FSTYPE 2>/dev/null | awk '{print "mount: " $1 " (" $2 ")"}' || true
        if [[ -f "$LLAMA_ENV" ]]; then
            echo "llama.cpp: $(systemctl is-active llama 2>/dev/null | grep . || echo '?')  model $(_llama_val MODEL_ALIAS | grep . || echo '?')  ctx $(_llama_val CTX | grep . || echo '?')  vision $(_llama_val VISION | grep . || echo '?')  on demand $(_llama_val ON_DEMAND | grep . || echo off)  port $(_llama_val PORT | grep . || echo 8080)"
        fi
        if [[ -f "$HERMES_DATA/config.yaml" ]]; then
            echo "hermes: $(_hermes_model | grep . || echo 'model not set')  shared $(_memo _hermes_shared)  $(has docker && _hermes_jobs brief 2>/dev/null | tail -1)"
        fi
        if has docker; then
            docker ps --format 'docker: {{.Names}}  {{.Image}}  {{.Status}}' 2>/dev/null || echo "docker: installed, daemon not reachable"
        fi
        ss -Hltnp 2>/dev/null | awk '{
            n = split($4, a, ":"); port = a[n]; addr = substr($4, 1, length($4) - length(port) - 1)
            if (addr ~ /^(127\.|\[::1\])/) next
            p = $6; sub(/^users:\(\("/, "", p); sub(/".*/, "", p)
            if (!(port in seen)) { seen[port] = 1; out = out (out ? ", " : "") port " " p }
        } END { if (out) print "listening: " out }' || true
        local u
        for u in /etc/systemd/system/*.service; do
            [[ -f "$u" && ! -L "$u" ]] || continue   # aliases point at packaged units
            u=${u##*/}
            echo "service: ${u%.service} ($(systemctl is-active "$u" 2>/dev/null || true), $(systemctl is-enabled "$u" 2>/dev/null || true))"
        done
        u=$(systemctl list-units --failed --no-legend --no-pager 2>/dev/null | wc -l)
        if (( u > 0 )); then echo "failed units: $u"; fi
        if u=$(pending_reboot); then echo "reboot pending: $u"; fi
    } | _tree
}

# --- Guest mode --------------------------------------------------------------
# Runs inside a VM or LXC: the host pipes this script into each running guest.
guest_report() {
    SECTIONS=21
    {
        echo "==================== GUEST REPORT: $(date) ===================="
        echo "Hostname: $(hostname)   Virtualisation: $(virt_type)"
    } >"$OUT"
    collect "SYSTEM MAP"        guest_map
    collect "HEALTH SUMMARY"    guest_summary
    collect "OS"                guest_os
    collect "VIRTUALISATION"    guest_virt
    collect "CPU"               guest_cpu
    collect "MEMORY"            guest_memory
    collect "GPU"               guest_gpu
    collect "FILESYSTEMS"       guest_filesystems
    collect "LVM"               guest_lvm
    collect "SMART"             guest_smart
    collect "NETWORK"           guest_network
    collect "DOCKER"            guest_docker
    collect "LLM STACK"         guest_llm
    collect "LLAMA.CPP"         guest_llama
    collect "HERMES AGENT"      guest_hermes
    collect "SERVICES"          guest_services
    collect "APT"               guest_apt
    collect "USERS & SSH"       guest_users
    collect "SECRET LOCATIONS"  sec_secrets
    collect "LOGS"              guest_logs
    collect "PERFORMANCE"       guest_perf
    { echo ""; echo "==================== END OF REPORT ===================="; } >>"$OUT"
}

# --- Guest reports -----------------------------------------------------------
# Pipes this script into each running Linux guest (pct exec, or the QEMU guest
# agent for VMs), runs it there in guest mode and collects the result.
SCRIPT_URL="https://github.com/therepos/proxmox/raw/main/apps/report-pve.sh"
# shellcheck disable=SC2016  # expanded inside the guest
_guest_cmd='src=$(cat); f=$(mktemp); l=$(mktemp)
SECTION_TIMEOUT="$1" bash <(printf "%s" "$src") guest /dev/fd/3 3>"$f" >"$l" 2>&1 || true
if [ -s "$f" ]; then cat "$f"; else echo "GUEST-ERROR: $(grep . "$l" | tail -1)"; fi
rm -f "$f" "$l"'

_self_src() { # this script's text: the -c string, else the file, else the latest from GitHub
    if [[ "${BASH_EXECUTION_STRING:-}" == *guest_report* ]]; then printf '%s' "$BASH_EXECUTION_STRING"
    elif [[ -f "${BASH_SOURCE[0]:-}" ]]; then cat "${BASH_SOURCE[0]}"
    else wget -qO- "$SCRIPT_URL?$(date +%s)" 2>/dev/null || curl -fsSL "$SCRIPT_URL" 2>/dev/null; fi
}

_guest_report() { # type id file
    local t="$1" id="$2" file="$3" j
    if [[ "$t" == CT ]]; then
        printf '%s' "$SELF_SRC" | timeout -k 10 620 pct exec "$id" -- bash -c "$_guest_cmd" _ "$SECTION_TIMEOUT" >"$file" 2>/dev/null || true
    else
        j=$(printf '%s' "$SELF_SRC" | timeout -k 10 620 qm guest exec "$id" --pass-stdin 1 --timeout 600 -- bash -c "$_guest_cmd" _ "$SECTION_TIMEOUT" 2>/dev/null) || true
        printf '%s' "$j" | python3 -c '
import json, sys
try: j = json.load(sys.stdin)
except Exception: sys.exit()
print(j.get("out-data", ""), end="")
if j.get("out-truncated"): print("\n(output truncated by the guest agent)")
' >"$file" 2>/dev/null || true
    fi
    grep -q '^==================== GUEST REPORT' "$file" 2>/dev/null
}

# The guest's report ran to its end, and so did its health check.
_guest_whole() { grep -q '^==================== END OF REPORT' "$1" && grep -qE '^(!! |No issues detected by)' "$1"; }

# Overview entry for a finished guest: its GPU / llama.cpp / Hermes lines and failed checks.
_guest_row() { # label file
    local n what
    n=$(grep -c '^!! ' "$2" || true)
    if (( n )); then what="$n issue(s)"; else what="no issues"; fi
    if _guest_whole "$2"; then what+=", full report below"
    elif (( n )); then what+=", report below is not complete"
    else what="report is not complete, see below"; fi
    echo "$1  —  $what"
    { awk '/^========== SYSTEM MAP/ {m=1; next} /^==========/ {m=0} m' "$2" |
          sed -n 's/^[^ ]* \(\(gpu\|llama\.cpp\|hermes\): .*\)/\1/p' || true
      grep '^!! ' "$2" || true; } | sed 's/^/    /'
}

run_guest_reports() {
    local t id cfg state label reason i k=0 rows=() pids=() slots=() labels=() files=()
    GUEST_ROWS=(); GUEST_FILES=(); GUEST_LABELS=()
    SELF_SRC=$(_self_src) || true
    if [[ "$SELF_SRC" != *guest_report* ]]; then
        warn "Cannot read this script to run in the guests; guest reports skipped"
        GUEST_ROWS+=("(skipped: could not read this script — no internet on the host?)")
        return 0
    fi
    while read -r t id; do
        [[ -n "$id" ]] || continue
        k=$(( k + 1 ))
        if [[ "$t" == CT ]]; then
            cfg=$(_memo pct config "$id" 2>/dev/null || true)
            label="LXC $id $(sed -n 's/^hostname: //p' <<<"$cfg")"
            state=$(timeout -k 5 15 pct status "$id" 2>/dev/null) || state="${state:-no answer from pct status}"
        else
            cfg=$(_memo qm config "$id" 2>/dev/null || true)
            label="VM $id $(sed -n 's/^name: //p' <<<"$cfg")"
            state=$(timeout -k 5 15 qm status "$id" 2>/dev/null) || state="${state:-no answer from qm status}"
        fi
        if [[ "$state" != *running* ]]; then
            [[ "$state" == "no answer"* ]] || state="not running"
            rows[k]="$label  —  skipped: $state"; continue
        fi
        if [[ "$t" == VM ]]; then
            if grep -q '^ostype: win' <<<"$cfg"; then rows[k]="$label  —  skipped: Windows guest"; continue; fi
            if ! timeout 8 qm guest cmd "$id" ping &>/dev/null; then
                warn "$label: guest agent not answering (install qemu-guest-agent in the VM)."
                rows[k]="$label  —  skipped: guest agent not answering (install qemu-guest-agent in the VM)"
                continue
            fi
        fi
        _guest_report "$t" "$id" "$_WORKDIR/guest-$id.txt" </dev/null &
        pids+=($!); slots+=("$k"); labels+=("$label"); files+=("$_WORKDIR/guest-$id.txt")
    done < <({ _memo pct list 2>/dev/null | awk 'NR>1 {print "CT", $1}'; _memo qm list 2>/dev/null | awk 'NR>1 {print "VM", $1}'; } | sort -k2n || true)
    for i in "${!pids[@]}"; do
        busy "$(( i + 1 )) of ${#pids[@]}  ${labels[i]}: collecting its report..."
        if wait "${pids[i]}"; then
            if _guest_whole "${files[i]}"; then ok "Guest: ${labels[i]}"; else warn "Guest report not complete: ${labels[i]}"; fi
            rows[slots[i]]=$(_guest_row "${labels[i]}" "${files[i]}")
            GUEST_FILES+=("${files[i]}"); GUEST_LABELS+=("${labels[i]}")
        else
            reason=$(sed -n 's/^GUEST-ERROR: //p' "${files[i]}" 2>/dev/null | head -1 | sed 's/^\[FAIL\] //')
            reason="${reason:-no report came back (no bash in the guest, or it took over 10 minutes)}"
            warn "${labels[i]}: $reason"
            rows[slots[i]]="${labels[i]}  —  failed: $reason"
        fi
    done
    (( ${#rows[@]} )) && GUEST_ROWS=("${rows[@]}")
    for t in pct qm; do
        _memo "$t" list &>/dev/null || GUEST_ROWS+=("($t list failed or did not answer: its guests are missing here)")
    done
    return 0
}

sec_guests() {
    if [[ "${GUEST_REPORTS:-1}" == 0 ]]; then echo "(turned off with GUEST_REPORTS=0)"; return 0; fi
    if (( ${#GUEST_ROWS[@]} )); then printf '%s\n' "${GUEST_ROWS[@]}"; else echo "(no guests)"; fi
}

# --- Pre-flight --------------------------------------------------------------
# >>> root
if [[ $EUID -ne 0 && ! "${1:-}" =~ ^(-h|--help)$ ]]; then
  [[ -n "${SCRIPT_URL:-}" ]] || fail "Run as root."
  command -v sudo >/dev/null 2>&1 || fail "Run as root (sudo is not installed)."
  # shellcheck disable=SC2016  # expanded by the root shell
  exec sudo bash -c 'src=$(wget -qLO- "$0?$(date +%s)") && [ -n "$src" ] || { echo "[FAIL] Could not download $0" >&2; exit 1; }; bash <(printf "%s" "$src") "$@"' "$SCRIPT_URL" "$@"
fi
# <<< root
MODE=host
[[ "${1:-}" == guest ]] && { MODE=guest; shift; }
case "${1:-}" in
    -h|--help)
        echo "report-pve.sh [output-file]        this host and every running guest"
        echo "report-pve.sh guest [output-file]  inside one VM/LXC: that guest only"
        exit 0 ;;
    -*) fail "Unknown option: $1" ;;
esac
if [[ "$MODE" == host ]] && ! is_pve_host; then
    fail "Run this on the Proxmox host, or add 'guest' for this machine only."
fi
[[ -f /etc/os-release ]] || fail "No /etc/os-release — is this Linux?"

REPORT_DIR="${REPORT_DIR:-/mnt/sec/media/shared}"
[[ -d "$REPORT_DIR" && -w "$REPORT_DIR" ]] || REPORT_DIR=.
_HOST=$(hostname -s 2>/dev/null || hostname 2>/dev/null || true)
_HOST=$(printf '%s' "${_HOST:-unknown}" | tr -c 'A-Za-z0-9._-' '_')
OUT="${1:-$REPORT_DIR/report-${_HOST}-$(date +%Y%m%d-%H%M).txt}"
# This machine's own dated reports, oldest first; none when the caller named the file.
old_reports() {
    local n='[0-9][0-9][0-9][0-9]'
    [[ -z "$_NAMED" ]] || return 0
    # shellcheck disable=SC2086  # $n is a pattern
    ls -1d "$REPORT_DIR/report-${_HOST}"-$n$n-$n.txt 2>/dev/null || true
}
_NAMED="${1:-}"
_WORKDIR=$(mktemp -d)
trap 'rm -rf "$_WORKDIR"' EXIT

# The report is built in the work folder and put in place at the end. The shared folder is writable by guests, so
# nothing there is opened or followed: a new file replaces whatever has the report's name, a symlink too.
_DEST=""
if [[ "$OUT" != /dev/* ]]; then   # /dev/stdout, /dev/fd/3: written as it goes
    _DEST="$OUT"; OUT="$_WORKDIR/report"
    _OUTDIR=$(dirname -- "$_DEST")
    [[ -d "$_OUTDIR" ]] || fail "Output directory does not exist: $_OUTDIR"
    [[ -w "$_OUTDIR" ]] || fail "Output directory is not writable: $_OUTDIR"
    [[ -L "$_DEST" || -f "$_DEST" || ! -e "$_DEST" ]] || fail "Not a file: $_DEST"
fi
save_report() {
    local tmp mode="" owner="" last="$_DEST" f
    [[ -n "$_DEST" ]] || return 0
    [[ -e "$last" || -L "$last" ]] || last=$(old_reports | tail -n 1)
    [[ -n "$last" || -n "$_NAMED" ]] || last="$REPORT_DIR/report-${_HOST}.txt"   # as older versions named it
    [[ -L "$last" || ! -f "$last" ]] || read -r mode owner < <(stat -c '%a %u:%g' "$last" 2>/dev/null) || true
    tmp=$(mktemp -u "$_OUTDIR/.report.XXXXXX")
    # noclobber creates the file or fails; it gets the mode and owner of the last report
    ( [[ -z "$mode" ]] || umask "$(printf '%03o' $(( 0777 & ~8#$mode )))"; set -C; cat "$OUT" >"$tmp" ) ||
        { rm -f "$tmp"; fail "Could not save the report in $_OUTDIR."; }
    [[ -z "$owner" ]] || chown -h "$owner" "$tmp" 2>/dev/null || true
    mv -fT "$tmp" "$_DEST" || { rm -f "$tmp"; fail "Could not save the report in $_OUTDIR."; }
    old_reports | head -n -5 | while IFS= read -r f; do rm -f "$f" || true; done
}

# --- Generate report ---------------------------------------------------------
if [[ "$MODE" == guest ]]; then
    info "Writing guest report to: ${_DEST:-$OUT}"
    guest_report
    save_report
    [[ -n "${SUDO_USER:-}" && -n "$_DEST" ]] && chown -h "$SUDO_USER" "$_DEST" 2>/dev/null || true
    ok "Report complete: $(realpath "${_DEST:-$OUT}" 2>/dev/null || echo "${_DEST:-$OUT}")"
    exit 0
fi

info "Writing Proxmox report to: ${_DEST:-$OUT}"
{
    echo "==================== PVE REPORT: $(date) ===================="
    echo "Hostname: $(hostname)"
} >"$OUT"

GUEST_ROWS=(); GUEST_FILES=(); GUEST_LABELS=()
if [[ "${GUEST_REPORTS:-1}" != 0 ]]; then
    working "Collecting the guests' reports (all at once)..."
    run_guest_reports
fi

collect "SYSTEM MAP"           sec_map
collect "HEALTH SUMMARY"       sec_summary
collect "GUEST OVERVIEW"       sec_guests
collect "PVE / KERNEL VERSION" sec_versions
collect "HOST / BOOT / IOMMU"  sec_host
collect "CLUSTER STATUS"       sec_cluster
collect "COROSYNC CONFIG"      sec_corosync
collect "VIRTUAL MACHINES"     _memo qm list
collect "LXC CONTAINERS"       _memo pct list
collect "GUEST CONFIGS"        sec_guest_configs
collect "STORAGE STATUS"       _memo pvesm status
collect "STORAGE CONFIG"       sec_storage_cfg
collect "FILESYSTEM USAGE"     sec_filesystems
collect "LVM"                  sec_lvm
collect "DISKS"                sec_disks
collect "CPU"                  sec_cpu
collect "MEMORY"               free -h
collect "NETWORK"              sec_network
collect "PCI DEVICES"          sec_pci
collect "BACKUP & REPLICATION" sec_backup
collect "APT REPOS"            sec_repos
collect "SERVICES"             sec_services
collect "USERS & ROLES"        sec_users
collect "SECRET LOCATIONS"     sec_secrets
collect "LOGS"                 sec_logs
collect "PERFORMANCE"          pveperf

for i in "${!GUEST_FILES[@]}"; do
    { echo ""; echo ""; echo "#################### GUEST: ${GUEST_LABELS[i]} ####################"
      grep -v '^==================== END OF REPORT' "${GUEST_FILES[i]}"; } >>"$OUT"
done

{ echo ""; echo "==================== END OF REPORT ===================="; } >>"$OUT"

save_report
ok "Report complete: ${_DEST:-$OUT}"
info "Contains hostnames, IPs, MACs and serials — review before sharing."
