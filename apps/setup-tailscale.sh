#!/usr/bin/env bash
# bash <(wget -qLO- https://github.com/therepos/proxmox/raw/main/apps/setup-tailscale.sh?$(date +%s))
# Name: Tailscale
# Purpose: Installs Tailscale subnet router LXC on Proxmox.
# =============================================================================
SCRIPT_VERSION="2026.12.25.1"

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
# >>> menu
declare -gA _MENU_LAST=() _MENU_ANCHOR=()
_MENU_TITLE=""; _MENU_FROM=""; _MENU_PENDING=0; _MENU_BACK=0; _MENU_FIRST=0; _MENU_ROW=""; _ROW=""
_MENU_KEYS="123456789abcdefghijklmnopqrstuvwxyz"; _MENU_LINES=0; MENU_RANGE=(); _MENU_STTY=""; _MENU_INT=""; _MENU_RAW=0; _MENU_SIG=0; _MENU_ENT=0; _MENU_VIA=""
# _MENU_HOME: Esc was pressed, so every menu with Back picks Back at once until the main menu shows
_MENU_HOME=0; _MENU_HOPS=0; _MENU_CHILD=0
# A supporting script run right after a menu choice continues that screen: the caller passes MENU_ROW and
# MENU_FROM (its _MENU_ROW and _MENU_FROM), so the first banner here replaces the "Title > Choice" banner.
if [[ -n "${MENU_ROW:-}" ]]; then _MENU_PENDING=1; _MENU_FIRST=1; _MENU_ROW="$MENU_ROW"; _MENU_FROM="${MENU_FROM:-}"; fi
[[ -z "${MENU_FROM+x}" ]] || _MENU_CHILD=1
unset MENU_ROW MENU_FROM
# 0: leave the script, and the caller too when it started this one from a menu
_menu_quit() { if (( _MENU_CHILD )); then exit 22; fi; exit 0; }
# A supporting script's Back from its own first menu: 21 when Esc is on its way to the caller's main menu
menu_leave() { if (( _MENU_HOME )); then exit 21; fi; exit 20; }
# After a supporting script's Back (exit 20), return to the caller's menu as a Back choice would: no Menu/Exit stop.
menu_back() { _MENU_PENDING=0; _MENU_BACK=1; }
# After an on/off row flipped: the same menu again at once, its row shows the result; a warning keeps the stop.
menu_stay() { (( _WARNED )) || menu_back; }
# The user cancelled or kept the value: says so (seen when run without a menu) and shows the menu again at once.
_CANCELLED=0
# shellcheck disable=SC2120  # the text is optional
cancelled() { info "${1:-Nothing changed}"; _CANCELLED=1; menu_back; }
# menu_sub <exit code of a supporting script started from a menu>: 20 Back, 21 Esc (on to the main menu),
# 22 the 0 key (exit here too); returns 1 for any other code, which the caller handles.
menu_sub() {
  case "$1" in
    20) menu_back ;;
    21) menu_back; _MENU_HOME=1; _MENU_HOPS=0 ;;
    22) _menu_quit ;;
    *)  return 1 ;;
  esac
}
# After an action's output, when the next screen has another title: Menu/Exit first, then a clean screen.
menu_pause() { (( _CANCELLED )) || _menu_footer; _MENU_PENDING=0; _MENU_BACK=1; }
if [[ -n "$_C0" ]]; then _MK=$'\033[30;107m'; _MX=$'\033[97;100m'; else _MK=''; _MX=''; fi
# Key block, 5 wide and centred so Esc fits the same column; _ML is the indent before it (none in colour)
_menu_key() { if [[ -n "$_MK" ]]; then printf '%s%s%s' "${2:-$_MK}" "$( ((${#1} > 1)) && printf ' %s ' "$1" || printf '  %s  ' "$1")" "$_C0"; else printf '[%s]' "$1"; fi; }
if [[ -n "$_MK" ]]; then _ML=''; else _ML='  '; fi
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
  # Keys typed just before the answer: kept for the next menu
  _a="${_a%$'\033'}"; [[ ! "$_a" =~ ^[0-9a-z\ ]+$ ]] || _MENU_TYPED+="$_a"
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
  if _menu_tty; then printf '\033[?25h' >/dev/tty; fi
  if [[ -n "$_MENU_STTY" ]]; then stty "$_MENU_STTY" </dev/tty 2>/dev/null || true; fi
  if [[ -n "$_MENU_INT" ]]; then eval "$_MENU_INT"; else trap - INT; fi
  if (( _MENU_SIG )); then printf '\n'; exit 130; fi
  return 0
}
# One keypress into the named variable: "" for Enter, UP/DOWN/LEFT/RIGHT for the arrows, SUP/SDOWN with
# Shift, ESC for Esc alone, KEY for other escape keys (Home, F1, ...)
_menu_read() {
  local -n _k="$1"; local _r _s
  local _rc
  if [[ -n "$_MENU_TYPED" ]]; then _k="${_MENU_TYPED:0:1}"; _MENU_TYPED="${_MENU_TYPED:1}"; return 0; fi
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
  _k=KEY
  # Read to the sequence's final byte only, so a held arrow key moves once per repeat
  while IFS= read -rsn1 -t 0.05 _r </dev/tty; do _s+="$_r"; [[ "$_s" == O? || "$_r" == [@-~] ]] && break; done
  case "$_s" in "[A"|OA) _k=UP ;; "[B"|OB) _k=DOWN ;; "[C"|OC) _k=RIGHT ;; "[D"|OD) _k=LEFT ;;
    "[1;2A"|"[a") _k=SUP ;; "[1;2B"|"[b") _k=SDOWN ;; esac
}
# Key shown for row <i> (set by menu in _MENU_GL): < for Back and > for More (also picked by Left and Right); the
# other rows are keyed 1, 2, 3 ... skipping them
_MENU_GL=(); _MENU_HASBACK=0
_menu_glyph() { printf '%s' "${_MENU_GL[$1]}"; }
# Drop an Enter typed out of habit so it does not reach the next prompt
# Rows that lead straight to another menu do not wait: that menu ignores an Enter until _MENU_T instead
_MENU_T=0; _MENU_TYPED=""
_menu_now() { local _n="${EPOCHREALTIME:-0}"; printf -v "$1" '%s' "${_n/[.,]/}"; }
_menu_late() { local t; [[ -z "$1" ]] && (( _MENU_T )) || return 1; _menu_now t; (( t < _MENU_T )); }
_menu_drain() { local _r; sleep 0.3; while IFS= read -rsn1 -t 0.01 _r </dev/tty; do :; done; return 0; }
_menu_footer() {
  local k
  (( ! _MENU_HOME )) || return 0
  _menu_echo_off
  _MENU_TYPED=""
  # Keys pressed while the result was coming would skip it
  while IFS= read -rsn1 -t 0.01 k </dev/tty; do :; done
  printf '%s%s%s\n' "$_CD" "${_RULE//=/-}" "$_C0"
  # The same rows as every result: Back (picked by Enter), Main menu, Exit
  if [[ -n "$_MK" ]]; then k=''; else k='> '; fi
  printf '%s%s %sBack%s\n' "$k" "$(_menu_key "<")" "$_CD" "$_C0"
  printf '%s %sMain menu%s\n' "$(_menu_key Esc "$_MX")" "$_CD" "$_C0"
  printf '%s%s %sExit%s\n\n' "$_ML" "$(_menu_key 0 "$_MX")" "$_CD" "$_C0"
  printf '  %sChoose 0 [<]:%s ' "$_CH" "$_C0"
  while true; do
    _menu_read k
    ! _menu_late "$k" || continue
    case "$k" in
      0) echo 0; _menu_echo_on; _menu_quit ;;
      1|""|LEFT|"<") echo "<"; _menu_now _MENU_T; _MENU_T=$((_MENU_T + 300000)); _menu_echo_on; return 0 ;;
      ESC) echo; _menu_echo_on; _MENU_HOME=1; _MENU_HOPS=0; return 0 ;;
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
  (( p )) && pk=" [$(_menu_glyph "$p")]"
  cols="$(stty size </dev/tty 2>/dev/null || true)"; cols="${cols#* }"; [[ "$cols" =~ ^[0-9]+$ ]] || cols=0
  _MENU_LINES=0
  for o in "$@"; do
    i=$((i + 1)); name="${o%%|*}"; desc=""; [[ "$o" == *"|"* ]] && desc="${o#*|}"
    lead="$_ML"; kc="$_MX"; nc="$_CH"; [[ "$name" == Back || "$name" == More ]] && nc="$_CD"
    if (( cur && i >= lo && i <= hi )); then if [[ -n "$_MK" ]]; then kc="$_MK"; else lead="> "; fi; fi
    printf '%s%s %s' "$lead" "$(_menu_key "$(_menu_glyph "$i")" "$kc")" "$nc"
    if [[ -n "$desc" ]]; then                # a toggle's [on] in green, the rest dimmed
      if [[ "$desc" == "[on]"* ]]; then printf '%-*s%s  %s[on]%s%s' "$w" "$name" "$_C0" "$_CK" "$_CD" "${desc:4}"
      else printf '%-*s%s  %s%s' "$w" "$name" "$_C0" "$_CD" "$desc"; fi
    else printf '%s' "$name"; fi
    printf '%s%s\n' "$_C0" "$eol"
    v=$(( 6 + (${#desc} ? w + 2 + ${#desc} : ${#name}) ))   # visible width; a wider row wraps
    _MENU_LINES=$(( _MENU_LINES + (cols ? (v - 1) / cols + 1 : 1) ))
  done
  if (( _MENU_HASBACK )); then           # its own row above Exit, counted so an arrow redraws it too
    printf '%s %sMain menu%s%s\n' "$(_menu_key Esc "$_MX")" "$_CD" "$_C0" "$eol"; _MENU_LINES=$((_MENU_LINES + 1))
  fi
  printf '%s%s %sExit%s' "$_ML" "$(_menu_key 0 "$_MX")" "$_CD" "$_C0"
  printf '%s\n%s\n' "$eol" "$eol"
  printf '  %sChoose %s%s:%s %s' "$_CH" "$range" "$pk" "$_C0" "$eol"
}
# MENU_DEFAULT=<option> on the line before menu: Enter picks that option this once (Done in a checklist),
# while Space picks the highlighted row. MENU_MULTI=1 on the line before menu allows a Shift range.
# MENU_QUICK=1: on/off rows flip without the short wait, for a list of switches that ask nothing (a checklist has it).
# _MENU_VIA says how the row was picked (key, space or enter), for a list where a key opens and Space marks.
menu() {
  local o i=0 w=0 n m=0 k cur=0 anc=0 dflt=0 pick=0 rng=0 range multi="${MENU_MULTI:-}" quick="${MENU_QUICK:-}${MENU_MULTI:-}${MENU_DEFAULT:-}" t _mr=() _mm=() _mb=()
  # More and Back always come last, More above Back, whatever order the caller gives
  for o in "$@"; do case "${o%%|*}" in More) _mm+=("$o") ;; Back) _mb+=("$o") ;; *) _mr+=("$o") ;; esac; done
  set -- ${_mr[@]+"${_mr[@]}"} ${_mm[@]+"${_mm[@]}"} ${_mb[@]+"${_mb[@]}"}
  n=$#; _MENU_HASBACK=${#_mb[@]}
  (( _MENU_HASBACK )) || [[ -z "$_MENU_TITLE" ]] || _MENU_MAIN="$_MENU_TITLE"
  # On the way to the main menu after Esc: Back at once, without drawing (a loop that never ends stops it)
  if (( _MENU_HOME )); then
    if (( _MENU_HASBACK && _MENU_HOPS < 100 )); then
      _MENU_HOPS=$((_MENU_HOPS + 1)); MENU_DEFAULT=""; MENU_MULTI=""; MENU_QUICK=""; _MENU_PENDING=0; _MENU_BACK=1; CHOICE=Back; return 0
    fi
    _MENU_HOME=0; _MENU_HOPS=0
  fi
  _MENU_GL=()
  local title="$_MENU_TITLE" keys="$_MENU_KEYS" key="${_MENU_TITLE:-.}" last alast
  last="${_MENU_LAST[$key]:-}"; alast="${_MENU_ANCHOR[$key]:-}"
  { true </dev/tty; } 2>/dev/null || { warn "No terminal for the menu."; exit 0; }
  (( n <= ${#keys} )) || { warn "Too many options for one-key choice."; exit 1; }
  _MENU_PENDING=0; _MENU_BACK=0
  for o in "$@"; do
    i=$((i + 1)); o="${o%%|*}"; (( ${#o} > w )) && w=${#o}
    case "$o" in Back) _MENU_GL[i]='<' ;; More) _MENU_GL[i]='>' ;; *) m=$((m + 1)); _MENU_GL[i]="${keys:m-1:1}" ;; esac
    [[ -n "$last" && "$o" == "$last" ]] && cur=$i
    [[ -n "$alast" && "$o" == "$alast" ]] && anc=$i
    [[ -n "${MENU_DEFAULT:-}" && "$o" == "$MENU_DEFAULT" ]] && dflt=$i
  done
  MENU_DEFAULT=""; MENU_MULTI=""; MENU_QUICK=""
  # A range picked last time stays highlighted when the caller shows the menu again
  [[ -n "$multi" ]] && (( cur && anc != cur )) || anc=0
  # A checklist starts on row 1, so Space works at once; Enter there is MENU_DEFAULT, never the highlight
  (( cur || ! dflt )) || cur=1
  # The range leaves out Back and More (shown as < and >)
  if (( m == 0 )); then range="0"
  elif (( m <= 9 )); then range="0-$m"
  elif (( m == 10 )); then range="0-9, a"
  else range="0-9, a-${keys:m-1:1}"; fi
  _menu_echo_off
  echo ""
  _menu_enter "$cur" "$dflt" "$@"
  _menu_draw "$cur" "$anc" "$_MENU_ENT" "$w" "$range" "" "$@"
  (( _MENU_T )) || _MENU_TYPED=""
  if (( _MENU_T )); then _menu_now t; (( t + 50000 < _MENU_T )) || _MENU_T=$((t + 50000)); fi  # one typed during the action
  while (( ! pick )); do
    _menu_read k
    ! _menu_late "$k" || continue
    # Without MENU_MULTI (or no highlight yet), Shift+arrow is a plain arrow
    [[ ( "$k" == SUP || "$k" == SDOWN ) && ( -z "$multi" || cur -eq 0 ) ]] && k="${k#S}"
    case "$k" in
      "")  _menu_enter "$cur" "$dflt" "$@"; pick=$_MENU_ENT; _MENU_VIA=enter; (( pick != cur || ! anc )) || rng=1 ;;
      " ") pick=$cur; _MENU_VIA=space; (( ! anc )) || rng=1 ;;
      0)   echo 0; _menu_echo_on; _menu_quit ;;
      LEFT|"<"|ESC|RIGHT|">")               # < picks Back, > More, Esc Back on the way to the main menu
        o=Back; [[ "$k" == RIGHT || "$k" == ">" ]] && o=More
        for (( i = 1; i <= n; i++ )); do [[ "${!i%%|*}" == "$o" ]] && { pick=$i; _MENU_VIA=key; break; }; done
        if [[ "$k" == ESC ]] && (( pick )); then _MENU_HOME=1; _MENU_HOPS=0; fi ;;
      KEY) ;;
      UP|DOWN|SUP|SDOWN)
        if [[ "$k" == *UP ]]; then i=$(( cur > 1 ? cur - 1 : (cur ? 1 : n) )); else i=$(( cur ? (cur < n ? cur + 1 : n) : 1 )); fi
        o=$anc
        if [[ "$k" == S* ]]; then (( anc || i == cur )) || anc=$cur; else anc=0; fi
        (( i != cur || anc != o )) || continue
        cur=$i; (( anc != cur )) || anc=0
        # In place on the terminal (not into a log); otherwise the rows again below
        _menu_enter "$cur" "$dflt" "$@"
        if _menu_tty; then
          # Cursor hidden while it moves up, or some terminals leave a block where it passed
          { printf '\033[?25l\r\033[%dA' $(( _MENU_LINES + 2 ))
            _menu_draw "$cur" "$anc" "$_MENU_ENT" "$w" "$range" $'\033[K' "$@"; printf '\033[?25h'; } >/dev/tty
        else echo ""; _menu_draw "$cur" "$anc" "$_MENU_ENT" "$w" "$range" "" "$@"; fi ;;
      *)
        k="${k,,}"
        [[ "$k" == [0-9a-z] ]] && for (( i = 1; i <= n; i++ )); do [[ "${_MENU_GL[i]}" == "$k" ]] && { pick=$i; _MENU_VIA=key; break; }; done ;;
    esac
  done
  if (( rng )); then                        # Space (or Enter) on a range: the caller gets its names
    echo ""; _menu_now _MENU_T; _MENU_T=$((_MENU_T + 300000)); _menu_echo_on
    MENU_RANGE=()
    for (( i = (anc < cur ? anc : cur); i <= (anc > cur ? anc : cur); i++ )); do o="${!i}"; MENU_RANGE+=("${o%%|*}"); done
    o="${!cur}"; _MENU_LAST[$key]="${o%%|*}"; o="${!anc}"; _MENU_ANCHOR[$key]="${o%%|*}"
    CHOICE="__RANGE__"; _MENU_BACK=1; return 0
  fi
  unset '_MENU_ANCHOR[$key]'
  _WARNED=0; _CANCELLED=0; _MENU_T=0
  _menu_glyph "$pick"; echo
  o="${!pick}"
  case "${o%%|*}|$_MENU_VIA" in
    "Back|"*|"More|"*|*"|space") quick=1 ;;
    *) [[ -n "$quick" && ( "$o" == *"|[on]"* || "$o" == *"|[off]"* ) ]] || quick="" ;;
  esac
  if [[ -n "$quick" ]]; then _menu_now _MENU_T; _MENU_T=$((_MENU_T + 300000)); else _menu_drain; fi
  _menu_echo_on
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
      "Back") if (( _cp && ! _MENU_HOME )); then _cp=$((_cp - 1)); else return 0; fi ;;
      *)      return 0 ;;
    esac
  done
}
# <<< menu

SCRIPT_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-tailscale.sh"
# >>> root
if [[ $EUID -ne 0 && ! "${1:-}" =~ ^(-h|--help)$ ]]; then
  [[ -n "${SCRIPT_URL:-}" ]] || fail "Run as root."
  command -v sudo >/dev/null 2>&1 || fail "Run as root (sudo is not installed)."
  # shellcheck disable=SC2016  # expanded by the root shell
  exec sudo bash -c 'src=$(wget -qLO- "$0?$(date +%s)") && [ -n "$src" ] || { echo "[FAIL] Could not download $0" >&2; exit 1; }; bash <(printf "%s" "$src") "$@"' "$SCRIPT_URL" "$@"
fi
# <<< root

CYAN="\e[36m"
RESET="\e[0m"

# Back-compat wrapper used within this script:
status_message() {
    case "$1" in
        success) ok "$2" ;;
        info)    info "$2" ;;
        *)       fail "$2" ;;   # error → print + exit
    esac
}

# --- Config ------------------------------------------------------------------
HOSTNAME="tailscale"
CTID_DEFAULT=100
MEMORY=512
CORES=1
DISK=2
STORAGE="local-lvm"
TEMPLATE_STORAGE="local"
BRIDGE="vmbr0"

# --- Shared helpers ----------------------------------------------------------
# jq runs on the Proxmox host (parsing JSON piped out of the container),
# so the container itself never needs it. Install on demand if absent.
ensure_jq() {
    if command -v jq &>/dev/null; then
        return 0
    fi
    info "Installing jq (required to check route status)..."
    if apt-get install -y -qq jq >/dev/null 2>&1; then
        ok "jq installed."
    else
        warn "Could not install jq; skipping route check."
        return 1
    fi
}

print_subnet_instructions() {
    local subnet="$1"
    echo ""
    echo -e "${CYAN}=============================================="
    echo "  Enable Subnet Routing"
    echo -e "==============================================${RESET}"
    echo ""
    echo "  1. Go to https://login.tailscale.com/admin/machines"
    echo "  2. Find '$HOSTNAME' -> ... -> Edit route settings"
    echo "  3. Tick $subnet and Save"
    echo "  4. ... -> Disable key expiry, or the sign-in ends after 180 days"
    echo ""
    echo "  Reach any LAN device from your tailnet at its normal IP,"
    echo "  e.g. <device-ip>:8080"
    echo ""
}

# --- Precheck ----------------------------------------------------------------
need_host

# Find existing CTID (if installed)
find_ctid() {  # reads the config files: pct list and pct config take about a second per container
    local f
    for f in /etc/pve/lxc/*.conf; do
        [[ -f "$f" ]] || continue
        if awk -v h="$HOSTNAME" '/^\[/ { exit } $1 == "hostname:" && $2 == h { found = 1; exit } END { exit !found }' "$f"; then
            basename "$f" .conf; return 0
        fi
    done
}

EXISTING_CTID=""

# --- Actions -----------------------------------------------------------------

# Protection or a lock makes pct refuse to delete the container, so look before anything is stopped
check_removable() {
    local why
    why=$(awk '/^\[/ { exit } $1 == "protection:" && $2 == 1 { print "protected"; exit } $1 == "lock:" { print $2; exit }' \
        "/etc/pve/lxc/$1.conf" 2>/dev/null || true)
    case "$why" in
        "")        return 0 ;;
        protected) fail "LXC $1 is protected. Turn that off in its Options first." ;;
        *)         fail "LXC $1 is locked ($why). Try again when that is done." ;;
    esac
}

remove_lxc() {
    local id="$1" out
    pct stop "$id" >/dev/null 2>&1 || true
    out=$(pct destroy "$id" --purge 2>&1) || {
        printf '%s\n' "$out" >&2
        fail "Could not delete LXC $id. Try: pct destroy $id --purge"
    }
    rm -f "/root/.tailscale-lxc-${id}.pw"
}

# Reinstall builds the new container beside the old one. NEW_CTID is set only once pct created it, so when the build
# fails or is stopped, only that new container is deleted and the old one keeps running.
NEW_CTID=""
NEW_ROUTE=""
drop_new() {
    local id="$NEW_CTID"
    [[ -n "$id" ]] || return 0
    trap '' HUP INT TERM
    set +e
    NEW_CTID=""
    info "Deleting the unfinished LXC $id..."
    pct stop "$id" >/dev/null 2>&1
    pct destroy "$id" --purge >/dev/null 2>&1 || warn "Could not delete LXC $id. Try: pct destroy $id --purge"
    rm -f "/root/.tailscale-lxc-${id}.pw"
    info "LXC $EXISTING_CTID was kept as it was."
}

# True once Tailscale has approved the new device's route. --peers=false: the old router lists the same route
route_approved() {
    local _
    for _ in 1 2 3 4 5; do
        if pct exec "$NEW_CTID" -- tailscale status --json --peers=false </dev/null 2>/dev/null \
            | grep -F "\"$NEW_ROUTE\"" >/dev/null; then
            return 0
        fi
        sleep 2
    done
    return 1
}

# Each signal deletes the new container by itself: one that comes just as the script ends would skip the EXIT trap
undo_on() {
    trap drop_new EXIT
    trap 'drop_new; exit 130' INT
    trap 'drop_new; exit 129' HUP
    trap 'drop_new; exit 143' TERM
}
undo_off() { NEW_CTID=""; trap - EXIT INT HUP TERM; }

action_reinstall() {
    local confirm="" answer="" addr
    check_removable "$EXISTING_CTID"
    warn "Reinstall builds a new LXC, then deletes LXC $EXISTING_CTID."
    warn "The new one needs a new sign-in and its route approved again."
    read -rp "Continue? [y/N]: " confirm </dev/tty || true
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        cancelled "Cancelled"
        return 0
    fi
    undo_on
    action_install
    addr=$(pct exec "$NEW_CTID" -- tailscale ip -4 </dev/null 2>/dev/null | head -1 || true)
    info "Do this for the new device${addr:+, address $addr}, not the old one."
    # The old router carries the LAN until the new route is approved, maybe this very session. So look, whatever was
    # pressed: a stray Enter, or the route saved on the old device, would leave no way in.
    while true; do
        read -rp "Press Enter once the route is saved (Ctrl+C keeps LXC $EXISTING_CTID): " answer </dev/tty \
            || fail "No answer."
        if route_approved; then break; fi
        if [[ "$answer" == DELETE ]]; then break; fi
        warn "Not approved yet. DELETE instead of Enter goes on anyway."
    done
    undo_off
    # This session may run through the old router: finish even when it is cut off
    trap '' HUP
    info "Deleting the old LXC $EXISTING_CTID..."
    # Signed out, so its route does not stay behind on a device that is gone
    timeout 30 pct exec "$EXISTING_CTID" -- tailscale logout </dev/null >/dev/null 2>&1 || true
    remove_lxc "$EXISTING_CTID"
    trap - HUP
    ok "Old LXC $EXISTING_CTID deleted."
    info "Remove the offline device at login.tailscale.com/admin/machines"
}

action_install() {
    # Pick free CTID
    # nextid checks VMs and containers cluster-wide (pct status only sees containers)
    local ctid
    ctid=$(pvesh get /cluster/nextid --vmid "$CTID_DEFAULT" 2>/dev/null) \
        || ctid=$(pvesh get /cluster/nextid)
    status_message "info" "Using CTID $ctid"

    # Detect subnet
    local lan_subnet
    lan_subnet=$(ip -4 route show dev "$BRIDGE" proto kernel scope link 2>/dev/null \
        | awk '{print $1}' | head -1)
    if [[ -z "$lan_subnet" || ! "$lan_subnet" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+$ ]]; then
        status_message "error" "Could not detect subnet from $BRIDGE."
    fi
    status_message "info" "Detected LAN subnet: $lan_subnet"

    # Template
    pveam update >/dev/null || fail "Could not update the template list. Check the internet."
    local template
    template=$(pveam available --section system | awk '/debian-12-standard/ {print $2}' | sort -V | tail -1)
    if [[ -z "$template" ]]; then
        status_message "error" "No Debian 12 template found."
    fi
    if ! pveam list "$TEMPLATE_STORAGE" | grep "$template" >/dev/null; then
        status_message "info" "Downloading template..."
        pveam download "$TEMPLATE_STORAGE" "$template" >/dev/null \
            || fail "Could not download the container template."
    fi

    local lxc_password
    lxc_password=$(openssl rand -base64 16)

    status_message "info" "Creating LXC..."
    # A connection that drops here would leave a container nobody cleans up: finish creating it first
    trap '' HUP
    pct create "$ctid" "${TEMPLATE_STORAGE}:vztmpl/${template}" \
        --timezone host \
        --hostname "$HOSTNAME" \
        --cores "$CORES" --memory "$MEMORY" --swap "$MEMORY" \
        --net0 "name=eth0,bridge=${BRIDGE},ip=dhcp" \
        --rootfs "${STORAGE}:${DISK}" \
        --unprivileged 1 --features nesting=1 --onboot 1 \
        --password "$lxc_password" >/dev/null
    # Reinstall: from here a failure deletes this new container (drop_new)
    if [[ -n "$EXISTING_CTID" ]]; then NEW_CTID="$ctid"; NEW_ROUTE="$lan_subnet"; undo_on; else trap - HUP; fi

    (umask 077; printf '%s\n' "$lxc_password" > "/root/.tailscale-lxc-${ctid}.pw")

    # TUN device
    cat >> "/etc/pve/lxc/${ctid}.conf" <<EOF
lxc.cgroup2.devices.allow: c 10:200 rwm
lxc.mount.entry: /dev/net/tun dev/net/tun none bind,create=file
EOF

    pct start "$ctid"
    info "Waiting for the container network..."
    for _ in $(seq 1 30); do
        pct exec "$ctid" -- getent hosts tailscale.com &>/dev/null && break
        sleep 2
    done
    pct exec "$ctid" -- getent hosts tailscale.com &>/dev/null \
        || fail "Container has no network/DNS after 60s (CTID $ctid)."

    status_message "info" "Installing Tailscale..."
    pct exec "$ctid" -- bash -c "
        set -e
        export LC_ALL=C
        export LANG=C
        echo 'LC_ALL=C' > /etc/default/locale
        apt update -qq >/dev/null 2>&1
        apt install -y -qq curl >/dev/null 2>&1
        curl -fsSL https://tailscale.com/install.sh | sh >/dev/null 2>&1
        echo 'net.ipv4.ip_forward = 1' >> /etc/sysctl.conf
        echo 'net.ipv6.conf.all.forwarding = 1' >> /etc/sysctl.conf
        sysctl -p >/dev/null
        tailscale set --auto-update >/dev/null 2>&1 || true
    " || fail "Tailscale install failed inside CTID $ctid. Check: pct enter $ctid"
    status_message "success" "Tailscale installed."

    # Auth
    echo ""
    echo -e "${CYAN}=============================================="
    echo "  Open the URL below in your browser to log in:"
    echo -e "==============================================${RESET}"
    pct exec "$ctid" -- tailscale up --advertise-routes="$lan_subnet" --accept-routes \
        || fail "Not signed in to Tailscale (CTID $ctid)."

    echo ""
    status_message "success" "Setup complete (CTID $ctid, subnet $lan_subnet)."
    print_subnet_instructions "$lan_subnet"
}

action_update() {
    if [[ -z "$EXISTING_CTID" ]]; then
        status_message "error" "No Tailscale LXC installed."
    fi
    local before
    before=$(pct exec "$EXISTING_CTID" -- tailscale version 2>/dev/null | head -1 || true)
    status_message "info" "Updating Tailscale in CTID $EXISTING_CTID..."
    # Error-Mode=any: apt otherwise calls an unreachable or unsigned package list a success
    pct exec "$EXISTING_CTID" -- bash -c "
        set -e
        export LC_ALL=C
        apt-get update -qq -o APT::Update::Error-Mode=any >/dev/null
        apt install -y -qq --only-upgrade tailscale
    " || fail "Update failed, Tailscale stays on its old version."
    local version
    version=$(pct exec "$EXISTING_CTID" -- tailscale version | head -1)
    if [[ "$version" == "$before" ]]; then
        status_message "success" "Already the newest. Version: $version"
    else
        status_message "success" "Tailscale updated. Version: $version"
    fi
}

action_uninstall() {
    if [[ -z "$EXISTING_CTID" ]]; then
        status_message "error" "No Tailscale LXC installed."
    fi
    local confirm=""
    check_removable "$EXISTING_CTID"
    warn "Uninstall deletes LXC $EXISTING_CTID and signs it out of Tailscale."
    read -rp "Continue? [y/N]: " confirm </dev/tty || true
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        cancelled "Cancelled"
        return 0
    fi
    status_message "info" "Logging out of Tailscale..."
    pct exec "$EXISTING_CTID" -- tailscale logout 2>/dev/null || true
    status_message "info" "Destroying LXC $EXISTING_CTID..."
    remove_lxc "$EXISTING_CTID"
    status_message "success" "Tailscale LXC removed."
    info "Also remove the device at login.tailscale.com/admin/machines"
}

action_status() {
    if [[ -z "$EXISTING_CTID" ]]; then
        status_message "info" "Tailscale LXC: not installed"
        return
    fi

    local state ip
    state=$(pct status "$EXISTING_CTID" | awk '{print $2}')
    ip=$(pct exec "$EXISTING_CTID" -- ip route get 1.1.1.1 2>/dev/null \
         | grep -oP 'src \K\S+' || true)

    echo ""
    echo "LXC $EXISTING_CTID status:"
    echo "${ip:-(no ip)}  ${state}"

    echo ""
    echo "Tailscale status:"
    pct exec "$EXISTING_CTID" -- tailscale status 2>/dev/null \
        || echo "  (LXC not running or tailscale not authenticated)"

    echo ""
    echo "Tailscale version:"
    pct exec "$EXISTING_CTID" -- tailscale version 2>/dev/null | head -1 || true

    # --- Subnet route approval check ---
    echo ""
    echo "Subnet route:"

    if ! ensure_jq; then
        return
    fi

    local json advertised approved
    json=$(pct exec "$EXISTING_CTID" -- tailscale status --json 2>/dev/null || true)

    if [[ -z "$json" ]]; then
        warn "Could not query tailscale (LXC stopped or not authenticated)"
        return
    fi
    if [[ "$(echo "$json" | jq -r '.BackendState // ""' 2>/dev/null || true)" == NeedsLogin ]]; then
        warn "Signed out of Tailscale. Reinstall signs in again."
        return
    fi

    # AllowedIPs holds the node's own addresses (/32, /128) and the approved routes
    approved=$(echo "$json" | jq -r '
        (.Self.AllowedIPs // []) + (.Self.PrimaryRoutes // [])
        - (.Self.TailscaleIPs // [] | map(. + "/32", . + "/128"))
        | .[]' 2>/dev/null || true)
    # The routes this node offers, approved or not, are only in its settings
    advertised=$({
        pct exec "$EXISTING_CTID" -- tailscale debug prefs 2>/dev/null | jq -r '.AdvertiseRoutes // [] | .[]' 2>/dev/null || true
        printf '%s\n' "$approved"
    } | sort -u | grep -v '^$' || true)

    if [[ -z "$advertised" ]]; then
        info "No subnet routes advertised"
        return
    fi

    local pending=0 route
    local LAST_PENDING_ROUTE=""
    while IFS= read -r route; do
        [[ -z "$route" ]] && continue
        if echo "$approved" | grep -xF "$route" >/dev/null; then
            ok "$route (approved)"
        else
            warn "$route advertised but NOT approved"
            pending=1
            LAST_PENDING_ROUTE="$route"
        fi
    done <<< "$advertised"

    if [[ "$pending" -eq 1 ]]; then
        print_subnet_instructions "$LAST_PENDING_ROUTE"
    fi
}

# --- Menu --------------------------------------------------------------------

# tailscaled keeps running when signed out (expired key, device removed), so ask for its state
ts_state() {
    pct exec "$EXISTING_CTID" -- tailscale status --json 2>/dev/null \
        | sed -n 's/.*"BackendState": *"\([^"]*\)".*/\1/p' | head -1 || true
}

menu_status() {
    local state=""
    if [[ -z "$EXISTING_CTID" ]]; then
        info "Not installed"
    elif [[ "$(pct status "$EXISTING_CTID" 2>/dev/null || true)" != *running* ]]; then
        warn "Installed, container stopped (CTID $EXISTING_CTID)"
    else
        state=$(ts_state)
        case "$state" in
            Running|Starting) ok "Tailscale running (CTID $EXISTING_CTID)" ;;
            NeedsLogin)       warn "Signed out of Tailscale, Reinstall signs in (CTID $EXISTING_CTID)" ;;
            NeedsMachineAuth) warn "Waiting for device approval in Tailscale (CTID $EXISTING_CTID)" ;;
            *)                warn "Installed, Tailscale not running (CTID $EXISTING_CTID)" ;;
        esac
    fi
}

main_menu() {
    while true; do
        EXISTING_CTID=$(find_ctid)
        banner "Tailscale"
        menu_status
        if [[ -z "$EXISTING_CTID" ]]; then
            # Main menu
            menu "Install"
        else
            # Main menu
            menu "Reinstall" "Update" "Status" "Uninstall"
        fi
        case "$CHOICE" in
            Install)   action_install ;;
            Reinstall) action_reinstall ;;
            Update)    action_update ;;
            Status)    action_status ;;
            Uninstall) action_uninstall ;;
        esac
    done
}

main_menu
