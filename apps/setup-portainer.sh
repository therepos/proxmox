#!/usr/bin/env bash
# bash -c "$(wget -qLO- https://github.com/therepos/proxmox/raw/main/apps/setup-portainer.sh?$(date +%s))"
# Name: Portainer
# Purpose: Installs Portainer.
# =============================================================================
# Usage:
#   setup-portainer                      Interactive menu
#   setup-portainer install              Install and start Portainer (setup continues in the menu)
#   setup-portainer update               Pull latest image, recreate container
#   setup-portainer backup               Back up Portainer to GitHub now
#   setup-portainer add [app ...]        Deploy apps from the docker repo (no names: pick from a list)
#   setup-portainer uninstall            Remove Portainer (needs CONFIRM=yes when run without a terminal)
#   setup-portainer backup-run           Nightly job (called by the systemd timer)
#
# Non-interactive (for Webmin custom commands):
#   bash -c "$(wget -qLO- https://github.com/therepos/proxmox/raw/main/apps/setup-portainer.sh?$(date +%s))" -- update
#
# Note: keep the `--` placeholder — bash assigns the first word after the
#       script body to $0, not $1, so without it the action is lost.
#
# Stored on this machine (root only, mode 600):
#   /etc/portainer-setup/github.env    GitHub PAT for the docker repo
#   /etc/portainer-setup/portainer.env Portainer API token used by the nightly backup
#   /etc/portainer-setup/backup.env    Backup password and nightly backup time
#   /etc/homelab/mail.env              Alert email settings (shared with setup-backup.sh)
# Backups: <backups repo>/portainer/portainer-backup.tar.gz (encrypted; git keeps history)
#          backups over 20 MB are stored as portainer-backup.tar.gz.part01, .part02, ... (see .json "parts")
# =============================================================================

set -euo pipefail

# --- Settings ----------------------------------------------------------------
IMAGE="portainer/portainer-ce:lts"
NAME="portainer"
PORT_HTTPS="9443"
HOST_BIND="${HOST_BIND-/mnt/sec/apps}"   # optional; leave empty to disable. Also the app data folder.
PORTAINER_URL="${PORTAINER_URL:-https://127.0.0.1:${PORT_HTTPS}}"
GH_REPO_DEFAULT="therepos/docker"      # compose files
BK_REPO_DEFAULT="therepos/backups"     # encrypted Portainer backups (same PAT)
GH_BRANCH="main"
BACKUP_FILE="portainer/portainer-backup.tar.gz"
BACKUP_TIME="02:15"         # default; changeable in Settings (stored in backup.env)
CONF_DIR="${CONF_DIR:-/etc/portainer-setup}"
MAIL_CONF="${MAIL_CONF:-/etc/homelab/mail.env}"
STATE_DIR="${STATE_DIR:-/var/lib/portainer-setup}"
SCRIPT_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-portainer.sh"
OLD_SELF="${OLD_SELF:-/usr/local/sbin/portainer-setup}"   # local copy of older installs, removed on the next run
TIMER="portainer-backup"
UNIT_DIR="${UNIT_DIR:-/etc/systemd/system}"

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
declare -gA _MENU_LAST=() _MENU_ANCHOR=()
_MENU_TITLE=""; _MENU_FROM=""; _MENU_PENDING=0; _MENU_BACK=0; _MENU_FIRST=0; _MENU_ROW=""; _ROW=""
_MENU_KEYS="123456789abcdefghijklmnopqrstuvwxyz"; _MENU_LINES=0; MENU_RANGE=(); _MENU_STTY=""; _MENU_INT=""; _MENU_RAW=0; _MENU_SIG=0; _MENU_ENT=0; _MENU_VIA=""
# A supporting script run right after a menu choice continues that screen: the caller passes MENU_ROW and
# MENU_FROM (its _MENU_ROW and _MENU_FROM), so the first banner here replaces the "Title > Choice" banner.
if [[ -n "${MENU_ROW:-}" ]]; then _MENU_PENDING=1; _MENU_FIRST=1; _MENU_ROW="$MENU_ROW"; _MENU_FROM="${MENU_FROM:-}"; fi
unset MENU_ROW MENU_FROM
# After a supporting script's Back (exit 20), return to the caller's menu as a Back choice would: no Menu/Exit stop.
menu_back() { _MENU_PENDING=0; _MENU_BACK=1; }
# After an action's output, when the next screen has another title: Menu/Exit first, then a clean screen.
menu_pause() { _menu_footer; _MENU_PENDING=0; _MENU_BACK=1; }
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
# Echo stays off while a menu waits, so keys pressed during a redraw do not print (^[[B).
# Ctrl+C only sets a flag: read restores its own terminal state first, then _menu_echo_on exits.
_menu_echo_off() {
  (( _MENU_RAW )) && return 0
  _MENU_RAW=1; _MENU_SIG=0; _MENU_INT="$(trap -p INT)"; _MENU_STTY="$(stty -g </dev/tty 2>/dev/null || true)"
  if [[ -n "$_MENU_STTY" ]]; then stty -echo </dev/tty 2>/dev/null || true; fi
  trap '_MENU_SIG=1' INT
}
_menu_echo_on() {
  (( _MENU_RAW )) || return 0
  _MENU_RAW=0
  if [[ -n "$_MENU_STTY" ]]; then stty "$_MENU_STTY" </dev/tty 2>/dev/null || true; fi
  if [[ -n "$_MENU_INT" ]]; then eval "$_MENU_INT"; else trap - INT; fi
  if (( _MENU_SIG )); then printf '\n'; exit 130; fi
  return 0
}
# One keypress into the named variable: "" for Enter, UP/DOWN for the arrows, SUP/SDOWN with Shift,
# ESC for other escape keys
_menu_read() {
  local -n _k="$1"; local _r _s
  local _rc
  # A short timeout lets a Ctrl+C (flag set by the trap) end the menu: read itself carries on after a trap
  while true; do
    IFS= read -rsn1 -t 0.2 _k </dev/tty && break
    _rc=$?
    (( ! _MENU_SIG )) || _menu_echo_on
    (( _rc > 128 )) || { _menu_echo_on; exit 0; }
  done
  [[ "$_k" == $'\033' ]] || return 0
  _k=ESC
  IFS= read -rsn1 -t 0.05 _s </dev/tty || return 0
  [[ "$_s" == "[" || "$_s" == O ]] || return 0
  # Read to the sequence's final byte only, so a held arrow key moves once per repeat
  while IFS= read -rsn1 -t 0.05 _r </dev/tty; do _s+="$_r"; [[ "$_s" == O? || "$_r" == [@-~] ]] && break; done
  case "$_s" in "[A"|OA) _k=UP ;; "[B"|OB) _k=DOWN ;; "[1;2A"|"[a") _k=SUP ;; "[1;2B"|"[b") _k=SDOWN ;; esac
}
# Drop an Enter typed out of habit so it does not reach the next prompt
_menu_drain() { local _r; sleep 0.3; while IFS= read -rsn1 -t 0.01 _r </dev/tty; do :; done; return 0; }
_menu_footer() {
  local k
  _menu_echo_off
  # Keys pressed while the result was coming would skip it
  while IFS= read -rsn1 -t 0.01 k </dev/tty; do :; done
  printf '%s%s%s\n' "$_CD" "${_RULE//=/-}" "$_C0"
  printf '  %s %sMenu%s   %s %sExit%s\n\n' "$(_menu_key 1)" "$_CH" "$_C0" "$(_menu_key 0 "$_MX")" "$_CD" "$_C0"
  printf '  %sChoose 0-1 [1]:%s ' "$_CH" "$_C0"
  while true; do
    _menu_read k
    case "$k" in
      0) echo 0; _menu_echo_on; exit 0 ;;
      1|"") echo 1; _menu_drain; _menu_echo_on; return 0 ;;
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
# The row Enter picks into _MENU_ENT: the highlighted row, or MENU_DEFAULT's when that is set and the
# highlight is on a checklist item ("name|[on]…") or nowhere. _menu_enter <highlighted> <default> <option>...
_menu_enter() {
  local c="$1" d="$2" o; shift 2
  _MENU_ENT=$c
  (( d )) || return 0
  if (( c )); then o="${!c}"; [[ "$o" == *"|[on]"* || "$o" == *"|[off]"* ]] || return 0; fi
  _MENU_ENT=$d
}
# Option rows down to the prompt: _menu_draw <highlighted row> <range anchor> <row Enter picks> <name width>
# <keys> <eol> <option>... (rows count from 1, 0 = none); the rows from anchor to highlight are highlighted.
# _MENU_LINES = screen lines of the options, so an arrow redraws them in place.
_menu_draw() {
  local cur="$1" anc="$2" p="$3" w="$4" range="$5" eol="$6" i=0 o name desc lead kc nc pk="" cols v lo hi
  shift 6
  lo=$(( anc && anc < cur ? anc : cur )); hi=$(( anc > cur ? anc : cur ))
  (( p )) && pk=" [${_MENU_KEYS:p-1:1}]"
  cols="$(stty size </dev/tty 2>/dev/null || true)"; cols="${cols#* }"; [[ "$cols" =~ ^[0-9]+$ ]] || cols=0
  _MENU_LINES=0
  for o in "$@"; do
    i=$((i + 1)); name="${o%%|*}"; desc=""; [[ "$o" == *"|"* ]] && desc="${o#*|}"
    lead="  "; kc="$_MX"; nc="$_CH"; [[ "$name" == Back || "$name" == More ]] && nc="$_CD"
    if (( cur && i >= lo && i <= hi )); then if [[ -n "$_MK" ]]; then kc="$_MK"; else lead="> "; fi; fi
    printf '%s%s %s' "$lead" "$(_menu_key "${_MENU_KEYS:i-1:1}" "$kc")" "$nc"
    if [[ -n "$desc" ]]; then printf '%-*s%s  %s%s' "$w" "$name" "$_C0" "$_CD" "$desc"; else printf '%s' "$name"; fi
    printf '%s%s\n' "$_C0" "$eol"
    v=$(( 6 + (${#desc} ? w + 2 + ${#desc} : ${#name}) ))   # visible width; a wider row wraps
    _MENU_LINES=$(( _MENU_LINES + (cols ? (v - 1) / cols + 1 : 1) ))
  done
  printf '  %s %sExit%s%s\n%s\n' "$(_menu_key 0 "$_MX")" "$_CD" "$_C0" "$eol" "$eol"
  printf '  %sChoose %s%s:%s %s' "$_CH" "$range" "$pk" "$_C0" "$eol"
}
# MENU_DEFAULT=<option> on the line before menu: Enter picks that option this once (Done in a checklist),
# while Space picks the highlighted row. MENU_MULTI=1 on the line before menu allows a Shift range.
# _MENU_VIA says how the row was picked (key, space or enter), for a list where a key opens and Space marks.
menu() {
  local o i=0 w=0 n=$# k cur=0 anc=0 dflt=0 pick=0 rng=0 range multi="${MENU_MULTI:-}"
  local title="$_MENU_TITLE" keys="$_MENU_KEYS" key="${_MENU_TITLE:-.}" last alast
  last="${_MENU_LAST[$key]:-}"; alast="${_MENU_ANCHOR[$key]:-}"
  { true </dev/tty; } 2>/dev/null || { warn "No terminal for the menu."; exit 0; }
  (( n <= ${#keys} )) || { warn "Too many options for one-key choice."; exit 1; }
  _MENU_PENDING=0; _MENU_BACK=0
  for o in "$@"; do
    i=$((i + 1)); o="${o%%|*}"; (( ${#o} > w )) && w=${#o}
    [[ -n "$last" && "$o" == "$last" ]] && cur=$i
    [[ -n "$alast" && "$o" == "$alast" ]] && anc=$i
    [[ -n "${MENU_DEFAULT:-}" && "$o" == "$MENU_DEFAULT" ]] && dflt=$i
  done
  MENU_DEFAULT=""; MENU_MULTI=""
  # A range picked last time stays highlighted when the caller shows the menu again
  [[ -n "$multi" ]] && (( cur && anc != cur )) || anc=0
  # A checklist starts on row 1, so Space works at once; Enter there is MENU_DEFAULT, never the highlight
  (( cur || ! dflt )) || cur=1
  if (( n <= 9 )); then range="0-$n"
  elif (( n == 10 )); then range="0-9, a"
  else range="0-9, a-${keys:n-1:1}"; fi
  _menu_echo_off
  echo ""
  _menu_enter "$cur" "$dflt" "$@"
  _menu_draw "$cur" "$anc" "$_MENU_ENT" "$w" "$range" "" "$@"
  while (( ! pick )); do
    _menu_read k
    # Without MENU_MULTI (or no highlight yet), Shift+arrow is a plain arrow
    [[ ( "$k" == SUP || "$k" == SDOWN ) && ( -z "$multi" || cur -eq 0 ) ]] && k="${k#S}"
    case "$k" in
      "")  _menu_enter "$cur" "$dflt" "$@"; pick=$_MENU_ENT; _MENU_VIA=enter; (( pick != cur || ! anc )) || rng=1 ;;
      " ") pick=$cur; _MENU_VIA=space; (( ! anc )) || rng=1 ;;
      0)   echo 0; _menu_echo_on; exit 0 ;;
      UP|DOWN|SUP|SDOWN)
        if [[ "$k" == *UP ]]; then i=$(( cur > 1 ? cur - 1 : (cur ? 1 : n) )); else i=$(( cur ? (cur < n ? cur + 1 : n) : 1 )); fi
        o=$anc
        if [[ "$k" == S* ]]; then (( anc || i == cur )) || anc=$cur; else anc=0; fi
        (( i != cur || anc != o )) || continue
        cur=$i; (( anc != cur )) || anc=0
        # In place on the terminal (not into a log); otherwise the rows again below
        _menu_enter "$cur" "$dflt" "$@"
        if _menu_tty; then
          { printf '\r\033[%dA' $(( _MENU_LINES + 2 )); _menu_draw "$cur" "$anc" "$_MENU_ENT" "$w" "$range" $'\033[K' "$@"; } >/dev/tty
        else echo ""; _menu_draw "$cur" "$anc" "$_MENU_ENT" "$w" "$range" "" "$@"; fi ;;
      *)
        k="${k,,}"; o="${keys%%"$k"*}"
        if [[ "$o" != "$keys" ]] && (( ${#o} < n )); then pick=$(( ${#o} + 1 )); _MENU_VIA=key; fi ;;
    esac
  done
  if (( rng )); then                        # Space (or Enter) on a range: the caller gets its names
    echo ""; _menu_drain; _menu_echo_on
    MENU_RANGE=()
    for (( i = (anc < cur ? anc : cur); i <= (anc > cur ? anc : cur); i++ )); do o="${!i}"; MENU_RANGE+=("${o%%|*}"); done
    o="${!cur}"; _MENU_LAST[$key]="${o%%|*}"; o="${!anc}"; _MENU_ANCHOR[$key]="${o%%|*}"
    CHOICE="__RANGE__"; _MENU_BACK=1; return 0
  fi
  unset '_MENU_ANCHOR[$key]'
  echo "${keys:pick-1:1}"
  _menu_drain; _menu_echo_on
  CHOICE="${!pick}"; CHOICE="${CHOICE%%|*}"
  if [[ "$CHOICE" == Back ]]; then _MENU_BACK=1; return 0; fi
  _MENU_LAST[$key]="$CHOICE"
  _MENU_FROM="$title"; _MENU_PENDING=1; _MENU_FIRST=1
  _menu_clear
  _MENU_TITLE="${title:+$title > }$CHOICE"
  _banner "$_MENU_TITLE"
  _menu_row; _MENU_ROW="$_ROW"
  return 0
}
# menu_per <other options>: how many rows of a long list fit on one page beside that many other options, so the
# banner, status line and prompt stay on screen: 5 to 30, 30 without a terminal
menu_per(){
  local s; s="$(stty size </dev/tty 2>/dev/null || true)"; s="${s%% *}"
  if [[ ! "$s" =~ ^[0-9]+$ ]] || (( s == 0 )); then echo 30; return 0; fi
  s=$(( s - 10 - ${1:-0} ))
  if (( s < 5 )); then s=5; elif (( s > 30 )); then s=30; fi
  echo "$s"
}
# choose_long <status> <option>...: like menu … "Back" for a list of any length: a page fits the terminal
# (menu_per), More for the next, Back to the previous page; the status line shows the page. Menus hold at most 35 options.
choose_long(){
  local _cs="$1" _ct="$_MENU_TITLE" _cn _cp=0 _cq _co=(); shift
  _cn=$(menu_per 2)
  local _ca=("$@"); _cq=$(( (${#_ca[@]} + _cn - 1) / _cn ))
  while true; do
    _co=("${_ca[@]:_cp*_cn:_cn}"); if (( _cp + 1 < _cq )); then _co+=("More"); fi
    menu_back; banner "$_ct"
    if (( _cq > 1 )); then info "$_cs. Page $((_cp + 1)) of $_cq"; else info "$_cs"; fi
    menu "${_co[@]}" "Back"
    case "$CHOICE" in
      "More") _cp=$((_cp + 1)) ;;
      "Back") if (( _cp )); then _cp=$((_cp - 1)); else return 0; fi ;;
      *)      return 0 ;;
    esac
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
# True only if a controlling terminal can actually be opened. Testing -r alone
# is not enough: /dev/tty exists and looks readable even with no controlling
# terminal, and the open then fails at runtime.
have_tty(){ [[ -r /dev/tty ]] && { : </dev/tty; } 2>/dev/null; }

ask(){ # ask "prompt" [default] -> answer on stdout
  local p="$1" def="${2:-}" in=""
  have_tty || fail "No terminal to ask: $p"
  if [[ -n "$def" ]]; then read -rp "$p (default: $def): " in </dev/tty; else read -rp "$p: " in </dev/tty; fi
  printf '%s' "${in:-$def}"
}
askv(){ # askv "  LABEL" [default] [e.g.] -> prompts "  LABEL (default: x) = "
  local l="$1" def="${2:-}" eg="${3:-}" in="" h=""
  have_tty || fail "No terminal to ask: $l"
  [[ -n "$eg" ]] && h="e.g. $eg"
  [[ -n "$def" ]] && h="${h:+$h, }default: $def"
  read -rp "$l${h:+ ($h)} = " in </dev/tty
  printf '%s' "${in:-$def}"
}
ask_secret(){ # ask_secret "prompt" -> answer on stdout (hidden)
  local in=""
  have_tty || fail "No terminal to ask: $1"
  read -rsp "$1: " in </dev/tty; echo >/dev/tty
  printf '%s' "$in"
}
ask_new_secret(){ # ask_new_secret "prompt" [minlen] -> asks twice
  local a b min="${2:-1}"
  while true; do
    a="$(ask_secret "$1")"; b="$(ask_secret "Confirm password")"
    [[ "$a" == "$b" ]] || { echo "Passwords do not match." >/dev/tty; continue; }
    (( ${#a} >= min )) || { echo "Must be at least $min characters." >/dev/tty; continue; }
    printf '%s' "$a"; return
  done
}
yesno(){ # yesno "prompt" default(y|n)
  local in d="${2:-y}"
  have_tty || { [[ "$d" == y ]]; return; }
  read -rp "$1 [$([[ $d == y ]] && echo Y/n || echo y/N)]: " in </dev/tty
  in="${in:-$d}"; [[ "${in,,}" == y* ]]
}

write_env(){ # write_env file KEY=VALUE ...  (mode 600, values single-quoted)
  local f="$1"; shift
  mkdir -p "$(dirname "$f")"; chmod 700 "$(dirname "$f")"
  ( umask 077; : >"$f.tmp"
    for kv in "$@"; do printf "%s='%s'\n" "${kv%%=*}" "$(printf '%s' "${kv#*=}" | sed "s/'/'\\\\''/g")" >>"$f.tmp"; done )
  mv "$f.tmp" "$f"; chmod 600 "$f"
}
# shellcheck disable=SC1090  # env file path is a runtime argument
load_env(){ [[ -f "$1" ]] && { set -a; . "$1"; set +a; }; return 0; }

# --- Prechecks ---------------------------------------------------------------
[[ $EUID -eq 0 ]] || fail "This script must be run as root (or via sudo)."
if [[ -f /etc/pve/.version ]] || command -v pveversion >/dev/null 2>&1; then
  fail "Run this on the Docker VM, not the Proxmox host."
fi
if ! command -v docker >/dev/null; then
  have_tty || fail "Docker not found. Install it first: setup-docker.sh"
  read -rp "Docker is not installed. Install it now? [Y/n]: " c </dev/tty || c=n
  [[ "${c:-y}" =~ ^[Yy]$ ]] || fail "Docker is required."
  bash -c "$(wget -qLO- "https://github.com/therepos/proxmox/raw/main/apps/setup-docker.sh?$(date +%s)")" \
    || fail "Docker install failed."
  command -v docker >/dev/null || fail "Docker still not found."
fi
command -v python3 >/dev/null || fail "python3 not found"
[[ -S /var/run/docker.sock ]] || fail "Docker socket missing: /var/run/docker.sock"
[[ -n "${HOST_BIND}" ]] && mkdir -p "${HOST_BIND}"

load_env "$CONF_DIR/github.env"
load_env "$CONF_DIR/portainer.env"
load_env "$CONF_DIR/backup.env"
load_env "$MAIL_CONF"
GH_REPO="${GH_REPO:-$GH_REPO_DEFAULT}"
BK_REPO="${BK_REPO:-$BK_REPO_DEFAULT}"
if [[ "${BK_REPO,,}" == "${GH_REPO,,}" ]]; then   # stacks clone GH_REPO, so backups there snowball in size
  warn "Backups went to ${GH_REPO} (the compose repo); now ${BK_REPO_DEFAULT}"
  BK_REPO="$BK_REPO_DEFAULT"
  if [[ -f "$CONF_DIR/github.env" ]]; then
    sed -i '/^BK_REPO=/d' "$CONF_DIR/github.env" && echo "BK_REPO=$BK_REPO" >>"$CONF_DIR/github.env"
  fi
fi

exists_container(){ docker ps -a --format '{{.Names}}' | grep -qx "$NAME"; }
timer_on(){ systemctl is-enabled "$TIMER.timer" >/dev/null 2>&1; }

# --- Engine: Portainer, GitHub and mail API calls ------------------------------
engine(){ # engine <action> [args]  — secrets are passed via environment, never argv
  local py rc=0; py="$(mktemp)"
  cat >"$py" <<'PY'
import base64, datetime, hashlib, json, os, re, secrets, smtplib, ssl, string, sys, time
import urllib.error, urllib.request
from email.message import EmailMessage

E = os.environ
P = E.get("PORTAINER_URL", "https://127.0.0.1:9443").rstrip("/")
GHAPI = E.get("GH_API", "https://api.github.com").rstrip("/")
REPO = E.get("GH_REPO", "")       # compose files
BKREPO = E.get("BK_REPO", REPO)   # encrypted backups
BRANCH = E.get("GH_BRANCH", "main")
BFILE = E.get("BACKUP_FILE", "portainer/portainer-backup.tar.gz")
BMETA = BFILE.rsplit(".tar.gz", 1)[0] + ".json"
MAX_MB = float(E.get("BACKUP_MAX_MB") or 25)   # a healthy backup is ~2 MB; bigger means junk got into /data
PART = 20_000_000   # GitHub contents API rejects large bodies (413); split bigger backups into parts
def part_name(i): return f"{BFILE}.part{i:02d}"
COLOR = bool(E.get("FORCE_COLOR") or sys.stdout.isatty())
def c(code, tag, m, err=False):
    s = f"\033[1;{code}m{tag}\033[0m" if COLOR else tag
    print(f"{s} {m}", file=sys.stderr if err else sys.stdout, flush=True)
ok   = lambda m: c(32, "[ OK ]", m)
info = lambda m: c(36, "[INFO]", m)
warn = lambda m: c(33, "[WARN]", m, True)
class Fail(Exception): pass
def fail(m): raise Fail(m)

CTX = ssl.create_default_context(); CTX.check_hostname = False; CTX.verify_mode = ssl.CERT_NONE
def http(method, url, body=None, headers=None, raw=False, data=None, timeout=600, ctx=CTX):
    h = dict(headers or {})
    if body is not None: data = json.dumps(body).encode(); h.setdefault("Content-Type", "application/json")
    req = urllib.request.Request(url, method=method, headers=h, data=data)
    with urllib.request.urlopen(req, context=ctx, timeout=timeout) as r:
        d = r.read()
        return d if raw else (json.loads(d) if d else None)
def errtext(e):
    try: return e.read().decode()[:300]
    except Exception: return str(e)

# ---- Portainer ----
def phdr():
    t = E.get("PORTAINER_TOKEN")
    if not t: fail("No Portainer API token")
    return {"X-API-Key": t}
def api(method, path, body=None, **kw):
    try: return http(method, P + "/api" + path, body, phdr(), **kw)
    except urllib.error.HTTPError as e:
        if e.code == 401: fail("Portainer API token no longer valid; run setup-portainer.sh to log in again")
        raise
def endpoint_id():
    eps = api("GET", "/endpoints")
    if len(eps) == 1: return eps[0]["Id"]
    local = [e for e in eps if str(e.get("URL", "")).startswith("unix://")]
    if len(local) == 1: return local[0]["Id"]
    fail("Several Portainer environments found; cannot pick one automatically")
def stacks(): return api("GET", "/stacks") or []
def wait_up(seconds=120):
    t0 = time.time()
    while time.time() - t0 < seconds:
        try: return http("GET", P + "/api/system/status", timeout=5)["Version"]
        except Exception: time.sleep(2)
    fail(f"Portainer did not answer at {P}")

# ---- GitHub ----
def ghdr(accept="application/vnd.github+json"):
    return {"Authorization": "Bearer " + E.get("GH_PAT", ""), "Accept": accept, "User-Agent": "portainer-setup",
            "X-GitHub-Api-Version": "2022-11-28"}
def repo_url(): return f"https://github.com/{REPO}"
def gh_tree(repo=None):
    repo = repo or REPO
    try: t = http("GET", f"{GHAPI}/repos/{repo}/git/trees/{BRANCH}?recursive=1", headers=ghdr(), timeout=30, ctx=None)
    except urllib.error.HTTPError as e:
        if e.code == 409 and repo == BKREPO: return set()      # empty repo (no commits yet)
        fail(f"GitHub PAT cannot read {repo} ({e.code}). Needs Repository access: {repo}, Contents: Read and write")
    return {x["path"] for x in t.get("tree", []) if x.get("type") == "blob"}
def gh_get(path, raw=True, repo=None):
    return http("GET", f"{GHAPI}/repos/{repo or REPO}/contents/{path}?ref={BRANCH}",
                headers=ghdr("application/vnd.github.raw" if raw else "application/vnd.github+json"),
                raw=raw, timeout=120, ctx=None)
def gh_put(path, content_bytes, message, repo=None):
    repo = repo or REPO; sha = None
    try: sha = gh_get(path, raw=False, repo=repo).get("sha")
    except urllib.error.HTTPError as e:
        if e.code != 404: raise
    body = {"message": message, "content": base64.b64encode(content_bytes).decode(), "branch": BRANCH}
    if sha: body["sha"] = sha
    try: http("PUT", f"{GHAPI}/repos/{repo}/contents/{path}", body, ghdr(), timeout=300, ctx=None)
    except urllib.error.HTTPError as e:
        if e.code in (401, 403, 404):
            fail(f"GitHub PAT cannot write to {repo} ({e.code}). Needs Repository access: {repo}, Contents: Read and write")
        if e.code == 413: fail(f"GitHub rejected {path} as too large ({len(content_bytes)/1e6:.1f} MB)")
        raise
def gh_delete(path, message, repo=None):
    repo = repo or REPO
    try: sha = gh_get(path, raw=False, repo=repo)["sha"]
    except urllib.error.HTTPError as e:
        if e.code == 404: return
        raise
    http("DELETE", f"{GHAPI}/repos/{repo}/contents/{path}", {"message": message, "sha": sha, "branch": BRANCH},
         ghdr(), timeout=60, ctx=None)

# ---- Mail ----
def send_mail(subject, body):
    need = ["SMTP_HOST", "SMTP_USERNAME", "SMTP_PASSWORD", "ALERT_TO"]
    if not all(E.get(k) for k in need): return False
    m = EmailMessage(); m["Subject"] = subject; m["From"] = E.get("SMTP_FROM") or E["SMTP_USERNAME"]; m["To"] = E["ALERT_TO"]
    m.set_content(body)
    port = int(E.get("SMTP_PORT") or 587)
    if (E.get("SMTP_SECURITY") or "starttls") == "force_tls" or port == 465:
        s = smtplib.SMTP_SSL(E["SMTP_HOST"], port, timeout=30)
    else:
        s = smtplib.SMTP(E["SMTP_HOST"], port, timeout=30)
        if (E.get("SMTP_SECURITY") or "starttls") != "off": s.starttls()
    with s:
        s.login(E["SMTP_USERNAME"], E["SMTP_PASSWORD"]); s.send_message(m)
    return True

# ---- tty prompts (stdin is not usable under bash -c "$(wget …)") ----
TTY_FD = None
def tty_in(prompt, secret=False):
    """Read one line from the terminal, byte by byte, so nothing typed ahead is swallowed."""
    global TTY_FD
    if TTY_FD is None:
        try: TTY_FD = os.open("/dev/tty", os.O_RDWR | os.O_NOCTTY)
        except OSError: return None
    os.write(TTY_FD, prompt.encode())
    old = None
    if secret:
        import termios
        try:
            old = termios.tcgetattr(TTY_FD); new = termios.tcgetattr(TTY_FD)
            new[3] &= ~termios.ECHO; termios.tcsetattr(TTY_FD, termios.TCSADRAIN, new)
        except termios.error: old = None
    buf = b""
    try:
        while True:
            ch = os.read(TTY_FD, 1)
            if not ch: return None if not buf else buf.decode()
            if ch == b"\n": break
            buf += ch
    finally:
        if old is not None:
            import termios; termios.tcsetattr(TTY_FD, termios.TCSADRAIN, old); os.write(TTY_FD, b"\n")
    return buf.decode().rstrip("\r")

# ================= actions =================
def a_wait_up():
    print(wait_up())

def a_setup_token():
    # Portainer >= 2.45 prints a one-time setup token in its startup log
    import subprocess
    logs = subprocess.run(["docker", "logs", E.get("NAME", "portainer")], capture_output=True, text=True)
    toks = re.findall(r"setup_token=([0-9a-f]{64})", logs.stdout + logs.stderr)
    print(toks[-1] if toks else "")

def a_init_admin():
    h = {"X-Setup-Token": E.get("SETUP_TOKEN", "")} if E.get("SETUP_TOKEN") else {}
    try: http("POST", P + "/api/users/admin/init", {"Username": E["ADMIN_USER"], "Password": E["ADMIN_PASS"]}, h, timeout=30)
    except urllib.error.HTTPError as e: fail(f"Admin account not created ({e.code}): {errtext(e)}")
    ok("Admin account created")

def a_make_token():
    try:
        jwt = http("POST", P + "/api/auth", {"username": E["P_USER"], "password": E["P_PASS"]}, timeout=30)["jwt"]
    except urllib.error.HTTPError as e: fail(f"Portainer login failed ({e.code})")
    h = {"Authorization": "Bearer " + jwt}
    me = http("GET", P + "/api/users/me", headers=h, timeout=30)
    desc = f"portainer-setup {datetime.date.today()}"
    r = http("POST", P + f"/api/users/{me['Id']}/tokens", {"password": E["P_PASS"], "description": desc}, h, timeout=30)
    print(r["rawAPIKey"])

def a_check_token():
    try: api("GET", "/users/me"); return
    except Exception: sys.exit(3)

def a_check_pat():
    gh_tree(); 
    if BKREPO != REPO: gh_tree(BKREPO)
    ok(f"PAT works ({REPO}, {BKREPO})" if BKREPO != REPO else f"PAT works ({REPO})")

def a_update_source():
    # Portainer keeps its own copy of the PAT on the git source shared by the stacks
    url = repo_url().lower()
    src = api("GET", "/gitops/sources?type=git")
    src = src.get("items", src) if isinstance(src, dict) else src
    hit = [s for s in src if ((s.get("git") or {}).get("URL", "").rstrip("/").removesuffix(".git").lower() == url)]
    for s in hit:
        api("PUT", f"/gitops/sources/{s['id']}", {"authentication": {"username": REPO.split("/")[0], "password": E["GH_PAT"]}})
    n = sum(1 for s in stacks() if (s.get("GitConfig") or {}).get("URL", "").rstrip("/").removesuffix(".git").lower() == url)
    if hit: ok(f"Portainer updated ({n} stacks)")

# ---- add stacks ----
VAR_RE = re.compile(r"(?<!\$)\$\{([A-Za-z_][A-Za-z0-9_]*)(?::?-([^}]*))?\}")   # $${X} is an escaped $, not a variable
def compose_vars(text):
    """[(name, compose_default, hint)] in order of first appearance."""
    out, seen = [], set()
    for line in text.splitlines():
        code, _, comment = line.partition("#")
        m_h = re.search(r"#\s*hint:\s*(.+)$", line)
        hint = m_h.group(1).strip() if m_h else ""
        for m in VAR_RE.finditer(code):
            if m.group(1) in seen: continue
            seen.add(m.group(1)); out.append((m.group(1), m.group(2), hint))
    return out
def label(name, cdef, hint):
    parts = []
    is_random = hint.lower().split(";")[-1].strip() == "random" or hint.lower() == "random"
    eg = [p.strip() for p in hint.split(";") if p.strip() and p.strip().lower() != "random"]
    parts += eg
    if is_random: parts.append("default: random")
    elif cdef not in (None, ""): parts.append(f"default: {cdef}")
    return (f"{name} ({', '.join(parts)})" if parts else name), is_random
def rand_secret(n=32):
    a = string.ascii_letters + string.digits
    return "".join(secrets.choice(a) for _ in range(n))
def parse_pick(text, n):
    text = (text or "").strip().lower()
    if text == "all": return list(range(1, n + 1))
    out = set()
    for tok in re.split(r"[\s,]+", text):
        if not tok: continue
        m = re.fullmatch(r"(\d+)(?:-(\d+))?", tok)
        if not m: return None
        a, b = int(m.group(1)), int(m.group(2) or m.group(1))
        if a < 1 or b > n or a > b: return None
        out.update(range(a, b + 1))
    return sorted(out) or None
def pick_apps(free):
    print("Apps:")
    w = len(str(len(free))); cols = 3; rows = -(-len(free) // cols)
    for r in range(rows):
        print("".join(f"  {i+1:>{w}}) {free[i]:<18}" for i in range(r, len(free), rows)))
    while True:
        ans = tty_in("Select (e.g. 1 3 5, 2-4, all): ")
        if ans is None: fail("No selection received; pass names instead, e.g. add jellyfin vaultwarden")
        if ans.strip() in ("", "0"): return []
        idx = parse_pick(ans, len(free))
        if idx: return [free[i - 1] for i in idx]
        print(f"  Use numbers 1-{len(free)}, ranges like 2-4, or all.")

def a_add(names):
    eid = endpoint_id()
    deployed = {s["Name"].lower() for s in stacks()}
    tree = gh_tree()
    avail = sorted(f[:-len("-compose.yml")] for f in tree if f.endswith("-compose.yml") and "/" not in f)
    if not names:
        free = [a for a in avail if a not in deployed]
        if not free: ok("Every app in the repo is already deployed"); return
        names = pick_apps(free)
        if not names: info("Nothing selected"); return
    names = [n.strip().lower() for n in names]
    bad = [n for n in names if n not in avail]
    if bad: fail(f"Not in repo: {', '.join(bad)}. Available: {', '.join(avail)}")
    for n in [n for n in names if n in deployed]: info(f"{n} already deployed, skipped")
    names = [n for n in names if n not in deployed]
    plan, generated = [], []
    for n in names:   # collect every value before creating anything
        vars_ = compose_vars(gh_get(f"{n}-compose.yml").decode())
        env = []
        if vars_:
            print(f"{n} (Enter = default):")
            for name, cdef, hint in vars_:
                lab, is_random = label(name, cdef, hint)
                val = E.get(name)
                if val is None:
                    val = tty_in(f"  {lab} = ", secret=bool(re.search(r"PASS|SECRET|TOKEN|KEY", name)) and not is_random)
                    if val is None:                       # no terminal: take the default if there is one
                        if is_random or cdef not in (None, ""): val = ""
                        else: fail(f"No terminal to ask for {name}; pass it as a variable, e.g. {name}=...")
                if val == "":
                    if is_random: val = rand_secret(); generated.append((n, name, val))
                    elif cdef not in (None, ""): continue           # compose default applies
                    else: warn(f"{n}: {name} left empty")
                env.append({"name": name, "value": val})
        plan.append((n, env))
    failed = []
    for n, env in plan:
        body = {"name": n, "repositoryURL": repo_url(), "repositoryReferenceName": f"refs/heads/{BRANCH}",
                "composeFile": f"{n}-compose.yml", "env": env, "tlsskipVerify": False,
                "repositoryAuthentication": True, "repositoryUsername": REPO.split("/")[0], "repositoryPassword": E["GH_PAT"]}
        try: api("POST", f"/stacks/create/standalone/repository?endpointId={eid}", body); ok(n)
        except urllib.error.HTTPError as e: failed.append(n); warn(f"{n} FAILED {e.code}: {errtext(e)}")
    if generated:
        print("Generated values (also in Portainer → stack → Environment variables):")
        for n, k, v in generated: print(f"  {n}: {k} = {v}")
    if failed: fail(f"{len(failed)} app(s) failed: {', '.join(failed)}")

# ---- backup ----
def snapshot():
    """Hashes only (never values): one per stack, one for users, one overall."""
    h = lambda o: hashlib.sha256(json.dumps(o, sort_keys=True).encode()).hexdigest()
    per = {}
    for s_ in stacks():
        g = s_.get("GitConfig") or {}
        per[s_["Name"]] = h([s_.get("Env"), s_.get("Type"), [g.get(k) for k in ("URL", "ConfigFilePath", "ReferenceName")]])
    users = h(sorted((u.get("Username"), u.get("Role")) for u in api("GET", "/users")))
    return per, users, h([per, users])

def describe(prev, per, users):
    if not prev.get("fingerprint"): return f"First backup ({len(per)} stack{'' if len(per) == 1 else 's'})"
    old = prev.get("stacks_hash")
    if old is None: return f"Updated ({len(per)} stack{'' if len(per) == 1 else 's'})"
    tok = [f"+{n}" for n in sorted(set(per) - set(old))] + [f"-{n}" for n in sorted(set(old) - set(per))] + \
          [f"~{n}" for n in sorted(set(per) & set(old)) if per[n] != old[n]]
    d = " ".join(tok)
    if users != prev.get("users_hash"): d = f"{d}, users changed" if d else "Users changed"
    return d or "Settings changed"

def state_path(): return os.path.join(E.get("STATE_DIR", "/var/lib/portainer-setup"), "state.json")
def state():
    try: return json.load(open(state_path()))
    except Exception: return {}
def save_state(**kw):
    s = state(); s.update(kw); os.makedirs(os.path.dirname(state_path()), exist_ok=True)
    json.dump(s, open(state_path(), "w"))

def do_backup(force):
    """-> (action, MB, detail): ('Pushed', 1.3, '+jellyfin') or ('Skipped', 0.0, 'No changes')"""
    per, users, fp = snapshot()
    try: meta = json.loads(gh_get(BMETA, repo=BKREPO).decode())
    except urllib.error.HTTPError as e:
        if e.code in (401, 403): fail(f"GitHub PAT cannot read {BKREPO} ({e.code})")
        meta = {}
    if not force and meta.get("fingerprint") == fp:
        return "Skipped", 0.0, "No changes"
    detail = describe(meta, per, users)
    if detail == "Settings changed" and meta.get("fingerprint") == fp: detail = "No changes (forced)"
    if BKREPO.lower() == REPO.lower():
        fail(f"Backups must not go to {REPO}: every stack clones it, so each backup would contain the last one")
    data = api("POST", "/backup", {"Password": E["BACKUP_PASSWORD"]}, raw=True)
    if len(data) > MAX_MB * 1e6:
        fail(f"Backup is {len(data)/1e6:.0f} MB (limit {MAX_MB:.0f} MB; normally ~2 MB), not uploaded. "
             f"Usually a large file in {REPO} (each stack keeps a copy). Check: "
             "docker run --rm -v portainer_data:/d alpine du -sh /d/compose")
    now = datetime.datetime.now().strftime("%Y-%m-%d %H:%M")
    ver = http("GET", P + "/api/system/status", timeout=10)["Version"]
    chunks = [data[i:i + PART] for i in range(0, len(data), PART)] or [b""]
    if len(chunks) == 1:
        gh_put(BFILE, data, f"Portainer backup {now}", repo=BKREPO)
        keep = {BFILE}
    else:
        for i, c in enumerate(chunks, 1):
            gh_put(part_name(i), c, f"Portainer backup {now} (part {i}/{len(chunks)})", repo=BKREPO)
        keep = {part_name(i) for i in range(1, len(chunks) + 1)}
    gh_put(BMETA, json.dumps({"created": now, "portainer_version": ver, "stacks": len(per), "fingerprint": fp,
                              "parts": len(chunks), "size": len(data), "sha256": hashlib.sha256(data).hexdigest(),
                              "stacks_hash": per, "users_hash": users}, indent=1).encode(), f"Portainer backup {now} (meta)", repo=BKREPO)
    for f in sorted(gh_tree(BKREPO)):   # drop leftovers from an earlier single-file / multi-part layout
        if (f == BFILE or f.startswith(BFILE + ".part")) and f not in keep:
            gh_delete(f, f"Portainer backup {now} (remove stale {os.path.basename(f)})", repo=BKREPO)
    return "Pushed", len(data) / 1e6, detail

def line(action, mb, detail): return f"{action:<8} {mb:.1f} MB  {detail}"

def a_backup(force=False):
    action, mb, detail = do_backup(force)
    ok(f"{action} {mb:.1f} MB: {detail}")
    save_state(last_run=time.time(), last_result="ok")

def a_backup_run():
    host = os.uname().nodename
    try:
        action, mb, detail = do_backup(False)
        save_state(last_run=time.time(), last_result="ok")
        print(line(action, mb, detail), flush=True)
        st = state()
        if time.time() - st.get("last_ok_mail", 0) > 7 * 86400 - 3600:
            if send_mail(f"[{host}] Backups OK", f"Portainer backup is working.\nLast run: {line(action, mb, detail)}\nRepo: {BKREPO}/{BFILE}\n"):
                save_state(last_ok_mail=time.time())
    except Exception as e:
        msg = str(e) if isinstance(e, Fail) else f"{type(e).__name__}: {e}"
        save_state(last_run=time.time(), last_result="failed: " + msg)
        print(line("Failed", 0.0, msg), flush=True)
        hint = ""
        if "PAT" in msg: hint = "\nFix: run setup-portainer.sh and choose Settings > Change GitHub PAT"
        elif "token" in msg.lower() or "401" in msg: hint = "\nFix: run setup-portainer.sh (it asks you to log in to Portainer once)"
        try: send_mail(f"[{host}] Portainer backup FAILED", f"{msg}{hint}\n")
        except Exception as m: print(f"alert email failed too: {m}", file=sys.stderr)
        sys.exit(1)

def a_backup_status():
    st = state()
    if not st.get("last_run"): print("never run"); return
    t = datetime.datetime.fromtimestamp(st["last_run"]).strftime("%Y-%m-%d %H:%M")
    r = st.get("last_result", "?")
    print(f"last: {t} {'OK' if r == 'ok' else 'FAILED'}")

# ---- restore ----
def a_restore_fetch(path):
    try: meta = json.loads(gh_get(BMETA, repo=BKREPO).decode())
    except urllib.error.HTTPError as e:
        if e.code in (404, 409): fail(f"No backup found in {BKREPO}/{os.path.dirname(BFILE)}")
        raise
    n = int(meta.get("parts") or 1)
    data = gh_get(BFILE, repo=BKREPO) if n == 1 else b"".join(gh_get(part_name(i), repo=BKREPO) for i in range(1, n + 1))
    if meta.get("sha256") and hashlib.sha256(data).hexdigest() != meta["sha256"]:
        fail("Downloaded backup is incomplete or corrupt (checksum mismatch)")
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "wb") as f: f.write(data)
    cur = wait_up()
    print(json.dumps({"created": meta.get("created"), "version": meta.get("portainer_version"), "current": cur}))

def a_restore_post(path):
    bnd = "----portainersetup" + secrets.token_hex(8)
    blob = open(path, "rb").read()
    body = (f"--{bnd}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"portainer-backup.tar.gz\"\r\n"
            f"Content-Type: application/gzip\r\n\r\n").encode() + blob + \
           (f"\r\n--{bnd}\r\nContent-Disposition: form-data; name=\"password\"\r\n\r\n{E.get('BACKUP_PASSWORD','')}\r\n--{bnd}--\r\n").encode()
    h = {"Content-Type": f"multipart/form-data; boundary={bnd}"}
    if E.get("SETUP_TOKEN"): h["X-Setup-Token"] = E["SETUP_TOKEN"]
    try: http("POST", P + "/api/restore", headers=h, data=body, raw=True, timeout=300)
    except urllib.error.HTTPError as e:
        t = errtext(e)
        if "password" in t.lower() or "decrypt" in t.lower() or "gzip" in t.lower(): fail("Wrong backup password")
        fail(f"Restore failed ({e.code}): {t}")
    time.sleep(5); wait_up(180)   # Portainer restarts itself after a restore
    ok("Portainer restored")

def a_redeploy_all():
    eid = endpoint_id(); failed = []
    st = sorted(stacks(), key=lambda s: s["Name"])
    for s in st:
        try:
            if s.get("GitConfig"):
                api("PUT", f"/stacks/{s['Id']}/git/redeploy?endpointId={eid}", {"RepullImageAndRedeploy": False})
            else:
                try: api("POST", f"/stacks/{s['Id']}/start?endpointId={eid}")
                except urllib.error.HTTPError as e:
                    if e.code != 400: raise          # 400 = already running
            ok(s["Name"])
        except urllib.error.HTTPError as e:
            failed.append(s["Name"]); warn(f"{s['Name']} FAILED {e.code}: {errtext(e)}")
    if failed: fail(f"{len(failed)} stack(s) failed: {', '.join(failed)}. Retry them in Portainer (Pull and redeploy).")

def a_stack_names():
    for s in sorted(stacks(), key=lambda s: s["Name"]): print(s["Name"])

def a_mail_test():
    host = os.uname().nodename
    try:
        if not send_mail(f"[{host}] Test alert", "Alert email is working.\n"): fail("Email settings incomplete")
    except Exception as e:
        if isinstance(e, Fail): raise
        fail(f"Email not sent: {e}")
    ok("Test email sent. Check your inbox.")

act, args = sys.argv[1], sys.argv[2:]
try:
    {"wait-up": a_wait_up, "setup-token": a_setup_token, "init-admin": a_init_admin, "make-token": a_make_token,
     "check-token": a_check_token, "check-pat": a_check_pat, "update-source": a_update_source,
     "add": lambda: a_add(args), "backup": lambda: a_backup("--force" in args), "backup-run": a_backup_run,
     "backup-status": a_backup_status, "restore-fetch": lambda: a_restore_fetch(args[0]),
     "restore-post": lambda: a_restore_post(args[0]), "redeploy-all": a_redeploy_all, "stack-names": a_stack_names, "mail-test": a_mail_test}[act]()
except Fail as e:
    c(31, "[FAIL]", str(e), True); sys.exit(1)
except urllib.error.URLError as e:
    c(31, "[FAIL]", f"Network error: {getattr(e, 'reason', e)}", True); sys.exit(1)
PY
  PORTAINER_URL="$PORTAINER_URL" GH_REPO="$GH_REPO" BK_REPO="$BK_REPO" GH_BRANCH="$GH_BRANCH" BACKUP_FILE="$BACKUP_FILE" \
    STATE_DIR="$STATE_DIR" NAME="$NAME" python3 "$py" "$@" || rc=$?
  rm -f "$py"
  return "$rc"
}

# --- Portainer container -----------------------------------------------------
start_portainer(){
  local sock_gid; sock_gid="$(stat -c '%g' /var/run/docker.sock)"
  docker volume inspect portainer_data >/dev/null 2>&1 || docker volume create portainer_data >/dev/null
  docker rm -f "${NAME}" >/dev/null 2>&1 || true
  local -a bind=()
  [[ -n "${HOST_BIND}" ]] && bind=(-v "${HOST_BIND}:/mnt/sec/apps")
  docker run -d --name "${NAME}" \
    --pull=always --restart=always \
    --security-opt apparmor=unconfined \
    --security-opt seccomp=unconfined \
    -p ${PORT_HTTPS}:${PORT_HTTPS} \
    -v /var/run/docker.sock:/var/run/docker.sock \
    -v portainer_data:/data \
    "${bind[@]}" \
    --group-add "${sock_gid}" \
    "${IMAGE}" \
    -H unix:///var/run/docker.sock >/dev/null
  engine wait-up >/dev/null || fail "Container failed to start"
  local ip; ip=$(hostname -I | awk '{print $1}')
  ok "Portainer is up at https://${ip}:${PORT_HTTPS}"
}

# --- Credentials -----------------------------------------------------------------
need_pat(){ # ensure a working PAT is stored; re-ask if the stored one stopped working
  if [[ -n "${GH_PAT:-}" ]] && engine check-pat >/dev/null 2>&1; then return; fi
  [[ -n "${GH_PAT:-}" ]] && warn "Stored GitHub PAT no longer works"
  have_tty || fail "GitHub PAT missing or invalid; run setup-portainer in a terminal"
  while true; do
    GH_PAT="$(ask_secret "GitHub PAT for ${GH_REPO} + ${BK_REPO} (Contents: Read and write)")"; export GH_PAT
    engine check-pat && break
  done
  write_env "$CONF_DIR/github.env" "GH_REPO=$GH_REPO" "BK_REPO=$BK_REPO" "GH_PAT=$GH_PAT"
  if [[ -n "${PORTAINER_TOKEN:-}" ]] && engine check-token 2>/dev/null; then engine update-source || true; fi
}

need_token(){ # ensure a working Portainer API token is stored
  if [[ -n "${PORTAINER_TOKEN:-}" ]] && engine check-token 2>/dev/null; then return; fi
  have_tty || fail "Portainer API token missing or bad; run setup-portainer in a terminal"
  local u p t
  while true; do
    u="$(ask 'Portainer username' admin)"; p="$(ask_secret 'Portainer password')"
    t="$(P_USER="$u" P_PASS="$p" engine make-token)" && break
  done
  PORTAINER_TOKEN="$t"; export PORTAINER_TOKEN
  write_env "$CONF_DIR/portainer.env" "PORTAINER_TOKEN=$PORTAINER_TOKEN"
}

need_mail(){ # alert email settings, shared with setup-backup.sh
  [[ -n "${SMTP_HOST:-}" && -n "${SMTP_PASSWORD:-}" && -n "${ALERT_TO:-}" ]] && return
  setup_mail
}
setup_mail(){
  local pw
  echo "Alert email (Enter = default):"
  SMTP_HOST="$(askv '  SMTP_HOST' "${SMTP_HOST:-smtp.zoho.com}")"
  SMTP_PORT="$(askv '  SMTP_PORT' "${SMTP_PORT:-587}")"
  SMTP_SECURITY="${SMTP_SECURITY:-starttls}"
  SMTP_USERNAME="$(askv '  SMTP_USERNAME' "${SMTP_USERNAME:-}" admin@example.com)"
  read -rsp "  SMTP_PASSWORD = " pw </dev/tty; echo >/dev/tty
  SMTP_PASSWORD="${pw:-${SMTP_PASSWORD:-}}"
  ALERT_TO="$(askv '  ALERT_TO' "${ALERT_TO:-$SMTP_USERNAME}")"
  export SMTP_HOST SMTP_PORT SMTP_SECURITY SMTP_USERNAME SMTP_PASSWORD ALERT_TO
  write_env "$MAIL_CONF" "SMTP_HOST=$SMTP_HOST" "SMTP_PORT=$SMTP_PORT" "SMTP_SECURITY=$SMTP_SECURITY" \
    "SMTP_USERNAME=$SMTP_USERNAME" "SMTP_PASSWORD=$SMTP_PASSWORD" "ALERT_TO=$ALERT_TO"
  engine mail-test || warn "Fix with Settings → Change alert email"
}

save_backup_env(){ write_env "$CONF_DIR/backup.env" "BACKUP_PASSWORD=${BACKUP_PASSWORD:-}" "BACKUP_TIME=$BACKUP_TIME"; }

need_backup_password(){
  [[ -n "${BACKUP_PASSWORD:-}" ]] && return
  BACKUP_PASSWORD="$(ask_new_secret 'Backup password')"; export BACKUP_PASSWORD
  save_backup_env
}

# --- Nightly backup timer ------------------------------------------------------
# The service runs the latest script from GitHub; a failed download fails the run.
write_service(){
  cat >"$UNIT_DIR/$TIMER.service" <<EOF
[Unit]
Description=Portainer backup to GitHub
After=docker.service network-online.target
Wants=network-online.target
[Service]
Type=oneshot
ExecStart=/bin/bash -c 'src=\$\$(wget -qLO- "$SCRIPT_URL?\$\$(date +%%s)") && [ -n "\$\$src" ] || { echo "Failed   0.0 MB  could not download setup-portainer.sh from GitHub"; exit 1; }; exec bash -c "\$\$src" setup-portainer backup-run'
EOF
}
# Older installs ran a local copy: remove it and point the service at GitHub.
migrate_self(){
  [[ -f "$OLD_SELF" ]] && rm -f "$OLD_SELF"
  if [[ -f "$UNIT_DIR/$TIMER.service" ]] && grep -qF "$OLD_SELF" "$UNIT_DIR/$TIMER.service"; then
    write_service; systemctl daemon-reload
  fi
  return 0
}
timer_enable(){
  migrate_self
  write_service
  cat >$UNIT_DIR/$TIMER.timer <<EOF
[Unit]
Description=Nightly Portainer backup
[Timer]
OnCalendar=*-*-* ${BACKUP_TIME}:00
Persistent=true
RandomizedDelaySec=5m
[Install]
WantedBy=timers.target
EOF
  systemctl daemon-reload
  systemctl enable --now "$TIMER.timer" >/dev/null 2>&1
  ok "Nightly at ${BACKUP_TIME}, email on failure only"
}
timer_disable(){
  systemctl disable --now "$TIMER.timer" >/dev/null 2>&1 || true
  rm -f $UNIT_DIR/$TIMER.service $UNIT_DIR/$TIMER.timer
  systemctl daemon-reload
  ok "Nightly backup turned off"
}

turn_on_backup(){
  need_token; need_pat; need_backup_password; need_mail
  engine backup --force || fail "Test backup failed; nightly backup not turned on"
  timer_enable
}

# --- Flows ----------------------------------------------------------------------
# App data comes from setup-backup.sh (separate tool): "restore <app>" exits 0 when
# restored, 3 when it has no backup for that app, anything else on failure.
BACKUP_TOOL_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-backup.sh"

restore_app_data(){ # restore_app_data <stack...>
  local body app rc restored=0 skipped=()
  body="$(wget -qLO- "${BACKUP_TOOL_URL}?$(date +%s)" 2>/dev/null)" || body=""
  if [[ -z "$body" ]]; then
    warn "No app data backups yet (setup-backup.sh); apps start with empty data"
    return 0
  fi
  for app in "$@"; do
    rc=0; bash -c "$body" setup-backup.sh restore "$app" || rc=$?
    case "$rc" in
      0) ok "App data restored: $app"; restored=$((restored + 1)) ;;
      3) skipped+=("$app") ;;
      *) warn "App data restore failed: $app" ;;
    esac
  done
  (( ${#skipped[@]} )) && info "No app data backup for: ${skipped[*]} (they start fresh)"
  info "App data restored for $restored of $# app(s)"
}

flow_restore(){ # flow_restore settings|all; Portainer must be freshly started (no admin yet)
  local mode="${1:-settings}"
  need_pat
  local f meta created ver cur pw tok
  f="$(mktemp)"
  meta="$(engine restore-fetch "$f")" || { rm -f "$f"; fail "Could not fetch backup"; }
  created="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["created"])' "$meta")"
  ver="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1]).get("version") or "?")' "$meta")"
  cur="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["current"])' "$meta")"
  info "Latest backup: ${created}"
  if [[ "$ver" != "?" ]] && [[ "$(printf '%s\n%s\n' "$ver" "$cur" | sort -V | head -1)" != "$ver" ]]; then
    warn "Backup is from Portainer ${ver}, newer than ${cur}: Update if it fails"
  fi
  while true; do
    pw="$(ask_secret 'Backup password')"
    engine wait-up >/dev/null; tok="$(engine setup-token)"
    if BACKUP_PASSWORD="$pw" SETUP_TOKEN="$tok" engine restore-post "$f"; then break; fi
    yesno "Try again?" y || { rm -f "$f"; fail "Restore cancelled"; }
  done
  rm -f "$f"
  BACKUP_PASSWORD="$pw"; export BACKUP_PASSWORD
  save_backup_env
  info "Log in with your Portainer account from the backup"
  PORTAINER_TOKEN=""; need_token
  engine update-source >/dev/null || true      # stacks pull with the current PAT
  if [[ "$mode" == all ]]; then
    local names=(); mapfile -t names < <(engine stack-names)
    (( ${#names[@]} )) && restore_app_data "${names[@]}"
  fi
  engine redeploy-all || true
  if yesno "Turn on nightly backup?" y; then need_mail; timer_enable; fi
  ok "Done. Log in with your account from the backup."
}

flow_fresh(){
  local u p tok
  u="$(ask 'Admin username' admin)"
  p="$(ask_new_secret 'Admin password (min 12 chars)' 12)"
  engine wait-up >/dev/null; tok="$(engine setup-token)"
  ADMIN_USER="$u" ADMIN_PASS="$p" SETUP_TOKEN="$tok" engine init-admin || fail "Admin account not created"
  PORTAINER_TOKEN="$(P_USER="$u" P_PASS="$p" engine make-token)" || fail "Could not create API token"
  export PORTAINER_TOKEN; write_env "$CONF_DIR/portainer.env" "PORTAINER_TOKEN=$PORTAINER_TOKEN"
  need_pat
  engine add || true
  yesno "Turn on nightly backup?" y && turn_on_backup
}

do_install(){
  start_portainer
  have_tty || { info "Finish setup by running setup-portainer in a terminal"; return; }
  menu "Restore from backup" "Start fresh" "Finish in the browser"
  case "$CHOICE" in
    "Restore from backup")   pick_restore ;;
    "Start fresh")           flow_fresh ;;
    "Finish in the browser") info "Open https://<host-ip>:${PORT_HTTPS} to finish setup in the browser" ;;
  esac
}

do_update(){
  info "Pulling ${IMAGE}…"
  docker pull "${IMAGE}" >/dev/null
  start_portainer
}

menu_backup(){
  local st state
  while true; do
    banner "Portainer > Backup"
    st="$(engine backup-status 2>/dev/null || echo '?')"
    if timer_on; then state=on; ok "Nightly backup at ${BACKUP_TIME}, ${st}"; else state=off; info "Nightly backup is off"; fi
    menu "Back up now" "Nightly backup|[$state]" "View log" "Back"
    case "$CHOICE" in
      "Back up now")    need_token; need_pat; need_backup_password; engine backup ;;
      "Nightly backup") if ! timer_on; then turn_on_backup
                        elif yesno "Turn off nightly backup?" n; then timer_disable; fi ;;
      "View log")       view_log ;;
      "Back")           return 0 ;;
    esac
  done
}

view_log(){ # last 20 nightly results, newest last
  local out
  out="$(journalctl -u "$TIMER.service" -n 200 --no-pager -o short-iso 2>/dev/null \
        | grep -E ': (Pushed|Skipped|Failed) |alert email' | tail -n 20)" || true
  if [[ -z "$out" ]]; then info "No nightly runs logged yet"; return; fi
  sed -E 's/^([0-9-]+)T([0-9:]{5})[^ ]* [^ ]+ [^:]+: /\1 \2  /' <<<"$out"
}

do_restore_installed(){
  info "Settings only starts apps empty; app data restores where backed up"
  menu "Settings only" "Settings and app data" "Back"
  case "$CHOICE" in
    "Settings only")         RESTORE_MODE=settings ;;
    "Settings and app data") RESTORE_MODE=all ;;
    "Back")                  return 0 ;;
  esac
  warn "This replaces Portainer's settings and stacks with the latest backup."
  yesno "Continue?" n || { info "Cancelled."; return; }
  if timer_on && [[ -n "${BACKUP_PASSWORD:-}" ]]; then
    info "Saving current state first…"; engine backup || warn "Pre-restore backup failed"
  fi
  docker rm -f "${NAME}" >/dev/null 2>&1 || true
  docker volume rm portainer_data >/dev/null 2>&1 || true
  start_portainer
  flow_restore "$RESTORE_MODE"
}

pick_restore(){ # restores into a fresh Portainer
  info "Settings only starts apps empty; app data restores where backed up"
  menu "Settings only" "Settings and app data"
  case "$CHOICE" in
    "Settings only")         flow_restore settings ;;
    "Settings and app data") flow_restore all ;;
  esac
}

menu_settings(){
  local old t tz
  while true; do
    banner "Portainer > Settings"
    info "Shortcut: '$(shortcut_name)' in a new shell runs the latest version"
    menu "Change GitHub PAT" "Change backup password" "Change backup time" \
         "Reset Portainer admin password" "Change alert email" "Shortcut|[$(shortcut_state)]" "Back"
    case "$CHOICE" in
      "Change GitHub PAT") old="${GH_PAT:-}"
         while true; do
           GH_PAT="$(ask_secret "GitHub PAT for ${GH_REPO} + ${BK_REPO} (Contents: Read and write)")"; export GH_PAT
           engine check-pat && break
         done
         write_env "$CONF_DIR/github.env" "GH_REPO=$GH_REPO" "BK_REPO=$BK_REPO" "GH_PAT=$GH_PAT"; ok "Saved for nightly backup"
         need_token; engine update-source
         [[ -n "$old" && "$old" != "$GH_PAT" ]] && info "Delete the old PAT on GitHub" ;;
      "Change backup password") BACKUP_PASSWORD="$(ask_new_secret 'New backup password')"; export BACKUP_PASSWORD
         save_backup_env
         need_token; need_pat; engine backup --force
         info "Older backups still need the old password" ;;
      "Change backup time") tz="$(date +%Z)"
         while true; do
           t="$(ask "Backup time, 24h server time ${tz}" "$BACKUP_TIME")"
           [[ "$t" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] && break
           echo "Use HH:MM, e.g. 02:15" >/dev/tty
         done
         BACKUP_TIME="$t"; save_backup_env
         if timer_on; then timer_enable; else ok "Saved. Turn on nightly backup under Backup."; fi ;;
      "Reset Portainer admin password")
         if yesno "Reset the original admin account's password?" n; then
           docker stop "$NAME" >/dev/null
           docker run --rm -v portainer_data:/data portainer/helper-reset-password 2>&1 | sed -n 's/.*\(Password succes.*\|Use the following.*\)/\1/p'
           docker start "$NAME" >/dev/null; engine wait-up >/dev/null
           ok "Log in with the password above, then change it in Portainer (My account)"
         fi ;;
      "Change alert email") setup_mail ;;
      "Shortcut") shortcut_toggle ;;
      "Back") return 0 ;;
    esac
  done
}

do_uninstall(){
  if have_tty; then yesno "Remove Portainer, its settings volume and nightly backup? (stacks keep running; GitHub backups are kept)" n || { info "Cancelled."; return; }
  else [[ "${CONFIRM:-}" == yes ]] || fail "Run with CONFIRM=yes to uninstall without a terminal"; fi
  timer_on && timer_disable
  docker rm -f "${NAME}" >/dev/null 2>&1 || true
  docker volume rm portainer_data >/dev/null 2>&1 || true
  docker images --format '{{.Repository}}:{{.Tag}}' | grep -i '^portainer/portainer-ce:' | xargs -r docker rmi -f >/dev/null 2>&1 || true
  rm -rf "$CONF_DIR" "$STATE_DIR" "$OLD_SELF"
  ok "Uninstalled Portainer (container, volume, images, saved secrets)"
  info "Alert email settings kept: $MAIL_CONF"
}

usage(){
  cat <<'EOF'
Usage:
  setup-portainer.sh                   # interactive menu (CLI)
  setup-portainer.sh install           # install, then set up in the menu
  setup-portainer.sh update
  setup-portainer.sh backup            # back up to GitHub now
  setup-portainer.sh add [app ...]     # deploy apps from the docker repo
  setup-portainer.sh uninstall         # CONFIRM=yes when no terminal
  setup-portainer.sh backup-run        # nightly job (systemd timer)

Piped from wget (Webmin custom command) — keep the '--' placeholder:
  bash -c "$(wget -qLO- .../setup-portainer.sh?$(date +%s))" -- update
EOF
}

run_action(){
  case "$1" in
    install)    exists_container && { info "Portainer is already installed"; return; }; do_install ;;
    update)     exists_container || fail "Portainer is not installed (try: install)"; do_update ;;
    backup)     need_token; need_pat; need_backup_password; engine backup ;;
    backup-run) engine backup-run ;;
    add)        shift; need_token; need_pat; engine add "$@" ;;
    uninstall)  do_uninstall ;;
    help|-h|--help) usage ;;
    *) usage >&2; fail "Unknown action '$1' (try: install|update|backup|add|uninstall)" ;;
  esac
}

# Parse optional CLI args (works in Webmin).
# Under `bash -c "$(wget …)" update` the word lands in $0 rather than $1, so
# accept it from there too — but only when it names a known action.
args=("$@")
if [[ $# -eq 0 ]]; then
  case "$0" in
    install|update|backup|backup-run|add|uninstall|help|-h|--help) args=("$0") ;;
  esac
fi
migrate_self
if (( ${#args[@]} )); then run_action "${args[@]}"; exit 0; fi

if ! have_tty; then
  usage >&2
  fail "No terminal for the interactive menu — pass an action (e.g. update)."
fi

main_menu(){
  banner "Portainer"
  if exists_container; then
    ok "Installed"
    menu "Update" "Backup" "Restore" "Add stack(s)" "Settings" "Uninstall"
    case "$CHOICE" in
      "Update")       do_update ;;
      "Backup")       menu_backup ;;
      "Restore")      do_restore_installed ;;
      "Add stack(s)") need_token; need_pat; engine add ;;
      "Settings")     menu_settings ;;
      "Uninstall")    do_uninstall ;;
    esac
  else
    info "Not installed"
    menu "Install"
    case "$CHOICE" in
      "Install") do_install ;;
    esac
  fi
}

while true; do main_menu; done
