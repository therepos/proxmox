#!/usr/bin/env bash
# Run by setup-hermes.sh, menu option "Backups" (also Install, Reinstall and Update). Not run directly.
# Name: Hermes Data
# Purpose: Hermes data in a host folder for setup-backup: move, keep, permissions, file and GitHub backups
# =============================================================================
# Usage:
#   hermes-data.sh                     Backups menu
#   hermes-data.sh save                save the data to a file in /root
#   hermes-data.sh reinstall           before Reinstall: offer to move data off the container's disk
#   hermes-data.sh detect              before Install: keep the data in the host folder or set it aside
#   hermes-data.sh attach <ctid>       new container: create the host folder and mount it
#   hermes-data.sh fix [<ctid>] [quiet]  fix permissions in the host folder and keep them fixed
# Note:
#   Needs HERMES_CTID and HERMES_HOST_DATA from setup-hermes.sh. Exits 20 on Back.
#   reinstall exits 0 (data safe on the host) or 3 (declined); detect 10 (keep) or 11 (fresh).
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
# >>> autofix
AUTOFIX_CRON="${AUTOFIX_CRON:-/etc/cron.d/smb-share-autofix}"
AUTOFIX_DIR="${AUTOFIX_DIR:-/etc/smb-share-autofix.d}"
_autofix_sh() {
  printf '%s' "for f in ${AUTOFIX_DIR}/*.group ${AUTOFIX_DIR}/*.rule; do [ -f \"\$f\" ] || continue;" \
    " while read -r p u g; do [ -d \"\$p\" ] || continue; case \"\$f\" in" \
    " *.group) find \"\$p\" \\( ! -group \"\$u\" -exec chgrp \"\$u\" {} + \\) , \\( ! -perm -g=w -exec chmod g+rwX {} + \\)" \
    " , \\( -type d ! -perm -g=s -exec chmod g+s {} + \\) ;;" \
    " *) find \"\$p\" \\( ! -user \"\$u\" -o ! -group \"\$g\" \\) -exec chown -h \"\$u:\$g\" {} +" \
    " , \\( ! -type l \\( -perm /077 -o ! -perm -u=rw -o -type d ! -perm -u=x \\) -exec chmod go-rwx,u+rwX {} + \\) ;;" \
    " esac; done <\"\$f\"; done"
}
autofix_sync() {
  local _m="${1:-}" _old _p
  mkdir -p "$AUTOFIX_DIR"
  # An older pve-smb.sh wrote its folders into the cron line itself: keep them as a rule.
  if [[ -f "$AUTOFIX_CRON" && ! -f "$AUTOFIX_DIR/media.group" ]] && ! grep -qF "$AUTOFIX_DIR" "$AUTOFIX_CRON"; then
    _old="$(sed -n 's/.* ionice -c3 find \(.*\) \\( ! -group \([^ ]*\) -exec .*/\2 \1/p' "$AUTOFIX_CRON" | head -n 1 || true)"
    if [[ -n "$_old" ]]; then
      for _p in ${_old#* }; do printf '%s %s\n' "$_p" "${_old%% *}"; done > "$AUTOFIX_DIR/media.group"
    fi
  fi
  [[ -n "$_m" ]] || _m="$(sed -n 's|^\*/\([0-9]*\) .*|\1|p' "$AUTOFIX_CRON" 2>/dev/null | head -n 1 || true)"
  if compgen -G "$AUTOFIX_DIR/*.group" >/dev/null || compgen -G "$AUTOFIX_DIR/*.rule" >/dev/null; then
    { printf '# Managed by pve-smb.sh and setup-hermes.sh. Rules: %s/*.group (group, g+w, setgid)\n' "$AUTOFIX_DIR"
      printf '# and *.rule (owner, private). Only entries that are wrong change.\n'
      printf '*/%s * * * * root nice -n 19 ionice -c3 sh -c '\''%s'\'' >/dev/null 2>&1\n' "${_m:-5}" "$(_autofix_sh)"
    } > "$AUTOFIX_CRON"
    chmod 644 "$AUTOFIX_CRON"
  else
    rm -f "$AUTOFIX_CRON"
  fi
}
autofix_run() { sh -c "$(_autofix_sh)" >/dev/null 2>&1 || true; }
# <<< autofix

[[ $EUID -eq 0 ]] || fail "Run as root."

# --- Config ------------------------------------------------------------------
DATA_DIR="/opt/hermes"
# Same path on the host and in the LXC, so setup-backup links Hermes' container to this app folder.
HOST_DATA="${HERMES_HOST_DATA:-${APPS_DIR:-/mnt/sec/apps}/hermes}"
HOST_DATA="${HOST_DATA%/}"
# Re-downloadable folders: a CACHEDIR.TAG makes setup-backup (restic --exclude-caches) and tar skip them.
CACHE_DIRS="cache .cache home/.cache .npm home/.npm lsp logs"
EXISTING_CTID="${HERMES_CTID:-}"

# --- Hermes helpers (same as setup-hermes.sh) --------------------------------
hermes_uid() {
    local uid
    uid=$(pct exec "$1" -- stat -L -c %u "${DATA_DIR}/data" 2>/dev/null || true)
    [[ "$uid" =~ ^[1-9][0-9]*$ ]] || uid=10000
    echo "$uid"
}

ensure_host_deps() {
    local missing=()
    command -v curl >/dev/null || missing+=(curl)
    command -v jq   >/dev/null || missing+=(jq)
    if (( ${#missing[@]} )); then
        info "Installing host prerequisites: ${missing[*]}"
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${missing[@]}" >/dev/null 2>&1 \
            || fail "Could not install: ${missing[*]}. Install them manually and re-run."
    fi
}

# --- Where the data lives ----------------------------------------------------
# The LXC is unprivileged with the default map: its uid N is host uid 100000+N.
host_uid() { echo $(( 100000 + $(hermes_uid "$1") )); }
mb() { echo $(( ${1:-0} / 1048576 )); }

on_host() { pct exec "$1" -- grep -qF -- "- ${HOST_DATA}:/opt/data" "${DATA_DIR}/docker-compose.yml" 2>/dev/null; }
old_copies() { pct exec "$1" -- sh -c "ls -d ${DATA_DIR}/data.pre-host-* 2>/dev/null" 2>/dev/null || true; }
data_mp() { pct config "$1" 2>/dev/null | sed -n "s|^\(mp[0-9]*\): ${HOST_DATA},.*|\1|p" | head -n 1 || true; }

# Owners only map one way when the container uses the default map; anything else is left to the owner.
idmap_ok() {
    local conf
    conf="$(pct config "$1" 2>/dev/null)" || return 1
    grep -q '^unprivileged: 1' <<<"$conf" && ! grep -q '^lxc\.idmap' <<<"$conf"
}

# host_prepare <host uid>: the folder exists, belongs to Hermes and is private.
host_prepare() {
    [[ -d "${HOST_DATA%/*}" ]] || { warn "Folder ${HOST_DATA%/*} not found. Mount the data drive first."; return 1; }
    mkdir -p "$HOST_DATA" && chown "$1:$1" "$HOST_DATA" && chmod 700 "$HOST_DATA"
}

# mp_add <ctid>: mounts the host folder at the same path (share_on's pattern in setup-hermes.sh).
mp_add() {
    local n=0
    [[ -n "$(data_mp "$1")" ]] && return 0
    while grep -q "^mp${n}:" <<<"$(pct config "$1")"; do n=$((n + 1)); done
    pct set "$1" "-mp${n}" "${HOST_DATA},mp=${HOST_DATA}" >/dev/null
}

# mp_attached <ctid>: the folder is mounted in the running container; reboots it once when not.
mp_attached() {
    local i
    pct exec "$1" -- mountpoint -q "$HOST_DATA" 2>/dev/null && return 0
    info "Restarting the container to attach the folder..."
    pct reboot "$1" >/dev/null 2>&1 || { pct stop "$1" >/dev/null 2>&1; pct start "$1" >/dev/null 2>&1; }
    for i in $(seq 1 20); do
        sleep 3
        pct exec "$1" -- mountpoint -q "$HOST_DATA" 2>/dev/null && return 0
    done
    return 1
}

write_tags() {
    local d t u g
    u="$(stat -c %u "$HOST_DATA")"; g="$(stat -c %g "$HOST_DATA")"
    for d in $CACHE_DIRS; do
        t="$HOST_DATA/$d/CACHEDIR.TAG"
        [[ -d "$HOST_DATA/$d" && ! -L "$HOST_DATA/$d" ]] || continue
        [[ "$(head -c 43 "$t" 2>/dev/null)" == 'Signature: 8a477f597d28d172789f06886806bc55' ]] && continue
        printf '%s\n%s\n' 'Signature: 8a477f597d28d172789f06886806bc55' \
            '# Cache folder: setup-backup and tar --exclude-caches skip it.' > "$t"
        chown "$u:$g" "$t"; chmod 600 "$t"
    done
}

# fix_perms <host uid> [quiet]: Hermes owns everything, nobody else can read it, scripts stay runnable.
fix_perms() {
    local u="$1" d="$HOST_DATA" f
    [[ -d "$d" ]] || { warn "No Hermes data in ${d}."; return 1; }
    chown -R -h "$u:$u" "$d" || { warn "Could not change the owner in ${d}."; return 1; }
    if command -v setfacl >/dev/null; then setfacl -bR "$d" 2>/dev/null || true; fi
    chmod -R go-rwx,u+rwX "$d" || { warn "Could not change the modes in ${d}."; return 1; }
    # Files edited from Windows: text scripts get LF line ends, #! files in bin/ the owner's exec bit.
    while IFS= read -r -d '' f; do
        grep -Iq . "$f" || continue
        if [[ "$(head -c 2 "$f")" == '#!' || "$f" == *.py || "$f" == *.sh ]]; then
            grep -q $'\r' "$f" && sed -i 's/\r$//' "$f"
            [[ "$f" == "$d/bin/"* && "$(head -c 2 "$f")" == '#!' ]] && chmod u+x "$f"
        fi
    done < <(find "$d/bin" "$d/scripts" -type f -print0 2>/dev/null)
    write_tags
    if [[ "$d" == *[[:space:]]* ]]; then
        warn "No auto-fix rule: the folder name has a space."
    else
        mkdir -p "$AUTOFIX_DIR" && printf '%s %s %s\n' "$d" "$u" "$u" > "$AUTOFIX_DIR/hermes.rule"
        autofix_sync
    fi
    [[ "${2:-}" == quiet ]] || ok "Permissions fixed in ${d}; auto-fix keeps them right"
}

# --- Move from the container's disk to the host ------------------------------
# move_undo <stage reached> <old copy>: puts everything back as it was before data_move.
move_undo() {
    local s="$1" old="${2:-}" id="$EXISTING_CTID"
    warn "Move failed; putting everything back."
    if (( s >= 6 )); then
        pct exec "$id" -- sed -i "s|- ${HOST_DATA}:/opt/data\$|- ${DATA_DIR}/data:/opt/data|" "${DATA_DIR}/docker-compose.yml" || true
        pct exec "$id" -- bash -c "cd ${DATA_DIR} && docker compose stop" >/dev/null 2>&1 || true
    fi
    if (( s >= 5 )); then
        pct exec "$id" -- sh -c "[ -L ${DATA_DIR}/data ] && rm -f ${DATA_DIR}/data; [ -d ${old} ] && mv ${old} ${DATA_DIR}/data" || true
    fi
    # The folder was empty before: only the copy made just now is removed.
    (( s >= 4 )) && { pct exec "$id" -- find "$HOST_DATA" -mindepth 1 -delete 2>/dev/null || true; }
    (( s >= 3 )) && { pct exec "$id" -- bash -c "cd ${DATA_DIR} && docker compose up -d" >/dev/null 2>&1 || true; }
    if pct exec "$id" -- sh -c "[ -d ${DATA_DIR}/data ] && [ ! -L ${DATA_DIR}/data ]" 2>/dev/null && ! on_host "$id"; then
        warn "Hermes runs on its old data again; nothing was lost."
    else
        warn "Could not put everything back. Check CT $id: ${DATA_DIR}"
    fi
}

# Count and total size of everything under a folder in the container.
tree_sum() {
    pct exec "$EXISTING_CTID" -- sh -c "cd '$1' && echo \$(find . | wc -l) \$(find . -type f -printf '%s\n' | awk '{s+=\$1} END {print s+0}')"
}

# data_move [noask]: 0 moved, 1 failed or refused (nothing changed), 2 cancelled.
data_move() {
    local id="$EXISTING_CTID" size avail c uid hu stamp old a b i
    if on_host "$id"; then ok "Hermes data is already in ${HOST_DATA}."; return 0; fi
    [[ "$(pct status "$id" 2>/dev/null)" == "status: running" ]] \
        || { warn "Container $id is stopped. Start it: pct start $id"; return 1; }
    if ! idmap_ok "$id"; then
        warn "CT $id is privileged or has its own lxc.idmap: owners would not map."
        warn "Nothing changed. Move the data by hand."
        return 1
    fi
    [[ -d "${HOST_DATA%/*}" ]] || { warn "Folder ${HOST_DATA%/*} not found. Mount the data drive first."; return 1; }
    if [[ -n "$(ls -A "$HOST_DATA" 2>/dev/null)" ]]; then
        warn "${HOST_DATA} already holds files. Nothing changed."
        echo "       Move them away first, or Reinstall to keep using them."
        return 1
    fi
    pct exec "$id" -- sh -c "[ -d ${DATA_DIR}/data ] && [ ! -L ${DATA_DIR}/data ]" 2>/dev/null \
        || { warn "No data folder in CT $id (${DATA_DIR}/data)."; return 1; }
    size="$(pct exec "$id" -- du -sb "${DATA_DIR}/data/" 2>/dev/null | awk '{print $1}' || true)"
    avail="$(df -B1 --output=avail "${HOST_DATA%/*}" 2>/dev/null | tail -n 1 | tr -d ' ' || true)"
    [[ "$size" =~ ^[0-9]+$ && "$avail" =~ ^[0-9]+$ ]] || { warn "Could not measure the data or the free space."; return 1; }
    (( avail > size + size / 10 )) || { warn "Not enough space: $(mb "$size") MB to move, $(mb "$avail") MB free."; return 1; }
    if [[ "${1:-}" != noask ]]; then
        info "Moves $(mb "$size") MB to ${HOST_DATA}; Hermes stops for a few minutes."
        read -rp "  Move now? [Y/n]: " c </dev/tty || c="n"
        [[ "$c" =~ ^[Nn] ]] && { info "Nothing changed."; return 2; }
    fi

    uid="$(hermes_uid "$id")"; hu=$(( 100000 + uid ))
    stamp="$(date +%Y%m%d-%H%M)"; old="${DATA_DIR}/data.pre-host-${stamp}"
    host_prepare "$hu" || return 1
    mp_add "$id" || { warn "Could not add ${HOST_DATA} to CT ${id}."; return 1; }
    mp_attached "$id" || { warn "${HOST_DATA} is not mounted in CT ${id}. Nothing moved."; return 1; }

    info "Stopping Hermes..."
    pct exec "$id" -- bash -c "cd ${DATA_DIR} && docker compose stop" >/dev/null 2>&1 || { move_undo 3; return 1; }
    info "Copying $(mb "$size") MB..."
    # Copied inside the container, so owners map to the host by themselves.
    pct exec "$id" -- bash -c "command -v rsync >/dev/null || DEBIAN_FRONTEND=noninteractive apt-get install -y -qq rsync >/dev/null 2>&1
        if command -v rsync >/dev/null; then rsync -aH --numeric-ids ${DATA_DIR}/data/ ${HOST_DATA}/
        else cp -a ${DATA_DIR}/data/. ${HOST_DATA}/; fi" || { warn "Copy failed."; move_undo 4; return 1; }
    a="$(tree_sum "${DATA_DIR}/data" || true)"; b="$(tree_sum "$HOST_DATA" || true)"
    if [[ -z "$a" || "$a" != "$b" ]]; then
        warn "Copy check failed: ${a:-?} vs ${b:-?} (items bytes)."
        move_undo 4; return 1
    fi
    ok "Copied and checked: ${a% *} items, $(mb "${a#* }") MB"
    pct exec "$id" -- sh -c "mv ${DATA_DIR}/data ${old} && ln -s ${HOST_DATA} ${DATA_DIR}/data" || { move_undo 5 "$old"; return 1; }
    pct exec "$id" -- sed -i "s|^\( *- \)${DATA_DIR}/data:/opt/data\$|\1${HOST_DATA}:/opt/data|" "${DATA_DIR}/docker-compose.yml" \
        && on_host "$id" || { warn "Could not switch docker-compose.yml."; move_undo 6 "$old"; return 1; }
    info "Starting Hermes on ${HOST_DATA}..."
    pct exec "$id" -- bash -c "cd ${DATA_DIR} && docker compose up -d" >/dev/null 2>&1 || { move_undo 6 "$old"; return 1; }
    for i in $(seq 1 12); do
        if [[ "$(pct exec "$id" -- docker inspect -f '{{.State.Running}}' hermes 2>/dev/null)" == true ]] \
            && pct exec "$id" -- docker exec -u "$uid" hermes sh -c 'f=/opt/data/.move-test; touch $f && rm -f $f' 2>/dev/null; then
            fix_perms "$hu" quiet || true
            ok "Hermes data moved to ${HOST_DATA}; setup-backup can back it up."
            [[ "${1:-}" == noask ]] && return 0
            info "Old copy kept in CT ${id}: ${old}"
            echo "       Delete it once all is well: Backups > Delete old copy"
            return 0
        fi
        sleep 5
    done
    warn "Hermes did not start on the new folder."
    move_undo 6 "$old"; return 1
}

drop_old() {
    local id="$EXISTING_CTID" list c f
    list="$(old_copies "$id")"
    [[ -n "$list" ]] || { info "No old copy."; return 0; }
    on_host "$id" || { warn "Hermes does not run on ${HOST_DATA}: the old copy stays."; return 1; }
    for f in $list; do
        echo "  $(pct exec "$id" -- du -sh "$f" 2>/dev/null | awk '{print $1}')  CT ${id}: ${f}"
    done
    read -rp "  Delete permanently? Hermes keeps running on ${HOST_DATA}. [y/N]: " c </dev/tty || c=""
    [[ "$c" =~ ^[Yy]$ ]] || { info "Nothing deleted."; return 0; }
    for f in $list; do pct exec "$id" -- rm -rf -- "$f"; done
    ok "Old copy deleted."
}

# --- Install and Reinstall ---------------------------------------------------
# Before Reinstall destroys the container: 0 data is safe on the host, 3 the owner declined the move.
before_reinstall() {
    local c
    if on_host "$EXISTING_CTID"; then
        info "Hermes data stays in ${HOST_DATA}; next you keep it or start fresh."
        return 0
    fi
    warn "Hermes data is on the container's disk: Reinstall would delete it."
    read -rp "  Move it to ${HOST_DATA} first? [Y/n]: " c </dev/tty || c="n"
    [[ "$c" =~ ^[Nn] ]] && return 3
    data_move noask || fail "Reinstall stopped. Nothing was deleted."
    info "The old copy goes with the container; the data is safe on the host."
}

newest() { find "$1" -type f -printf '%T@\n' 2>/dev/null | sort -n | tail -n 1 | cut -d. -f1; }

# Before a new container: 10 keeps the data in the host folder, 11 starts fresh (old data set aside, never
# deleted). Any other exit (the menu's 0 Exit, no terminal) stops the install.
detect() {
    local aside t sz
    [[ -n "$(ls -A "$HOST_DATA" 2>/dev/null)" ]] || return 11
    if [[ -f "$HOST_DATA/config.yaml" ]]; then
        t="$(newest "$HOST_DATA")"; t="$(date -d "@${t:-0}" '+%Y-%m-%d %H:%M')"
        sz="$(du -sh "$HOST_DATA" 2>/dev/null | cut -f1)"
        info "Hermes data found in ${HOST_DATA}: ${sz}B, last changed ${t}"
        menu "Keep data" "Start fresh"
        case "$CHOICE" in
            "Keep data")   ok "Keeping its memory, skills, settings and sign-ins."; return 10 ;;
            "Start fresh") ;;
            *)             fail "No choice made. Nothing changed." ;;
        esac
    else
        info "${HOST_DATA} has files but no Hermes settings."
    fi
    # Dot name: setup-backup skips it, so it does not stay in every backup.
    aside="${HOST_DATA%/*}/.${HOST_DATA##*/}-old-$(date +%Y%m%d-%H%M)"
    mv "$HOST_DATA" "$aside" || fail "Could not move ${HOST_DATA} aside."
    ok "Old data moved to ${aside}; delete it yourself when sure."
    return 11
}

# attach <ctid>: new container (stopped) gets the host folder at the same path.
attach() {
    local u=110000
    if [[ -d "$HOST_DATA" ]]; then u="$(stat -c %u "$HOST_DATA")"; (( u >= 100000 )) || u=110000; fi
    host_prepare "$u" || return 1
    mp_add "$1" || { warn "Could not add ${HOST_DATA} to CT ${1}."; return 1; }
}

# --- Save to file ------------------------------------------------------------
# Restarts Hermes after a backup, but only if the backup stopped it.
hermes_restart_after_backup() {
    [[ -z "${1:-}" ]] && return 0
    pct exec "$EXISTING_CTID" -- bash -c "cd ${DATA_DIR} && docker compose up -d" \
        >/dev/null 2>&1 || warn "Hermes did not restart. Run this again and choose Status."
}

action_backup() {
    if [[ "$(pct status "$EXISTING_CTID" 2>/dev/null)" != "status: running" ]]; then
        warn "Container $EXISTING_CTID is stopped. Start it: pct start $EXISTING_CTID"
        return 1
    fi
    if ! pct exec "$EXISTING_CTID" -- test -d "${DATA_DIR}/data" 2>/dev/null; then
        warn "Nothing to back up: ${DATA_DIR}/data is missing in CTID $EXISTING_CTID"
        return 1
    fi

    local stamp dest tmp err rc was_running=""
    on_host "$EXISTING_CTID" && write_tags
    stamp="$(date +%Y%m%d-%H%M%S)"
    dest="/root/hermes-backup-${stamp}.tar.gz"
    tmp="/tmp/hermes-backup-${stamp}.tar.gz"

    # Hermes keeps writing to its data dir, so stop it for a consistent copy.
    if [[ "$(pct exec "$EXISTING_CTID" -- docker inspect -f '{{.State.Running}}' hermes 2>/dev/null)" == true ]]; then
        was_running=1
        info "Pausing Hermes for a consistent copy..."
        pct exec "$EXISTING_CTID" -- docker stop hermes >/dev/null 2>&1 || true
    fi

    # pct exec streams stdout line by line, which corrupts a tar stream, so the
    # archive is written inside the container and copied out with pct pull.
    rc=0
    err="$(pct exec "$EXISTING_CTID" -- \
        tar --warning=no-file-changed --exclude-caches -czf "$tmp" -C "${DATA_DIR}/data" --transform 's,^\.,data,' . 2>&1)" || rc=$?
    # tar exits 1 for warnings such as a file changing as it was read; the
    # archive is still usable. Only 2 and above means it did not finish.
    if (( rc >= 2 )); then
        pct exec "$EXISTING_CTID" -- rm -f "$tmp" >/dev/null 2>&1 || true
        hermes_restart_after_backup "$was_running"
        [[ -n "$err" ]] && warn "$err"
        return 1
    fi
    [[ $rc -eq 1 && -n "$err" ]] && warn "$err"

    if ! err="$(pct pull "$EXISTING_CTID" "$tmp" "$dest" 2>&1)"; then
        pct exec "$EXISTING_CTID" -- rm -f "$tmp" >/dev/null 2>&1 || true
        rm -f "$dest"
        hermes_restart_after_backup "$was_running"
        [[ -n "$err" ]] && warn "$err"
        return 1
    fi
    pct exec "$EXISTING_CTID" -- rm -f "$tmp" >/dev/null 2>&1 || true
    hermes_restart_after_backup "$was_running"

    # The archive contains data/.env, so it holds API keys in plain text.
    chmod 600 "$dest"
    ok "Backup saved to: $dest ($(du -h "$dest" | awk '{print $1}'))"
}

# --- GitHub backup -----------------------------------------------------------
# A nightly job inside the container copies skills, scripts, scheduled jobs,
# settings and memories to a private GitHub repo, using a deploy key that can
# only reach that one repo. The job itself is apps/hermes-backup.sh.
GHB_TOOL_URL="https://github.com/therepos/proxmox/raw/main/apps/hermes-backup.sh"
GHB_KEY="/root/.ssh/hermes_backup"
GHB_CONF="/etc/hermes-backup.conf"
GHB_REPO_DEFAULT="therepos/backups"      # one repo for every app's backups (as setup-portainer)
GHB_DIR_DEFAULT="hermes"
GHB_CRON="/etc/cron.d/hermes-backup"
GHB_LOG="/var/log/hermes-backup.log"

ghb_conf_get() {  # ghb_conf_get <ctid> <VAR>
    pct exec "$1" -- sh -c ". $GHB_CONF 2>/dev/null; printf '%s' \"\$$2\"" 2>/dev/null || true
}

action_github_backup() {
    [[ "$(pct status "$EXISTING_CTID" 2>/dev/null)" == "status: running" ]] \
        || fail "Container $EXISTING_CTID is stopped. Start it: pct start $EXISTING_CTID"
    local id="$EXISTING_CTID" c

    if pct exec "$id" -- test -f "$GHB_CRON" 2>/dev/null; then
        echo "  GitHub backup is on, nightly at 03:30."
        echo "    Repo   : $(ghb_conf_get "$id" HERMES_BACKUP_REPO)"
        echo "    Folder : $(ghb_conf_get "$id" HERMES_BACKUP_DIR)/"
        echo "  Last run:"
        pct exec "$id" -- tail -n 3 "$GHB_LOG" 2>/dev/null | sed 's/^/    /' \
            || echo "    (no runs yet)"
        menu "Back up now" "Restore" "Change repo or folder" "Turn off" "Back"
        case "$CHOICE" in
            "Back up now")           pct exec "$id" -- /usr/local/bin/hermes-backup.sh || fail "Backup failed."; return ;;
            Restore)                 ghb_restore "$id"; return ;;
            "Change repo or folder") ;;
            "Turn off")              ghb_off "$id"; return ;;
            Back)                    return ;;
        esac
    fi
    ghb_setup "$id"
}

# True when GitHub accepts the container's key for <repo>. Output in GHB_SSH_OUT.
# Read access is enough to pass; a key added without write access fails at push.
GHB_SSH_OUT=""
ghb_key_works() {  # ghb_key_works <ctid> <owner/repo>
    GHB_SSH_OUT=$(pct exec "$1" -- ssh -i "$GHB_KEY" -o IdentitiesOnly=yes \
        -o StrictHostKeyChecking=accept-new -o BatchMode=yes -T git@github.com 2>&1 || true)
    [[ "${GHB_SSH_OUT,,}" == *"hi ${2,,}!"* ]]
}

ghb_setup() {
    local id="$1" repo dir c code pub

    banner "Back up Hermes to GitHub"
    echo ""
    echo "  Every night Hermes copies its skills, scripts, scheduled jobs,"
    echo "  settings and memories to a GitHub repo. API keys and the Google"
    echo "  sign-in are never copied."
    echo ""
    echo "  Use a PRIVATE repo: memories and job prompts are personal."
    echo "  No repo yet? Create one at https://github.com/new (tick Private)."
    echo ""
    read -p "  Repo (owner/name) [${GHB_REPO_DEFAULT}]: " repo </dev/tty
    repo="${repo:-$GHB_REPO_DEFAULT}"
    repo="${repo#https://github.com/}"; repo="${repo%.git}"; repo="${repo%/}"
    [[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || fail "Enter it as owner/name, e.g. jane/backups."

    read -p "  Folder inside the repo [${GHB_DIR_DEFAULT}]: " dir </dev/tty
    dir="${dir:-$GHB_DIR_DEFAULT}"; dir="${dir#/}"; dir="${dir%/}"
    [[ "$dir" =~ ^[A-Za-z0-9_./-]+$ && "$dir" != *..* ]] || fail "Use letters, digits, - _ . and / only."
    if [[ "$dir" =~ ^(docs|static|public|src/pages)(/|$) ]]; then
        warn "Website builders (Docusaurus, MkDocs...) publish '${dir%%/*}/'."
        read -p "  Use '$dir' anyway? [y/N]: " c </dev/tty
        [[ "$c" =~ ^[Yy]$ ]] || { info "Cancelled."; return; }
    fi

    ensure_host_deps
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "https://github.com/$repo" || echo 000)
    if [[ "$code" == "200" ]]; then
        warn "github.com/$repo is PUBLIC. Anyone could read your memories and prompts."
        read -p "  Continue anyway? [y/N]: " c </dev/tty
        [[ "$c" =~ ^[Yy]$ ]] || { info "Cancelled. Make the repo private and try again."; return; }
    fi

    info "Preparing the container..."
    pct exec "$id" -- bash -c "apt-get install -y git rsync cron openssh-client >/dev/null 2>&1" \
        || fail "Could not install git/rsync/cron in the container."
    pct exec "$id" -- bash -c "mkdir -p /root/.ssh && chmod 700 /root/.ssh && \
        { [ -f $GHB_KEY ] || ssh-keygen -t ed25519 -N '' -C hermes-backup -f $GHB_KEY >/dev/null; }" \
        || fail "Could not create the backup key."
    # Reuse an existing key: only ask the user to add it if GitHub refuses it.
    if ghb_key_works "$id" "$repo"; then
        ok "GitHub already accepts this container's key for $repo."
    else
        pub=$(pct exec "$id" -- cat "$GHB_KEY.pub")
        echo ""
        banner "Add this key to GitHub (it can only reach $repo):"
        echo ""
        echo "  1. Open https://github.com/$repo/settings/keys/new"
        echo "  2. Title: hermes-backup"
        echo "  3. Key:"
        echo ""
        echo "     $pub"
        echo ""
        echo "  4. Tick 'Allow write access', then click 'Add key'."
        echo ""
        read -p "  Press Enter once the key is added..." _ </dev/tty
        echo ""
        if ! ghb_key_works "$id" "$repo"; then
            warn "GitHub did not accept the key for $repo:"
            echo "$GHB_SSH_OUT" | sed 's/^/    /'
            fail "Check the key is on $repo with write access, then retry this option"
        fi
        ok "GitHub accepted the key."
    fi

    pct exec "$id" -- bash -c "umask 077; printf '%s\n' \
        'HERMES_BACKUP_REPO=git@github.com:${repo}.git' 'HERMES_BACKUP_DIR=${dir}' > $GHB_CONF" \
        || fail "Could not save backup settings."

    ghb_push_tool "$id"

    pct exec "$id" -- /usr/local/bin/hermes-backup.sh --install || fail "First backup failed."
    echo ""
    ok "GitHub backup is on: github.com/$repo/tree/HEAD/$dir"
}

ghb_push_tool() {  # refresh the backup job in the container from main
    local tmp; tmp=$(mktemp)
    curl -fsSL --max-time 30 "${GHB_TOOL_URL}?$(date +%s)" -o "$tmp" || { rm -f "$tmp"; fail "Could not download the backup job."; }
    pct push "$1" "$tmp" /usr/local/bin/hermes-backup.sh --perms 755 || { rm -f "$tmp"; fail "Could not copy the backup job."; }
    rm -f "$tmp"
}

ghb_restore() {
    local id="$1" c rc=0
    warn "This replaces Hermes' skills, scripts, jobs, settings and memories"
    warn "with the latest GitHub backup. API keys and Google sign-in stay."
    read -p "  Restore now? [y/N]: " c </dev/tty
    [[ "$c" =~ ^[Yy]$ ]] || { info "Cancelled."; return; }
    ghb_push_tool "$id"
    info "Stopping Hermes..."
    pct exec "$id" -- bash -c "cd ${DATA_DIR} && docker compose stop" >/dev/null 2>&1 || true
    pct exec "$id" -- env HERMES_DATA="${DATA_DIR}/data" /usr/local/bin/hermes-backup.sh --restore || rc=$?
    info "Starting Hermes..."
    pct exec "$id" -- bash -c "cd ${DATA_DIR} && docker compose up -d" >/dev/null || fail "Could not start Hermes."
    (( rc == 0 )) || fail "Restore failed. Hermes was started with its previous files."
    ok "Hermes restored and running."
}

ghb_off() {
    local id="$1" c repo
    repo=$(ghb_conf_get "$id" HERMES_BACKUP_REPO)
    read -p "  Turn off the nightly GitHub backup? [y/N]: " c </dev/tty
    [[ "$c" =~ ^[Yy]$ ]] || { info "Cancelled."; return; }
    pct exec "$id" -- rm -rf "$GHB_CRON" "$GHB_CONF" /root/hermes-backup-repo \
        "$GHB_KEY" "$GHB_KEY.pub" /usr/local/bin/hermes-backup.sh \
        /etc/cron.d/backup-hermes /etc/backup-hermes.conf /root/backup-hermes-repo \
        /root/.ssh/backup_hermes /root/.ssh/backup_hermes.pub /usr/local/bin/backup-hermes.sh
    ok "Nightly backup off. Files already on GitHub stay."
    repo="${repo#git@github.com:}"; repo="${repo%.git}"
    if [[ -n "$repo" ]]; then
        echo "  Also delete the 'hermes-backup' (or older 'backup-hermes') key at https://github.com/$repo/settings/keys"
    fi
}

# --- Menu --------------------------------------------------------------------
backups_menu() {
    local id="$EXISTING_CTID" opts host gh
    while true; do
        banner "Backups"
        host=0; gh="off"
        on_host "$id" && host=1
        pct exec "$id" -- test -f "$GHB_CRON" 2>/dev/null && gh="on"
        if (( host )); then ok "Data in ${HOST_DATA} for setup-backup; nightly GitHub backup ${gh}"
        else warn "Data on the container's disk, out of setup-backup's reach; GitHub ${gh}"; fi
        opts=("Save to file" "Nightly to GitHub")
        if (( host )); then opts+=("Fix permissions"); else opts+=("Move data to host"); fi
        [[ -z "$(old_copies "$id")" ]] || opts+=("Delete old copy")
        menu "${opts[@]}" "Back"
        case "$CHOICE" in
            "Save to file")      action_backup || warn "Backup failed." ;;
            "Nightly to GitHub") action_github_backup ;;
            "Move data to host") data_move || true ;;
            "Fix permissions")   fix_perms "$(host_uid "$id")" || true ;;
            "Delete old copy")   drop_old || true ;;
            Back)                exit 20 ;;
        esac
    done
}

# --- Main --------------------------------------------------------------------
case "${1:-}" in
    attach) attach "${2:?ctid}"; exit ;;
    detect) detect; exit ;;
    fix)    EXISTING_CTID="${2:-$EXISTING_CTID}" ;;
esac
[[ -n "$EXISTING_CTID" ]] || fail "Run setup-hermes.sh and choose Backups."
case "${1:-}" in
    "")        backups_menu ;;
    save)      action_backup ;;
    reinstall) before_reinstall ;;
    fix)       fix_perms "$(host_uid "$EXISTING_CTID")" "${3:-}" ;;
    *)         fail "Usage: hermes-data.sh [save|reinstall|detect|attach <ctid>|fix <ctid>]" ;;
esac
