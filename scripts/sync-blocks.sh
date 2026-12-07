#!/usr/bin/env bash
# Purpose: Copy the shared blocks (admonition, menu, shortcut, steps) into every installer and tool
# =============================================================================
# Usage:
#   scripts/sync-blocks.sh           copy each block into every script that has its markers
#   scripts/sync-blocks.sh --check   report scripts out of sync, change nothing
#
# Markers:
#   # >>> <name>  …  # <<< <name>
# =============================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# --- Blocks ------------------------------------------------------------------
BLOCK_NAMES=(admonition menu shortcut steps)

# admonition: ok/info/warn/fail output, banner titles and status rows (every script).
# The 16 standard colours, so every terminal draws them: OK green, INFO gray, WARN yellow,
# FAIL red, banner cyan.
# shellcheck disable=SC2034  # read via ${!var} below
BLOCK_admonition=$(cat <<'BLOCK'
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
BLOCK
)

# menu: one-key menu (scripts with a menu; needs the admonition block above it)
#   menu "Install" "Status" "Shortcut|[on]" "Back"
#   case "$CHOICE" in Install) ... ;; Status) ... ;; Back) ... ;; esac
# Keys 1-9 then a-z, "0 Exit", the prompt and the last choice as default ([n], Enter) are
# generated. A choice other than Back clears the screen under a "Title > Choice" banner; when
# the loop comes back to the same banner after output, "1 Menu / 0 Exit" shows first, so the
# result stays on screen. 0 or no terminal exits.
# shellcheck disable=SC2034  # read via ${!var} below
BLOCK_menu=$(cat <<'BLOCK'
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
BLOCK
)

# shortcut: Settings > Shortcut, a shell command named after the script that runs the latest
# version from GitHub (needs SCRIPT_URL, the raw URL of the script, set above the block)
#   menu "Shortcut|[$(shortcut_state)]  type '$(shortcut_name)' in a new shell" "Back"
#   case "$CHOICE" in Shortcut) shortcut_toggle ;; ... esac
# shellcheck disable=SC2034  # read via ${!var} below
BLOCK_shortcut=$(cat <<'BLOCK'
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
BLOCK
)

# steps: long installs as named steps with one live progress line (needs the admonition block)
#   steps 4 /var/log/setup-llama.log       total steps (0 = unknown) and the log for their output
#   step "Installing build tools" apt-get install -y cmake
#   step "Building llama.cpp" build_llama
#   ok "Installed in $(steps_time)."
# On a terminal (also when the script tees to a log with FORCE_COLOR set) the step's output goes
# to the log and a live line on the terminal shows the bar (steps done out of the total), "x of y",
# a spinner and the time; a finished step leaves "[ OK ] label  m:ss".
# A failed step prints [FAIL], the last log lines and the log path, and returns its exit code.
# Without a terminal the output passes through (orchestrators log it). A step runs in a
# subshell: variables it sets do not reach the script, and it must not prompt. Call it as a
# plain command: inside if/||/&& bash ignores set -e in the step's own commands too.
# shellcheck disable=SC2034  # read via ${!var} below
BLOCK_steps=$(cat <<'BLOCK'
STEP_N=0; STEP_TOTAL=0; STEP_LOG=/dev/null; STEP_T0=$SECONDS
_step_mmss() { printf '%d:%02d' $(( $1 / 60 )) $(( $1 % 60 )); }
# A new log path starts the log afresh; the same path again keeps adding to it.
steps() {
  local log="${2:-/var/log/steps.log}"
  STEP_TOTAL="${1:-0}"; STEP_N=0; STEP_T0=$SECONDS
  [[ "$log" == "${_STEP_PATH:-}" ]] && return 0
  _STEP_PATH="$log"; STEP_LOG="$log"
  { mkdir -p "$(dirname "$log")" && : >"$log"; } 2>/dev/null || STEP_LOG="$(mktemp /tmp/steps.XXXXXX.log)"
}
steps_time() { _step_mmss $(( SECONDS - STEP_T0 )); }
_step_tty() { [[ -t 1 ]] && return 0; [[ -n "${FORCE_COLOR:-}" ]] && { true >/dev/tty; } 2>/dev/null; }
_step_line() {
  local f=$'|/-\\' bar='' left='' fill=0 width=30
  if (( STEP_TOTAL > 0 )); then
    fill=$(( (STEP_N - 1) * width / STEP_TOTAL ))
    printf -v bar '%*s' "$fill" ''; bar="${bar// /█}"
    printf -v left '%*s' $(( width - fill )) ''; left="${left// /░}"
    printf '\r  %s%s%s%s%s  %s%d of %d   %s  %s%s\033[K' "$_CB" "$bar" "$_CD" "$left" "$_C0" \
      "$_CH" "$STEP_N" "$STEP_TOTAL" "${f:$1 % 4:1}" "$(_step_mmss "$2")" "$_C0"
  else
    printf '\r  %s%s  %s%s\033[K' "$_CH" "${f:$1 % 4:1}" "$(_step_mmss "$2")" "$_C0"
  fi
}
step() {
  local label="$1" pid rc=0 t0=$SECONDS fr=0 live=0 old t
  shift
  STEP_N=$(( STEP_N + 1 ))
  printf '\n=== %s (%s) ===\n' "$label" "$(date '+%F %T')" >>"$STEP_LOG"
  _step_tty && live=1
  if (( live )); then
    printf '  %s%s%s\n' "$_CH" "$label" "$_C0" >/dev/tty
    ( "$@" ) >>"$STEP_LOG" 2>&1 </dev/null &
  else
    info "$label"
    ( set -o pipefail; { "$@"; } 2>&1 </dev/null | tee -a "$STEP_LOG" ) &
  fi
  pid=$!
  old="$(trap -p INT)"
  # shellcheck disable=SC2064  # pid is fixed now
  trap "kill $pid 2>/dev/null; printf '\n'; exit 130" INT
  while kill -0 "$pid" 2>/dev/null; do
    (( live )) && _step_line "$fr" $(( SECONDS - t0 )) >/dev/tty
    fr=$(( fr + 1 )); sleep 0.25
  done
  wait "$pid" || rc=$?
  if [[ -n "$old" ]]; then eval "$old"; else trap - INT; fi
  t="$(_step_mmss $(( SECONDS - t0 )))"
  (( live )) && printf '\r\033[K\033[1A\033[K' >/dev/tty
  if (( rc == 0 )); then
    printf '%s[ OK ]%s %-34s %s%s%s\n' "$_CK" "$_C0" "$label" "$_CD" "$t" "$_C0"
    return 0
  fi
  printf '%s[FAIL]%s %-34s %s%s%s\n' "$_CE" "$_C0" "$label" "$_CD" "$t" "$_C0" >&2
  if (( live )); then
    awk -v l="=== $label (" 'index($0, l) == 1 { n = 0; c = 0; next } { a[n++ % 8] = $0; c = n }
      END { s = (c > 8) ? c - 8 : 0; for (i = s; i < c; i++) print "       " a[i % 8] }' "$STEP_LOG" >&2
    info "Full log: $STEP_LOG"
  fi
  return "$rc"
}
BLOCK
)

# --- Sync --------------------------------------------------------------------
CHECK=0
[[ "${1:-}" == "--check" ]] && CHECK=1

TMP_BLOCK=$(mktemp)
trap 'rm -f "$TMP_BLOCK"' EXIT

drift=0
changed=0
for f in "$ROOT"/apps/*.sh; do
    [[ -f "$f" ]] || continue
    cp "$f" "$f.new"
    for b in "${BLOCK_NAMES[@]}"; do
        grep -qE "^# >>> $b( |$)" "$f.new" || continue
        var="BLOCK_$b"
        printf '%s\n' "${!var}" > "$TMP_BLOCK"
        awk -v blockfile="$TMP_BLOCK" -v b="$b" '
            BEGIN { n=0; while ((getline l < blockfile) > 0) blk[n++]=l; close(blockfile) }
            $0 ~ "^# >>> " b "( |$)" { print; for (i=0;i<n;i++) print blk[i]; skip=1; next }
            $0 ~ "^# <<< " b "( |$)" { skip=0; print; next }
            !skip { print }
        ' "$f.new" > "$f.tmp" && mv "$f.tmp" "$f.new"
    done

    if cmp -s "$f" "$f.new"; then
        rm -f "$f.new"
    elif [[ $CHECK -eq 1 ]]; then
        rm -f "$f.new"
        echo "DRIFT: $(basename "$f")"
        drift=1
    else
        cat "$f.new" > "$f" && rm -f "$f.new"
        echo "updated: $(basename "$f")"
        changed=1
    fi
done

if [[ $CHECK -eq 1 ]]; then
    [[ $drift -eq 0 ]] && { echo "All in sync."; exit 0; } || { echo "Out of sync — run scripts/sync-blocks.sh"; exit 1; }
fi
[[ $changed -eq 0 ]] && echo "All in sync."
exit 0
