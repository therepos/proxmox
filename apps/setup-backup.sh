#!/usr/bin/env bash
# bash -c "$(wget -qLO- https://github.com/therepos/proxmox/raw/main/apps/setup-backup.sh?$(date +%s))"
# Name: Backup
# Purpose: Encrypted backup of app data and chosen folders.
# =============================================================================
# Usage:
#   setup-backup                   Interactive menu (on the machine that holds the data: the PVE host, or a VM)
#   setup-backup run               Back up now (what the nightly timer runs)
#   setup-backup run usb           Back up to the USB drive only (runs when the drive is plugged in)
#   setup-backup restore <app>     Restore one app's data: exit 0 restored, 3 no backup, other failure
#
# Stored on this machine (root only, mode 600):
#   /etc/setup-backup/backup.env   Backup password, GitHub token, time, destinations and what to back up
#   /etc/setup-backup/rclone.conf  OneDrive sign-in
#   /etc/homelab/mail.env          Alert email settings (shared with setup-portainer.sh)
# Backups: <USB drive>/proxmox and OneDrive:/proxmox (restic repositories)
# =============================================================================

set -euo pipefail

# --- Settings ----------------------------------------------------------------
APPS_DIR="${APPS_DIR:-/mnt/sec/apps}"
CONF_DIR="${CONF_DIR:-/etc/setup-backup}"
CONF="$CONF_DIR/backup.env"
RCLONE_CONFIG="${RCLONE_CONFIG:-$CONF_DIR/rclone.conf}"
MAIL_CONF="${MAIL_CONF:-/etc/homelab/mail.env}"
PORTAINER_BACKUP_ENV="/etc/portainer-setup/backup.env"
STATE_DIR="${STATE_DIR:-/var/lib/setup-backup}"
USB_MNT="${USB_MNT:-/mnt/backup}"
FSTAB="${FSTAB:-/etc/fstab}"
REPO_NAME="proxmox"
SNAP_HOST="proxmox"            # fixed, so a rebuilt VM finds its old snapshots
BACKUP_TIME_DEFAULT="03:00"
UNIT="setup-backup"
UNIT_DIR="${UNIT_DIR:-/etc/systemd/system}"
PLUG_RULE="${PLUG_RULE:-/etc/udev/rules.d/99-setup-backup.rules}"
MIRROR_DIR="${MIRROR_DIR:-$APPS_DIR/github}"   # copies of the owner's GitHub repositories, backed up like an app
GITHUB_API="${GITHUB_API:-https://api.github.com}"
GITHUB_GIT="${GITHUB_GIT:-https://github.com}"
SCRIPT_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-backup.sh"
# Re-downloadable or throwaway data, never backed up
EXCLUDES="${EXCLUDES:-.cache
$APPS_DIR/comfyui/models
$APPS_DIR/comfyui/python
$APPS_DIR/comfyui/cache
$APPS_DIR/ollama/models}"
export APPS_DIR RCLONE_CONFIG STATE_DIR USB_MNT REPO_NAME SNAP_HOST EXCLUDES MIRROR_DIR GITHUB_API GITHUB_GIT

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
declare -gA _MENU_LAST=()
_MENU_TITLE=""; _MENU_FROM=""; _MENU_PENDING=0; _MENU_BACK=0; _MENU_FIRST=0; _MENU_ROW=""; _ROW=""
_MENU_KEYS="123456789abcdefghijklmnopqrstuvwxyz"; _MENU_LINES=0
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
# One keypress into the named variable: "" for Enter, UP/DOWN for the arrows, ESC for other escape keys
_menu_read() {
  local -n _k="$1"; local _r _s
  IFS= read -rsn1 _k </dev/tty || exit 0
  [[ "$_k" == $'\033' ]] || return 0
  _k=ESC
  IFS= read -rsn1 -t 0.05 _s </dev/tty || return 0
  [[ "$_s" == "[" || "$_s" == O ]] || return 0
  # Read to the sequence's final byte only, so a held arrow key moves once per repeat
  while IFS= read -rsn1 -t 0.05 _r </dev/tty; do _s+="$_r"; [[ "$_s" == O? || "$_r" == [@-~] ]] && break; done
  case "$_s" in "[A"|OA) _k=UP ;; "[B"|OB) _k=DOWN ;; esac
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
# Option rows down to the prompt: _menu_draw <highlighted row> <row Enter picks> <name width> <range> <eol> <option>...
# (rows count from 1, 0 = none). _MENU_LINES = screen lines of the options, so an arrow redraws them in place.
_menu_draw() {
  local cur="$1" p="$2" w="$3" range="$4" eol="$5" i=0 o name desc lead on kc nc pk="" cols v
  shift 5
  (( p )) || p="$cur"
  (( p )) && pk=" [${_MENU_KEYS:p-1:1}]"
  cols="$(stty size </dev/tty 2>/dev/null || true)"; cols="${cols#* }"; [[ "$cols" =~ ^[0-9]+$ ]] || cols=0
  _MENU_LINES=0
  for o in "$@"; do
    i=$((i + 1)); name="${o%%|*}"; desc=""; [[ "$o" == *"|"* ]] && desc="${o#*|}"
    lead="  "; on=""; kc="$_MK"; nc="$_CH"; [[ "$name" == Back ]] && { kc="$_MX"; nc="$_CD"; }
    if (( i == cur )); then if [[ -n "$_MK" ]]; then on=$'\033[7m'; else lead="> "; fi; fi
    printf '%s%s %s' "$lead" "$(_menu_key "${_MENU_KEYS:i-1:1}" "$kc$on")" "$nc$on"
    if [[ -n "$desc" ]]; then printf '%-*s%s  %s%s' "$w" "$name" "$_C0" "$_CD" "$desc"; else printf '%s' "$name"; fi
    printf '%s%s\n' "$_C0" "$eol"
    v=$(( 6 + (${#desc} ? w + 2 + ${#desc} : ${#name}) ))   # visible width; a wider row wraps
    _MENU_LINES=$(( _MENU_LINES + (cols ? (v - 1) / cols + 1 : 1) ))
  done
  printf '  %s %sExit%s%s\n%s\n' "$(_menu_key 0 "$_MX")" "$_CD" "$_C0" "$eol" "$eol"
  printf '  %sChoose %s%s:%s %s' "$_CH" "$range" "$pk" "$_C0" "$eol"
}
# MENU_DEFAULT=<option> on the line before menu: Enter picks that option this once (Done in a checklist),
# while Space picks the highlighted row.
menu() {
  local o i=0 w=0 n=$# k cur=0 dflt=0 pick=0 range
  local title="$_MENU_TITLE" keys="$_MENU_KEYS" last="${_MENU_LAST[$_MENU_TITLE]:-}"
  { true </dev/tty; } 2>/dev/null || { warn "No terminal for the menu."; exit 0; }
  (( n <= ${#keys} )) || { warn "Too many options for one-key choice."; exit 1; }
  _MENU_PENDING=0; _MENU_BACK=0
  for o in "$@"; do
    i=$((i + 1)); o="${o%%|*}"; (( ${#o} > w )) && w=${#o}
    [[ -n "$last" && "$o" == "$last" ]] && cur=$i
    [[ -n "${MENU_DEFAULT:-}" && "$o" == "$MENU_DEFAULT" ]] && dflt=$i
  done
  MENU_DEFAULT=""
  # A checklist starts on row 1, so Space works at once; Enter there is MENU_DEFAULT, never the highlight
  (( cur || ! dflt )) || cur=1
  if (( n <= 9 )); then range="0-$n"
  elif (( n == 10 )); then range="0-9, a"
  else range="0-9, a-${keys:n-1:1}"; fi
  echo ""
  _menu_draw "$cur" "$dflt" "$w" "$range" "" "$@"
  while (( ! pick )); do
    _menu_read k
    case "$k" in
      "")  pick=$(( dflt ? dflt : cur )) ;;
      " ") pick=$cur ;;
      0)   echo 0; exit 0 ;;
      UP|DOWN)
        if [[ "$k" == UP ]]; then i=$(( cur > 1 ? cur - 1 : (cur ? 1 : n) )); else i=$(( cur ? (cur < n ? cur + 1 : n) : 1 )); fi
        (( i != cur )) || continue
        cur=$i
        # In place on the terminal (not into a log); otherwise the rows again below
        if _menu_tty; then
          { printf '\r\033[%dA' $(( _MENU_LINES + 2 )); _menu_draw "$cur" "$dflt" "$w" "$range" $'\033[K' "$@"; } >/dev/tty
        else echo ""; _menu_draw "$cur" "$dflt" "$w" "$range" "" "$@"; fi ;;
      *)
        k="${k,,}"; o="${keys%%"$k"*}"
        if [[ "$o" != "$keys" ]] && (( ${#o} < n )); then pick=$(( ${#o} + 1 )); fi ;;
    esac
  done
  echo "${keys:pick-1:1}"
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

# True only if a controlling terminal can actually be opened.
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
ask_secret(){ local in=""; have_tty || fail "No terminal to ask: $1"
  read -rsp "$1: " in </dev/tty; echo >/dev/tty; printf '%s' "$in"; }
ask_new_secret(){ # asks twice
  local a b
  while true; do
    a="$(ask_secret "$1")"; b="$(ask_secret "Confirm password")"
    [[ -n "$a" ]] || { echo "Password cannot be empty." >/dev/tty; continue; }
    [[ "$a" == "$b" ]] || { echo "Passwords do not match." >/dev/tty; continue; }
    printf '%s' "$a"; return
  done
}
yesno(){ # yesno "prompt" default(y|n); no terminal -> default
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

is_pve(){ [[ "${IS_PVE:-}" == 1 ]] || { [[ -z "${IS_PVE:-}" ]] && { [[ -f /etc/pve/.version ]] || command -v pveversion >/dev/null 2>&1; }; }; }
if is_pve; then IS_PVE=1; else IS_PVE=0; fi; export IS_PVE

# --- Engine: restic runs, container pausing, restore, mail ---------------------
engine(){ # engine <action> [args]  — secrets are passed via environment, never argv
  local py rc=0; py="$(mktemp)"
  cat >"$py" <<'PY'
import datetime, json, os, shutil, signal, smtplib, subprocess, sys, tempfile, time
from email.message import EmailMessage

def _bye(sig, frame): raise SystemExit(128 + sig)   # so finally blocks unpause/restart containers
for _s in (signal.SIGTERM, signal.SIGHUP): signal.signal(_s, _bye)

E = os.environ
APPS = E["APPS_DIR"]
LABEL = {"usb": "USB drive", "onedrive": "OneDrive"}
EXCL = [x for x in E.get("EXCLUDES", "").split("\n") if x]
TTY = sys.stderr.isatty()

class Fail(Exception): pass
C = sys.stdout.isatty() or bool(E.get("FORCE_COLOR"))
def ok(m): print(("\033[1;32m[ OK ]\033[0m " if C else "[ OK ] ") + m, flush=True)
def info(m): print(("\033[1;36m[INFO]\033[0m " if C else "[INFO] ") + m, flush=True)
def warn(m): print(("\033[1;33m[WARN]\033[0m " if C else "[WARN] ") + m, file=sys.stderr, flush=True)

def repo(dest):
    return f"{E['USB_MNT']}/{E['REPO_NAME']}" if dest == "usb" else f"rclone:onedrive:{E['REPO_NAME']}"

def restic(dest, *args, check=True, stream=None):
    env = dict(E, RESTIC_PASSWORD=E.get("BACKUP_PASSWORD", ""), RESTIC_PROGRESS_FPS="0.5")
    cmd = ["restic", "-r", repo(dest), "--no-cache" if dest == "usb" else "--cleanup-cache", *args]
    if stream:
        ef = tempfile.TemporaryFile(mode="w+")
        p = subprocess.Popen(cmd, env=env, stdout=subprocess.PIPE, stderr=ef, text=True)
        last = None
        for l in p.stdout:
            try: m = json.loads(l)
            except ValueError: continue
            if m.get("message_type") == "summary": last = m
            elif m.get("message_type") == "status" and TTY:
                done, tot = m.get("bytes_done", 0), m.get("total_bytes", 0) or 1
                sys.stderr.write(f"\r       {stream}: {100 * done // tot:3d}%  ({gb(done)} of {gb(tot)})   ")
        p.wait(); ef.seek(0); err = ef.read(); ef.close()
        if TTY: sys.stderr.write("\r" + " " * 70 + "\r")
        if p.returncode not in (0, 3): raise Fail(short(err) or f"restic exit {p.returncode}")
        if not last: raise Fail("restic gave no result")
        return last, p.returncode
    r = subprocess.run(cmd, env=env, capture_output=True, text=True)
    if check and r.returncode != 0: raise Fail(short(r.stderr) or f"restic exit {r.returncode}")
    return r

def short(err):
    lines = [l.strip() for l in (err or "").strip().splitlines() if l.strip()]
    fatal = [l for l in lines if l.startswith("Fatal:") or "rror" in l]
    return (fatal or lines or [""])[0][:300]

def gb(n): return f"{n/1e9:.1f} GB" if n >= 1e8 else f"{n/1e6:.0f} MB"

def dests(): return [d for d in E.get("DESTS", "").split() if d in LABEL]

def items(dest):
    """[(name, path)] for one destination: every app folder except skipped ones, plus chosen folders."""
    skip = set(x for x in E.get(f"SKIP_APPS_{dest}", "").split("|") if x)
    out = []
    if os.path.isdir(APPS):
        for n in sorted(os.listdir(APPS)):
            p = os.path.join(APPS, n)
            if not n.startswith(".") and os.path.isdir(p) and n not in skip: out.append((n, p))
    for f in E.get(f"FOLDERS_{dest}", "").split("|"):
        if f: out.append((os.path.basename(f.rstrip("/")) or f, f))
    return out

def excluded(path, root):
    return os.path.basename(path) in [x for x in EXCL if "/" not in x] or path in EXCL

def walk_size(root):
    total = files = 0
    for d, dirs, fs in os.walk(root):
        dirs[:] = [x for x in dirs if not excluded(os.path.join(d, x), root)]
        for f in fs:
            try: total += os.lstat(os.path.join(d, f)).st_size; files += 1
            except OSError: pass
    return total, files

def has_files(root):
    for d, dirs, fs in os.walk(root):
        dirs[:] = [x for x in dirs if not excluded(os.path.join(d, x), root)]
        if fs: return True
    return False

def excl_args(path):
    a = ["--exclude-caches"]
    for x in EXCL:
        if "/" not in x: a.append(f"--exclude={x}")
        elif x.startswith(path.rstrip("/") + "/"): a.append(f"--exclude={x}")
    return a

# ---- Docker, on this machine and inside Proxmox guests ----
import re, shlex
PVE = E.get("IS_PVE") == "1"
DBIMG = re.compile(r"postgres|postgis|pgvector|timescale|mariadb|mysql|mongo|redis|valkey|couchdb|influx|clickhouse|elastic|meili", re.I)
LIST = ("command -v docker >/dev/null 2>&1 || exit 0; docker ps -q | xargs -r docker inspect "
        "--format '{{.Name}}|{{.Config.Image}}|{{range .Mounts}}{{.Source}};{{end}}'")

def guests():
    """Running VMs and containers of this Proxmox host: [("qm"|"pct", id)]."""
    out = []
    if not PVE: return out
    for kind, col in (("qm", 2), ("pct", 1)):
        r = subprocess.run([kind, "list"], capture_output=True, text=True)
        for l in r.stdout.splitlines()[1:]:
            f = l.split()
            if len(f) > col and f[0].isdigit() and f[col] == "running": out.append((kind, f[0]))
    return out

def gexec(where, script, timeout=60):
    """Run a shell line here (where is None) or in a guest; its output, or None when it failed."""
    try:
        if where is None:
            r = subprocess.run(["sh", "-c", script], capture_output=True, text=True, timeout=timeout)
            return r.stdout if r.returncode == 0 else None
        kind, gid = where
        if kind == "pct":
            r = subprocess.run(["pct", "exec", gid, "--", "sh", "-c", script], capture_output=True, text=True, timeout=timeout)
            return r.stdout if r.returncode == 0 else None
        r = subprocess.run(["qm", "guest", "exec", gid, "--timeout", str(timeout), "--", "sh", "-c", script],
                           capture_output=True, text=True, timeout=timeout + 30)
        j = json.loads(r.stdout or "{}")
        return j.get("out-data", "") if r.returncode == 0 and j.get("exitcode") == 0 else None
    except (subprocess.TimeoutExpired, ValueError, OSError):
        return None

_ctrs = None
def all_containers():
    """[(where, name, image, [bind sources])] for every running container that can be reached."""
    global _ctrs
    if _ctrs is None:
        _ctrs = []
        for where in [None] + guests():
            for l in (gexec(where, LIST) or "").splitlines():
                f = l.split("|")
                if len(f) == 3: _ctrs.append((where, f[0].lstrip("/"), f[1], [x for x in f[2].split(";") if x]))
    return _ctrs

def containers_using(path):
    """Running containers with a bind mount at or below path (a guest may mount the share elsewhere)."""
    p = path.rstrip("/"); a = APPS.rstrip("/")
    tail = f"/{os.path.basename(a)}/{os.path.basename(p)}/" if p.startswith(a + "/") else None
    out = []
    for c in all_containers():
        for s in c[3]:
            s = s.rstrip("/")
            if s == p or s.startswith(p + "/") or (c[0] and tail and tail in s + "/"):
                out.append(c); break
    return out

def docker(c, *args):
    gexec(c[0], "docker " + " ".join(shlex.quote(x) for x in (*args, c[1])), timeout=180)

def quiesce(path):
    """Freeze the apps using path: stopped when one is a database (a clean copy), else paused."""
    cs = sorted(containers_using(path), key=lambda c: bool(DBIMG.search(c[2])))     # databases last
    mode = "stop" if any(DBIMG.search(c[2]) for c in cs) else "pause"
    for c in cs: docker(c, *(("stop", "-t", "60") if mode == "stop" else ("pause",)))
    return cs, mode

def resume(cs, mode):
    for c in reversed(cs): docker(c, "start" if mode == "stop" else "unpause")

# ---- Proxmox settings ----
PVE_FILES = ["/etc/pve/storage.cfg", "/etc/pve/datacenter.cfg", "/etc/pve/jobs.cfg", "/etc/pve/user.cfg",
             "/etc/pve/qemu-server", "/etc/pve/lxc", "/etc/pve/firewall", "/etc/pve/mapping",
             "/etc/network/interfaces", "/etc/fstab", "/etc/hosts", "/etc/hostname", "/etc/modules", "/etc/modprobe.d",
             "/etc/default/grub", "/etc/kernel/cmdline", "/etc/udev/rules.d", "/etc/vzdump.conf",
             "/etc/apt/sources.list", "/etc/apt/sources.list.d", "/var/spool/cron/crontabs/root"]

def pve_settings():
    """Copy this host's settings (no keys or passwords) into the apps folder, where they are backed up like an app."""
    if not PVE or not os.path.isdir(APPS): return
    root = E.get("PVE_ROOT", ""); dst = os.path.join(APPS, "proxmox"); tmp = dst + ".new"
    shutil.rmtree(tmp, ignore_errors=True)
    for f in PVE_FILES:
        src = root + f; to = tmp + f
        try:
            if os.path.isdir(src): shutil.copytree(src, to, copy_function=shutil.copy2, dirs_exist_ok=True)
            elif os.path.isfile(src): os.makedirs(os.path.dirname(to), exist_ok=True); shutil.copy2(src, to)
        except OSError: pass
    if not os.path.isdir(tmp): return
    with open(os.path.join(tmp, "README.txt"), "w") as f:
        f.write("Settings of this Proxmox host, copied before each backup. Each file sits under its original path.\n"
                "To reuse one on a rebuilt host, copy it back to that path (a VM is etc/pve/qemu-server/<id>.conf).\n")
    os.utime(os.path.join(tmp, "README.txt"), (0, 0))        # a fixed date: an unchanged copy stays unchanged
    old = dst + ".old"; shutil.rmtree(old, ignore_errors=True)
    if os.path.isdir(dst): os.rename(dst, old)
    os.rename(tmp, dst); shutil.rmtree(old, ignore_errors=True)

# ---- State and mail ----
def state():
    try: return json.load(open(os.path.join(E["STATE_DIR"], "state.json")))
    except Exception: return {}
def save_state(**kw):
    os.makedirs(E["STATE_DIR"], exist_ok=True)
    s = state(); s.update(kw)
    json.dump(s, open(os.path.join(E["STATE_DIR"], "state.json"), "w"))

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

# ---- GitHub repositories ----
MIRROR = E.get("MIRROR_DIR", "")

def gh_api(path):
    import urllib.error, urllib.request
    req = urllib.request.Request(E["GITHUB_API"] + path, headers={
        "Authorization": "Bearer " + E.get("GITHUB_BACKUP_TOKEN", ""), "Accept": "application/vnd.github+json",
        "User-Agent": "setup-backup"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r: return json.load(r)
    except urllib.error.HTTPError as e:
        if e.code in (401, 403): raise Fail(f"GitHub did not accept the token ({e.code})")
        raise Fail(f"GitHub answered {e.code}")
    except (OSError, ValueError) as e:
        raise Fail(f"GitHub not reachable ({getattr(e, 'reason', e)})")

def gh_repos():
    """owner/name of every repository the token's user owns, alone or through an organization."""
    import re
    out = set(); page = 1
    while True:
        got = gh_api(f"/user/repos?affiliation=owner,organization_member&per_page=100&page={page}")
        for r in got:
            n = r.get("full_name", "")
            if re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9._-]*/[A-Za-z0-9_][A-Za-z0-9._-]*", n) and not n.startswith("deleted/"):
                out.add(n)
        if len(got) < 100: return sorted(out)
        page += 1

def git(*args, cwd=None):
    import base64
    auth = base64.b64encode(("x-access-token:" + E.get("GITHUB_BACKUP_TOKEN", "")).encode()).decode()
    env = dict(E, GIT_TERMINAL_PROMPT="0", GIT_CONFIG_COUNT="2",       # the token never reaches argv or the disk
               GIT_CONFIG_KEY_0="http.extraHeader", GIT_CONFIG_VALUE_0="Authorization: Basic " + auth,
               GIT_CONFIG_KEY_1="safe.directory", GIT_CONFIG_VALUE_1="*")
    r = subprocess.run(["git", *args], cwd=cwd, env=env, capture_output=True, text=True, timeout=3600)
    if r.returncode != 0:
        err = [l.strip() for l in r.stderr.splitlines() if l.strip()]
        raise Fail(([l for l in err if l.startswith(("fatal:", "error:"))] or err or [f"git exit {r.returncode}"])[0][:200])

def mirror():
    """Update the copies; returns (summary, repositories that left GitHub this run)."""
    if not shutil.which("git"): raise Fail("git is not installed")
    if not os.path.isdir(APPS): raise Fail(f"{APPS} is missing (is /mnt/sec mounted?)")
    want = gh_repos()
    if not want: raise Fail("the token sees no repositories")
    gone_dir = os.path.join(MIRROR, "deleted")
    new = []; errors = []; gone = []
    for full in want:
        dst = os.path.join(MIRROR, full + ".git"); old = os.path.join(gone_dir, full + ".git")
        try:
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            if not os.path.isdir(dst) and os.path.isdir(old):                          # it is back on GitHub
                os.rename(old, dst)
                if not os.listdir(os.path.dirname(old)): os.rmdir(os.path.dirname(old))
            if os.path.isdir(dst):
                git("fetch", "--prune", "--quiet", "origin", cwd=dst)
            else:
                tmp = dst + ".part"; shutil.rmtree(tmp, ignore_errors=True)
                git("clone", "--mirror", "--quiet", f"{E['GITHUB_GIT']}/{full}.git", tmp)
                os.rename(tmp, dst); new.append(full)
        except (Fail, OSError, subprocess.TimeoutExpired) as e:
            errors.append(f"{full}: {e}")
    # GitHub's list was complete, so a copy that is not on it left GitHub: keep it under deleted/
    for owner in sorted(os.listdir(MIRROR)):
        od = os.path.join(MIRROR, owner)
        if owner == "deleted" or owner.startswith(".") or not os.path.isdir(od): continue
        for d in sorted(os.listdir(od)):
            full = f"{owner}/{d[:-4]}"
            if not d.endswith(".git") or full in want: continue
            tgt = os.path.join(gone_dir, owner, d)
            os.makedirs(os.path.dirname(tgt), exist_ok=True); shutil.rmtree(tgt, ignore_errors=True)
            os.rename(os.path.join(od, d), tgt); gone.append(full)
        if not os.listdir(od): os.rmdir(od)
    detail = f"{len(want)} repositories"
    if new and len(new) < len(want): detail += f", new: {' '.join(new)}"
    if gone: detail += f", no longer on GitHub (kept in deleted/): {' '.join(gone)}"
    if errors: raise Fail("; ".join(errors[:5]) + (f" and {len(errors) - 5} more" if len(errors) > 5 else ""))
    return detail, gone

def a_github_check():
    print(f"{gh_api('/user').get('login', '?')}, {len(gh_repos())} repositories")

def a_github_mirror():
    detail, _ = mirror()
    ok(f"GitHub: {detail}, in {MIRROR}")

# ---- Backup ----
def reachable(dest):
    if dest == "usb":
        try: os.listdir(E["USB_MNT"])          # triggers the automount
        except OSError: pass
        if not os.path.isdir(repo(dest)): raise Fail("USB drive not connected")
    restic(dest, "cat", "config")

def line(action, mb, detail): return f"{action:<8} {mb:.1f} MB  {detail}"

def backup_dest(dest):
    reachable(dest)
    restic(dest, "unlock", check=False)
    snaps = json.loads(restic(dest, "snapshots", "--json").stdout or "[]")
    seen = set(p for s in snaps for p in s.get("paths", []))
    added = 0; marks = []; errors = []; empty = []
    its = items(dest)
    apps = [p for n, p in its if p.startswith(APPS.rstrip("/") + "/")]
    if not os.path.isdir(APPS) or (apps and not any(os.path.isdir(p) and has_files(p) for p in apps)):
        raise Fail(f"{APPS} is missing or empty (is /mnt/sec mounted?); nothing backed up")
    for name, path in its:
        if not os.path.isdir(path) or not has_files(path):
            empty.append(name); continue            # never let an empty folder become the latest backup
        frozen, mode = quiesce(path)
        try:
            tag = f"app:{name}" if path.startswith(APPS.rstrip("/") + "/") else "folder"
            s, rc = restic(dest, "backup", path, "--json", "--host", E["SNAP_HOST"], "--tag", tag, *excl_args(path),
                           stream=f"{LABEL[dest]}: {name}")
        except Fail as e:
            errors.append(f"{name}: {e}"); continue
        finally:
            resume(frozen, mode)
        if rc == 3: errors.append(f"{name}: some files could not be read (rest saved)")
        added += s.get("data_added", 0)
        if path not in seen: marks.append("+" + name)
        elif s.get("files_new", 0) or s.get("files_changed", 0): marks.append("~" + name)
    keep = ["--host", E["SNAP_HOST"], "--keep-daily", "7", "--keep-weekly", "4", "--keep-monthly", "12", "--keep-yearly", "3"]
    if datetime.date.today().isoweekday() == 7 or E.get("PRUNE") == "1": keep.append("--prune")
    try: restic(dest, "forget", *keep)
    except Fail as e: errors.append(f"cleanup: {e}")
    detail = " ".join(marks) or "No changes"
    if empty: detail += f" (empty, skipped: {' '.join(empty)})"
    if errors: raise Fail("; ".join(errors) + (f" (saved: {detail})" if marks else ""))
    return added / 1e6, detail

def usb_present():
    try: os.listdir(E["USB_MNT"])              # triggers the automount
    except OSError: pass
    return os.path.isdir(repo("usb"))

def usb_reminder(host):
    """One email when the unplugged drive has not been updated for 30 days, then weekly."""
    st = state(); now = time.time()
    last = st.get("usb_last_ok") or st.get("usb_since")
    if not last: save_state(usb_since=now); return
    if E.get("NIGHTLY") != "1" or now - last < 30 * 86400 or now - st.get("usb_reminded", 0) < 7 * 86400 - 3600: return
    when = datetime.datetime.fromtimestamp(last).strftime("%Y-%m-%d")
    try:
        if send_mail(f"[{host}] Plug in the backup drive", f"The USB drive has not been updated since {when}.\n"
                     "Plug it into the server: the backup starts by itself and an email tells you when it is safe to unplug.\n"):
            save_state(usb_reminded=now)
    except Exception as m: print(f"reminder email failed: {m}", file=sys.stderr)

def verify(dest):
    """Every 30 days, read back a sample of the backup to prove it can be restored."""
    if time.time() - state().get(f"checked_{dest}", 0) < 30 * 86400: return
    try: restic(dest, "check", "--read-data-subset=2%")
    except Fail as e: raise Fail(f"saved, but the backup failed its monthly check: {e}")
    save_state(**{f"checked_{dest}": time.time()})

def a_run(only=""):
    host = os.uname().nodename
    plugged = only == "usb" and E.get("PLUGGED") == "1"     # started by plugging the drive in
    ds = [d for d in dests() if not only or d == only]
    if not ds: raise Fail("No backup destination set up")
    if plugged and time.time() - state().get("usb_last_ok", 0) < 3600: return
    if datetime.date.today().isoweekday() == 7 and E.get("NIGHTLY") == "1" and not only:
        for c in (["restic", "self-update"], ["rclone", "selfupdate"]):
            if shutil.which(c[0]): subprocess.run(c, capture_output=True)
    lines = []; failed = []; gone = []
    if not only:
        try: pve_settings()
        except Exception as e: warn(f"Proxmox settings not copied: {e}")
    if E.get("GITHUB_BACKUP_TOKEN") and not only:   # first, so tonight's copies are in tonight's backup
        try:
            detail, gone = mirror()
            lines.append(line("Saved", 0.0, f"GitHub: {detail}"))
            if E.get("NIGHTLY") == "1": print(lines[-1], flush=True)
            else: ok(f"GitHub: {detail}")
        except Exception as e:
            msg = str(e) if isinstance(e, Fail) else f"{type(e).__name__}: {e}"
            lines.append(line("Failed", 0.0, f"GitHub: {msg}")); failed.append(("github", msg))
            if E.get("NIGHTLY") == "1": print(lines[-1], flush=True)
            else: warn(f"GitHub: {msg}")
    for d in ds:
        if d == "usb" and not only and len(ds) > 1 and not usb_present():
            usb_reminder(host)                # the drive is kept unplugged: not a failure
            if E.get("NIGHTLY") != "1": info("USB drive: not connected, skipped. Plug it in and it updates by itself.")
            continue
        try:
            mb, detail = backup_dest(d)
            save_state(**{f"{d}_last_ok": time.time()})
            verify(d)
            lines.append(line("Saved", mb, f"{LABEL[d]}: {detail}"))
            if E.get("NIGHTLY") == "1": print(lines[-1], flush=True)
            else: ok(f"{LABEL[d]}: saved {mb:.1f} MB ({detail})")
        except Exception as e:
            msg = str(e) if isinstance(e, Fail) else f"{type(e).__name__}: {e}"
            lines.append(line("Failed", 0.0, f"{LABEL[d]}: {msg}")); failed.append((d, msg))
            if E.get("NIGHTLY") == "1": print(lines[-1], flush=True)
            else: warn(f"{LABEL[d]}: {msg}")
    save_state(last_run=time.time(), last_result="ok" if not failed else "failed")
    if failed:
        hints = []
        for d, msg in failed:
            if d == "github":
                if "token" in msg: hints.append("Run setup-backup → Settings → GitHub repositories → Change token.")
            elif "not connected" in msg: hints.append("Plug the USB drive back in; it reconnects by itself.")
            elif d == "onedrive" and ("token" in msg.lower() or "401" in msg or "auth" in msg.lower()):
                hints.append("Run setup-backup → Where to back up → Reconnect OneDrive.")
            elif "monthly check" in msg: hints.append("Run setup-backup → Back up now. If it fails again, that drive or OneDrive folder is damaged: replace it and set it up again.")
            elif "password" in msg.lower(): hints.append("Run setup-backup → Settings → Change backup password.")
        try: send_mail(f"[{host}] App data backup FAILED", "\n".join(lines) + ("\n\nFix: " + " ".join(hints) if hints else "") + "\n")
        except Exception as m: print(f"alert email failed too: {m}", file=sys.stderr)
        sys.exit(1)
    if plugged:
        subprocess.run(["sync"]); subprocess.run(["umount", E["USB_MNT"]], capture_output=True)
        try: send_mail(f"[{host}] USB drive updated, safe to unplug", "\n".join(lines) + "\n")
        except Exception as m: print(f"email failed: {m}", file=sys.stderr)
    if gone and E.get("NIGHTLY") == "1":
        try: send_mail(f"[{host}] GitHub repository no longer on GitHub", "Its copy is kept in " + os.path.join(MIRROR, "deleted") + ":\n" + "\n".join(gone) + "\n")
        except Exception as m: print(f"email failed: {m}", file=sys.stderr)
    if E.get("NIGHTLY") == "1" and not only and time.time() - state().get("last_ok_mail", 0) > 7 * 86400 - 3600:
        try:
            if send_mail(f"[{host}] App data backups OK", "App data backup is working.\n" + "\n".join(lines) + "\n"):
                save_state(last_ok_mail=time.time())
        except Exception as m: print(f"weekly email failed: {m}", file=sys.stderr)

def a_status():
    st = state()
    if not st.get("last_run"): print("never run"); return
    t = datetime.datetime.fromtimestamp(st["last_run"]).strftime("%Y-%m-%d %H:%M")
    print(f"last: {t} {'OK' if st.get('last_result') == 'ok' else 'FAILED'}")

# ---- Restore ----
def latest(path):
    """Newest snapshot of path across destinations: (dest, snapshot) or (None, None)."""
    best = (None, None); down = []; usb = None
    for d in dests():
        try:
            reachable(d)
            snaps = json.loads(restic(d, "snapshots", "--json", "--path", path).stdout or "[]")
        except Fail as e:
            down.append(f"{LABEL[d]}: {e}"); continue
        for s in snaps:
            if best[1] is None or s["time"] > best[1]["time"]: best = (d, s)
            if d == "usb" and (usb is None or s["time"] > usb["time"]): usb = s
    if best[1] is None and down: raise Fail("Cannot check backups: " + "; ".join(down))
    if down and best[1] is not None: best = (best[0], dict(best[1], _down=down))
    if best[0] != "usb" and usb and newest(usb) >= newest(best[1]) - 6 * 3600:
        best = ("usb", usb)                  # nearly as new and much faster than the cloud
    return best

def newest(s): return datetime.datetime.fromisoformat(s["time"][:19]).timestamp()

def ask_tty(prompt):
    try: fd = os.open("/dev/tty", os.O_RDWR | os.O_NOCTTY)
    except OSError: return False
    try:
        os.write(fd, prompt.encode()); ans = b""
        while not ans.endswith(b"\n"):
            c = os.read(fd, 1)
            if not c: break
            ans += c
        return ans.decode(errors="ignore").strip().lower().startswith("y")
    finally:
        os.close(fd)

def cache_dirs(path):
    out = []
    for d, dirs, fs in os.walk(path):
        if "CACHEDIR.TAG" in fs: out.append(d); dirs[:] = []
    return out

def a_restore(target, dest="", sid=""):
    path = target if target.startswith("/") else os.path.join(APPS, target)
    path = path.rstrip("/")
    name = os.path.basename(path)
    if sid:                                  # an older copy chosen by the user
        d = dest; reachable(d)
        snap = next((x for x in json.loads(restic(d, "snapshots", "--json", "--path", path).stdout or "[]")
                     if x["id"].startswith(sid)), None)
    else:
        d, snap = latest(path)
    if not snap:
        info(f"No backup of {name}"); sys.exit(3)
    when = snap["time"][:16].replace("T", " ")
    if snap.get("_down"):
        warn("Not reachable, it may hold a newer copy: " + "; ".join(snap["_down"]))
        if not ask_tty(f"Restore {name} from {LABEL[d]} ({when}) anyway? [y/N]: "):
            raise Fail(f"Not restored: {name} (a destination was unreachable)")
    tmp = os.path.join(os.path.dirname(path), f".restore-{name}")
    stopped = containers_using(path)
    for c in stopped: docker(c, "stop", "-t", "60")
    try:
        shutil.rmtree(tmp, ignore_errors=True)
        r = restic(d, "restore", snap["id"], "--target", tmp, check=False)
        src = tmp + path
        if r.returncode != 0 or not os.path.isdir(src): raise Fail(short(r.stderr) or "restore failed")
        os.makedirs(path, exist_ok=True)
        rs = ["rsync", "-aH", "--numeric-ids", "--delete"]
        for x in EXCL:                       # keep re-downloadable data that was never backed up
            if "/" not in x: rs.append(f"--exclude={x}")
            elif x.startswith(path + "/"): rs.append(f"--exclude=/{x[len(path) + 1:]}")
        for c in cache_dirs(path):           # caches are skipped by backup, so keep them too
            if c != path: rs.append(f"--exclude=/{os.path.relpath(c, path)}")
        r = subprocess.run(rs + [src + "/", path + "/"], capture_output=True, text=True)
        if r.returncode != 0: raise Fail(short(r.stderr) or "copy failed")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
        for c in reversed(stopped): docker(c, "start")
    ok(f"Restored {name} from {LABEL[d]} ({when})")
    kept = [x for x in EXCL if x.startswith(path + "/")]
    if kept: info("Not in backups, kept as they were: " + ", ".join(os.path.relpath(x, path) for x in kept))

def a_backed_up():
    """name<TAB>path<TAB>time<TAB>destination for everything with a backup (the copy a restore would use)."""
    paths = set()
    for d in dests():
        try:
            reachable(d); snaps = json.loads(restic(d, "snapshots", "--json").stdout or "[]")
        except Fail:
            continue
        paths.update(p for s in snaps for p in s.get("paths", []))
    for p in sorted(paths, key=lambda x: (not x.startswith(APPS), x)):
        d, s = latest(p)
        n = os.path.basename(p) if p.startswith(APPS.rstrip("/") + "/") else p
        if s: print(f"{n}\t{p}\t{s['time'][:16].replace('T', ' ')}\t{LABEL[d]}")

def a_versions(path):
    """id<TAB>time<TAB>destination for every kept copy of path, newest first."""
    rows = []
    for d in dests():
        try:
            reachable(d)
            for x in json.loads(restic(d, "snapshots", "--json", "--path", path).stdout or "[]"):
                rows.append((x["time"][:16].replace("T", " "), x["id"][:8], d))
        except Fail: continue
    for when, sid, d in sorted(rows, reverse=True)[:30]: print(f"{sid}\t{when}\t{LABEL[d]}\t{d}")

def a_find(path, pattern):
    """Files and folders in the newest copy of path whose name contains pattern."""
    d, snap = latest(path)
    if not snap: raise Fail("No backup found")
    r = restic(d, "find", "--json", "--ignore-case", "--snapshot", snap["id"], f"*{pattern}*")
    n = 0
    for grp in json.loads(r.stdout or "[]"):
        for m in grp.get("matches", []):
            if m["path"].startswith(path.rstrip("/") + "/") and n < 30:
                print(f"{m['path']}\t{d}\t{snap['id'][:8]}"); n += 1

def a_extract(dest, sid, item, out):
    """Restore one file or folder next to the live data, never over it."""
    reachable(dest); os.makedirs(out, exist_ok=True)
    r = restic(dest, "restore", sid, "--target", out, "--include", item, check=False)
    if r.returncode != 0 or not os.path.exists(out + item): raise Fail(short(r.stderr) or "restore failed")
    ok(f"Restored to {out + item}")

def a_test(path):
    """Read the newest copy back in full (to nowhere): proves every file in it can be restored."""
    d, snap = latest(path)
    if not snap: raise Fail("No backup found")
    when = snap["time"][:16].replace("T", " ")
    try: st = json.loads(restic(d, "stats", snap["id"], "--json").stdout or "{}")
    except Fail as e: raise Fail(f"The copy from {when} on {LABEL[d]} is damaged: {e}")
    total = st.get("total_size", 0) or 1; done = 0
    env = dict(E, RESTIC_PASSWORD=E.get("BACKUP_PASSWORD", ""))
    ef = tempfile.TemporaryFile(mode="w+")
    pr = subprocess.Popen(["restic", "-r", repo(d), "--no-cache" if d == "usb" else "--cleanup-cache", "dump", snap["id"], path],
                          env=env, stdout=subprocess.PIPE, stderr=ef)
    while True:
        chunk = pr.stdout.read(4 << 20)
        if not chunk: break
        done += len(chunk)
        if TTY: sys.stderr.write(f"\r       Reading back: {min(100, 100 * done // total):3d}%  ({gb(done)})   ")
    pr.wait(); ef.seek(0); err = ef.read(); ef.close()
    if TTY: sys.stderr.write("\r" + " " * 70 + "\r")
    if pr.returncode != 0: raise Fail(f"The copy from {when} on {LABEL[d]} is damaged: {short(err)}")
    ok(f"Test passed: the whole copy from {when} on {LABEL[d]} ({gb(st.get('total_size', 0))}) was read back without errors")

def a_last_ok(dest):
    t = state().get(f"{dest}_last_ok")
    if t: print(datetime.datetime.fromtimestamp(t).strftime("%Y-%m-%d %H:%M"))

def a_sizes_of(paths):
    for p in paths:
        b, _ = walk_size(p) if os.path.isdir(p) else (0, 0)
        print(f"{p}\t{b}")

def a_free(dest):
    """Free bytes on a destination, or nothing when unknown."""
    try:
        if dest == "usb": print(shutil.disk_usage(E["USB_MNT"]).free)
        else:
            r = subprocess.run(["rclone", "about", "onedrive:", "--json"], capture_output=True, text=True, timeout=60)
            f = json.loads(r.stdout or "{}").get("free")
            if f is not None: print(int(f))
    except Exception: pass

def a_sizes(dest):
    for n, p in items(dest):
        b, _ = walk_size(p) if os.path.isdir(p) else (0, 0)
        print(f"{n}\t{p}\t{b}")

def a_repo_exists(dest):
    if dest == "usb": ok = os.path.isfile(repo(dest) + "/config")
    else:
        r = subprocess.run(["rclone", "lsf", f"onedrive:{E['REPO_NAME']}/config"], capture_output=True, text=True)
        ok = r.returncode == 0 and r.stdout.strip() == "config"
    sys.exit(0 if ok else 2)

def a_check_repo(dest):
    """0 = repo opens with the password, 1 = wrong password or unreachable."""
    r = restic(dest, "cat", "config", check=False)
    if r.returncode != 0: print(short(r.stderr), file=sys.stderr); sys.exit(1)

def a_init(dest):
    if dest == "usb": os.makedirs(repo(dest), exist_ok=True)
    restic(dest, "init")

def a_key_id(dest):
    """id of the key the current password opens"""
    keys = json.loads(restic(dest, "key", "list", "--json").stdout or "[]")
    print(next(k["id"] for k in keys if k.get("current")))

def a_key_add(dest):
    pf = os.path.join(E["STATE_DIR"], ".newpw"); os.makedirs(E["STATE_DIR"], exist_ok=True)
    with open(os.open(pf, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f: f.write(E["NEW_PASSWORD"])
    try: restic(dest, "key", "add", "--new-password-file", pf)
    finally: os.unlink(pf)

def a_key_remove(dest, kid):
    restic(dest, "key", "remove", kid)

def main():
    a = sys.argv[1:] or [""]
    try:
        if a[0] == "run": a_run(a[1] if len(a) > 1 else "")
        elif a[0] == "status": a_status()
        elif a[0] == "restore": a_restore(*a[1:4])
        elif a[0] == "versions": a_versions(a[1])
        elif a[0] == "find": a_find(a[1], a[2])
        elif a[0] == "extract": a_extract(a[1], a[2], a[3], a[4])
        elif a[0] == "test": a_test(a[1])
        elif a[0] == "sizes-of": a_sizes_of(a[1:])
        elif a[0] == "last-ok": a_last_ok(a[1])
        elif a[0] == "free": a_free(a[1])
        elif a[0] == "backed-up": a_backed_up()
        elif a[0] == "sizes": a_sizes(a[1])
        elif a[0] == "check-repo": a_check_repo(a[1])
        elif a[0] == "repo-exists": a_repo_exists(a[1])
        elif a[0] == "init": a_init(a[1])
        elif a[0] == "key-id": a_key_id(a[1])
        elif a[0] == "key-add": a_key_add(a[1])
        elif a[0] == "key-remove": a_key_remove(a[1], a[2])
        elif a[0] == "github-check": a_github_check()
        elif a[0] == "github-mirror": a_github_mirror()
        elif a[0] == "mail-test":
            if not send_mail(f"[{os.uname().nodename}] Test alert", "Alert email is working.\n"): raise Fail("Email settings incomplete")
            print("Test email sent")
        else: raise Fail(f"unknown engine action {a[0]}")
    except Fail as e:
        print(f"[FAIL] {e}", file=sys.stderr); sys.exit(1)

main()
PY
  python3 "$py" "$@" || rc=$?
  rm -f "$py"
  return "$rc"
}

# --- Tools: restic and rclone ----------------------------------------------------
gh_latest(){ # gh_latest owner/repo -> version without the v
  local u
  u="$(curl -fsSL -o /dev/null -w '%{url_effective}' "https://github.com/$1/releases/latest" 2>/dev/null)" \
    || u="$(curl -fsSL "https://api.github.com/repos/$1/releases/latest" 2>/dev/null | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p')" \
    || true
  [[ "$u" == */v* || "$u" == v* ]] || return 1
  printf '%s' "${u##*v}"
}
need_restic(){
  command -v rsync >/dev/null || apt-get install -y -qq rsync >/dev/null || fail "Could not install rsync"
  command -v restic >/dev/null && return
  info "Installing restic…"
  command -v curl >/dev/null && command -v bunzip2 >/dev/null || apt-get install -y -qq curl bzip2 >/dev/null
  local v a t; a="$(dpkg --print-architecture)"; v="$(gh_latest restic/restic)" || fail "Could not reach GitHub"
  t="$(mktemp -d)"
  curl -fsSL -o "$t/restic.bz2" "https://github.com/restic/restic/releases/download/v$v/restic_${v}_linux_$a.bz2" \
    && curl -fsSL -o "$t/SHA256SUMS" "https://github.com/restic/restic/releases/download/v$v/SHA256SUMS" \
    || { rm -rf "$t"; fail "restic download failed"; }
  ( cd "$t" && grep " restic_${v}_linux_$a.bz2\$" SHA256SUMS | sed 's/restic_.*$/restic.bz2/' | sha256sum -c --quiet ) \
    || { rm -rf "$t"; fail "restic download is corrupt"; }
  bunzip2 "$t/restic.bz2" && install -m 755 "$t/restic" /usr/local/bin/restic
  rm -rf "$t"
  ok "restic $v installed"
}
need_rclone(){
  command -v rclone >/dev/null && [[ "$(rclone version 2>/dev/null | head -1)" != *v1.6* ]] && return
  info "Installing rclone…"
  command -v unzip >/dev/null && command -v curl >/dev/null || apt-get install -y -qq curl unzip >/dev/null
  local src; src="$(curl -fsSL https://rclone.org/install.sh)" || fail "Could not download the rclone installer"
  bash -c "$src" >/dev/null 2>&1 || command -v rclone >/dev/null || fail "rclone install failed"
  ok "$(rclone version | head -1) installed"
}

# --- USB drive -------------------------------------------------------------------
usb_parts(){ # PATH<TAB>SIZE<TAB>FSTYPE<TAB>UUID<TAB>MODEL for partitions (or whole disks) on USB
  lsblk -J -b -o NAME,PATH,TRAN,SIZE,FSTYPE,UUID,MODEL,TYPE,MOUNTPOINT 2>/dev/null | python3 -c '
import json, sys
def walk(n, usb, model):
    usb = usb or n.get("tran") == "usb"; model = n.get("model") or model
    kids = n.get("children") or []
    if usb and n.get("type") in ("part", "disk") and (n.get("type") == "part" or not kids):
        print("\t".join(str(x or "") for x in (n["path"], n["size"], n.get("fstype"), n.get("uuid"), (model or "USB drive").strip(), n.get("mountpoint"))))
    for k in kids: walk(k, usb, model)
for n in json.load(sys.stdin).get("blockdevices", []): walk(n, False, "")'
}
human(){ numfmt --to=si --suffix=B "$1" 2>/dev/null || echo "$1 bytes"; }
automount_unit(){ systemd-escape -p --suffix=automount "$USB_MNT"; }

setup_usb(){ # find the drive, mount it at USB_MNT (automount, survives unplugging)
  local rows=() r dev size fs uuid model mnt
  mapfile -t rows < <(usb_parts)
  if (( ${#rows[@]} == 0 )); then
    if is_pve; then
      warn "No USB drive found. Plug it into the server and try again."
      info "If it was given to a VM: Settings → USB drive for a VM → Remove USB drive from VM."
    else
      warn "No USB drive found in this VM."
      info "Plug it into the server, then on the Proxmox host run this script and choose"
      echo "       Settings → USB drive for a VM → Pass USB drive to VM. Then run this again."
    fi
    return 1
  fi
  # largest partition with a filesystem
  r="$(printf '%s\n' "${rows[@]}" | awk -F'\t' '$3!=""' | sort -t$'\t' -k2,2n | tail -1)"
  if [[ -z "$r" ]]; then
    r="$(printf '%s\n' "${rows[@]}" | sort -t$'\t' -k2,2n | tail -1)"
    IFS=$'\t' read -r dev size fs uuid model mnt <<<"$r"
    warn "$model ($(human "$size")) at $dev has no filesystem."
    yesno "Erase it and format it for backups (ext4)?" n || return 1
    wipefs -aq "$dev" && mkfs.ext4 -q -F -L proxmox-backup "$dev" || fail "Format failed"
    udevadm settle; r="$(usb_parts | awk -F'\t' -v d="$dev" '$1==d')"
  fi
  IFS=$'\t' read -r dev size fs uuid model mnt <<<"$r"
  [[ -n "$uuid" && -n "$fs" ]] || fail "Could not read the drive's ID; unplug it, plug it in again and retry"
  local type="$fs" opts="nofail,x-systemd.automount,x-systemd.idle-timeout=10min,x-systemd.device-timeout=10s"
  case "$fs" in
    ntfs)  if modprobe ntfs3 2>/dev/null; then type=ntfs3; else apt-get install -y -qq ntfs-3g >/dev/null; type=ntfs-3g; fi ;;
    exfat|vfat|ext4|ext3|xfs|btrfs) ;;
    *) fail "Unsupported filesystem '$fs' on $dev" ;;
  esac
  [[ -n "$mnt" && "$mnt" != "$USB_MNT" ]] && umount "$mnt" 2>/dev/null || true
  mkdir -p "$USB_MNT"
  sed -i "\|[[:space:]]${USB_MNT}[[:space:]]|d" "$FSTAB"
  printf 'UUID=%s %s %s %s 0 0\n' "$uuid" "$USB_MNT" "$type" "$opts" >>"$FSTAB"
  systemctl daemon-reload
  systemctl restart "$(automount_unit)" 2>/dev/null || systemctl start "$(automount_unit)" 2>/dev/null || true
  ls "$USB_MNT" >/dev/null 2>&1 || true
  mountpoint -q "$USB_MNT" || fail "Could not mount $dev at $USB_MNT"
  USB_UUID="$uuid"
  plug_enable
  ok "USB drive: $model, $(human "$size") ($fs), $(df -h --output=avail "$USB_MNT" | tail -1 | tr -d ' ') free"
}
plug_enable(){ # plugging the drive in starts a backup to it; quiet when already in place
  [[ -n "${USB_UUID:-}" ]] && command -v systemctl >/dev/null && command -v udevadm >/dev/null || return 0
  local svc="$UNIT_DIR/$UNIT-usb.service" unit rule
  unit="[Unit]
Description=Back up to the USB drive when it is plugged in (setup-backup)
After=docker.service network-online.target
Wants=network-online.target
RequiresMountsFor=$APPS_DIR
[Service]
Type=oneshot
Environment=NIGHTLY=1
Environment=PLUGGED=1
ExecStartPre=/bin/sleep 20
ExecStart=/bin/bash -c 'src=\$\$(wget -qLO- \"$SCRIPT_URL?\$\$(date +%%s)\") || { echo \"Failed   0.0 MB  could not download setup-backup.sh from GitHub\"; exit 1; }; exec bash -c \"\$\$src\" setup-backup run usb'"
  rule="ACTION==\"add\", SUBSYSTEM==\"block\", ENV{ID_FS_UUID}==\"$USB_UUID\", TAG+=\"systemd\", ENV{SYSTEMD_WANTS}+=\"$UNIT-usb.service\""
  [[ "$(cat "$svc" 2>/dev/null)" == "$unit" && "$(cat "$PLUG_RULE" 2>/dev/null)" == "$rule" ]] && return 0
  printf '%s\n' "$unit" >"$svc"; printf '%s\n' "$rule" >"$PLUG_RULE"
  systemctl daemon-reload; udevadm control --reload 2>/dev/null || true
}
plug_disable(){
  [[ -e "$PLUG_RULE" || -e "$UNIT_DIR/$UNIT-usb.service" ]] || return 0
  rm -f "$PLUG_RULE" "$UNIT_DIR/$UNIT-usb.service"
  systemctl daemon-reload 2>/dev/null || true; udevadm control --reload 2>/dev/null || true
}
run_backup(){ # run_backup [usb]: one backup at a time
  mkdir -p "$STATE_DIR"
  ( flock -w 14400 9 || { echo "Failed   0.0 MB  another backup was still running after 4 hours"; exit 1; }
    engine run "$@" ) 9>"$STATE_DIR/lock"
}
remove_usb_mount(){
  plug_disable
  systemctl stop "$(automount_unit)" 2>/dev/null || true
  umount "$USB_MNT" 2>/dev/null || true
  sed -i "\|[[:space:]]${USB_MNT}[[:space:]]|d" "$FSTAB"
  systemctl daemon-reload
}

# --- OneDrive ----------------------------------------------------------------------
setup_onedrive(){
  need_rclone
  if [[ -s "$RCLONE_CONFIG" ]] && timeout 60 rclone --config "$RCLONE_CONFIG" about onedrive: >/dev/null 2>&1; then
    ok "OneDrive already connected"
    return 0
  fi
  echo ""
  info "OneDrive needs a one-time sign-in from a computer with a browser."
  echo "       On your Windows PC, open PowerShell and paste this line:"
  echo ""
  # shellcheck disable=SC2016  # PowerShell text, shown to the user
  echo '       winget install -e --id Rclone.Rclone; $env:Path=[Environment]::GetEnvironmentVariable("Path","User")+";"+$env:Path; rclone authorize "onedrive"'
  echo ""
  echo "       Sign in to Microsoft in the browser that opens. PowerShell then shows a line"
  echo "       starting with {\"access_token\" ... Copy that whole line and paste it here."
  echo ""
  local tok
  while true; do
    tok="$(ask 'Token (Enter to cancel)')"
    [[ -z "$tok" ]] && return 1
    tok="$(python3 -c '
import base64, json, sys
t = sys.argv[1].strip()
for cand in (t, ):
    try:
        j = json.loads(cand)
    except ValueError:
        try: j = json.loads(base64.b64decode(cand + "=" * (-len(cand) % 4)))
        except Exception: sys.exit(1)
    j = j.get("token", j) if isinstance(j, dict) else j
    if isinstance(j, str): j = json.loads(j)
    if "access_token" not in j: sys.exit(1)
    print(json.dumps(j))' "$tok")" && break
    warn "That is not the token line. Copy the line that starts with {\"access_token\"."
  done
  _menu_drain   # drop the rest of a multi-line paste, so it cannot answer the next question
  mkdir -p "$CONF_DIR"; chmod 700 "$CONF_DIR"
  info "Connecting to OneDrive…"
  # rclone's own pick of drive can be one that fails, and then it asks again forever: name the main drive
  local drive
  drive="$(python3 -c '
import json, sys, urllib.request
req = urllib.request.Request("https://graph.microsoft.com/v1.0/me/drive",
                             headers={"Authorization": "Bearer " + json.loads(sys.argv[1])["access_token"]})
d = json.load(urllib.request.urlopen(req, timeout=30))
print(d["id"], d["driveType"])' "$tok" 2>/dev/null)" \
    || { warn "OneDrive did not accept the sign-in. Run the PowerShell line again for a fresh token."; return 1; }
  rclone --config "$RCLONE_CONFIG" config delete onedrive >/dev/null 2>&1 || true
  timeout 120 rclone --config "$RCLONE_CONFIG" config create onedrive onedrive token "$tok" config_refresh_token false \
    config_type onedrive config_driveid "${drive% *}" drive_id "${drive% *}" drive_type "${drive#* }" \
    </dev/null >/dev/null 2>&1 || true
  chmod 600 "$RCLONE_CONFIG" 2>/dev/null || true
  if ! rclone --config "$RCLONE_CONFIG" about onedrive: >/dev/null 2>&1; then
    warn "OneDrive did not accept the sign-in. Run the PowerShell line again for a fresh token."
    return 1
  fi
  ok "OneDrive connected ($(rclone --config "$RCLONE_CONFIG" about onedrive: 2>/dev/null | awk -F': *' '/^Free/{print $2}' | xargs) free)"
}

# --- Configuration -------------------------------------------------------------------
save_conf(){
  write_env "$CONF" "BACKUP_PASSWORD=${BACKUP_PASSWORD:-}" "BACKUP_TIME=$BACKUP_TIME" "DESTS=${DESTS:-}" \
    "USB_UUID=${USB_UUID:-}" "GITHUB_BACKUP_TOKEN=${GITHUB_BACKUP_TOKEN:-}" \
    "SKIP_APPS_usb=${SKIP_APPS_usb:-}" "FOLDERS_usb=${FOLDERS_usb:-}" \
    "SKIP_APPS_onedrive=${SKIP_APPS_onedrive:-}" "FOLDERS_onedrive=${FOLDERS_onedrive:-}"
}
configured(){ [[ -n "${DESTS:-}" && -n "${BACKUP_PASSWORD:-}" ]]; }
label(){ case "$1" in usb) echo "USB drive" ;; onedrive) echo "OneDrive" ;; esac; }
has_dest(){ [[ " ${DESTS:-} " == *" $1 "* ]]; }
add_dest(){ has_dest "$1" || DESTS="$(xargs <<<"${DESTS:-} $1")"; export DESTS; }
del_dest(){ DESTS="$(tr ' ' '\n' <<<"${DESTS:-}" | grep -vx "$1" | xargs || true)"; export DESTS; }

prepare_dest(){ # prepare_dest usb|onedrive: connect, then open or create its repository
  case "$1" in
    usb)      setup_usb || return 1 ;;
    onedrive) setup_onedrive || return 1 ;;
  esac
  if engine repo-exists "$1"; then
    info "Found existing backups on $(label "$1")"
    local known="${BACKUP_PASSWORD:-}" pw="${BACKUP_PASSWORD:-}"
    until [[ -n "$pw" ]] && BACKUP_PASSWORD="$pw" engine check-repo "$1" 2>/dev/null; do
      [[ -n "$pw" ]] && warn "Wrong password for the backups on $(label "$1")"
      pw="$(ask_secret "Backup password (Enter to skip $(label "$1"))")"
      [[ -z "$pw" ]] && { BACKUP_PASSWORD="$known"; export BACKUP_PASSWORD; return 1; }
    done
    if [[ -n "${DESTS:-}" && -n "$known" && "$pw" != "$known" ]]; then
      warn "$(label "$1") uses a different password from $(label "${DESTS%% *}"); skipped. One password must open both."
      return 1
    fi
    BACKUP_PASSWORD="$pw"; export BACKUP_PASSWORD
    ok "Password accepted"
  else
    need_password
    engine init "$1" >/dev/null || fail "Could not create the backup on $(label "$1")"
    ok "Backup storage created on $(label "$1")"
  fi
  add_dest "$1"
}

need_password(){
  [[ -n "${BACKUP_PASSWORD:-}" ]] && return
  local pw=""
  if [[ -f "$PORTAINER_BACKUP_ENV" ]]; then
    pw="$(load_env "$PORTAINER_BACKUP_ENV"; printf '%s' "${BACKUP_PASSWORD:-}")"
  fi
  if [[ -n "$pw" ]] && yesno "Use the same password as the Portainer backup?" y; then BACKUP_PASSWORD="$pw"
  else
    info "Backups are encrypted with this password. Keep it in Vaultwarden and on paper: without it nothing can be restored."
    BACKUP_PASSWORD="$(ask_new_secret 'Backup password')"
  fi
  export BACKUP_PASSWORD
}

need_mail(){ [[ -n "${SMTP_HOST:-}" && -n "${SMTP_PASSWORD:-}" && -n "${ALERT_TO:-}" ]] || setup_mail; }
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

# --- What to back up -------------------------------------------------------------------
MEDIA_DIR="${MEDIA_DIR:-/mnt/sec/media}"
declare -A SIZE=()     # path -> bytes, measured once per run
OD_FREE="?"            # OneDrive free bytes: ? not asked yet, empty when unknown
OD_ADDED=0             # bytes turned on for OneDrive in this run
NOTE=""                # warning for the next checklist screen
measure(){ # measure <path>...: fill SIZE for paths not measured yet
  local need=() p b
  for p in "$@"; do [[ -n "${SIZE[$p]:-}" ]] || need+=("$p"); done
  (( ${#need[@]} )) || return 0
  info "Measuring folder sizes…"
  while IFS=$'\t' read -r p b; do [[ -n "$p" ]] && SIZE[$p]="$b"; done < <(engine sizes-of "${need[@]}")
}
list_has(){ [[ "|${!1:-}|" == *"|$2|"* ]]; }
list_add(){ list_has "$1" "$2" || printf -v "$1" '%s' "${!1:+${!1}|}$2"; export "${1?}"; }
list_del(){ local v; v="$(tr '|' '\n' <<<"${!1:-}" | grep -vxF "$2" | paste -sd'|' || true)"; printf -v "$1" '%s' "$v"; export "${1?}"; }

# An item is an app folder (app|<name>) or any other folder (dir|<path>).
# Its level says where it is backed up: both, usb, onedrive or off.
lvl_get(){ # lvl_get app|dir <name|path>
  local u=0 o=0
  if [[ "$1" == app ]]; then
    has_dest usb && ! list_has SKIP_APPS_usb "$2" && u=1
    has_dest onedrive && ! list_has SKIP_APPS_onedrive "$2" && o=1
  else
    has_dest usb && list_has FOLDERS_usb "$2" && u=1
    has_dest onedrive && list_has FOLDERS_onedrive "$2" && o=1
  fi
  case "$u$o" in 11) echo both ;; 10) echo usb ;; 01) echo onedrive ;; *) echo off ;; esac
}
lvl_set(){ # lvl_set app|dir <name|path> both|usb|onedrive|off
  local d
  for d in usb onedrive; do
    has_dest "$d" || continue
    if [[ "$3" == both || "$3" == "$d" ]]; then
      if [[ "$1" == app ]]; then list_del "SKIP_APPS_$d" "$2"; else list_add "FOLDERS_$d" "$2"; fi
    else
      if [[ "$1" == app ]]; then list_add "SKIP_APPS_$d" "$2"; else list_del "FOLDERS_$d" "$2"; fi
    fi
  done
}
lvl_label(){
  if has_dest usb && has_dest onedrive; then
    case "$1" in both) echo "Everywhere" ;; usb) echo "USB drive only" ;; onedrive) echo "OneDrive only" ;; *) echo "Not backed up" ;; esac
  else
    case "$1" in off) echo "Not backed up" ;; *) echo "Backed up" ;; esac
  fi
}
all_items(){ # "app|<name>" and "dir|<path>" lines: every app, chosen folder and media folder
  local n p
  for n in $(find "$APPS_DIR" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -printf '%f\n' 2>/dev/null | sort); do echo "app|$n"; done
  { tr '|' '\n' <<<"${FOLDERS_usb:-}|${FOLDERS_onedrive:-}"
    find "$MEDIA_DIR" -mindepth 1 -maxdepth 1 -type d ! -name '.*' 2>/dev/null; } | grep -v '^$' | sort -u | sed 's/^/dir|/' || true
}
item_path(){ if [[ "$1" == app ]]; then echo "$APPS_DIR/$2"; else echo "$2"; fi; }
measure_items(){ local it ps=(); for it in "$@"; do ps+=("$(item_path "${it%%|*}" "${it#*|}")"); done; measure "${ps[@]}"; }
list_text(){ local IFS=,; printf '%s' "${*}" | sed 's/,/, /g'; }

od_fits(){ # od_fits <bytes>: OneDrive can take this much more (also when its free space is unknown)
  if [[ "$OD_FREE" == "?" ]]; then info "Checking free space on OneDrive…"; OD_FREE="$(engine free onedrive </dev/null || true)"; fi
  [[ -z "$OD_FREE" ]] || (( OD_ADDED + $1 <= OD_FREE * 8 / 10 ))
}
turn_on(){ # turn_on <item>...: back up everywhere, but what would not fit on OneDrive stays on the drive
  local it rank size kind name p rows=() big=() tight=() free
  (( $# )) || return 0
  measure_items "$@"
  for it in "$@"; do               # apps first, then photos, documents, the rest; smaller first
    p="$(item_path "${it%%|*}" "${it#*|}")"
    if [[ "$it" == app\|* ]]; then rank=0
    else case "${p,,}" in *photo*|*picture*|*image*) rank=1 ;; *doc*|*book*|*paper*) rank=2 ;; *) rank=3 ;; esac; fi
    rows+=("$rank"$'\t'"${SIZE[$p]:-0}"$'\t'"$it")
  done
  while IFS=$'\t' read -r rank size it; do
    [[ -n "$it" ]] || continue
    kind="${it%%|*}"; name="${it#*|}"
    if ! has_dest onedrive || od_fits "$size"; then lvl_set "$kind" "$name" both
    elif has_dest usb; then lvl_set "$kind" "$name" usb; big+=("${name##*/}"); continue
    else lvl_set "$kind" "$name" both; tight+=("${name##*/}")
    fi
    has_dest onedrive && OD_ADDED=$((OD_ADDED + size))
  done < <(printf '%s\n' "${rows[@]}" | sort -t$'\t' -k1,1n -k2,2n)
  (( ${#big[@]} + ${#tight[@]} )) || return 0
  free="$(human "$OD_FREE") free"
  (( ${#big[@]} )) && NOTE="Too big for OneDrive ($free), so on the USB drive only: $(list_text "${big[@]}")"
  (( ${#tight[@]} )) && NOTE+="${NOTE:+. }May not fit on OneDrive ($free): $(list_text "${tight[@]}")"
  return 0
}
turn_off(){ # turn_off <item>...
  local it p lv
  for it in "$@"; do
    p="$(item_path "${it%%|*}" "${it#*|}")"; lv="$(lvl_get "${it%%|*}" "${it#*|}")"
    [[ "$lv" == both || "$lv" == onedrive ]] && OD_ADDED=$(( OD_ADDED > ${SIZE[$p]:-0} ? OD_ADDED - ${SIZE[$p]:-0} : 0 ))
    lvl_set "${it%%|*}" "${it#*|}" off
  done
}
choose_long(){ # like menu … "Back" for a list of any length: a long list is first split into ranges
  local all=("$@") per=30 i last groups=()
  if (( ${#all[@]} <= per )); then
    menu "${all[@]}" "Back"
    case "$CHOICE" in *) return 0 ;; esac
  fi
  for (( i = 0; i < ${#all[@]}; i += per )); do
    last=$(( i + per - 1 < ${#all[@]} ? i + per - 1 : ${#all[@]} - 1 ))
    groups+=("${all[i]%%|*} … ${all[last]%%|*}")
  done
  menu "${groups[@]}" "Back"
  case "$CHOICE" in Back) return 0 ;; esac
  for (( i = 0; i < ${#groups[@]}; i++ )); do [[ "${groups[i]}" == "$CHOICE" ]] && break; done
  menu "${all[@]:i*per:per}" "Back"
  case "$CHOICE" in *) return 0 ;; esac
}

item_row(){ # item_row app|dir <name|path> [where]: "name|[on]  size  where" for a checklist
  local p lv where=""
  p="$(item_path "$1" "$2")"; lv="$(lvl_get "$1" "$2")"
  if [[ "$lv" != off ]] && has_dest usb && has_dest onedrive && [[ "$lv" != both ]]; then where="  $(lvl_label "$lv")"; fi
  printf '%s|%-5s %7s%s' "$2" "[$([[ "$lv" == off ]] && echo off || echo on)]" "$(human "${SIZE[$p]:-0}")" "$where"
}

pick_items(){ # checklist: a key turns one item on or off, All and None change many, Enter is Done
  local items=() shown=() apps=() dirs=() opts=() it name p lv i last on bytes ub od per=30 page=-1 title
  while true; do
    mapfile -t items < <(all_items); apps=(); dirs=(); opts=(); on=0; bytes=0; ub=0; od=0
    measure_items "${items[@]}"
    for it in "${items[@]}"; do
      if [[ "$it" == app\|* ]]; then apps+=("${it#*|}"); else dirs+=("${it#*|}"); fi
      p="$(item_path "${it%%|*}" "${it#*|}")"; lv="$(lvl_get "${it%%|*}" "${it#*|}")"
      [[ "$lv" == off ]] && continue
      on=$((on + 1)); bytes=$((bytes + ${SIZE[$p]:-0}))
      [[ "$lv" == both || "$lv" == usb ]] && ub=$((ub + ${SIZE[$p]:-0}))
      [[ "$lv" == both || "$lv" == onedrive ]] && od=$((od + ${SIZE[$p]:-0}))
    done
    (( ${#items[@]} > per )) || page=-1
    if (( page >= 0 )); then                  # one range of a long app list
      shown=(); for name in "${apps[@]:page*per:per}"; do shown+=("app|$name"); opts+=("$(item_row app "$name")"); done
      title="Apps ${apps[page*per]} … ${shown[-1]#app|}"
      opts+=("All" "None" "Back")
    else
      shown=("${items[@]}")
      if (( ${#items[@]} <= per )); then
        for name in "${apps[@]}"; do opts+=("$(item_row app "$name")"); done
      else                                    # many apps: one line per range
        for (( i = 0; i < ${#apps[@]}; i += per )); do
          last=$(( i + per - 1 < ${#apps[@]} ? i + per - 1 : ${#apps[@]} - 1 )); lv=0
          for name in "${apps[@]:i:per}"; do [[ "$(lvl_get app "$name")" == off ]] || lv=$((lv + 1)); done
          opts+=("Apps ${apps[i]} … ${apps[last]}|[$lv of $((last - i + 1)) on]")
        done
      fi
      for p in "${dirs[@]}"; do opts+=("$(item_row dir "$p")"); done
      opts+=("All" "None")
      has_dest usb && has_dest onedrive && opts+=("USB drive only")
      opts+=("Add a folder" "Done")
      title="What to back up"
    fi
    menu_back; banner "$title"
    if [[ -n "$NOTE" ]]; then warn "$NOTE"; NOTE=""
    elif (( ! on )); then info "Choose what to back up: Space or an item's key turns it on or off; Enter when done."
    elif has_dest usb && has_dest onedrive; then info "$on of ${#items[@]} backed up: $(human "$ub") to the USB drive, $(human "$od") to OneDrive"
    else info "$on of ${#items[@]} backed up ($(human "$bytes"))"; fi
    if (( page >= 0 )); then MENU_DEFAULT=Back; else MENU_DEFAULT=Done; fi
    menu "${opts[@]}"
    case "$CHOICE" in
      "Done")
        (( on )) && return 0
        NOTE="Nothing is chosen. Choose at least one." ;;
      "Back") page=-1 ;;
      "All")
        mapfile -t items < <(for it in "${shown[@]}"; do [[ "$(lvl_get "${it%%|*}" "${it#*|}")" == off ]] && echo "$it"; done || true)
        turn_on "${items[@]}" ;;
      "None") turn_off "${shown[@]}" ;;
      "USB drive only") pick_usb_only ;;
      "Add a folder")
        p="$(ask '  Folder to back up, e.g. /mnt/sec/media/photos (Enter cancels)')"; p="${p%/}"
        if [[ -z "$p" ]]; then :
        elif [[ "$p" != /* || ! -d "$p" ]]; then NOTE="Not a folder: $p"
        elif [[ "$p/" == "$APPS_DIR/"* ]]; then NOTE="App folders are in the list already"
        else turn_on "dir|$p"; fi ;;
      "Apps "*" … "*)
        for (( i = 0; i * per < ${#apps[@]}; i++ )); do [[ "$CHOICE" == "Apps ${apps[i*per]} … "* ]] && page=$i; done ;;
      /*) if [[ "$(lvl_get dir "$CHOICE")" == off ]]; then turn_on "dir|$CHOICE"; else turn_off "dir|$CHOICE"; fi ;;
      *)  if [[ "$(lvl_get app "$CHOICE")" == off ]]; then turn_on "app|$CHOICE"; else turn_off "app|$CHOICE"; fi ;;
    esac
    save_conf
  done
}

pick_usb_only(){ # with both destinations: which items stay off OneDrive (largest first)
  local items=() rows=() opts=() it p lv size
  while true; do
    mapfile -t items < <(all_items); rows=(); opts=()
    for it in "${items[@]}"; do
      lv="$(lvl_get "${it%%|*}" "${it#*|}")"; [[ "$lv" == off ]] && continue
      p="$(item_path "${it%%|*}" "${it#*|}")"; rows+=("${SIZE[$p]:-0}"$'\t'"$it")
    done
    mapfile -t rows < <(printf '%s\n' "${rows[@]}" | sort -t$'\t' -k1,1nr | head -n 30)
    for it in "${rows[@]}"; do
      [[ -n "$it" ]] || continue
      it="${it#*$'\t'}"; lv="$(lvl_get "${it%%|*}" "${it#*|}")"; p="$(item_path "${it%%|*}" "${it#*|}")"
      opts+=("$(printf '%s|%-5s %7s' "${it#*|}" "[$([[ "$lv" == usb ]] && echo on || echo off)]" "$(human "${SIZE[$p]:-0}")")")
    done
    menu_back; banner "USB drive only"
    if [[ -n "$NOTE" ]]; then warn "$NOTE"; NOTE=""
    elif (( ${#opts[@]} )); then info "Turned on: backed up to the USB drive, not to OneDrive."
    else info "Nothing is backed up yet. Choose what to back up first."; fi
    MENU_DEFAULT=Done
    menu "${opts[@]}" "Done"
    case "$CHOICE" in
      "Done") return 0 ;;
      *)
        if [[ "$CHOICE" == /* ]]; then it="dir|$CHOICE"; else it="app|$CHOICE"; fi
        p="$(item_path "${it%%|*}" "${it#*|}")"; size="${SIZE[$p]:-0}"
        if [[ "$(lvl_get "${it%%|*}" "${it#*|}")" == usb ]]; then
          od_fits "$size" || NOTE="May not fit on OneDrive ($(human "$OD_FREE") free): ${CHOICE##*/}"
          lvl_set "${it%%|*}" "${it#*|}" both; OD_ADDED=$((OD_ADDED + size))
        else
          lvl_set "${it%%|*}" "${it#*|}" usb; OD_ADDED=$(( OD_ADDED > size ? OD_ADDED - size : 0 ))
        fi ;;
    esac
    save_conf
  done
}

# --- GitHub repositories ----------------------------------------------------------------
github_state(){ if [[ -n "${GITHUB_BACKUP_TOKEN:-}" ]]; then printf on; else printf off; fi; }
github_toggle(){
  if [[ -z "${GITHUB_BACKUP_TOKEN:-}" ]]; then github_token; return 0; fi
  menu "Change token" "Turn off" "Back"
  case "$CHOICE" in
    "Change token") github_token ;;
    "Turn off")
      yesno "Stop copying your GitHub repositories? (the copies in $MIRROR_DIR are kept)" n || { info "Cancelled."; return 0; }
      GITHUB_BACKUP_TOKEN=""; export GITHUB_BACKUP_TOKEN; save_conf
      ok "GitHub repositories are no longer copied" ;;
    "Back") return 0 ;;
  esac
}
github_token(){ # ask for a token, check it, then copy everything once
  local t who
  cat <<EOF
  Each night, before the backup, every repository you own is copied to
  $MIRROR_DIR and backed up like an app.
  It needs a GitHub token that can only read:
    github.com → Settings → Developer settings → Fine-grained tokens → Generate new token
    Resource owner: the account that holds your repositories
    Repository access: All repositories      Permissions → Contents: Read-only
EOF
  t="$(ask_secret '  GitHub token (Enter cancels)')"
  [[ -n "$t" ]] || { info "Cancelled."; return 0; }
  who="$(GITHUB_BACKUP_TOKEN="$t" engine github-check)" || { warn "Nothing changed. Check the token and try again."; return 0; }
  command -v git >/dev/null || { info "Installing git…"; apt-get install -y -qq git >/dev/null || fail "Could not install git"; }
  GITHUB_BACKUP_TOKEN="$t"; export GITHUB_BACKUP_TOKEN; save_conf
  ok "GitHub accepted the token: $who"
  info "Copying them now…"
  engine github-mirror || warn "Not everything was copied; the nightly backup tries again"
}

# --- Nightly timer --------------------------------------------------------------------------
timer_on(){ systemctl is-enabled "$UNIT.timer" >/dev/null 2>&1; }
timer_enable(){
  cat >"$UNIT_DIR/$UNIT.service" <<EOF
[Unit]
Description=App data backup (setup-backup)
After=docker.service network-online.target
Wants=network-online.target
RequiresMountsFor=$APPS_DIR
[Service]
Type=oneshot
Environment=NIGHTLY=1
ExecStart=/bin/bash -c 'src=\$\$(wget -qLO- "$SCRIPT_URL?\$\$(date +%%s)") || { echo "Failed   0.0 MB  could not download setup-backup.sh from GitHub"; exit 1; }; exec bash -c "\$\$src" setup-backup run'
EOF
  cat >"$UNIT_DIR/$UNIT.timer" <<EOF
[Unit]
Description=Nightly app data backup
[Timer]
OnCalendar=*-*-* ${BACKUP_TIME}:00
Persistent=true
RandomizedDelaySec=5m
[Install]
WantedBy=timers.target
EOF
  systemctl daemon-reload
  systemctl enable --now "$UNIT.timer" >/dev/null 2>&1
  ok "Nightly at ${BACKUP_TIME}, email on failure and a weekly OK"
}
timer_disable(){
  systemctl disable --now "$UNIT.timer" >/dev/null 2>&1 || true
  rm -f "$UNIT_DIR/$UNIT.service" "$UNIT_DIR/$UNIT.timer"
  systemctl daemon-reload
  ok "Nightly backup turned off"
}

view_log(){ # last 20 results, newest last
  local out
  out="$(journalctl -u "$UNIT.service" -n 300 --no-pager -o short-iso 2>/dev/null \
        | grep -E ': (Saved|Failed) |email' | tail -n 20)" || true
  if [[ -z "$out" ]]; then info "No nightly runs logged yet"; return; fi
  sed -E 's/^([0-9-]+)T([0-9:]{5})[^ ]* [^ ]+ [^:]+: /\1 \2  /' <<<"$out"
}

# --- Flows ---------------------------------------------------------------------------------
choose_dests(){ # sets WANT to "usb onedrive" etc.
  menu "USB drive and OneDrive" "USB drive only" "OneDrive only"
  case "$CHOICE" in
    "USB drive and OneDrive") WANT="usb onedrive" ;;
    "USB drive only")         WANT="usb" ;;
    "OneDrive only")          WANT="onedrive" ;;
  esac
}

connect(){ # connect: destinations and password only (used before a restore)
  local d
  choose_dests
  need_restic
  DESTS=""
  for d in $WANT; do prepare_dest "$d" || warn "$(label "$d") skipped"; done
  [[ -n "$DESTS" ]] || fail "No backup destination available"
  BACKUP_TIME="${BACKUP_TIME:-$BACKUP_TIME_DEFAULT}"
  save_conf
}

flow_setup(){
  local items=()
  banner "Backup: set up"
  connect
  echo ""
  if [[ -z "${FOLDERS_usb:-}${FOLDERS_onedrive:-}${SKIP_APPS_usb:-}${SKIP_APPS_onedrive:-}" ]]; then
    mapfile -t items < <(all_items); turn_off "${items[@]}"   # apps are on unless skipped
  fi
  pick_items; menu_back; banner "Backup: set up"
  save_conf
  other_backups
  need_mail
  timer_enable
  info "First backup now (the first one takes longest)…"
  run_backup || warn "First backup had problems; see above"
}

pick_restore(){
  local rows=() opts=() r name path when where
  info "Looking for backups…"
  mapfile -t rows < <(engine backed-up)
  (( ${#rows[@]} )) || { warn "No backups found"; return; }
  for r in "${rows[@]}"; do IFS=$'\t' read -r name path when where <<<"$r"; opts+=("$name|$when, $where"); done
  choose_long "${opts[@]}"
  [[ "$CHOICE" == "Back" ]] && return 0
  for r in "${rows[@]}"; do IFS=$'\t' read -r name path when where <<<"$r"; [[ "$name" == "$CHOICE" ]] && break; done
  info "Newest copy of $name: $when, $where"
  menu "Restore the newest copy" "Restore an older copy" "Get back one file or folder" "Test this backup" "Back"
  case "$CHOICE" in
    "Restore the newest copy")
      warn "This replaces $path with the copy from $when ($where). Its apps stop while it restores."
      yesno "Continue?" n || { info "Cancelled."; return 0; }
      engine restore "$path" || true ;;
    "Restore an older copy")
      local vs=() v sid vwhen vlabel vdest
      mapfile -t vs < <(engine versions "$path"); opts=()
      (( ${#vs[@]} )) || { warn "No copies found"; return 0; }
      for v in "${vs[@]}"; do IFS=$'\t' read -r sid vwhen vlabel vdest <<<"$v"; opts+=("$vwhen  $vlabel"); done
      choose_long "${opts[@]}"
      [[ "$CHOICE" == "Back" ]] && return 0
      for v in "${vs[@]}"; do IFS=$'\t' read -r sid vwhen vlabel vdest <<<"$v"; [[ "$vwhen  $vlabel" == "$CHOICE" ]] && break; done
      warn "This replaces $path with the copy from $vwhen ($vlabel). Its apps stop while it restores."
      yesno "Continue?" n || { info "Cancelled."; return 0; }
      engine restore "$path" "$vdest" "$sid" || true ;;
    "Get back one file or folder")
      local q ms=() m item mdest msid out
      q="$(ask '  Part of its name')"; [[ -n "$q" ]] || return 0
      mapfile -t ms < <(engine find "$path" "$q"); opts=()
      (( ${#ms[@]} )) || { warn "Nothing named like '$q' in the newest copy"; return 0; }
      for m in "${ms[@]}"; do opts+=("${m%%$'\t'*}"); done
      choose_long "${opts[@]}"
      [[ "$CHOICE" == "Back" ]] && return 0
      for m in "${ms[@]}"; do IFS=$'\t' read -r item mdest msid <<<"$m"; [[ "$item" == "$CHOICE" ]] && break; done
      out="${RESTORE_DIR:-$(dirname "$APPS_DIR")/restored}/$(date +%Y%m%d-%H%M)"
      engine extract "$mdest" "$msid" "$item" "$out" || true
      info "The live data was not touched. Copy what you need from there, then delete the folder." ;;
    "Test this backup") engine test "$path" || true ;;
    "Back") return 0 ;;
  esac
}

where_status(){ # when each destination last got a good backup
  local d t out=""
  for d in usb onedrive; do
    has_dest "$d" || continue
    t="$(engine last-ok "$d" 2>/dev/null || true)"
    out+="${out:+. }$(label "$d"): ${t:+updated $t}${t:-no backup yet}"
  done
  printf '%s' "$out"
}
dest_state(){ if has_dest "$1"; then printf on; else printf off; fi; }
dest_toggle(){ # turn a destination off, or on with the items that are backed up now
  local d="$1" items=() on=() off=() only=() it lv
  mapfile -t items < <(all_items)
  for it in "${items[@]}"; do
    lv="$(lvl_get "${it%%|*}" "${it#*|}")"
    if [[ "$lv" == off ]]; then off+=("$it"); else on+=("$it"); fi
    [[ "$lv" == "$d" ]] && only+=("$it")
  done
  if has_dest "$d"; then
    [[ "$DESTS" == "$d" ]] && { warn "$(label "$d") is the only place backups go. Turn on the other one first, or choose Uninstall."; return 0; }
    [[ "$d" == usb && ${#only[@]} -gt 0 ]] && warn "On the USB drive only, so no longer backed up: $(list_text "${only[@]##*/}")"
    yesno "Stop backing up to $(label "$d")? (backups already there are kept)" n || { info "Cancelled."; return 0; }
    [[ "$d" == onedrive ]] && for it in "${only[@]}"; do lvl_set "${it%%|*}" "${it#*|}" both; done   # they move to the drive
    del_dest "$d"
    if [[ "$d" == usb ]]; then remove_usb_mount; else rm -f "$RCLONE_CONFIG"; fi
    save_conf; ok "$(label "$d") turned off"
    return 0
  fi
  need_restic
  prepare_dest "$d" || { warn "$(label "$d") not turned on"; return 0; }
  for it in "${off[@]}"; do lvl_set "${it%%|*}" "${it#*|}" off; done
  if [[ "$d" == usb ]]; then for it in "${on[@]}"; do lvl_set "${it%%|*}" "${it#*|}" both; done
  else turn_on "${on[@]}"; fi
  save_conf
  ok "$(label "$d") turned on for the ${#on[@]} items you back up; the next backup copies them there"
  [[ -n "$NOTE" ]] && { warn "$NOTE"; NOTE=""; }
  return 0
}
menu_where(){
  while true; do
    banner "Where to back up"
    info "$(where_status)"
    local opts=("USB drive|[$(dest_state usb)]" "OneDrive|[$(dest_state onedrive)]")
    has_dest onedrive && opts+=("Reconnect OneDrive")
    menu "${opts[@]}" "Back"
    case "$CHOICE" in
      "USB drive")          dest_toggle usb ;;
      "OneDrive")           dest_toggle onedrive ;;
      "Reconnect OneDrive") need_restic; if prepare_dest onedrive; then save_conf; fi ;;
      "Back")               return 0 ;;
    esac
  done
}

menu_settings(){
  while true; do
    banner "Settings"
    local opts=("GitHub repositories|[$(github_state)]" "Change backup password" "Change backup time" "Change alert email")
    is_pve && opts+=("USB drive for a VM")
    menu "${opts[@]}" "Shortcut|[$(shortcut_state)]" "Back"
    case "$CHOICE" in
      "USB drive for a VM") host_menu ;;
      "GitHub repositories") github_toggle ;;
      "Change backup password")
         local np d; local -A old=()
         np="$(ask_new_secret 'New backup password')"
         for d in $DESTS; do old[$d]="$(engine key-id "$d")" || fail "$(label "$d") not reachable; nothing changed"; done
         for d in $DESTS; do   # both passwords work until every destination has the new one
           NEW_PASSWORD="$np" engine key-add "$d" || fail "Could not add it on $(label "$d"); the old password still works everywhere"
         done
         BACKUP_PASSWORD="$np"; export BACKUP_PASSWORD; save_conf
         for d in $DESTS; do engine key-remove "$d" "${old[$d]}" || warn "Old password still also works on $(label "$d")"; done
         ok "Changed for all backups, old ones included. Update it in Vaultwarden." ;;
      "Change backup time") local t
         while true; do
           t="$(ask "Backup time, 24h server time $(date +%Z)" "$BACKUP_TIME")"
           [[ "$t" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] && break
           echo "Use HH:MM, e.g. 03:00" >/dev/tty
         done
         BACKUP_TIME="$t"; save_conf
         if timer_on; then timer_enable; else ok "Saved. Turn on nightly backup in the main menu."; fi ;;
      "Change alert email") setup_mail ;;
      "Shortcut") shortcut_toggle ;;
      "Back") return 0 ;;
    esac
  done
}

guide(){
  banner "Backup: guide"
  cat <<EOF
  Where      USB drive: $USB_MNT/$REPO_NAME   OneDrive: /$REPO_NAME   (turn each on or off in Where to back up)
             Encrypted restic backups; the files are not readable without the password.
  What       The app folders in $APPS_DIR and folders in $MEDIA_DIR you choose in What to back up.
             App folders added later are backed up too.
             A folder too big for OneDrive stays on the USB drive only; USB drive only changes that.
             Apps are paused while they are copied; apps with a database are stopped for that moment.
             On a Proxmox host its own settings are saved too, as the app "proxmox". Skipped: models, caches.
  GitHub     Settings → GitHub repositories copies your repositories to $MIRROR_DIR
             each night. A repository that leaves GitHub is kept in deleted/.
             To use a copy: git clone $MIRROR_DIR/<owner>/<name>.git
  When       Nightly at ${BACKUP_TIME:-$BACKUP_TIME_DEFAULT}. Keeps 7 daily, 4 weekly, 12 monthly and 3 yearly copies.
  Check      View log, or the weekly "Backups OK" email.
  Restore    Restore in this menu: the newest or an older copy, one file or folder, or a test
             that reads a backup back in full without changing anything.
             New server: setup-portainer.sh → Restore → Settings and app data
             (it asks for this backup's password once).
  USB drive  Keep it unplugged in a safe place. Plug it in now and then: the backup starts by itself
             and an email says when it is safe to unplug. A reminder comes after 30 days without one.
             Left connected, it is updated every night as well.
  Checks     Once a month a sample of each backup is read back; you get an email only if it fails.
  Undo       Uninstall in this menu. Backups on the drive and OneDrive are kept.
EOF
}

do_uninstall(){
  yesno "Stop app data backups and remove their settings from this machine? (backups are kept)" n || { info "Cancelled."; return; }
  timer_on && timer_disable
  remove_usb_mount
  rm -rf "$CONF_DIR" "$STATE_DIR"
  DESTS=""; BACKUP_PASSWORD=""; USB_UUID=""; GITHUB_BACKUP_TOKEN=""
  SKIP_APPS_usb=""; FOLDERS_usb=""; SKIP_APPS_onedrive=""; FOLDERS_onedrive=""
  ok "Uninstalled. Backups on the USB drive and OneDrive are kept. Alert email settings kept: $MAIL_CONF"
}

# --- Proxmox host: pass the USB drive to the VM --------------------------------------------
usb_devices(){ # VID:PID<TAB>name for USB mass-storage devices
  local d c
  for d in "${SYS_USB:-/sys/bus/usb/devices}"/*; do
    [[ -f "$d/idVendor" ]] || continue
    for c in "$d"/*:*/bInterfaceClass; do
      [[ -f "$c" && "$(cat "$c")" == 08 ]] || continue
      printf '%s:%s\t%s %s\n' "$(cat "$d/idVendor")" "$(cat "$d/idProduct")" \
        "$(cat "$d/manufacturer" 2>/dev/null || true)" "$(cat "$d/product" 2>/dev/null || echo 'USB drive')"
      break
    done
  done | sort -u
}
host_menu(){ # only for backups that run inside a VM instead of on this host
  banner "USB drive for a VM"
  info "Gives the drive to a VM that runs its own backup. This host can then no longer use it."
  menu "Pass USB drive to VM" "Remove USB drive from VM" "Back"
  case "$CHOICE" in
    "Pass USB drive to VM")     host_pass ;;
    "Remove USB drive from VM") host_unpass ;;
    "Back") return 0 ;;
  esac
}
other_backups(){ # warn when a VM of this host also runs the nightly backup
  is_pve || return 0
  local id
  for id in $(qm list 2>/dev/null | awk '$3=="running"{print $1}'); do
    qm guest exec "$id" --timeout 15 -- systemctl is-enabled "$UNIT.timer" 2>/dev/null | grep -q '"out-data" *: *"enabled' || continue
    warn "VM $id also runs this backup every night. Keep one: in that VM run setup-backup and choose Turn off nightly backup."
  done
}
pick_vm(){ # sets VMID
  local opts=() r
  mapfile -t opts < <(qm list 2>/dev/null | awk 'NR>1{print $1" "$2"|"$3}')
  (( ${#opts[@]} )) || fail "No VMs found"
  echo "Which VM runs the backups (your Docker VM)?"
  menu "${opts[@]}"
  case "$CHOICE" in
    *) r="$CHOICE"; VMID="${r%% *}" ;;
  esac
}
host_pass(){
  local devs=() opts=() id name n used i
  mapfile -t devs < <(usb_devices)
  (( ${#devs[@]} )) || fail "No USB drive found. Plug it into the server and try again."
  for i in "${devs[@]}"; do opts+=("${i#*$'\t'} (${i%%$'\t'*})"); done
  echo "Which drive?"
  menu "${opts[@]}"
  case "$CHOICE" in
    *) id="${CHOICE##*(}"; id="${id%)}"; name="${CHOICE% (*}" ;;
  esac
  pick_vm
  if qm config "$VMID" | grep -qE "^usb[0-9]+: host=$id"; then ok "$name is already passed to VM $VMID"; return; fi
  used="$(qm config "$VMID" | sed -n 's/^usb\([0-9]*\):.*/\1/p')"
  for n in $(seq 0 13); do grep -qx "$n" <<<"$used" || break; done
  qm set "$VMID" -"usb$n" "host=$id,usb3=1" >/dev/null || fail "Could not pass the drive to VM $VMID"
  ok "$name passed to VM $VMID (usb$n)"
  info "In the VM, run setup-backup and choose Set up. If the drive is not found there, restart the VM once."
}
host_unpass(){
  local opts=() l
  pick_vm
  mapfile -t opts < <(qm config "$VMID" | sed -n 's/^\(usb[0-9]*\): host=\([0-9a-f:]*\).*/\1 \2/p')
  (( ${#opts[@]} )) || { info "VM $VMID has no USB devices"; return; }
  menu "${opts[@]}" "Back"
  case "$CHOICE" in
    "Back") return ;;
    *) l="${CHOICE%% *}"; qm set "$VMID" -delete "$l" >/dev/null && ok "Removed $l from VM $VMID" ;;
  esac
}

# --- Main --------------------------------------------------------------------------------------
[[ $EUID -eq 0 ]] || fail "Run as root (or via sudo)."

load_env "$CONF"
load_env "$MAIL_CONF"
BACKUP_TIME="${BACKUP_TIME:-$BACKUP_TIME_DEFAULT}"
export BACKUP_PASSWORD DESTS SKIP_APPS_usb FOLDERS_usb SKIP_APPS_onedrive FOLDERS_onedrive GITHUB_BACKUP_TOKEN
command -v python3 >/dev/null || fail "python3 not found"
has_dest usb && plug_enable   # installs made before plug-in backups get them on the next run

run_action(){
  case "$1" in
    run)
      configured || fail "Not set up yet; run setup-backup in a terminal"
      [[ "${2:-}" == "" || "${2:-}" == usb ]] || fail "Usage: setup-backup run [usb]"
      need_restic; run_backup ${2:+"$2"} ;;
    restore)
      [[ -n "${2:-}" ]] || fail "Usage: setup-backup restore <app>"
      [[ "$2" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || fail "Not an app name: $2"
      if ! configured; then
        have_tty || exit 3
        info "App data backups are not connected on this machine yet."
        yesno "Connect to your backups now (USB drive or OneDrive)?" y || exit 3
        connect
        info "Nightly backup stays off until you turn it on in setup-backup (after your apps are back)."
      fi
      need_restic
      local rc=0; engine restore "$2" || rc=$?
      exit "$rc" ;;
    help|-h|--help) printf '%s\n' "Usage: setup-backup [run | restore <app>]" ;;
    *) fail "Unknown action '$1' (try: run, restore <app>)" ;;
  esac
}

args=("$@")
if [[ $# -eq 0 ]]; then
  case "$0" in run|restore|help|-h|--help) args=("$0") ;; esac
fi
if (( ${#args[@]} )); then run_action "${args[@]}"; exit 0; fi
have_tty || fail "No terminal for the menu; pass an action (run, restore <app>)."

main_menu(){
  banner "Backup"
  if ! configured; then
    info "Not set up"
    menu "Set up" "Guide"
    case "$CHOICE" in
      "Set up") flow_setup ;;
      "Guide")  guide ;;
    esac
    return
  fi
  local toggle st
  st="$(engine status 2>/dev/null || echo '?')"
  if timer_on; then ok "Nightly backup: ON at ${BACKUP_TIME} (${st})"; toggle="Turn off nightly backup"
  else info "Nightly backup: OFF (${st})"; toggle="Turn on nightly backup"; fi
  menu "Back up now" "Restore" "What to back up" "Where to back up" "$toggle" "View log" "Settings" "Guide" "Uninstall"
  case "$CHOICE" in
    "Back up now") need_restic; run_backup || true ;;
    "Restore")     need_restic; pick_restore ;;
    "What to back up")  pick_items ;;
    "Where to back up") menu_where ;;
    "$toggle")     if timer_on; then timer_disable; else need_mail; timer_enable; fi ;;
    "View log")    view_log ;;
    "Settings")    menu_settings ;;
    "Guide")       guide ;;
    "Uninstall")   do_uninstall ;;
  esac
}

while true; do main_menu; done
