#!/usr/bin/env bash
# bash -c "$(wget -qLO- https://github.com/therepos/proxmox/raw/main/apps/setup-hermes.sh?$(date +%s))"
# Name: Hermes
# Purpose: Install / Update / Uninstall Hermes Agent LXC (Docker) on Proxmox
# =============================================================================

set -euo pipefail

LOG_DIR="/var/log"
LOG_FILE="$LOG_DIR/hermes-install-$(date +%F).log"
mkdir -p "$LOG_DIR"; : >"$LOG_FILE"; chmod 0644 "$LOG_FILE"
[[ -t 1 ]] && export FORCE_COLOR=1
exec > >(tee >(sed -u 's/\x1b\[[0-9;]*m//g' >> "$LOG_FILE")) 2>&1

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
# >>> steps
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
# <<< steps
# >>> menu
declare -gA _MENU_LAST=()
_MENU_TITLE=""; _MENU_FROM=""; _MENU_PENDING=0; _MENU_BACK=0; _MENU_FIRST=0; _MENU_ROW=""; _ROW=""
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
menu() {
  local o name desc i=1 w=0 n=$# k key def="" defkey="" last range pick=""
  local title="$_MENU_TITLE" keys="123456789abcdefghijklmnopqrstuvwxyz"
  { true </dev/tty; } 2>/dev/null || { warn "No terminal for the menu."; exit 0; }
  (( n <= ${#keys} )) || { warn "Too many options for one-key choice."; exit 1; }
  _MENU_PENDING=0; _MENU_BACK=0
  last="${_MENU_LAST[$title]:-}"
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
# <<< menu

CYAN="\e[36m"
RESET="\e[0m"

hr() { echo "----------------------------------------------------------------"; }

# --- Config ------------------------------------------------------------------
HOSTNAME="hermes"
CTID_DEFAULT=120
MEMORY=8192
CORES=2
DISK=32
SWAP=2048
STORAGE="local-lvm"
TEMPLATE_STORAGE="local"
BRIDGE="vmbr0"
TIMEZONE="$(cat /etc/timezone 2>/dev/null || echo UTC)"

IMAGE="nousresearch/hermes-agent:latest"
DATA_DIR="/opt/hermes"
DASH_PORT=9119
GW_PORT=8642
DASH_BIND="127.0.0.1"
DASH_ENABLE=""
DASH_USER=""
DASH_PASS=""

SANDBOX_URL="https://github.com/therepos/proxmox/raw/main/apps/hermes-sandbox.sh"
LLAMA_URL="https://github.com/therepos/proxmox/raw/main/apps/setup-llama.sh"

PAGES_PORT=8088
PAGES_DIR="/opt/hermes-pages"

# Local LLM on the GPU VM (installed by setup-llama.sh). The VM saves its address and
# API key to this file on the shared drive, so this host can connect Hermes with no typing.
LLM_ENV="${LLM_ENV:-/mnt/sec/apps/llama/env}"
LLM_SONNET="claude-sonnet-5-5"
LLM_OPUS="claude-opus-5-5"
GEMINI_MODEL="gemini-3.6-flash"
OPENAI_MODEL="gpt-6.1-sol"
OPENAI_STRONG="gpt-6-astra"
# Fallback model: OpenRouter takes over a reply when the main model fails.
BACKUP_MODEL="anthropic/claude-sonnet-5.5"

PROVIDER_LABEL=""
PROVIDER_ENVVAR=""
PROVIDER_MODEL=""
PROVIDER_KEY=""
TG_TOKEN=""
TG_USERID=""
TG_BOTNAME=""

# --- Preflight ---------------------------------------------------------------
require_root() { [[ $EUID -eq 0 ]] || fail "Run as root on the Proxmox host."; }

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

preflight() {
    require_root
    command -v pct >/dev/null || fail "pct not found. Run this on the Proxmox host, not inside a VM or LXC."
    ensure_host_deps

    pvesm status 2>/dev/null | awk 'NR>1 {print $1}' | grep -qx "$STORAGE" \
        || fail "Storage '$STORAGE' not found. Edit STORAGE near the top of this script."
    pvesm status 2>/dev/null | awk 'NR>1 {print $1}' | grep -qx "$TEMPLATE_STORAGE" \
        || fail "Template storage '$TEMPLATE_STORAGE' not found. Edit TEMPLATE_STORAGE."

    local free_mb
    free_mb=$(free -m | awk '/^Mem:/ {print $7}')
    if (( free_mb < MEMORY )); then
        warn "Only ${free_mb}MB RAM free; this container requests ${MEMORY}MB."
        read -p "  Continue anyway? [y/N]: " c </dev/tty
        [[ "$c" =~ ^[Yy]$ ]] || fail "Cancelled."
    fi

    curl -fsS --max-time 10 https://api.telegram.org >/dev/null 2>&1 \
        || warn "Cannot reach api.telegram.org from this host. Check DNS if setup stalls later."

    ok "Preflight checks passed."
}

# --- Guided setup ------------------------------------------------------------
choose_provider() {
    banner "Step 1 of 4 - Choose your AI provider"
    echo ""
    echo "  You need a paid API key from ONE of these providers."
    echo "  A chat subscription (Claude Pro/Max, ChatGPT Plus, Gemini"
    echo "  Advanced) is NOT the same thing and will not work here."
    echo ""
    menu "Anthropic|Claude    console.anthropic.com" "Google|Gemini    aistudio.google.com" \
        "OpenAI|GPT       platform.openai.com" "OpenRouter|many      openrouter.ai"
    case "$CHOICE" in
        Anthropic)  PROVIDER_LABEL="Anthropic";  PROVIDER_ENVVAR="ANTHROPIC_API_KEY";  PROVIDER_ID="anthropic";  PROVIDER_MODEL="claude-haiku-5-5" ;;
        Google)     PROVIDER_LABEL="Gemini";     PROVIDER_ENVVAR="GEMINI_API_KEY";     PROVIDER_ID="gemini";     PROVIDER_MODEL="$GEMINI_MODEL" ;;
        OpenAI)     PROVIDER_LABEL="OpenAI";     PROVIDER_ENVVAR="OPENAI_API_KEY";     PROVIDER_ID="openai-api"; PROVIDER_MODEL="$OPENAI_MODEL" ;;
        OpenRouter) PROVIDER_LABEL="OpenRouter"; PROVIDER_ENVVAR="OPENROUTER_API_KEY"; PROVIDER_ID="openrouter"; PROVIDER_MODEL="" ;;
    esac

    echo ""
    read -rsp "  Paste your ${PROVIDER_LABEL} API key (typing is hidden): " PROVIDER_KEY </dev/tty
    echo ""
    PROVIDER_KEY="${PROVIDER_KEY//[[:space:]]/}"
    [[ -n "$PROVIDER_KEY" ]] || fail "No API key entered."

    if [[ "$PROVIDER_ENVVAR" == "ANTHROPIC_API_KEY" ]]; then
        info "Checking the key with Anthropic..."
        local code
        code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 \
            https://api.anthropic.com/v1/models \
            -H "x-api-key: ${PROVIDER_KEY}" \
            -H "anthropic-version: 2023-06-01" 2>/dev/null || echo 000)
        case "$code" in
            200)     ok "API key accepted." ;;
            401|403) fail "Anthropic rejected that key (HTTP $code). Copy it again and re-run." ;;
            000)     warn "Could not reach Anthropic to check. Continuing." ;;
            *)       warn "Unexpected reply while checking key (HTTP $code). Continuing." ;;
        esac
    elif [[ "$PROVIDER_ENVVAR" == "OPENAI_API_KEY" ]]; then
        info "Checking the key with OpenAI..."
        local code
        # The key reaches curl on stdin, never on a command line.
        code=$(printf 'header = "Authorization: Bearer %s"\n' "$PROVIDER_KEY" | curl -s -o /dev/null -w '%{http_code}' \
            --max-time 20 -K - https://api.openai.com/v1/models 2>/dev/null || echo 000)
        case "$code" in
            200)     ok "API key accepted." ;;
            401|403) fail "OpenAI rejected that key (HTTP $code). Copy it again and re-run." ;;
            000)     warn "Could not reach OpenAI to check. Continuing." ;;
            *)       warn "Unexpected reply while checking key (HTTP $code). Continuing." ;;
        esac
    else
        info "Key saved. It gets tested at the end of the install."
    fi
}

setup_telegram() {
    banner "Step 2 of 4 - Connect Telegram"
    echo ""
    echo "  This is how you will talk to your assistant, from any device."
    echo ""
    echo "  On your phone:"
    echo "    1. Open Telegram, search for:  @BotFather"
    echo "    2. Send:  /newbot"
    echo "    3. Give it any display name, then a username ending in 'bot'"
    echo "    4. BotFather replies with a token that looks like this:"
    echo "         123456789:AAExxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"
    echo ""
    local c
    read -p "  Set up Telegram now? [Y/n]: " c </dev/tty
    if [[ "$c" =~ ^[Nn]$ ]]; then
        warn "Skipping. You can add it later: run this again and choose Telegram."
        return
    fi

    while :; do
        echo ""
        read -rp "  Paste the bot token: " TG_TOKEN </dev/tty
        TG_TOKEN="${TG_TOKEN//[[:space:]]/}"
        if [[ -z "$TG_TOKEN" ]]; then warn "Nothing entered."; continue; fi

        local resp
        resp=$(curl -fsS --max-time 20 "https://api.telegram.org/bot${TG_TOKEN}/getMe" 2>/dev/null || echo '')
        if [[ -z "$resp" ]] || [[ "$(echo "$resp" | jq -r '.ok // false' 2>/dev/null)" != "true" ]]; then
            warn "Telegram did not accept that token."
            read -p "  Try again? [Y/n]: " c </dev/tty
            if [[ "$c" =~ ^[Nn]$ ]]; then TG_TOKEN=""; return; fi
            continue
        fi
        TG_BOTNAME=$(echo "$resp" | jq -r '.result.username')
        ok "Connected to your bot: @${TG_BOTNAME}"
        break
    done

    # Capture the owner's numeric ID automatically. Done before the gateway
    # starts so nothing else is competing for getUpdates.
    echo ""
    echo -e "${CYAN}  Now open this link on your phone and press START:"
    echo "      https://t.me/${TG_BOTNAME}"
    echo -e "  Then send it any message, such as: hi${RESET}"
    echo ""
    info "Waiting for your message (up to 3 minutes)..."

    local waited=0 updates who
    while (( waited < 180 )); do
        updates=$(curl -fsS --max-time 15 "https://api.telegram.org/bot${TG_TOKEN}/getUpdates" 2>/dev/null || echo '')
        TG_USERID=$(echo "$updates" | jq -r '[.result[]?.message.from.id] | last // empty' 2>/dev/null || echo '')
        if [[ -n "$TG_USERID" && "$TG_USERID" != "null" ]]; then
            who=$(echo "$updates" | jq -r '[.result[]?.message.from.first_name] | last // "you"' 2>/dev/null)
            ok "Paired with ${who} (ID ${TG_USERID}). Only this account can use the bot."
            break
        fi
        sleep 5; waited=$((waited + 5))
        if (( waited % 30 == 0 )); then info "  still waiting... (${waited}s)"; fi
    done

    if [[ -z "$TG_USERID" || "$TG_USERID" == "null" ]]; then
        warn "No message arrived. Install continues, but the bot is locked to nobody."
        warn "Run this again and choose Telegram to finish pairing."
        TG_USERID=""
    fi
}

setup_dashboard() {
    banner "Step 3 of 4 - Web dashboard (optional)"
    echo ""
    echo "  The dashboard is a web page on your home network where you can"
    echo "  see logs, skills, memory and settings in a browser. Telegram"
    echo "  works fine without it. You can turn it on later (choose Web dashboard)."
    echo ""
    local c
    read -p "  Enable the web dashboard? [Y/n]: " c </dev/tty
    if [[ "$c" =~ ^[Nn]$ ]]; then DASH_ENABLE=""; return; fi
    DASH_ENABLE="1"
    read -p "  Dashboard username [admin]: " DASH_USER </dev/tty
    DASH_USER="${DASH_USER:-admin}"
    while :; do
        read -rsp "  Dashboard password (8+ characters, typing is hidden): " DASH_PASS </dev/tty; echo ""
        (( ${#DASH_PASS} >= 8 )) && break
        warn "Too short."
    done
    ok "Dashboard will be enabled for ${DASH_USER}."
}

confirm_plan() {
    banner "Step 4 of 4 - Review"
    echo ""
    echo "  Container   : LXC named '$HOSTNAME' on $STORAGE"
    echo "  Resources   : ${CORES} cores, $((MEMORY/1024))GB RAM, ${DISK}GB disk"
    echo "  AI provider : ${PROVIDER_LABEL}${PROVIDER_MODEL:+ (${PROVIDER_MODEL})}"
    if [[ -n "$TG_TOKEN" ]]; then
        echo "  Telegram    : @${TG_BOTNAME}${TG_USERID:+  locked to ID ${TG_USERID}}"
    else
        echo "  Telegram    : not configured"
    fi
    if [[ -n "$DASH_ENABLE" ]]; then
        echo "  Dashboard   : on (home network only, user ${DASH_USER})"
    else
        echo "  Dashboard   : off"
    fi
    echo "  Timezone    : ${TIMEZONE}"
    echo ""
    echo "  Nothing is opened to the internet. The assistant only makes"
    echo "  outbound connections, so no ports or tunnels are needed."
    echo ""
    echo "  This takes 5-15 minutes, mostly downloading."
    echo ""
    local c
    read -p "  Proceed? [Y/n]: " c </dev/tty
    [[ "$c" =~ ^[Nn]$ ]] && fail "Cancelled."
}

# --- Container helpers -------------------------------------------------------
# Reads the container configs directly: exact hostname, current config only (snapshots follow a [name] line).
find_ctid() {
    local f
    for f in /etc/pve/lxc/*.conf; do
        [[ -f "$f" ]] || continue
        if awk -v h="$HOSTNAME" '/^\[/ { exit } $1 == "hostname:" && $2 == h { found = 1; exit } END { exit !found }' "$f"; then
            basename "$f" .conf; return
        fi
    done
}

{ [[ -d /etc/pve/lxc ]] && command -v pct >/dev/null; } \
    || fail "Run this on the Proxmox host, not inside a VM or container (pct not found here)."
EXISTING_CTID="$(find_ctid || true)"

ct_ip() { pct exec "$1" -- ip route get 1.1.1.1 2>/dev/null | grep -oP 'src \K\S+' || true; }

# Keep the DHCP address for good: a moving IP breaks the sandbox firewall rules and links.
pin_ct_ip() {
    local ctid="$1" ip cidr gw net0
    net0=$(pct config "$ctid" | sed -n 's/^net0: //p')
    [[ "$net0" == *"ip=dhcp"* ]] || return 0
    ip="$(ct_ip "$ctid")"
    cidr=$(ip -4 -o addr show dev "$BRIDGE" 2>/dev/null | awk '{print $4; exit}')
    gw=$(ip -4 route show default 2>/dev/null | awk '{print $3; exit}')
    [[ -n "$ip" && -n "$cidr" && -n "$gw" ]] || { warn "Could not fix the container IP; it stays on DHCP."; return 0; }
    pct set "$ctid" --net0 "${net0/ip=dhcp/ip=${ip}/${cidr#*/},gw=${gw}}" >/dev/null 2>&1 || true   # live apply can clash with the lease
    pct config "$ctid" | grep -q "^net0:.*ip=${ip}/" || { warn "Could not fix the container IP; it stays on DHCP."; return 0; }
    pct reboot "$ctid" >/dev/null
    local tries=0
    until pct exec "$ctid" -- getent hosts deb.debian.org >/dev/null 2>&1; do
        sleep 3; tries=$((tries + 1))
        (( tries > 20 )) && fail "Container lost its network after fixing the IP. Check CT $ctid."
    done
    ok "Container IP fixed at ${ip}. Reserve it in your router so no other device gets it."
}

sandbox_vmid() { qm list 2>/dev/null | awk 'NR>1 && $2 == "hermes-sb" {print $1; exit}'; }
run_sandbox() {
    local src
    src=$(wget -qLO- "${SANDBOX_URL}?$(date +%s)") && [[ -n "$src" ]] || { warn "Could not download hermes-sandbox.sh."; return 1; }
    bash -c "$src" hermes-sandbox.sh "$@"
}

# Files in the data dir belong to the Hermes user, not root. docker exec runs as
# root by default, so commands that write there (config, tokens) must run as
# the data dir's owner or Hermes can no longer update them.
hermes_uid() {
    local uid
    uid=$(pct exec "$1" -- stat -c %u "${DATA_DIR}/data" 2>/dev/null || true)
    [[ "$uid" =~ ^[1-9][0-9]*$ ]] || uid=10000
    echo "$uid"
}
hx() { local id="$1"; shift; pct exec "$id" -- docker exec -u "$(hermes_uid "$id")" hermes hermes "$@"; }

pick_template() {
    pveam update >/dev/null 2>&1 || warn "Could not refresh template list; using cached."
    local t
    t=$(pveam available --section system 2>/dev/null | awk '/debian-12-standard/ {print $2}' | sort -V | tail -1)
    [[ -n "$t" ]] || fail "No Debian 12 template found."
    if ! pveam list "$TEMPLATE_STORAGE" 2>/dev/null | grep -q "$t"; then
        info "Downloading container template (one time, ~120MB)..."
        pveam download "$TEMPLATE_STORAGE" "$t" >/dev/null || fail "Template download failed."
    fi
    echo "$t"
}

write_env() {
    local ctid="$1"
    pct exec "$ctid" -- bash -s <<EOSH || fail "Could not save credentials."
umask 077
mkdir -p ${DATA_DIR}/data
touch ${DATA_DIR}/data/.env
sed -i '/^${PROVIDER_ENVVAR}=/d' ${DATA_DIR}/data/.env 2>/dev/null || true
[ -n '${PROVIDER_KEY}' ] && echo '${PROVIDER_ENVVAR}=${PROVIDER_KEY}' >> ${DATA_DIR}/data/.env
if [ -n '${TG_TOKEN}' ]; then
  sed -i '/^TELEGRAM_/d' ${DATA_DIR}/data/.env 2>/dev/null || true
  echo 'TELEGRAM_BOT_TOKEN=${TG_TOKEN}' >> ${DATA_DIR}/data/.env
  if [ -n '${TG_USERID}' ]; then
    echo 'TELEGRAM_ALLOWED_USERS=${TG_USERID}' >> ${DATA_DIR}/data/.env
    echo 'TELEGRAM_HOME_CHANNEL=${TG_USERID}' >> ${DATA_DIR}/data/.env
  fi
fi
chmod 600 ${DATA_DIR}/data/.env
EOSH
    ok "Credentials saved."
}

write_dashboard_env() {
    # Dashboard settings live in their own file so they survive updates and
    # can be changed later without editing docker-compose.yml.
    local ctid="$1" secret
    secret="$(openssl rand -hex 32)"
    if [[ -n "$DASH_ENABLE" ]]; then
        pct exec "$ctid" -- bash -c "umask 077; cat > ${DATA_DIR}/dashboard.env <<EOF
HERMES_DASHBOARD=1
HERMES_DASHBOARD_BASIC_AUTH_USERNAME=${DASH_USER}
HERMES_DASHBOARD_BASIC_AUTH_PASSWORD=${DASH_PASS}
HERMES_DASHBOARD_BASIC_AUTH_SECRET=${secret}
EOF
sed -i 's/127\.0\.0\.1:${DASH_PORT}:/0.0.0.0:${DASH_PORT}:/' ${DATA_DIR}/docker-compose.yml"
    else
        pct exec "$ctid" -- bash -c "umask 077; : > ${DATA_DIR}/dashboard.env
sed -i 's/0\.0\.0\.0:${DASH_PORT}:/127.0.0.1:${DASH_PORT}:/' ${DATA_DIR}/docker-compose.yml"
    fi
    ok "Dashboard settings saved."
}

# Hermes reads the active model from model.default / model.provider.
set_model() {
    local ctid="$1"
    # The local model forces images through; other providers report it themselves.
    hx "$ctid" config set agent.image_input_mode auto >/dev/null 2>&1 || true
    if [[ -n "$PROVIDER_ID" ]]; then
        hx "$ctid" config set model.provider "$PROVIDER_ID" >/dev/null 2>&1 \
            || warn "Could not set model.provider to ${PROVIDER_ID}."
    fi
    if [[ -n "$PROVIDER_MODEL" ]]; then
        hx "$ctid" config set model.default "$PROVIDER_MODEL" >/dev/null 2>&1 \
            || warn "Could not set model.default to ${PROVIDER_MODEL}."
    else
        info "Pick a ${PROVIDER_LABEL} model: pct exec ${ctid} -- docker exec -it -u $(hermes_uid "$ctid") hermes hermes setup model"
    fi
}

enable_telegram_platform() {
    # The setup wizard stores the token but does not add a platforms: block,
    # so the gateway starts with "no messaging platforms enabled". Set it here.
    local ctid="$1"
    [[ -z "$TG_TOKEN" ]] && return 0
    if ! hx "$ctid" config set platforms.telegram.enabled true >/dev/null 2>&1; then
        pct exec "$ctid" -- bash -c "
            grep -q '^platforms:' ${DATA_DIR}/data/config.yaml 2>/dev/null \
              || printf '\nplatforms:\n  telegram:\n    enabled: true\n' >> ${DATA_DIR}/data/config.yaml"
    fi
    ok "Telegram enabled."
}

smoke_test() {
    local ctid="$1" out=""
    info "Testing the AI connection (makes one real API call)..."
    out=$(hx "$ctid" chat -q "Reply with exactly: hermes-ok" 2>&1 || true)
    if grep -q "hermes-ok" <<<"$out"; then
        ok "AI provider is working."
    else
        warn "The test reply did not come back as expected:"
        echo "$out" | tail -12 | sed 's/^/    /'
        warn "Fix the provider (run this again and choose Models > Main model), or run:"
        warn "  pct exec ${ctid} -- docker exec -it -u $(hermes_uid "$ctid") hermes hermes setup model"
        return 1
    fi

    if [[ -n "$TG_TOKEN" && -n "$TG_USERID" ]]; then
        if hx "$ctid" send --to telegram \
             "Hermes is online and ready." >/dev/null 2>&1; then
            ok "Test message sent to your Telegram."
        else
            warn "Telegram test message failed. Run this again and choose Logs."
        fi
    fi
}

# --- Actions -----------------------------------------------------------------
action_install() {
    if [[ -n "$EXISTING_CTID" ]]; then
        warn "Hermes is already installed at CTID $EXISTING_CTID."
        echo "  Reinstalling DELETES its memory, skills, sessions and scheduled jobs."
        echo "  To keep them, quit now and choose Backups > Save to file first."
        echo ""
        local c
        read -p "  Type 'reinstall' to continue: " c </dev/tty
        [[ "$c" == "reinstall" ]] || { info "Cancelled."; exit 0; }
        action_uninstall_silent
        EXISTING_CTID=""
    fi

    preflight
    choose_provider
    setup_telegram
    setup_dashboard
    confirm_plan

    local ctid=$CTID_DEFAULT
    while pct status "$ctid" &>/dev/null; do ctid=$((ctid + 1)); done
    info "Using CTID $ctid"

    local template pw
    template="$(pick_template)"
    pw="$(openssl rand -base64 16)"

    info "Creating the container..."
    pct create "$ctid" "${TEMPLATE_STORAGE}:vztmpl/${template}" \
        --timezone host \
        --hostname "$HOSTNAME" \
        --cores "$CORES" --memory "$MEMORY" --swap "$SWAP" \
        --net0 "name=eth0,bridge=${BRIDGE},ip=dhcp" \
        --rootfs "${STORAGE}:${DISK}" \
        --unprivileged 1 --features nesting=1,keyctl=1 --onboot 1 \
        --password "$pw" >/dev/null || fail "Container creation failed. See $LOG_FILE"

    echo "$pw" > "/root/.hermes-lxc-${ctid}.pw"; chmod 600 "/root/.hermes-lxc-${ctid}.pw"

    pct start "$ctid" || fail "Container would not start."

    info "Waiting for network..."
    local tries=0
    until pct exec "$ctid" -- getent hosts deb.debian.org >/dev/null 2>&1; do
        sleep 3; tries=$((tries + 1))
        (( tries > 20 )) && fail "Container has no internet. Check bridge '$BRIDGE' and your DHCP server."
    done
    pin_ct_ip "$ctid"

    steps 2 "$LOG_FILE.steps"
    step "Installing Docker" pct exec "$ctid" -- bash -c "
        export LC_ALL=C LANG=C DEBIAN_FRONTEND=noninteractive
        echo 'LC_ALL=C' > /etc/default/locale
        apt-get update -qq >/dev/null 2>&1
        apt-get install -y -qq curl ca-certificates >/dev/null 2>&1
        curl -fsSL https://get.docker.com | sh >/dev/null 2>&1
        systemctl enable --now docker >/dev/null 2>&1
    " || fail "Docker installation failed."

    step "Downloading Hermes Agent (large image)" pct exec "$ctid" -- bash -c "
        set -e
        mkdir -p ${DATA_DIR}/data
        cat > ${DATA_DIR}/docker-compose.yml <<'YAML'
services:
  hermes:
    image: ${IMAGE}
    container_name: hermes
    command: gateway run
    restart: unless-stopped
    volumes:
      - ${DATA_DIR}/data:/opt/data
    ports:
      - \"${DASH_BIND}:${DASH_PORT}:${DASH_PORT}\"
      - \"${DASH_BIND}:${GW_PORT}:${GW_PORT}\"
    environment:
      - TZ=${TIMEZONE}
    env_file:
      - ${DATA_DIR}/dashboard.env
YAML
        : > ${DATA_DIR}/dashboard.env
        cd ${DATA_DIR} && docker compose pull -q && docker compose up -d
    " || fail "Hermes deployment failed."

    info "Waiting for first-run setup..."
    sleep 25
    pct exec "$ctid" -- docker ps --filter name=hermes --filter status=running -q | grep -q . \
        || fail "Hermes did not start. Run this again and choose Logs."
    ok "Hermes is running."

    write_env "$ctid"
    write_dashboard_env "$ctid"
    enable_telegram_platform "$ctid"
    set_model "$ctid"

    info "Restarting to apply settings..."
    pct exec "$ctid" -- bash -c "cd ${DATA_DIR} && docker compose up -d" >/dev/null
    sleep 15

    smoke_test "$ctid" || true
    google_deps "$ctid" || true

    local ip; ip="$(ct_ip "$ctid")"
    echo ""
    hr
    ok "Hermes Agent is ready."
    hr
    echo ""
    if [[ -n "$TG_USERID" ]]; then
        echo "  Open Telegram and message your bot:"
        echo "      https://t.me/${TG_BOTNAME}"
        echo ""
        echo "  Try asking:  what can you do?"
    else
        echo "  Telegram is not paired. Run this again and choose Telegram."
    fi
    echo ""
    echo "  Container : CTID ${ctid} at ${ip:-unknown}"
    echo "  Password  : /root/.hermes-lxc-${ctid}.pw"
    if [[ -n "$DASH_ENABLE" ]]; then
        echo "  Dashboard : http://${ip:-<container-ip>}:${DASH_PORT}  (user ${DASH_USER})"
        echo "              Home network only. Do NOT expose this through Cloudflare."
    fi
    echo "  Log file  : ${LOG_FILE}"
    echo ""
    echo "  Re-run this script anytime to check status, back up or update."
    echo ""
    if [[ -n "$(sandbox_vmid)" ]]; then
        # A reinstalled Hermes has a new key and maybe a new IP: reconnect the existing sandbox.
        info "Reconnecting Hermes to its sandbox..."
        run_sandbox install || warn "Sandbox reconnect stopped. Run this again and choose Browser sandbox, then Install."
    else
        info "Recommended: give Hermes its own sandbox computer for web browsing,"
        echo "       cut off from your home network. Takes 5-10 minutes."
        local c
        read -rp "  Set up the sandbox now? [Y/n]: " c </dev/tty || c="n"
        if [[ "$c" =~ ^[Nn] ]]; then
            info "Later: run this again and choose Browser sandbox."
        else
            run_sandbox install || warn "Sandbox setup stopped. Hermes works without it; run this again and choose Browser sandbox."
        fi
    fi
}

action_add_telegram() {
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed yet. Choose Install."
    ensure_host_deps
    setup_telegram
    [[ -z "$TG_TOKEN" ]] && { info "Nothing changed."; return; }
    PROVIDER_ENVVAR="_UNUSED_"; PROVIDER_KEY=""
    write_env "$EXISTING_CTID"
    enable_telegram_platform "$EXISTING_CTID"
    pct exec "$EXISTING_CTID" -- docker restart hermes >/dev/null; sleep 15
    if hx "$EXISTING_CTID" send --to telegram \
         "Hermes is online and ready." >/dev/null 2>&1; then
        ok "Done. Check Telegram for a test message."
    else
        warn "Saved, but the test message failed. Run this again and choose Logs."
    fi
}

action_change_provider() {
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed yet."
    ensure_host_deps
    choose_provider
    write_env "$EXISTING_CTID"
    set_model "$EXISTING_CTID"
    pct exec "$EXISTING_CTID" -- docker restart hermes >/dev/null; sleep 15
    smoke_test "$EXISTING_CTID" || true
}

# True when the container can resolve and reach Docker Hub.
container_online() {
    pct exec "$1" -- getent hosts registry-1.docker.io >/dev/null 2>&1
}

report_offline_container() {
    local ctid="$1" gw
    gw="$(pct exec "$ctid" -- ip route 2>/dev/null | awk '/^default/{print $3; exit}')"
    warn "CTID $ctid cannot reach Docker Hub. Hermes is offline too until this is fixed."
    echo "  Gateway seen by the container: ${gw:-none}"
    echo "  Check from this host:"
    echo "    pct exec $ctid -- ip -4 addr show eth0"
    echo "    pct exec $ctid -- ip route"
    echo "    pct exec $ctid -- cat /etc/resolv.conf"
}

# Offers a container reboot, which renews the DHCP lease, then waits for
# the network to come back. Returns 1 if the user declines or it stays down.
recover_container_network() {
    local ctid="$1" c
    read -p "  Reboot CTID $ctid now to renew its network lease? [Y/n]: " c </dev/tty
    [[ "${c:-Y}" =~ ^[Yy]$ ]] || return 1
    info "Rebooting CTID $ctid..."
    pct reboot "$ctid" >/dev/null 2>&1 || { warn "pct reboot failed."; return 1; }
    for _ in $(seq 1 12); do
        sleep 5
        container_online "$ctid" && { ok "Network is back."; return 0; }
    done
    warn "Still no network after the reboot. Check bridge ${BRIDGE} and your DHCP server."
    return 1
}

action_update() {
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed yet."
    info "Checking that the container can reach Docker Hub..."
    if ! container_online "$EXISTING_CTID"; then
        report_offline_container "$EXISTING_CTID"
        recover_container_network "$EXISTING_CTID" \
            || fail "Update stopped before any change was made."
    fi
    info "Taking a backup first..."
    action_backup || fail "Backup failed, so the update was stopped. Your data was not touched."
    info "Downloading the latest version..."
    # Docker installs do not support `hermes update`; pull a new image instead.
    if ! pct exec "$EXISTING_CTID" -- bash -c "
        cd ${DATA_DIR} && docker compose pull && docker compose up -d && docker image prune -f
    "; then
        # The pull may have dropped the network mid-way; leave the old version up.
        pct exec "$EXISTING_CTID" -- bash -c "cd ${DATA_DIR} && docker compose up -d" \
            >/dev/null 2>&1 || true
        fail "Update failed. Your data was not touched and Hermes is still running."
    fi
    sleep 15
    ok "Updated. Memory, skills and scheduled jobs were preserved."
    google_deps "$EXISTING_CTID" || true
}

action_logs() {
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed yet."
    echo "  Live logs. Press Ctrl+C to stop."
    echo ""
    pct exec "$EXISTING_CTID" -- docker logs --tail 100 -f hermes
}

# Restarts Hermes after a backup, but only if the backup stopped it.
hermes_restart_after_backup() {
    [[ -z "${1:-}" ]] && return 0
    pct exec "$EXISTING_CTID" -- bash -c "cd ${DATA_DIR} && docker compose up -d" \
        >/dev/null 2>&1 || warn "Hermes did not restart. Run this again and choose Status."
}

action_backup() {
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed yet."

    if [[ "$(pct status "$EXISTING_CTID" 2>/dev/null)" != "status: running" ]]; then
        warn "Container $EXISTING_CTID is not running. Start it with: pct start $EXISTING_CTID"
        return 1
    fi
    if ! pct exec "$EXISTING_CTID" -- test -d "${DATA_DIR}/data" 2>/dev/null; then
        warn "Nothing to back up: ${DATA_DIR}/data does not exist in CTID $EXISTING_CTID."
        return 1
    fi

    local stamp dest tmp err rc was_running=""
    stamp="$(date +%Y%m%d-%H%M%S)"
    dest="/root/hermes-backup-${stamp}.tar.gz"
    tmp="/tmp/hermes-backup-${stamp}.tar.gz"

    # Hermes keeps writing to its data dir, so stop it for a consistent copy.
    if pct exec "$EXISTING_CTID" -- docker inspect -f '{{.State.Running}}' hermes 2>/dev/null \
        | grep -q true; then
        was_running=1
        info "Pausing Hermes for a consistent copy..."
        pct exec "$EXISTING_CTID" -- docker stop hermes >/dev/null 2>&1 || true
    fi

    # pct exec streams stdout line by line, which corrupts a tar stream, so the
    # archive is written inside the container and copied out with pct pull.
    rc=0
    err="$(pct exec "$EXISTING_CTID" -- \
        tar --warning=no-file-changed -czf "$tmp" -C "${DATA_DIR}" data 2>&1)" || rc=$?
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
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed yet."
    [[ "$(pct status "$EXISTING_CTID" 2>/dev/null)" == "status: running" ]] \
        || fail "Container $EXISTING_CTID is not running. Start it with: pct start $EXISTING_CTID"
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
            fail "Check the key was added to $repo with write access, then run this option again."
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
    warn "This replaces Hermes' skills, scripts, scheduled jobs, settings and memories"
    warn "with the latest GitHub backup. API keys and the Google sign-in stay as they are."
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
    ok "Nightly backup turned off. Files already on GitHub were left as they are."
    repo="${repo#git@github.com:}"; repo="${repo%.git}"
    if [[ -n "$repo" ]]; then
        echo "  Also delete the 'hermes-backup' (or older 'backup-hermes') key at https://github.com/$repo/settings/keys"
    fi
}

# --- Google (Gmail, Calendar) -------------------------------------------------
# Hermes' google-workspace skill signs in with OAuth. The browser lands on an
# unreachable http://localhost:1/?code=... page; the user pastes that address
# back and setup.py exchanges it for a token. Everything runs as the Hermes
# user so the token stays writable for the hourly refresh.
GSETUP="/opt/data/skills/productivity/google-workspace/scripts/setup.py"

gsetup() {  # gsetup <ctid> <setup.py args...>
    local id="$1"; shift
    pct exec "$id" -- docker exec -u "$(hermes_uid "$id")" hermes python "$GSETUP" "$@"
}

google_status() {  # one line: AUTHENTICATED... / NOT_AUTHENTICATED... / unavailable
    gsetup "$1" --check 2>&1 | head -n 1 || true
}

# The image's venv has no pip. Some Hermes versions pin exact Google library
# versions and install them with pip, so --check fails even when (newer)
# libraries are present, and anything installed is lost when the container is
# recreated (Install, Update). Give the venv pip, then let the skill install
# what it wants itself, as root because the venv belongs to root.
google_deps() {  # google_deps <ctid>
    local id="$1"
    pct exec "$id" -- docker exec hermes test -f "$GSETUP" 2>/dev/null || return 0
    pct exec "$id" -- docker exec -u 0 hermes sh -c 'P=$(command -v python)
        "$P" -m pip --version >/dev/null 2>&1 || "$P" -m ensurepip || {
            "$P" -c "import urllib.request as u; u.urlretrieve(\"https://bootstrap.pypa.io/get-pip.py\", \"/tmp/get-pip.py\")" \
            && "$P" /tmp/get-pip.py; }' >>"$LOG_FILE" 2>&1 || true
    if pct exec "$id" -- docker exec -u 0 hermes python "$GSETUP" --install-deps >>"$LOG_FILE" 2>&1; then
        ok "Google libraries are ready."
    else
        warn "Could not install the Google libraries. See $LOG_FILE"
        return 1
    fi
}

action_google() {
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed yet."
    [[ "$(pct status "$EXISTING_CTID" 2>/dev/null)" == "status: running" ]] \
        || fail "Container $EXISTING_CTID is not running. Start it with: pct start $EXISTING_CTID"
    local id="$EXISTING_CTID" c st path url code uid
    uid="$(hermes_uid "$id")"
    pct exec "$id" -- docker exec hermes test -f "$GSETUP" \
        || fail "The google-workspace skill is missing. Update Hermes (choose Update) and try again."
    google_deps "$id" || fail "Gmail and Calendar cannot work without them."

    st="$(google_status "$id")"
    echo "  Google: $st"
    echo ""
    if [[ "$st" == AUTHENTICATED* ]]; then
        read -p "  Already connected. Reconnect anyway? [y/N]: " c </dev/tty
        [[ "$c" =~ ^[Yy]$ ]] || return 0
    fi

    if ! pct exec "$id" -- test -f "${DATA_DIR}/data/google_client_secret.json"; then
        echo "  First, Hermes needs a Google OAuth client (a JSON file):"
        echo "    1. https://console.cloud.google.com/apis/credentials"
        echo "    2. Create credentials -> OAuth client ID -> Desktop app"
        echo "    3. Download the JSON and copy it to this Proxmox host"
        echo "  Enable the Gmail and Google Calendar APIs in the same project."
        echo ""
        read -p "  Path to the JSON on this host: " path </dev/tty
        [[ -f "$path" ]] || fail "File not found: $path"
        pct push "$id" "$path" "${DATA_DIR}/data/.client_secret_upload.json" \
            --user "$uid" --group "$uid" --perms 600 || fail "Could not copy the file."
        gsetup "$id" --client-secret /opt/data/.client_secret_upload.json >/dev/null 2>&1 || true
        pct exec "$id" -- rm -f "${DATA_DIR}/data/.client_secret_upload.json"
        pct exec "$id" -- test -f "${DATA_DIR}/data/google_client_secret.json" \
            || fail "Hermes did not accept that file. Check it is the Desktop app JSON."
        ok "OAuth client saved."
        rm -i "$path" </dev/tty || true
    fi

    url="$(gsetup "$id" --auth-url 2>&1 | grep -oE 'https://accounts\.google\.com/[^ "]+' | head -n 1)"
    [[ -n "$url" ]] || fail "Could not get a sign-in link from Hermes."

    echo ""
    banner "1. Open this link and sign in with the Google account Hermes should use:"
    echo ""
    echo "$url"
    echo ""
    echo "  2. If Google warns the app is unverified: Advanced -> Go to ... (unsafe)."
    echo "  3. Tick every box and Continue."
    echo "  4. The browser ends on a 'site can't be reached' page at http://localhost:1/..."
    echo "     That is expected. Copy the WHOLE address from the address bar."
    echo ""
    read -r -p "  Paste the address here: " code </dev/tty
    code="${code//[[:space:]]/}"
    [[ "$code" == *code=* || ${#code} -gt 20 ]] || fail "That does not look like the address. Run this option again."

    gsetup "$id" --auth-code "$code" >/dev/null 2>&1 || true
    # Whatever ran setup before, the token must belong to Hermes and be private.
    pct exec "$id" -- sh -c "f=${DATA_DIR}/data/google_token.json; [ -f \$f ] && chown $uid:$uid \$f && chmod 600 \$f" || true

    st="$(google_status "$id")"
    if [[ "$st" == AUTHENTICATED* ]]; then
        ok "Google connected. Gmail and Calendar jobs will work from the next run."
    else
        warn "Google did not connect: $st"
        fail "The address may have expired (it lasts a few minutes). Run this option again."
    fi
}

# --- Outlook (Microsoft mail) ------------------------------------------------
# Hermes' Outlook scripts sign in with Microsoft's device-code flow: the user
# opens microsoft.com/link on any device and types the code shown here, so
# nothing has to reach the container. One shared Azure app, one token per account.
OUTLOOK_PY="/opt/data/scripts/outlook_auth.py"

oauth() {  # oauth <ctid> <outlook_auth.py args...>
    local id="$1"; shift
    pct exec "$id" -- docker exec -u "$(hermes_uid "$id")" hermes python -u "$OUTLOOK_PY" "$@"
}

outlook_ready() { pct exec "$1" -- docker exec hermes test -f "$OUTLOOK_PY" 2>/dev/null; }

outlook_accounts() { oauth "$1" accounts 2>/dev/null || true; }

outlook_status() {  # outlook_status <ctid> <account>: CONNECTED... / NOT_CONNECTED... / NO_APP... / ERROR...
    oauth "$1" status --account "$2" 2>&1 | head -n 1 || true
}

outlook_app() {  # saves the Azure app's client ID once; every account shares it
    local id="$1" cid
    echo "  First, Hermes needs a Microsoft app (free, one time):"
    echo "    1. https://portal.azure.com -> App registrations -> New registration"
    echo "    2. Name: Hermes Outlook. Account types: Personal accounts only. Register."
    echo "    3. Manage -> Authentication -> Allow public client flows: Yes -> Save"
    echo "  If the portal says your account is not in a tenant, sign up for a free"
    echo "  Azure account with the same address first."
    echo ""
    read -r -p "  Application (client) ID from the app's Overview page: " cid </dev/tty
    cid="${cid//[[:space:]]/}"
    oauth "$id" setup "$cid" >/dev/null 2>&1 \
        || fail "Hermes did not accept that ID. Copy the Application (client) ID from the Overview page."
    ok "Microsoft app saved."
}

action_outlook() {  # action_outlook [account]
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed yet."
    [[ "$(pct status "$EXISTING_CTID" 2>/dev/null)" == "status: running" ]] \
        || fail "Container $EXISTING_CTID is not running. Start it with: pct start $EXISTING_CTID"
    local id="$EXISTING_CTID" acct="${1:-}" c st
    outlook_ready "$id" || fail "Outlook is not set up in this Hermes yet. Ask Hermes on Telegram to set up Outlook mail."

    if [[ -z "$acct" ]]; then
        read -r -p "  Short name for this person (e.g. mum): " acct </dev/tty
        acct="$(printf '%s' "$acct" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
    fi
    [[ "$acct" =~ ^[a-z0-9_-]{1,32}$ ]] || fail "Use lowercase letters, digits, - or _ (e.g. mum)."

    st="$(outlook_status "$id" "$acct")"
    if [[ "$st" == NO_APP* ]]; then
        outlook_app "$id"
        st="$(outlook_status "$id" "$acct")"
    fi
    if [[ "$st" == CONNECTED* ]]; then
        echo "  ${st#CONNECTED: }"
        read -r -p "  Already connected. Reconnect anyway? [y/N]: " c </dev/tty
        [[ "$c" =~ ^[Yy]$ ]] || return 0
    fi

    echo ""
    banner "Sign in to Outlook for '${acct}'"
    echo ""
    echo "  1. On any phone or computer, open the link below and enter the code."
    echo "  2. Sign in with the Outlook account for '${acct}' and accept."
    echo "  3. Leave this screen open; it continues by itself (the code lasts 15 minutes)."
    echo ""
    oauth "$id" login --account "$acct" || fail "Sign-in did not finish. Run this option again for a new code."

    st="$(outlook_status "$id" "$acct")"
    if [[ "$st" == CONNECTED* ]]; then
        ok "Outlook connected: ${st#CONNECTED: }"
    else
        fail "Outlook did not connect: $st"
    fi
}

# --- GitHub (Hermes as a GitHub App) -----------------------------------------
# Hermes works on GitHub as its own app (<name>[bot]) so repo rules can block it
# from main while the owner bypasses them. The app is created from a manifest on
# the script page (GitHub only takes it from a form); the returned code is
# exchanged inside the container, so the private key never touches the host.
GH_APP_PAGE="https://therepos.github.io/proxmox/github-app.html"
GH_HELPER="/opt/data/bin/hermes-github"

hgh() {  # hgh <ctid> <hermes-github args...>
    local id="$1"; shift
    pct exec "$id" -- docker exec -i -u "$(hermes_uid "$id")" -e HOME=/opt/data/home hermes \
        python "$GH_HELPER" "$@"
}

github_status() { hgh "$1" status 2>&1 | head -n 1 || true; }

github_ready() {  # running container with the current helper installed
    local id="$1"
    [[ "$(pct status "$id" 2>/dev/null)" == "status: running" ]] \
        || fail "Container $id is not running. Start it with: pct start $id"
    pct exec "$id" -- docker exec -i -u "$(hermes_uid "$id")" hermes \
        sh -c "mkdir -p /opt/data/bin && umask 022 && cat > $GH_HELPER && chmod 755 $GH_HELPER" <<'HERMES_GITHUB_PY' \
        || fail "Could not install the GitHub helper in Hermes."
#!/usr/bin/env python3
"""Hermes as a GitHub App: tokens, connect, protect, disconnect. Never prints secrets.

  hermes-github manifest <code>     finish app creation (GitHub manifest code), save id + key
  hermes-github status              one line: CONNECTED ... / NO_APP / NOT_INSTALLED ... / ERROR ...
  hermes-github check               app, permissions, installation, repos
  hermes-github repos               repos the app can reach: name private protected
  hermes-github protect             admin token on stdin (used once, never saved): add 'protect main' rule
  hermes-github disconnect          uninstall the app from the account and delete local files
  hermes-github install-gh          download the gh CLI and put the app-token wrapper in front of it
  hermes-github setup-git           commit as <app>[bot] and push with app tokens
  hermes-github token               print an installation token (for the gh wrapper; do not run by hand)
  hermes-github get                 git credential helper
"""
import base64, io, json, os, platform, subprocess, sys, tarfile, time, urllib.error, urllib.request
from pathlib import Path

SECRETS = Path(os.environ.get("HERMES_SECRETS", "/opt/data/secrets"))
CONF = SECRETS / "github_app.json"
KEY = SECRETS / "github_app.pem"
CACHE = SECRETS / "github_app_token.json"
API = "https://api.github.com"
BIN = Path(os.environ.get("HERMES_BIN", "/opt/data/bin"))
SELF = BIN / "hermes-github"
WRAPPER = """#!/bin/sh
# gh as Hermes' GitHub App (setup-hermes.sh > GitHub). Token minted per call, cached ~1h.
GH_TOKEN="$(%s token)" || { echo "gh: GitHub App not connected (setup-hermes.sh > GitHub)" >&2; exit 1; }
export GH_TOKEN
exec %s "$@"
"""
RULESET = "protect main"
RULESET_BODY = {
    "name": RULESET, "target": "branch", "enforcement": "active",
    "bypass_actors": [{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "always"}],
    "conditions": {"ref_name": {"include": ["~DEFAULT_BRANCH"], "exclude": []}},
    "rules": [{"type": "deletion"}, {"type": "non_fast_forward"},
              {"type": "pull_request", "parameters": {
                  "required_approving_review_count": 1, "dismiss_stale_reviews_on_push": False,
                  "require_code_owner_review": False, "require_last_push_approval": False,
                  "required_review_thread_resolution": False}}],
}


def _write_private(path, text):
    SECRETS.mkdir(mode=0o700, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(text)
    os.replace(tmp, path)


def b64(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def conf():
    return json.loads(CONF.read_text())


def app_jwt():
    now = int(time.time())
    head = b64(json.dumps({"alg": "RS256", "typ": "JWT"}).encode())
    body = b64(json.dumps({"iat": now - 60, "exp": now + 540, "iss": str(conf()["app_id"])}).encode())
    msg = f"{head}.{body}".encode()
    sig = subprocess.run(["openssl", "dgst", "-sha256", "-sign", str(KEY)], input=msg,
                         capture_output=True, check=True).stdout
    return f"{head}.{body}.{b64(sig)}"


def api(method, path, auth=None, body=None):
    headers = {"Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28"}
    if auth:
        headers["Authorization"] = auth
    req = urllib.request.Request(API + path, method=method, headers=headers,
                                 data=json.dumps(body).encode() if body is not None else None)
    with urllib.request.urlopen(req, timeout=30) as r:
        raw = r.read()
        return json.loads(raw) if raw else {}


def installation_id(jwt, refresh=False):
    c = conf()
    if c.get("installation_id") and not refresh:
        return c["installation_id"]
    insts = api("GET", "/app/installations", f"Bearer {jwt}")
    if not insts:
        return None
    c["installation_id"] = insts[0]["id"]
    _write_private(CONF, json.dumps(c))
    return c["installation_id"]


def token():
    if CACHE.exists():
        c = json.loads(CACHE.read_text())
        if c.get("exp", 0) - 300 > time.time():
            return c["token"]
    jwt = app_jwt()
    iid = installation_id(jwt)
    if not iid:
        raise SystemExit("NOT_INSTALLED: the GitHub App is not installed on any repository yet")
    try:
        t = api("POST", f"/app/installations/{iid}/access_tokens", f"Bearer {jwt}")
    except urllib.error.HTTPError as e:
        if e.code != 404:
            raise
        iid = installation_id(jwt, refresh=True)  # reinstalled: new installation id
        if not iid:
            raise SystemExit("NOT_INSTALLED: the GitHub App is not installed on any repository yet")
        t = api("POST", f"/app/installations/{iid}/access_tokens", f"Bearer {jwt}")
    exp = time.mktime(time.strptime(t["expires_at"], "%Y-%m-%dT%H:%M:%SZ")) - time.timezone
    _write_private(CACHE, json.dumps({"token": t["token"], "exp": exp}))
    return t["token"]


def repos():
    out, page = [], 1
    while True:
        r = api("GET", f"/installation/repositories?per_page=100&page={page}", f"token {token()}")
        out += r["repositories"]
        if len(out) >= r["total_count"] or not r["repositories"]:
            return out
        page += 1


def protected(full_name, tok):
    try:
        rs = api("GET", f"/repos/{full_name}/rulesets", f"token {tok}")
    except urllib.error.HTTPError:
        return False
    return any(r.get("name") == RULESET and r.get("enforcement") == "active" for r in rs)


def cmd_manifest(code):
    try:
        a = api("POST", f"/app-manifests/{code.strip()}/conversions")
    except urllib.error.HTTPError as e:
        raise SystemExit(f"GitHub refused the code ({e.code}). It lasts one hour and works once; start again.")
    _write_private(KEY, a["pem"])
    _write_private(CONF, json.dumps({"app_id": a["id"], "app_slug": a["slug"], "owner": a["owner"]["login"]}))
    if CACHE.exists():
        CACHE.unlink()
    print(f"{a['slug']} {a['owner']['login']}")


def cmd_status():
    if not CONF.exists() or not KEY.exists():
        print("NO_APP: no GitHub App connected")
        return 2
    try:
        c = conf()
        if not installation_id(app_jwt(), refresh=True):
            print(f"NOT_INSTALLED: {c['app_slug']} is not installed on any repository")
            return 2
        n = len(repos())
    except urllib.error.HTTPError as e:
        print(f"ERROR: GitHub returned {e.code}")
        return 1
    except (OSError, subprocess.CalledProcessError) as e:
        print(f"ERROR: {e.__class__.__name__}")
        return 1
    print(f"CONNECTED: {c['app_slug']}[bot], {n} repos")
    return 0


def cmd_check():
    jwt = app_jwt()
    a = api("GET", "/app", f"Bearer {jwt}")
    print(f"App: {a['slug']} (id {a['id']}), owner {a['owner']['login']}")
    print("Permissions: " + ", ".join(f"{k}={v}" for k, v in sorted(a["permissions"].items())))
    iid = installation_id(jwt, refresh=True)
    if not iid:
        print("Installed: no")
        return
    inst = api("GET", f"/app/installations/{iid}", f"Bearer {jwt}")
    print(f"Installed on: {inst['account']['login']} ({inst['repository_selection']} repositories)")
    print(f"Repos: {len(repos())}")


def cmd_repos():
    tok = token()
    for r in repos():
        print(f"{r['name']} {'private' if r['private'] else 'public'} "
              f"{'protected' if protected(r['full_name'], tok) else 'unprotected'}")


def cmd_protect():
    admin = sys.stdin.readline().strip()
    if not admin:
        raise SystemExit("No admin token given.")
    tok = token()
    done = made = 0
    problems = []
    for r in repos():
        name = r["full_name"]
        if protected(name, tok):
            done += 1
            continue
        try:
            api("POST", f"/repos/{name}/rulesets", f"token {admin}", RULESET_BODY)
            made += 1
        except urllib.error.HTTPError as e:
            msg = e.read().decode(errors="replace")
            if "Upgrade to GitHub Pro" in msg:
                problems.append(f"{r['name']}: private, the free plan cannot protect it. Remove it from the app.")
            elif e.code in (401, 403, 404):
                problems.append(f"{r['name']}: the token cannot change this repo's rules ({e.code}).")
            else:
                problems.append(f"{r['name']}: GitHub returned {e.code}.")
    print(f"ADDED {made}")
    print(f"ALREADY {done}")
    for p in problems:
        print(f"PROBLEM {p}")
    return 1 if problems else 0


def cmd_disconnect():
    slug = ""
    if CONF.exists() and KEY.exists():
        slug = conf().get("app_slug", "")
        try:
            jwt = app_jwt()
            iid = installation_id(jwt, refresh=True)
            if iid:
                api("DELETE", f"/app/installations/{iid}", f"Bearer {jwt}")
        except (urllib.error.HTTPError, OSError, subprocess.CalledProcessError):
            pass
    for p in (KEY, CONF, CACHE):
        if p.exists():
            p.unlink()
    print(slug)


def cmd_install_gh():
    BIN.mkdir(parents=True, exist_ok=True)
    real = BIN / "gh-real"
    if not real.exists():
        arch = {"x86_64": "amd64", "aarch64": "arm64", "arm64": "arm64"}.get(platform.machine(), "amd64")
        rel = api("GET", "/repos/cli/cli/releases/latest")
        ver = rel["tag_name"].lstrip("v")
        url = f"https://github.com/cli/cli/releases/download/v{ver}/gh_{ver}_linux_{arch}.tar.gz"
        with urllib.request.urlopen(url, timeout=120) as r:
            data = r.read()
        with tarfile.open(fileobj=io.BytesIO(data)) as t:
            member = next(m for m in t.getmembers() if m.name.endswith("/bin/gh"))
            real.write_bytes(t.extractfile(member).read())
        real.chmod(0o755)
    wrapper = BIN / "gh"
    wrapper.write_text(WRAPPER % (SELF, real))
    wrapper.chmod(0o755)
    print(subprocess.run([str(real), "--version"], capture_output=True, text=True).stdout.split("\n")[0])


def _git(*args):
    os.makedirs(os.path.expanduser("~"), exist_ok=True)
    subprocess.run(["git", "config", "--global", *args], check=False)


def cmd_setup_git():
    slug = conf()["app_slug"]
    uid = api("GET", f"/users/{slug}%5Bbot%5D")["id"]
    _git("user.name", f"{slug}[bot]")
    _git("user.email", f"{uid}+{slug}[bot]@users.noreply.github.com")
    _git("--unset-all", "credential.https://github.com.helper")
    _git("credential.https://github.com.helper", f"!{SELF}")
    print(f"{slug}[bot]")


def cmd_unset_git():
    for k in ("user.name", "user.email", "credential.https://github.com.helper"):
        _git("--unset-all", k)
    wrapper = BIN / "gh"
    if wrapper.exists() and "hermes-github" in wrapper.read_text(errors="replace"):
        wrapper.unlink()


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    try:
        if cmd == "manifest" and len(sys.argv) == 3:
            cmd_manifest(sys.argv[2])
        elif cmd == "status":
            sys.exit(cmd_status())
        elif cmd == "check":
            cmd_check()
        elif cmd == "repos":
            cmd_repos()
        elif cmd == "protect":
            sys.exit(cmd_protect())
        elif cmd == "disconnect":
            cmd_disconnect()
            cmd_unset_git()
        elif cmd == "install-gh":
            cmd_install_gh()
        elif cmd == "setup-git":
            cmd_setup_git()
        elif cmd == "token":
            print(token())
        elif cmd == "get":
            req = dict(l.split("=", 1) for l in sys.stdin.read().splitlines() if "=" in l)
            if req.get("host") == "github.com":
                print(f"username=x-access-token\npassword={token()}")
        elif cmd in ("store", "erase"):
            pass
        else:
            sys.exit(__doc__)
    except urllib.error.HTTPError as e:
        sys.exit(f"ERROR: GitHub returned {e.code}")
HERMES_GITHUB_PY
}

action_github_connect() {
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed yet."
    local id="$EXISTING_CTID" st owner code out slug
    github_ready "$id"
    st="$(github_status "$id")"

    if [[ "$st" == NO_APP* ]]; then
        read -r -p "  Your GitHub username: " owner </dev/tty
        owner="${owner//[^A-Za-z0-9-]/}"
        [[ -n "$owner" ]] || fail "No username given."
        echo ""
        banner "1. Create the app"
        echo ""
        echo "${GH_APP_PAGE}?owner=${owner}&name=${owner}-hermes"
        echo ""
        echo "  Open the link, click Create on GitHub, then Create GitHub App."
        echo "  If the name is taken, change it on GitHub first."
        echo "  The page then shows a code. Copy it."
        echo ""
        read -r -p "  Paste the code here: " code </dev/tty
        code="${code//[^A-Za-z0-9]/}"
        [[ -n "$code" ]] || fail "No code given. Run this option again."
        out="$(hgh "$id" manifest "$code" 2>&1)" || fail "$out"
        slug="${out%% *}"
        ok "App created: ${slug}"
        st="$(github_status "$id")"
    fi

    if [[ "$st" == NOT_INSTALLED* ]]; then
        slug="$(hgh "$id" check 2>/dev/null | sed -n 's/^App: \([^ ]*\).*/\1/p' || true)"
        echo ""
        banner "2. Choose its repositories"
        echo ""
        echo "https://github.com/apps/${slug}/installations/new"
        echo ""
        echo "  Pick Only select repositories and add your public ones. A private repo"
        echo "  on the free plan cannot get the protect-main rule, so leave it out."
        echo ""
        read -r -p "  Press Enter once it is installed: " _ </dev/tty
        st="$(github_status "$id")"
        [[ "$st" == CONNECTED* ]] || fail "Not installed yet ($st). Run this option again after installing."
    fi

    [[ "$st" == CONNECTED* ]] || fail "GitHub: $st"
    hgh "$id" install-gh >>"$LOG_FILE" 2>&1 || fail "Could not install the gh CLI in Hermes. See $LOG_FILE"
    hgh "$id" setup-git >>"$LOG_FILE" 2>&1 || fail "Could not set up git in Hermes. See $LOG_FILE"
    ok "Hermes works on GitHub as ${st#CONNECTED: }"
    info "Next: choose Protect repos so it cannot merge or push to main."
}

action_github_protect() {
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed yet."
    local id="$EXISTING_CTID" st t out line
    github_ready "$id"
    st="$(github_status "$id")"
    [[ "$st" == CONNECTED* ]] || fail "Connect the app first (GitHub: $st)."

    echo "  Adds a 'protect main' rule to every repo the app can reach: changes to main"
    echo "  need a pull request with one approval; you (repo admin) can bypass it."
    echo ""
    echo "  The app has no admin rights, so this needs a short-lived token of yours:"
    echo "    1. https://github.com/settings/personal-access-tokens/new"
    echo "    2. Expiration: 1 day. Repository access: All repositories."
    echo "    3. Permissions: Administration -> Read and write. Generate token."
    echo "  It is used once and never saved."
    echo ""
    read -r -s -p "  Paste the token (hidden): " t </dev/tty; echo ""
    [[ -n "$t" ]] || fail "No token given."
    out="$(printf '%s\n' "$t" | hgh "$id" protect 2>&1 || true)"
    unset t
    while IFS= read -r line; do
        case "$line" in
            "ADDED "*)   ok "Protected now: ${line#ADDED }" ;;
            "ALREADY "*) ok "Already protected: ${line#ALREADY }" ;;
            "PROBLEM "*) warn "${line#PROBLEM }" ;;
            "") ;;
            *)           warn "$line" ;;
        esac
    done <<<"$out"
    info "Delete the token now: https://github.com/settings/personal-access-tokens"
}

action_github_disconnect() {
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed yet."
    local id="$EXISTING_CTID" c slug
    github_ready "$id"
    read -r -p "  Remove the GitHub App from Hermes and your repos? [y/N]: " c </dev/tty
    [[ "$c" =~ ^[Yy]$ ]] || return 0
    slug="$(hgh "$id" disconnect 2>/dev/null || true)"
    ok "GitHub App removed from Hermes."
    [[ -n "$slug" ]] && info "Delete the app itself: https://github.com/settings/apps/${slug}/advanced"
    return 0
}

action_uninstall_silent() {
    if [[ -n "$EXISTING_CTID" ]]; then
        pct stop "$EXISTING_CTID" 2>/dev/null || true
        pct destroy "$EXISTING_CTID" --purge 2>/dev/null || true
        rm -f "/root/.hermes-lxc-${EXISTING_CTID}.pw"
    fi
}

action_uninstall() {
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed."

    # Read the bot name out before the container is destroyed, so we can tell
    # the user exactly which bot to delete afterwards.
    local botname=""
    botname=$(pct exec "$EXISTING_CTID" -- bash -c \
        "grep -m1 '^TELEGRAM_BOT_TOKEN=' ${DATA_DIR}/data/.env 2>/dev/null | cut -d= -f2-" 2>/dev/null || true)
    if [[ -n "$botname" ]] && command -v curl >/dev/null && command -v jq >/dev/null; then
        botname=$(curl -fsS --max-time 10 "https://api.telegram.org/bot${botname}/getMe" 2>/dev/null \
            | jq -r '.result.username // empty' 2>/dev/null || true)
    else
        botname=""
    fi

    local ghb_repo
    ghb_repo=$(ghb_conf_get "$EXISTING_CTID" HERMES_BACKUP_REPO)
    ghb_repo="${ghb_repo#git@github.com:}"; ghb_repo="${ghb_repo%.git}"

    local sb; sb="$(sandbox_vmid)"
    if [[ -n "$sb" ]]; then
        warn "Hermes has a sandbox VM ($sb). It is useless without Hermes."
        local c=""
        read -rp "  Remove the sandbox first? [Y/n]: " c </dev/tty || c="n"
        [[ "$c" =~ ^[Nn] ]] || run_sandbox uninstall || warn "Sandbox not removed. Remove it later: run this again and choose Browser sandbox, then Uninstall."
    fi
    echo "  This permanently deletes container $EXISTING_CTID and everything inside:"
    echo "  memory, skills, sessions, scheduled jobs and saved API keys."
    echo ""
    local c
    read -p "  Type 'yes' to confirm: " c </dev/tty
    [[ "$c" == "yes" ]] || { info "Cancelled."; exit 0; }

    action_uninstall_silent
    ok "Container removed."

    # Backups contain the .env file, so they hold API keys in plain text.
    local backups
    backups=$(find /root -maxdepth 1 -name 'hermes-backup-*.tar.gz' 2>/dev/null | sort || true)
    if [[ -n "$backups" ]]; then
        echo ""
        warn "Backup files were found. These contain your API keys in plain text:"
        echo "$backups" | sed 's/^/    /'
        echo ""
        echo "  Keep them only if you plan to restore Hermes later."
        read -p "  Delete these backups? [y/N]: " c </dev/tty
        if [[ "$c" =~ ^[Yy]$ ]]; then
            echo "$backups" | xargs -r rm -f
            ok "Backups deleted."
        else
            warn "Backups kept. Store them somewhere safe or delete them yourself."
        fi
    fi

    local logs
    logs=$(find /var/log -maxdepth 1 -name 'hermes-install-*.log' 2>/dev/null || true)
    if [[ -n "$logs" ]]; then
        echo ""
        read -p "  Delete installer log files too? [y/N]: " c </dev/tty
        if [[ "$c" =~ ^[Yy]$ ]]; then
            # Keep today's log: this script is still writing to it.
            echo "$logs" | grep -v -F "$LOG_FILE" | xargs -r rm -f
            ok "Old logs deleted."
        fi
    fi

    EXISTING_CTID=""
    echo ""
    hr
    ok "Hermes fully removed."
    hr
    echo ""
    echo "  One last step, on your phone:"
    if [[ -n "$botname" ]]; then
        echo "    Open Telegram, message @BotFather, send /deletebot"
        echo "    and choose @${botname}."
    else
        echo "    Open Telegram, message @BotFather, send /deletebot"
        echo "    and choose the bot you created for Hermes."
    fi
    echo ""
    echo "  Until you do, that bot token stays valid."
    echo ""
    echo "  Also consider revoking the API key you used, at your"
    echo "  provider's website."
    if [[ -n "$ghb_repo" ]]; then
        echo ""
        echo "  GitHub backup: delete the 'hermes-backup' (or older 'backup-hermes') key at"
        echo "    https://github.com/${ghb_repo}/settings/keys"
    fi
    echo ""
}

action_dashboard() {
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed yet. Choose Install."
    setup_dashboard
    write_dashboard_env "$EXISTING_CTID"
    pct exec "$EXISTING_CTID" -- bash -c "cd ${DATA_DIR} && docker compose up -d" >/dev/null || fail "Restart failed."
    sleep 10
    if [[ -n "$DASH_ENABLE" ]]; then
        local ip; ip="$(ct_ip "$EXISTING_CTID")"
        ok "Dashboard is on: http://${ip:-<container-ip>}:${DASH_PORT}  (user ${DASH_USER})"
        echo "  Home network only. Do NOT expose this through Cloudflare."
    else
        ok "Dashboard is off."
    fi
}

# Status: one check per line (status only), a count, then "To fix:" steps.
ST_PASS=0; ST_WARN=0; ST_FAIL=0; ST_FIX=()
st_ok()   { ok "$1"; ST_PASS=$((ST_PASS + 1)); }
st_warn() { warn "$1"; ST_WARN=$((ST_WARN + 1)); [[ -z "${2:-}" ]] || ST_FIX+=("$2"); }
st_fail() { printf '%s[FAIL]%s %s\n' "$_CE" "$_C0" "$1"; ST_FAIL=$((ST_FAIL + 1)); [[ -z "${2:-}" ]] || ST_FIX+=("$2"); }

# Prints "provider<TAB>model<TAB>base_url" from config.yaml; base_url comes from providers.<provider> when model: has none.
cfg_model() {
    pct exec "$1" -- awk '
        /^[^[:space:]#]/ { t = $1; s = "" }
        t == "model:" && $1 == "provider:" { p = $2 }
        t == "model:" && $1 == "default:"  { d = $2 }
        t == "model:" && $1 == "base_url:" { b = $2 }
        t == "providers:" && /^  [^[:space:]#]/ { s = $1; sub(/:$/, "", s) }
        t == "providers:" && s != "" && $1 == "base_url:" { pb[s] = $2 }
        END { gsub(/["\047]/, "", p); gsub(/["\047]/, "", d)
              if (b == "" && (p in pb)) b = pb[p]
              gsub(/["\047]/, "", b); print p "\t" d "\t" b }' \
        "${DATA_DIR}/data/config.yaml" 2>/dev/null || true
}

provider_name() {
    case "${1,,}" in
        anthropic) echo "Anthropic" ;; openrouter) echo "OpenRouter" ;; openai|openai-api) echo "OpenAI" ;;
        nous) echo "Nous" ;; gemini|google) echo "Google" ;; xai) echo "xAI" ;; *) echo "$1" ;;
    esac
}

# Hermes doctor as "section<TAB>v|x<TAB>text" lines (v = passed, x = failed).
doctor_lines() {
    hx "$1" doctor 2>&1 | sed 's/\x1b\[[0-9;]*m//g; s/\r//g; s/[[:space:]]*$//' | awk '
        /◆/ { s = $0; sub(/^.*◆[[:space:]]*/, "", s); sec = s; next }
        /✗/ { t = $0; sub(/^.*✗[[:space:]]*/, "", t); print sec "\tx\t" t; next }
        /✓/ { t = $0; sub(/^.*✓[[:space:]]*/, "", t); print sec "\tv\t" t }' || true
}

action_status() {
    [[ -z "$EXISTING_CTID" ]] && { info "Hermes is not installed."; return; }
    local id="$EXISTING_CTID" ip up doc line prov model base host pname fb fbname api mark text n f
    local -A apis=()
    ST_PASS=0; ST_WARN=0; ST_FAIL=0; ST_FIX=()
    banner "Hermes Status"
    ip="$(ct_ip "$id")"

    if [[ "$(pct status "$id" 2>/dev/null)" != "status: running" ]]; then
        st_fail "Container stopped (CT ${id})" "Container: start it with: pct start ${id}"
        status_summary; return
    fi
    st_ok "Container running (CT ${id}${ip:+, ${ip}})"

    up="$(pct exec "$id" -- docker ps --filter name=hermes --format '{{.Status}}' 2>/dev/null | head -n 1 || true)"
    if [[ "$up" == Up* ]]; then st_ok "Hermes running (${up/Up /up })"
    else st_fail "Hermes not running" "Hermes: choose Logs to see why, then Update to restart it."; status_summary; return; fi

    [[ -n "${FORCE_COLOR:-}" ]] && printf '  Checking (about 20 seconds)...\r'
    doc="$(doctor_lines "$id")"
    [[ -n "${FORCE_COLOR:-}" ]] && printf '\033[2K'
    while IFS=$'\t' read -r _ mark text; do
        api="${text%% API*}"; apis["${api,,}"]="$mark|$text"
    done < <(grep -P '^API Connectivity\t' <<<"$doc" | grep -v 'IPv6' || true)

    if ! pct exec "$id" -- grep -q '^TELEGRAM_BOT_TOKEN=.' "${DATA_DIR}/data/.env" 2>/dev/null; then
        st_warn "Telegram not set up" "Telegram: choose Telegram to connect your bot."
    elif ! pct exec "$id" -- grep -q '^TELEGRAM_ALLOWED_USERS=.' "${DATA_DIR}/data/.env" 2>/dev/null; then
        st_warn "Telegram not paired" "Telegram: choose Telegram to finish pairing."
    elif [[ "$(hx "$id" gateway status 2>&1 || true)" == *"ateway is running"* ]]; then
        st_ok "Telegram connected"
    else
        st_fail "Telegram gateway not running" "Telegram: choose Logs to see why, then Update to restart Hermes."
    fi

    IFS=$'\t' read -r prov model base <<<"$(cfg_model "$id")"
    fb="$(backup_model_get "$id")"
    if [[ -n "$base" ]]; then
        if curl -fsS --max-time 5 "${base%/v1}/health" >/dev/null 2>&1; then
            host="${base#*://}"; st_ok "Main model answers (${model}, local at ${host%%[:/]*})"
        elif [[ -n "$fb" ]]; then
            st_warn "Main model not answering (${model}, local); replies use the fallback" \
                "Main model: resume it in setup-llama.sh on the GPU VM, or repair it in Models > Local model."
        else
            st_fail "Main model not answering (${model}, local)" \
                "Main model: resume it in setup-llama.sh on the GPU VM, or repair it in Models > Local model."
        fi
    else
        pname="$(provider_name "$prov")"
        line="${apis[${pname,,}]:-}"
        if [[ "$line" == v\|* ]]; then st_ok "Main model reachable (${model:-?} via ${pname})"
        elif [[ "$line" == x\|* ]]; then
            st_fail "Main model: ${pname} API key rejected" "${pname} API key: replace it in Models > Main model."
        else st_ok "Main model set (${model:-?} via ${pname:-?})"; fi
        [[ -n "$pname" ]] && unset "apis[${pname,,}]"
    fi

    if [[ -n "$fb" ]]; then
        fbname="${fb##*(}"; fbname="$(provider_name "${fbname%)}")"
        line="${apis[${fbname,,}]:-}"
        if [[ "$line" == x\|* ]]; then
            st_fail "Fallback model: ${fbname} API key rejected" "Fallback model: replace the key in Models > Fallback model."
        else st_ok "Fallback model reachable (${fb% (*} via ${fbname})"; fi
        unset "apis[${fbname,,}]"
    elif [[ -n "$base" ]]; then
        st_warn "No fallback model" "Fallback model: add one in Models > Fallback model, so replies work while the local model is off."
    fi

    for api in "${!apis[@]}"; do
        line="${apis[$api]}"; [[ "$line" == x\|* ]] || continue
        text="${line#x|}"; pname="${text%% API*}"
        st_fail "${pname} API key rejected" \
            "${pname} API key: replace it in Models > Main model"$'\n'"(skip if you no longer use ${pname} directly)."
    done

    line="$(google_status "$id")"
    if [[ "$line" == AUTHENTICATED* ]]; then st_ok "Google connected (Gmail, Calendar)"
    elif pct exec "$id" -- test -f "${DATA_DIR}/data/google_client_secret.json" 2>/dev/null; then
        st_fail "Google sign-in expired" "Google: sign in again in Gmail & Calendar > Connect account."
    fi

    local jobs=0 bad=()
    while IFS=$'\t' read -r n f; do
        jobs=$((jobs + 1))
        [[ -z "$f" || "${f,,}" == ok* || "${f,,}" == never* ]] || bad+=("$n")
    done < <(hx "$id" cron list 2>/dev/null | awk '
        /Name:/     { sub(/^.*Name: */, ""); name = $0 }
        /Last run:/ { sub(/^.*Last run: */, ""); split($0, a, "  "); print name "\t" a[2] }' || true)
    if (( ${#bad[@]} )); then
        st_warn "Scheduled jobs: ${jobs}, ${#bad[@]} failed (${bad[*]})" "Scheduled jobs: choose Logs to see why they failed."
    elif (( jobs )); then st_ok "Scheduled jobs: ${jobs}, last runs OK"; fi

    local size cfgbad
    size="$(pct exec "$id" -- du -sh "${DATA_DIR}/data" 2>/dev/null | awk '{print $1}' || true)"
    cfgbad="$(grep -P '^(Python Environment|Required Packages|Configuration Files|Directory Structure)\tx\t' <<<"$doc" | cut -f3 | head -n 1 || true)"
    if [[ -n "$cfgbad" ]]; then
        st_fail "Config, memory or sessions: ${cfgbad}" "Config: see Full health report; Update often repairs it."
    else st_ok "Config, memory and sessions OK${size:+ (${size}B)}"; fi

    if pct exec "$id" -- test -f "$GHB_CRON" 2>/dev/null; then
        line="$(pct exec "$id" -- tail -n 1 "$GHB_LOG" 2>/dev/null || true)"
        if [[ "${line,,}" == *fail* || "${line,,}" == *error* ]]; then
            st_warn "Nightly backup failing" "Backup: check it in Backups > Nightly to GitHub."
        else st_ok "Nightly backup to GitHub${line:+ (last: ${line:0:40})}"; fi
    else
        st_warn "No backup" "Backup: turn one on in Backups > Nightly to GitHub."
    fi

    local dash="off" sb
    pct exec "$id" -- grep -q '^HERMES_DASHBOARD=1' "${DATA_DIR}/dashboard.env" 2>/dev/null \
        && dash="http://${ip:-<container-ip>}:${DASH_PORT}"
    sb="$(sandbox_vmid)"
    info "Dashboard ${dash} · Sandbox ${sb:+VM }${sb:-none}"
    status_summary

    menu "Full health report" "Back"
    case "$CHOICE" in
        "Full health report") hx "$id" doctor 2>&1 | sed 's/^/  /' || true ;;
        Back)                 main_menu ;;
    esac
}

status_summary() {
    local parts=() i=1 fx
    (( ST_PASS )) && parts+=("${ST_PASS} passed")
    local pl=""; (( ST_WARN > 1 )) && pl="s"
    (( ST_WARN )) && parts+=("${ST_WARN} warning${pl}")
    (( ST_FAIL )) && parts+=("${ST_FAIL} failed")
    echo ""
    local IFS=','; echo "  ${parts[*]}" | sed 's/,/, /g'
    (( ${#ST_FIX[@]} )) || return 0
    echo ""
    echo "  To fix:"
    for fx in "${ST_FIX[@]}"; do
        printf '    %d. %s\n' "$i" "${fx%%$'\n'*}"
        [[ "$fx" == *$'\n'* ]] && printf '       %s\n' "${fx#*$'\n'}"
        i=$((i + 1))
    done
}

action_consent_pages() {
    # Google requires an external OAuth app in "production" to publish a home
    # page, privacy policy and terms of service on a domain you own. These are
    # static pages; they contain no user data. Served from the Hermes LXC and
    # exposed through an existing Cloudflare Tunnel route.
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed yet. Choose Install."

    banner "OAuth consent pages"
    echo ""
    echo "  Publishing your Google Cloud OAuth app stops refresh tokens from"
    echo "  expiring every 7 days. Google requires three public pages first."
    echo "  This serves them from Hermes on port ${PAGES_PORT}."
    echo ""
    menu "Install|or update the pages" "Remove|the pages" "Back"
    case "$CHOICE" in
        Back)    return 0 ;;
        Install) ;;
        Remove)
            pct exec "$EXISTING_CTID" -- bash -c "
                systemctl disable --now hermes-pages >/dev/null 2>&1 || true
                rm -f /etc/systemd/system/hermes-pages.service
                rm -rf ${PAGES_DIR}
                systemctl daemon-reload >/dev/null 2>&1 || true" || true
            ok "Consent pages removed. Delete the Cloudflare route manually if unused."
            return ;;
    esac

    local host owner email law
    read -p "  Public hostname (e.g. hermes.example.com): " host </dev/tty
    host="${host//[[:space:]]/}"
    [[ -n "$host" ]] || fail "A hostname is required."
    read -p "  Owner name shown on the pages: " owner </dev/tty
    owner="${owner:-the owner}"
    read -p "  Contact email: " email </dev/tty
    email="${email//[[:space:]]/}"
    [[ -n "$email" ]] || fail "A contact email is required."
    read -p "  Governing law / country [Singapore]: " law </dev/tty
    law="${law:-Singapore}"

    local today; today="$(date +'%-d %B %Y')"

    info "Writing pages into the container..."
    pct exec "$EXISTING_CTID" -- bash -s <<EOSH || fail "Could not write the consent pages."
set -e
command -v python3 >/dev/null 2>&1 || {
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq >/dev/null 2>&1
    apt-get install -y -qq python3 >/dev/null 2>&1
}
mkdir -p ${PAGES_DIR}

cat > ${PAGES_DIR}/index.html <<'HTML'
<!doctype html><meta charset=utf-8><title>Personal Assistant</title>
<meta name=viewport content="width=device-width,initial-scale=1">
<style>body{max-width:680px;margin:40px auto;padding:0 16px;font:16px/1.6 system-ui,sans-serif;color:#222}</style>
<h1>Personal Assistant</h1>
<p>A private, single-user automation tool operated by ${owner}. It connects only to its owner's own Google account &mdash; Gmail, Calendar and Drive &mdash; to organise mail, events and files.</p>
<p>There is no sign-up, no hosted service and no other user. The application runs on hardware controlled by its owner.</p>
<p>Use of information received from Google APIs adheres to the <a href="https://developers.google.com/terms/api-services-user-data-policy">Google API Services User Data Policy</a>, including the Limited Use requirements.</p>
<p>Contact: ${email}</p>
<p><a href="/privacy.html">Privacy Policy</a> &middot; <a href="/terms.html">Terms of Service</a></p>
HTML

cat > ${PAGES_DIR}/privacy.html <<'HTML'
<!doctype html><meta charset=utf-8><title>Privacy Policy</title>
<meta name=viewport content="width=device-width,initial-scale=1">
<style>body{max-width:680px;margin:40px auto;padding:0 16px;font:16px/1.6 system-ui,sans-serif;color:#222}</style>
<h1>Privacy Policy</h1>
<p>Last updated: ${today}</p>
<p>Personal Assistant is operated by ${owner} (${email}) and has exactly one user: its owner. It does not accept registrations.</p>
<h2>Data accessed</h2>
<p>With the owner's explicit Google authorisation, the application may access, in the owner's own account: Gmail messages, labels and settings; Calendar events and availability; Drive files it creates or the owner opens with it; and the account email address.</p>
<h2>How it is used</h2>
<p>Solely to carry out tasks the owner requests, when he requests them. Never for advertising, profiling or resale.</p>
<h2>Storage</h2>
<p>Data is processed in memory and retained only as needed to complete a task. OAuth tokens are stored on the owner's own machine, readable only by his system account. No copy of Google user data is held on any third-party server operated by this application.</p>
<h2>Sharing</h2>
<p>Google user data is never sold, rented or shared. Where an external API is used to process a request, only the minimum content required is sent, and such providers may not use it to train models.</p>
<h2>Limited Use</h2>
<p>This application's use and transfer of information received from Google APIs to any other app adheres to the <a href="https://developers.google.com/terms/api-services-user-data-policy">Google API Services User Data Policy</a>, including the Limited Use requirements.</p>
<h2>Security and revocation</h2>
<p>Access requires the owner's Google credentials and the application's own client secret. Authorisation can be revoked at any time at <a href="https://myaccount.google.com/permissions">myaccount.google.com/permissions</a>, which immediately ends all access.</p>
<h2>Deletion</h2>
<p>Revoking access, or deleting the local token file, removes any further ability to read data. Locally cached data is deleted by removing it from the owner's machine.</p>
<h2>Contact</h2>
<p>${email}</p>
<p><a href="/">Home</a> &middot; <a href="/terms.html">Terms of Service</a></p>
HTML

cat > ${PAGES_DIR}/terms.html <<'HTML'
<!doctype html><meta charset=utf-8><title>Terms of Service</title>
<meta name=viewport content="width=device-width,initial-scale=1">
<style>body{max-width:680px;margin:40px auto;padding:0 16px;font:16px/1.6 system-ui,sans-serif;color:#222}</style>
<h1>Terms of Service</h1>
<p>Last updated: ${today}</p>
<p>Personal Assistant is a private application operated by ${owner} for his own use. It is not a commercial product and is not offered to the public.</p>
<h2>Permitted use</h2>
<p>Only the owner may authorise or operate the application. Any other access is unauthorised.</p>
<h2>Google services</h2>
<p>The application accesses Google services using the owner's own authorisation and complies with the Google API Services User Data Policy. Data handling is described in the <a href="/privacy.html">Privacy Policy</a>.</p>
<h2>No warranty</h2>
<p>Provided "as is", without warranty of any kind. It may be modified or discontinued at any time.</p>
<h2>Liability</h2>
<p>To the maximum extent permitted by law, the operator is not liable for any loss or damage arising from use of the application.</p>
<h2>Termination</h2>
<p>Authorisation may be revoked at any time at <a href="https://myaccount.google.com/permissions">myaccount.google.com/permissions</a>.</p>
<h2>Governing law</h2>
<p>These terms are governed by the laws of ${law}.</p>
<h2>Contact</h2>
<p>${email}</p>
<p><a href="/">Home</a> &middot; <a href="/privacy.html">Privacy Policy</a></p>
HTML

cat > /etc/systemd/system/hermes-pages.service <<'UNIT'
[Unit]
Description=Hermes OAuth consent pages
After=network-online.target

[Service]
ExecStart=/usr/bin/python3 -m http.server ${PAGES_PORT} --bind 0.0.0.0 --directory ${PAGES_DIR}
Restart=always

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable --now hermes-pages >/dev/null 2>&1
EOSH

    sleep 2
    local ip; ip="$(ct_ip "$EXISTING_CTID")"
    if pct exec "$EXISTING_CTID" -- systemctl is-active --quiet hermes-pages; then
        ok "Pages are being served on port ${PAGES_PORT}."
    else
        warn "The page server did not start. Check: pct exec $EXISTING_CTID -- journalctl -u hermes-pages -n 30"
    fi

    echo ""
    banner "Next steps (done in a browser)"
    echo ""
    echo "  1. Cloudflare Tunnel route  ->  http://${ip:-<container-ip>}:${PAGES_PORT}"
    echo "     published as:            https://${host}"
    echo ""
    echo "  2. Verify the domain in Google Search Console (DNS TXT record)."
    echo ""
    echo "  3. Google Cloud -> Google Auth Platform -> Branding:"
    echo "       Home page       https://${host}/"
    echo "       Privacy policy  https://${host}/privacy.html"
    echo "       Terms           https://${host}/terms.html"
    echo "       Authorised domain: the root domain of ${host}"
    echo ""
    echo "  4. Audience -> Publish app, then reconnect Google (choose Gmail & Calendar > Connect account)."
    echo ""
    echo "  Note: the container uses DHCP, so if its IP changes you must"
    echo "  update the Cloudflare route."
    echo ""
}


# --- Local LLM ---------------------------------------------------------------
llm_val() { { grep "^$1=" <<<"$LLM_DATA" || true; } | cut -d= -f2- | tr -d "'"; }

# Runs a command in VM $1 through the QEMU guest agent: prints its output, returns its
# exit code (125 when the agent does not answer).
vm_exec() {
    local id="$1" j; shift
    j=$(qm guest exec "$id" --timeout 120 -- "$@" 2>/dev/null) || return 125
    jq -j '."out-data" // ""' <<<"$j"
    return "$(jq -r '.exitcode // 1' <<<"$j")"
}
vm_name() { qm config "$1" 2>/dev/null | awk '/^name:/ {print $2}'; }
vm_agent_up() { qm guest cmd "$1" ping >/dev/null 2>&1; }

llm_wait_agent() { # llm_wait_agent vmid seconds
    local id="$1" t=0
    info "Waiting for VM $id to answer..."
    until vm_agent_up "$id"; do
        sleep 5; t=$((t + 5))
        (( t >= $2 )) && return 1
    done
    ok "VM $id is up."
}

# Sets LLM_VM to the VM with a GPU passed through (asks when there are several).
llm_pick_vm() {
    local id vms=() opts=()
    while read -r id; do
        [[ -n "$id" ]] && qm config "$id" 2>/dev/null | grep -q '^hostpci' && vms+=("$id")
    done < <(qm list 2>/dev/null | awk 'NR>1 {print $1}')
    if (( ${#vms[@]} == 0 )); then
        warn "No VM has a GPU passed through, so there is nowhere to run a local LLM."
        echo "       Create one with setup-vm.sh (choose Create VM), install Ubuntu in it, then run this again and choose Models > Local model."
        return 1
    fi
    if (( ${#vms[@]} == 1 )); then LLM_VM="${vms[0]}"; return 0; fi
    for id in "${vms[@]}"; do opts+=("VM $id|$(vm_name "$id")"); done
    info "Which VM runs the local LLM?"
    menu "${opts[@]}" "Back"
    case "$CHOICE" in
        Back) return 1 ;;
        *)    LLM_VM="${CHOICE#VM }" ;;
    esac
}

# Starts VM $1 if needed and makes sure this host can run commands in it.
llm_vm_ready() {
    local id="$1" c
    if ! qm config "$id" 2>/dev/null | grep -qE '^agent:.*(^|[ ,:])(1|enabled=1)'; then
        warn "VM $id has the QEMU guest agent turned off, so this host cannot run commands in it."
        read -rp "  Turn it on? VM $id restarts. [Y/n]: " c </dev/tty || c="n"
        [[ "$c" =~ ^[Nn] ]] && return 1
        qm set "$id" --agent enabled=1 >/dev/null || { warn "Could not turn on the guest agent."; return 1; }
        if qm status "$id" 2>/dev/null | grep -q running; then
            qm reboot "$id" --timeout 300 >/dev/null 2>&1 || { warn "Could not restart VM $id. Restart it, then run this again."; return 1; }
        fi
    fi
    if ! qm status "$id" 2>/dev/null | grep -q running; then
        read -rp "  VM $id ($(vm_name "$id")) is stopped. Start it? [Y/n]: " c </dev/tty || c="n"
        [[ "$c" =~ ^[Nn] ]] && return 1
        qm start "$id" >/dev/null || { warn "VM $id did not start. Check it in the Proxmox UI."; return 1; }
    fi
    vm_agent_up "$id" && return 0
    if ! llm_wait_agent "$id" 180; then
        warn "VM $id does not answer this host (its guest agent is not installed or not running)."
        echo "       In the Proxmox UI open VM $id > Console, log in and run:"
        echo "         sudo apt install -y qemu-guest-agent && sudo systemctl start qemu-guest-agent"
        echo "       Then run this again and choose Models > Local model."
        return 3
    fi
}

# Runs setup-llama.sh install -y inside the VM as a systemd unit, so it survives this
# shell; a run already in progress is followed instead of started again.
# shellcheck disable=SC2016  # expanded inside the VM
LLM_RUNNER='#!/bin/bash
exec >>/var/log/hermes-llama.log 2>&1
rc=0
src=$(wget -qLO- "$1?$(date +%s)") && [ -n "$src" ] || { echo "[FAIL] Could not download setup-llama.sh. Is the VM online?"; rc=1; }
[ "$rc" = 0 ] && { bash -c "$src" setup-llama ${LLM_ARGS:-install} -y || rc=$?; }
echo "$rc" > /var/lib/hermes-llama/rc'
# shellcheck disable=SC2016
LLM_LAUNCH='systemctl is-active -q hermes-llama && exit 0
mkdir -p /var/lib/hermes-llama && printf "%s\n" "$1" > /var/lib/hermes-llama/run.sh || exit 1
rm -f /var/lib/hermes-llama/rc; : > /var/log/hermes-llama.log
u=$(id -nu 1000 2>/dev/null || true)
systemd-run --unit=hermes-llama --collect --quiet -E HOME=/root -E LLM_CALLER=hermes \
    ${3:+-E FORCE_COLOR=1} ${4:+-E LLM_PRESET=$4} ${5:+-E "LLM_ARGS=$5"} ${u:+-E SUDO_USER=$u} bash /var/lib/hermes-llama/run.sh "$2"'
# Prints the log lines after line $1, then "@@hermes <lines> <download %> <rc> <state>".
# shellcheck disable=SC2016
LLM_POLL='L=/var/log/hermes-llama.log
t=$(wc -l < "$L" 2>/dev/null || echo 0)
[ "$t" -gt "$1" ] && sed -n "$(($1 + 1)),${t}p" "$L" | sed "s/.*\r//"
p=""; [ -n "$(tail -c1 "$L" 2>/dev/null)" ] && p=$(tail -c 200 "$L" | tr "\r" "\n" | tail -n1 | grep -o "[0-9.]*%" | tail -n1)
rc=$(cat /var/lib/hermes-llama/rc 2>/dev/null || true)
echo "@@hermes $t ${p:--} ${rc:--} $(systemctl is-active hermes-llama 2>/dev/null || true)"'

# Shows the install log as it grows; sets LLM_RC to setup-llama.sh's exit code.
llm_follow() {
    local id="$1" n=0 out line meta t p rc st last="" lastt=0 miss=0 final=0
    LLM_RC=1
    while true; do
        if ! out=$(vm_exec "$id" bash -c "$LLM_POLL" _ "$n"); then
            miss=$((miss + 1))
            (( miss > 60 )) && { warn "Lost contact with VM $id. Run this again and choose Models > Local model to follow the install."; return 1; }
            sleep 5; continue
        fi
        miss=0; meta=""
        while IFS= read -r line; do
            if [[ "$line" == "@@hermes "* ]]; then meta="$line"; else printf '%s\n' "$line"; fi
        done <<<"$out"
        [[ -z "$meta" ]] && { sleep 5; continue; }
        read -r _ t p rc st <<<"$meta"
        [[ "$t" =~ ^[0-9]+$ ]] && n="$t"
        if [[ "$p" != "-" && -n "$p" && "$p" != "$last" ]] && { [[ -z "$last" ]] || (( SECONDS - lastt >= 30 )); }; then
            info "Downloading the model: $p"; last="$p"; lastt=$SECONDS
        fi
        if [[ -n "$rc" && "$rc" != "-" ]]; then
            (( final )) && { LLM_RC="$rc"; return 0; }
            final=1; continue
        fi
        if [[ "$st" != "active" && "$st" != "activating" ]]; then
            (( final )) && { warn "The install in VM $id stopped without finishing. Run this again and choose Models > Local model."; return 1; }
            final=1; continue
        fi
        sleep 5
    done
}

llm_install() { llm_run "$1" install && ok "Local model installed in VM $1."; }

# Runs a setup-llama.sh command in the VM in the background and follows it; restarts the VM when it asks.
llm_run() {
    local id="$1" args="$2" boots=0
    while true; do
        vm_exec "$id" bash -c "$LLM_LAUNCH" _ "$LLM_RUNNER" "$LLAMA_URL" "${FORCE_COLOR:-}" "${LLM_PRESET:-}" "$args" >/dev/null \
            || { warn "Could not start setup-llama.sh in VM $id."; return 1; }
        llm_follow "$id" || return 1
        case "$LLM_RC" in
            0)  return 0 ;;
            10) boots=$((boots + 1))
                (( boots > 2 )) && { warn "VM $id still needs a reboot after two restarts. Check the NVIDIA driver in the VM."; return 1; }
                info "Restarting VM $id to load the NVIDIA driver..."
                qm reboot "$id" --timeout 300 >/dev/null 2>&1 \
                    || { warn "Could not restart VM $id. Restart it, then run this again and choose Models > Local model."; return 1; }
                sleep 10
                llm_wait_agent "$id" 300 || { warn "VM $id did not come back. Check it in the Proxmox UI."; return 1; } ;;
            *)  warn "The local LLM install stopped (exit $LLM_RC); the messages above say why."
                echo "       Run this again and choose Models > Local model; finished steps are skipped."
                return 1 ;;
        esac
    done
}

# Sets LLM_DATA from the GPU VM, installing the local LLM there first when it is missing.
# Reads the local LLM settings from the VM, installing it first if needed.
# Returns 3 when the VM cannot be reached, 1 when stopped.
llm_from_vm() {
    local id c rc=0
    llm_pick_vm || return 1
    id="$LLM_VM"
    llm_vm_ready "$id" || rc=$?
    (( rc )) && return "$rc"
    if ! vm_exec "$id" test -f /etc/llama/env -a -f /etc/systemd/system/llama.service; then
        if ! vm_exec "$id" systemctl is-active -q hermes-llama; then
            info "No local LLM in VM $id ($(vm_name "$id")) yet."
            echo "       It runs on the VM's GPU: 20-40 min, about 22 GB download."
            read -rp "  Install it now? [Y/n]: " c </dev/tty || c="n"
            [[ "$c" =~ ^[Nn] ]] && return 1
            llm_choose_model || return 1
        fi
        llm_install "$id" || return 1
    fi
    LLM_DATA="$(vm_exec "$id" cat /etc/llama/env)" || { warn "Could not read the local LLM settings from VM $id."; return 3; }
}

# Asks which model to install; sets LLM_PRESET. The list comes from setup-llama.sh.
llm_choose_model() {
    local src list name label rec reclabel opts=() c
    LLM_PRESET=""
    src="$(curl -fsSL --max-time 30 "${LLAMA_URL}?$(date +%s)" 2>/dev/null)" || return 0
    list="$(bash -c "$src" setup-llama presets 2>/dev/null || true)"
    [[ -n "$list" ]] || return 0
    IFS='|' read -r rec reclabel <<<"$(head -n 1 <<<"$list")"
    read -rp "  Recommended model: ${reclabel}. Use it? [Y/n]: " c </dev/tty || c="y"
    if [[ ! "$c" =~ ^[Nn] ]]; then LLM_PRESET="$rec"; return 0; fi
    while IFS='|' read -r name label; do [[ -n "$name" ]] && opts+=("${name}|${label}"); done <<<"$list"
    info "Models that run well on this setup:"
    echo "       Others (any GGUF file): after the install, run setup-llama.sh in the VM and choose Model."
    menu "${opts[@]}" "Back"
    case "$CHOICE" in
        Back) return 1 ;;
        *)    LLM_PRESET="$CHOICE" ;;
    esac
    if [[ "$LLM_PRESET" == Uncensored ]]; then
        warn "Uncensored is a community version: it refuses less and may call tools less reliably."
        echo "       Hermes can run commands, so text it reads (web pages, email) has more sway over it."
    fi
    ok "Model: ${LLM_PRESET}."
}


# Deletes the named keys from the top-level model: block of config.yaml.
cfg_model_unset() {
    local ctid="$1" f="${DATA_DIR}/data/config.yaml" out; shift
    out="$(pct exec "$ctid" -- awk -v keys="$*" '
        BEGIN { n = split(keys, k, " "); for (i = 1; i <= n; i++) del[k[i] ":"] = 1 }
        /^[^[:space:]#]/ { m = ($1 == "model:") }
        m && ($1 in del) { next }
        { print }' "$f" 2>/dev/null)" || return 0
    [[ -n "$out" ]] || return 0
    printf '%s\n' "$out" | pct exec "$ctid" -- bash -c 'cat > "$1"' _ "$f"
}

# True when config.yaml has providers.<id> with a base_url.
cfg_has_provider() {
    pct exec "$1" -- awk -v id="$2" '
        /^[^[:space:]#]/ { t = $1; s = "" }
        t == "providers:" && /^  [^[:space:]#]/ { s = $1; sub(/:$/, "", s) }
        t == "providers:" && s == id && $1 == "base_url:" && $2 != "" { found = 1 }
        END { exit !found }' "${DATA_DIR}/data/config.yaml" 2>/dev/null
}

# Cloud routes Hermes has a key for, as "provider|Label|model", best fallback first.
saved_cloud_routes() {
    local names
    names="$(pct exec "$1" -- sed -nE 's/^([A-Z_]+)=.+/\1/p' "${DATA_DIR}/data/.env" 2>/dev/null || true)"
    if grep -qx ANTHROPIC_API_KEY <<<"$names"; then echo "anthropic|Anthropic|${LLM_SONNET}"; fi
    if grep -qx OPENAI_API_KEY <<<"$names"; then echo "openai-api|OpenAI|${OPENAI_MODEL}"; fi
    if grep -qx OPENROUTER_API_KEY <<<"$names"; then echo "openrouter|OpenRouter|${BACKUP_MODEL}"; fi
    if grep -qxE 'GEMINI_API_KEY|GOOGLE_API_KEY' <<<"$names"; then echo "gemini|Google|${GEMINI_MODEL}"; fi
    return 0
}

# Offers a fallback for the local model: Claude Sonnet, else the cloud model used before, else another saved key.
local_fallback() {
    local ctid="$1" pid="$2" pp pm pb routes route="" p label m c
    [[ -n "$(backup_model_get "$ctid")" ]] && return 0
    IFS=$'\t' read -r pp pm pb <<<"$3"
    routes="$(saved_cloud_routes "$ctid")"
    route="$(grep '^anthropic|' <<<"$routes" || true)"
    # The model Hermes ran before this step, if it was a cloud provider (no base_url).
    if [[ -z "$route" && -n "$pp" && -n "$pm" && -z "$pb" && "$pp" != "$pid" && "$pp" != custom ]]; then
        route="${pp}|$(provider_name "$pp")|${pm}"
    fi
    [[ -n "$route" ]] || route="$(head -n 1 <<<"$routes")"
    if [[ -z "$route" ]]; then
        warn "No safety net if the VM is down: choose Models > Fallback model to add one."
        return 0
    fi
    IFS='|' read -r p label m <<<"$route"
    read -rp "  If the local model is down, answer with ${m} (${label})? [Y/n]: " c </dev/tty || c="y"
    if [[ "$c" =~ ^[Nn] ]]; then
        info "No fallback set. Add one later: choose Models > Fallback model."
        return 0
    fi
    backup_model_set "$ctid" "$p" "$m" || { warn "Could not set the fallback model."; return 0; }
    ok "Safety net: if the VM is down, the turn goes to ${m} (${label}) instead of failing."
}

# Deletes <top>.<key> (a two-space-indented block) from config.yaml.
cfg_drop_entry() {
    local ctid="$1" f="${DATA_DIR}/data/config.yaml" out
    # A section left empty is removed too, so it never becomes null.
    out="$(pct exec "$ctid" -- awk -v top="$2:" -v key="$3:" '
        /^[^[:space:]#]/ { if (hold != "") hold = ""; t = $1; d = 0; if (t == top) { hold = $0; next } }
        t == top && /^  [^[:space:]#]/ { d = ($1 == key) }
        d { next }
        t == top && hold != "" && /^[[:space:]]/ { print hold; hold = "" }
        { print }' "$f" 2>/dev/null)" || return 0
    [[ -n "$out" ]] || return 0
    printf '%s\n' "$out" | pct exec "$ctid" -- bash -c 'cat > "$1"' _ "$f"
}

# Runs a quick setup-llama.sh command in the VM and prints its output; keeps its exit code.
llm_vm_cmd() {
    local id="$1"; shift
    # shellcheck disable=SC2016
    vm_exec "$id" bash -c 'src=$(wget -qLO- "$1?$(date +%s)") && [ -n "$src" ] || exit 99; shift; bash -c "$src" setup-llama "$@"' \
        _ "$LLAMA_URL" "$@"
}

local_model_menu() {
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed yet."
    ensure_host_deps
    local id rc=0 label
    llm_pick_vm || return 0
    id="$LLM_VM"
    llm_vm_ready "$id" || rc=$?
    (( rc == 1 )) && return 0
    if (( rc )) || ! vm_exec "$id" test -f /etc/llama/env -a -f /etc/systemd/system/llama.service; then
        action_local_llm; return
    fi
    banner "Models > Local model"
    label="$(vm_exec "$id" bash -c '. /etc/llama/env 2>/dev/null; echo "${MODEL_LABEL:-$MODEL_ALIAS}"' || true)"
    if vm_exec "$id" systemctl is-active -q llama; then ok "Running: ${label} in VM ${id}"
    else warn "Stopped: ${label} in VM ${id}. Repair starts it."; fi
    menu "Switch model" "Repair" "Back"
    case "$CHOICE" in
        "Switch model") llm_switch "$id" ;;
        Repair)         llm_repair "$id" ;;
        Back)           models_menu ;;
    esac
}

# Repair: re-runs setup-llama.sh install in the VM (finished steps are skipped), then updates Hermes.
llm_repair() {
    local id="$1"
    info "Checking the local LLM in VM ${id}. This runs in the VM; you can watch it here."
    LLM_PRESET=""
    llm_run "$id" install || { warn "The repair in VM ${id} stopped; the messages above say why."; return 1; }
    LLM_DATA="$(vm_exec "$id" cat /etc/llama/env)" || { warn "Could not read the local LLM settings from VM $id."; return 1; }
    info "Updating Hermes..."
    llm_point_hermes
}

# Switch model: built-in models or any Hugging Face GGUF that fits; setup-llama.sh does the work in the VM.
llm_switch() {
    local id="$1" list name label state opts=() args="" repo out rc=0 vram ram file gb rec fb c
    banner "Models > Local model > Switch model"
    list="$(llm_vm_cmd "$id" presets || true)"
    while IFS='|' read -r name label state; do
        [[ -n "$name" ]] && opts+=("${name}|${label}${state:+   ${state}}")
    done <<<"$list"
    menu "${opts[@]}" "Other model|any GGUF from Hugging Face" "Back"
    case "$CHOICE" in
        Back) return 0 ;;
        "Other model")
            info "Find a model on huggingface.co (search \"GGUF\"), then copy its name from the page title,"
            echo "       for example: unsloth/gpt-oss-20b-GGUF"
            read -rp "  Hugging Face repo (owner/name or link): " repo </dev/tty || repo=""
            [[ -n "$repo" ]] || return 0
            out="$(llm_vm_cmd "$id" fits "$repo")" || rc=$?
            read -r _ vram ram <<<"$(head -n 1 <<<"$out")"
            case "$rc" in
                0) ;;
                3) warn "None of the files in ${repo} fit VM ${id} (${vram} GB GPU + ${ram} GB RAM)."; return 0 ;;
                *) warn "No single-file GGUF models found in ${repo} (or it is private / misspelt)."; return 0 ;;
            esac
            opts=()
            while IFS='|' read -r file gb rec; do
                opts+=("${file##*/}|${gb} GB${rec:+  recommended}")
            done < <(tail -n +2 <<<"$out")
            info "Files that fit VM ${id} (${vram} GB GPU + ${ram} GB RAM):"
            menu "${opts[@]}" "Back"
            case "$CHOICE" in
                Back) return 0 ;;
                *)    while IFS='|' read -r file gb rec; do [[ "${file##*/}" == "$CHOICE" ]] && break; done < <(tail -n +2 <<<"$out") ;;
            esac
            repo="${repo#https://huggingface.co/}"; repo="${repo%%/tree/*}"; repo="${repo%%/blob/*}"; repo="${repo%/}"
            if [[ "${repo,,}" != *qwen* ]]; then
                warn "This is not a Qwen model, so the reply settings may not suit it."
                echo "       Hermes needs working tool calls; the test at the end shows whether they work."
            fi
            label="${repo##*/} (${CHOICE%.gguf})"; args="switch ${repo} ${file}" ;;
        *)
            while IFS='|' read -r name label state; do [[ "$name" == "$CHOICE" ]] && break; done <<<"$list"
            [[ "$state" == running ]] && { info "Already running ${label}."; return 0; }
            args="switch ${CHOICE}" ;;
    esac

    echo ""
    info "${label}"
    fb="$(backup_model_get "$EXISTING_CTID")"
    if [[ -n "$fb" ]]; then echo "       Replies use your fallback model (${fb% (*}) for a few minutes while it switches."
    else warn "No fallback model: Hermes cannot reply for a few minutes while it switches."; fi
    read -rp "  Switch to this model? [Y/n]: " c </dev/tty || c="y"
    [[ "$c" =~ ^[Nn] ]] && { info "Nothing changed."; return 0; }

    info "Switching VM ${id}. This runs in the VM; you can watch it here."
    LLM_PRESET=""
    if ! llm_run "$id" "$args"; then
        warn "Could not switch; the previous model is running again."
        return 1
    fi
    LLM_DATA="$(vm_exec "$id" cat /etc/llama/env)" || { warn "Could not read the local LLM settings from VM $id."; return 1; }
    info "Updating Hermes..."
    llm_point_hermes
}

action_local_llm() {
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed yet."
    ensure_host_deps
    LLM_DATA=""
    # The VM's settings are the source of truth; the host copy is a backup.
    local rc=0
    llm_from_vm || rc=$?
    if (( rc == 3 )) && [[ -f "$LLM_ENV" ]]; then
        warn "Using the copy of the local LLM settings saved on the host (${LLM_ENV})."
        LLM_DATA="$(cat "$LLM_ENV")"
    elif (( rc )); then
        return 1
    fi
    llm_point_hermes
}

# Points Hermes at the local model described by LLM_DATA, then tests it.
llm_point_hermes() {
    local key ip port model ctx base
    key="$(llm_val LLAMA_API_KEY)"; ip="$(llm_val LAN_IP)"; port="$(llm_val PORT)"
    model="$(llm_val MODEL_ALIAS)"; ctx="$(llm_val CTX)"
    if [[ -z "$ip" && -r /dev/tty ]]; then
        # Settings saved by an older setup-llama.sh have no address; ask once.
        read -rp "  GPU VM IP address (shown by 'setup-llama.sh > Status'): " ip </dev/tty
    fi
    [[ -n "$key" && -n "$ip" && -n "$port" && -n "$model" ]] \
        || fail "The local LLM settings are incomplete. In the GPU VM, run setup-llama.sh and choose Install."
    base="http://${ip}:${port}/v1"

    info "Checking the local model at ${base}..."
    if ! curl -fsS --max-time 5 -H "Authorization: Bearer ${key}" "${base}/models" >/dev/null 2>&1; then
        fail "The local model is not answering at ${base}. Is the GPU VM running? (In the VM: setup-llama.sh > Status)"
    fi
    ok "Local model is online (${model})."

    local ctid="$EXISTING_CTID" pid pname prev
    # Provider and /model shortcut stay "local"; the model name and display name follow the loaded model.
    pid="local"; pname="$(llm_val MODEL_LABEL)"; pname="${pname:-$model}"
    prev="$(cfg_model "$ctid")"
    info "Pointing Hermes at it..."
    hx "$ctid" config set LLAMA_API_KEY "$key" >/dev/null 2>&1 || fail "Could not save the API key in Hermes."
    # A named provider shows by name in /model instead of "Custom endpoint".
    hx "$ctid" config set "providers.${pid}.name" "$pname" >/dev/null 2>&1
    hx "$ctid" config set "providers.${pid}.base_url" "$base" >/dev/null 2>&1
    hx "$ctid" config set "providers.${pid}.key_env" LLAMA_API_KEY >/dev/null 2>&1
    hx "$ctid" config set "providers.${pid}.default_model" "$model" >/dev/null 2>&1
    hx "$ctid" config set "providers.${pid}.context_length" "${ctx:-65536}" >/dev/null 2>&1
    hx "$ctid" config set model.provider "$pid" >/dev/null 2>&1
    hx "$ctid" config set model.default "$model" >/dev/null 2>&1
    hx "$ctid" config set model.context_length "${ctx:-65536}" >/dev/null 2>&1
    # model.base_url overrides the named provider; older installs set it.
    cfg_model_unset "$ctid" base_url key_env
    local oldp oldb
    IFS=$'\t' read -r oldp _ oldb <<<"$prev"
    if [[ -n "$oldp" && "$oldp" != "$pid" && "$oldb" == "$base" ]]; then
        cfg_drop_entry "$ctid" providers "$oldp"; cfg_drop_entry "$ctid" model_aliases "$oldp"
    fi
    hx "$ctid" config set "model_aliases.${pid}.provider" "$pid" >/dev/null 2>&1
    hx "$ctid" config set "model_aliases.${pid}.model" "$model" >/dev/null 2>&1
    if ! cfg_has_provider "$ctid" "$pid"; then
        pct exec "$ctid" -- bash -c "grep -q '^providers:' ${DATA_DIR}/data/config.yaml 2>/dev/null \
            || printf '\nproviders:\n  %s:\n    name: \"%s\"\n    base_url: %s\n    key_env: LLAMA_API_KEY\n    default_model: %s\n    context_length: %s\n' \
                '${pid}' '${pname}' '${base}' '${model}' '${ctx:-65536}' >> ${DATA_DIR}/data/config.yaml"
        cfg_has_provider "$ctid" "$pid" \
            || fail "Could not add the ${pname} provider to Hermes. Choose Logs, then run this again."
    fi
    ok "Hermes now uses the local model by default: ${pname} (/model ${pid})."
    # Hermes cannot tell that a custom model reads images, so say so. Older setups (no VISION) are left as they are.
    case "$(llm_val VISION)" in
        gpu|cpu) hx "$ctid" config set agent.image_input_mode native >/dev/null 2>&1 \
                     && ok "Images go straight to the local model." \
                     || warn "Could not turn on image reading in Hermes." ;;
        off)     hx "$ctid" config set agent.image_input_mode auto >/dev/null 2>&1 || true
                 info "This local model reads text only, so Hermes handles images the usual way." ;;
    esac

    # Claude stays one command away.
    if pct exec "$ctid" -- grep -q '^ANTHROPIC_API_KEY=.' "${DATA_DIR}/data/.env" 2>/dev/null; then
        hx "$ctid" config set model_aliases.sonnet.provider anthropic >/dev/null 2>&1
        hx "$ctid" config set model_aliases.sonnet.model "$LLM_SONNET" >/dev/null 2>&1
        hx "$ctid" config set model_aliases.opus.provider anthropic >/dev/null 2>&1
        hx "$ctid" config set model_aliases.opus.model "$LLM_OPUS" >/dev/null 2>&1
        ok "Claude shortcuts set: /model sonnet --once (judgement), /model opus --once (hard analysis)."
    fi
    if pct exec "$ctid" -- grep -q '^OPENAI_API_KEY=.' "${DATA_DIR}/data/.env" 2>/dev/null; then
        hx "$ctid" config set model_aliases.sol.provider openai-api >/dev/null 2>&1
        hx "$ctid" config set model_aliases.sol.model "$OPENAI_MODEL" >/dev/null 2>&1
        hx "$ctid" config set model_aliases.astra.provider openai-api >/dev/null 2>&1
        hx "$ctid" config set model_aliases.astra.model "$OPENAI_STRONG" >/dev/null 2>&1
        ok "OpenAI shortcuts set: /model sol --once (judgement), /model astra --once (hard analysis)."
    fi
    if ! pct exec "$ctid" -- grep -qE '^(ANTHROPIC|OPENAI)_API_KEY=.' "${DATA_DIR}/data/.env" 2>/dev/null; then
        info "No Anthropic or OpenAI key in Hermes, so no cloud shortcuts. Add one later: choose Models > Main model."
    fi
    local_fallback "$ctid" "$pid" "$prev"

    pct exec "$ctid" -- docker restart hermes >/dev/null; sleep 15
    smoke_test "$ctid" || return 1
    echo ""
    echo "  Done. Hermes works on your own GPU for free."
    if pct exec "$ctid" -- grep -q '^ANTHROPIC_API_KEY=.' "${DATA_DIR}/data/.env" 2>/dev/null; then
        echo "  In any chat, put /model sonnet --once or /model opus --once before a question that needs Claude."
    fi
    if pct exec "$ctid" -- grep -q '^OPENAI_API_KEY=.' "${DATA_DIR}/data/.env" 2>/dev/null; then
        echo "  In any chat, put /model sol --once or /model astra --once before a question that needs OpenAI."
    fi
    echo "  /model ${pid} switches back to it. To use a cloud model for everything: choose Models > Main model."
    echo ""
}

# --- Fallback model ----------------------------------------------------------
# Prints the first fallback as "<model> (<provider>)", or nothing.
backup_model_get() {
    pct exec "$1" -- awk '
        /^fallback_(providers|model):/ { f = 1; next }
        f && /^[^[:space:]-]/ { exit }
        f && /provider:/ { sub(/.*provider:[[:space:]]*/, ""); gsub(/["\047]/, ""); p = $0 }
        f && /model:/    { sub(/.*model:[[:space:]]*/, "");    gsub(/["\047]/, ""); print $0 " (" p ")"; exit }' \
        "${DATA_DIR}/data/config.yaml" 2>/dev/null || true
}

# Removes fallback_providers and the legacy fallback_model block from config.yaml.
backup_model_clear() {
    pct exec "$1" -- sed -i -E \
        '/^fallback_(providers|model):/,/^[^[:space:]-]/{/^fallback_(providers|model):/d;/^[[:space:]-]/d}' \
        "${DATA_DIR}/data/config.yaml"
}

backup_model_set() {
    local ctid="$1" provider="$2" model="$3"
    backup_model_clear "$ctid" || return 1
    pct exec "$ctid" -- bash -c "f='${DATA_DIR}/data/config.yaml'
[ -n \"\$(tail -c1 \"\$f\")\" ] && echo >> \"\$f\"
printf 'fallback_providers:\n  - provider: %s\n    model: %s\n' '${provider}' '${model}' >> \"\$f\""
}

# Returns 0 when the key gets a reply from BACKUP_MODEL, 2 when OpenRouter is unreachable.
openrouter_check() {
    local out code msg
    info "Testing the key with ${BACKUP_MODEL} (one tiny paid request)..."
    out=$(curl -s --max-time 60 -w '\n%{http_code}' https://openrouter.ai/api/v1/chat/completions \
        -H "Authorization: Bearer $1" -H "Content-Type: application/json" \
        -d "{\"model\":\"${BACKUP_MODEL}\",\"messages\":[{\"role\":\"user\",\"content\":\"Reply with exactly: ok\"}],\"max_tokens\":10}" \
        2>/dev/null || true)
    code="${out##*$'\n'}"
    msg=$(jq -r '.error.message // empty' <<<"${out%$'\n'*}" 2>/dev/null || true)
    case "$code" in
        200)     ok "OpenRouter key works." ;;
        401|403) warn "OpenRouter rejected that key. Copy it again from openrouter.ai > Keys."; return 1 ;;
        402)     warn "No credits left. Add some at openrouter.ai > Settings > Credits, or raise the key's limit."; return 1 ;;
        000|"")  warn "Could not reach openrouter.ai from this host."; return 2 ;;
        *)       warn "OpenRouter test failed (HTTP ${code})${msg:+: ${msg}}"; return 1 ;;
    esac
}

action_backup_model() {
    [[ -z "$EXISTING_CTID" ]] && fail "Hermes is not installed yet. Choose Install."
    ensure_host_deps
    local ctid="$EXISTING_CTID" cur saved key c rc=0 target r p label m opts=()
    local -A routes=()
    target="${BACKUP_MODEL} (openrouter)"
    banner "Fallback model"
    cur="$(backup_model_get "$ctid")"
    if [[ -n "$cur" ]]; then ok "Fallback: ${cur}"; else info "No fallback model. If the main model fails, the reply fails."; fi
    echo ""
    echo "  If the main model fails during a reply (local GPU VM down, provider"
    echo "  outage), Hermes retries that reply on the fallback. It costs nothing"
    echo "  until it is used. Pick a provider Hermes already has a key for, or"
    echo "  OpenRouter, which needs an API key with credits:"
    echo "    1. openrouter.ai > Settings > Credits: add credits (card or USDC)"
    echo "    2. openrouter.ai > Keys > New key: set a credit limit, copy the key"
    while IFS='|' read -r p label m; do
        [[ -z "$p" || "$p" == openrouter ]] && continue
        routes["$label"]="${p}|${m}"; opts+=("${label}|${m}, saved key")
    done < <(saved_cloud_routes "$ctid")
    menu "${opts[@]}" "OpenRouter|${BACKUP_MODEL}, pay per use" "Remove|no fallback" "Back"
    case "$CHOICE" in
        OpenRouter) ;;
        Back) return ;;
        Anthropic|OpenAI|Google)
            r="${routes[$CHOICE]:-}"; [[ -n "$r" ]] || return
            p="${r%%|*}"; m="${r#*|}"
            if [[ "$cur" == "${m} (${p})" ]]; then ok "Fallback already set to ${cur}. Nothing to change."; return; fi
            pct exec "$ctid" -- cp "${DATA_DIR}/data/config.yaml" "${DATA_DIR}/data/config.yaml.bak" 2>/dev/null || true
            backup_model_set "$ctid" "$p" "$m" || fail "Could not edit config.yaml (old copy: config.yaml.bak)."
            [[ "$(backup_model_get "$ctid")" == "${m} (${p})" ]] || fail "config.yaml did not take the change (old copy: config.yaml.bak)."
            info "Restarting Hermes..."
            pct exec "$ctid" -- docker restart hermes >/dev/null; sleep 15
            ok "Fallback set: if the main model fails, Hermes answers with ${m} via ${CHOICE}."
            return ;;
        Remove)
            [[ -z "$cur" ]] && { info "No fallback model set. Nothing to do."; return; }
            read -rp "  Remove the fallback model? [y/N]: " c </dev/tty || c="n"
            [[ "$c" =~ ^[Yy]$ ]] || { info "Nothing changed."; return; }
            backup_model_clear "$ctid" || fail "Could not edit config.yaml."
            pct exec "$ctid" -- docker restart hermes >/dev/null; sleep 15
            ok "Fallback model removed. Its API key stays saved in Hermes."
            return ;;
    esac

    saved=$(pct exec "$ctid" -- sed -n 's/^OPENROUTER_API_KEY=//p' "${DATA_DIR}/data/.env" 2>/dev/null | tail -n 1 || true)
    if [[ -n "$saved" ]]; then
        read -rp "  Use the saved OpenRouter key (ends ${saved: -4})? [Y/n]: " c </dev/tty || c="y"
        [[ "$c" =~ ^[Nn] ]] || key="$saved"
    fi
    if [[ -z "${key:-}" ]]; then
        read -rsp "  Paste your OpenRouter API key (typing is hidden): " key </dev/tty; echo ""
        key="${key//[[:space:]]/}"
        [[ -n "$key" ]] || fail "No API key entered."
    fi
    openrouter_check "$key" || rc=$?
    (( rc == 1 )) && fail "Nothing changed."
    (( rc == 2 )) && warn "Saving it anyway; Hermes tests it on its first fallback."

    if [[ "$key" == "$saved" && "$cur" == "$target" ]]; then
        ok "Fallback already set to ${target}. Nothing to change."
        return
    fi
    if [[ "$key" != "$saved" ]]; then
        printf '%s\n' "$key" | pct exec "$ctid" -- bash -c "umask 077; f='${DATA_DIR}/data/.env'; touch \"\$f\"
sed -i '/^OPENROUTER_API_KEY=/d' \"\$f\"; IFS= read -r k; echo \"OPENROUTER_API_KEY=\$k\" >> \"\$f\"; chmod 600 \"\$f\"" \
            || fail "Could not save the key."
        ok "Key saved."
    fi
    if [[ "$cur" != "$target" ]]; then
        pct exec "$ctid" -- cp "${DATA_DIR}/data/config.yaml" "${DATA_DIR}/data/config.yaml.bak" 2>/dev/null || true
        backup_model_set "$ctid" openrouter "$BACKUP_MODEL" || fail "Could not edit config.yaml (old copy: config.yaml.bak)."
        [[ "$(backup_model_get "$ctid")" == "$target" ]] || fail "config.yaml did not take the change (old copy: config.yaml.bak)."
    fi
    info "Restarting Hermes..."
    pct exec "$ctid" -- docker restart hermes >/dev/null; sleep 15
    pct exec "$ctid" -- docker ps --filter name=hermes --format '{{.Status}}' 2>/dev/null | grep -q '^Up' \
        || fail "Hermes did not come back up. Run this again and choose Logs (old config: config.yaml.bak)."
    ok "Fallback set: if the main model fails, Hermes answers with ${BACKUP_MODEL} via OpenRouter."
    echo "       Spending stops at the key's credit limit. Usage: openrouter.ai > Activity."
}

# --- Menu --------------------------------------------------------------------
models_menu() {
    banner "Models"
    local fb; fb="$(backup_model_get "$EXISTING_CTID")"
    if [[ -n "$fb" ]]; then ok "Fallback: ${fb}"; else info "No fallback model"; fi
    menu "Main model" "Local model" "Fallback model" "Back"
    case "$CHOICE" in
        "Main model")     action_change_provider ;;
        "Local model")    local_model_menu ;;
        "Fallback model") action_backup_model ;;
        Back)             main_menu ;;
    esac
}

google_menu() {
    banner "Gmail & Calendar"
    local st; st="$(google_status "$EXISTING_CTID")"
    info "Google: ${st:-unknown}"
    menu "Connect account" "Consent pages" "Back"
    case "$CHOICE" in
        "Connect account") action_google ;;
        "Consent pages")   action_consent_pages ;;
        Back)              main_menu ;;
    esac
}

outlook_menu() {
    banner "Outlook"
    local -a accts=() opts=()
    local a
    if outlook_ready "$EXISTING_CTID"; then
        mapfile -t accts < <(outlook_accounts "$EXISTING_CTID")
        if (( ${#accts[@]} )); then info "Connected: ${accts[*]}"; else info "No account connected"; fi
    else
        info "Not set up in this Hermes"
    fi
    for a in "${accts[@]}"; do opts+=("Reconnect ${a}"); done
    menu "${opts[@]}" "Add account" "Back"
    case "$CHOICE" in
        "Add account") action_outlook ;;
        Back)          main_menu ;;
        *)             action_outlook "${CHOICE#Reconnect }" ;;
    esac
}

github_menu() {
    banner "GitHub"
    local st=""
    [[ "$(pct status "$EXISTING_CTID" 2>/dev/null)" == "status: running" ]] \
        && pct exec "$EXISTING_CTID" -- docker exec hermes test -f "$GH_HELPER" 2>/dev/null \
        && st="$(github_status "$EXISTING_CTID")"
    case "$st" in
        CONNECTED*) ok "${st#CONNECTED: }" ;;
        "")         info "Not connected" ;;
        *)          info "${st#*: }" ;;
    esac
    menu "Connect app" "Protect repos" "Disconnect" "Back"
    case "$CHOICE" in
        "Connect app")   action_github_connect ;;
        "Protect repos") action_github_protect ;;
        Disconnect)      action_github_disconnect ;;
        Back)            main_menu ;;
    esac
}

backups_menu() {
    banner "Backups"
    if pct exec "$EXISTING_CTID" -- test -f "$GHB_CRON" 2>/dev/null; then ok "Nightly GitHub backup is on"
    else info "No nightly backup"; fi
    menu "Save to file" "Nightly to GitHub" "Back"
    case "$CHOICE" in
        "Save to file")      action_backup || fail "Backup failed." ;;
        "Nightly to GitHub") action_github_backup ;;
        Back)                main_menu ;;
    esac
}

main_menu() {
    banner "Hermes Agent"
    if [[ -z "$EXISTING_CTID" ]]; then
        info "Not installed"
        echo ""
        echo "  Hermes is a personal AI assistant you message on Telegram."
        echo "  Have ready: an AI provider API key, and Telegram on your phone."
        menu "Install"
        case "$CHOICE" in
            Install) action_install ;;
        esac
        return
    fi
    if [[ "$(pct status "$EXISTING_CTID" 2>/dev/null)" == "status: running" ]]; then
        ok "Running (CT $EXISTING_CTID)"
    else
        warn "Stopped (CT $EXISTING_CTID). Start it with: pct start $EXISTING_CTID"
    fi
    menu "Status" "Logs" "Update" "Models" "Telegram" "Gmail & Calendar" "Outlook" "GitHub" "Web dashboard" \
        "Browser sandbox" "Backups" "Reinstall" "Uninstall"
    case "$CHOICE" in
        Status)             action_status ;;
        Logs)               action_logs ;;
        Update)             action_update ;;
        Models)             models_menu ;;
        Telegram)           action_add_telegram ;;
        "Gmail & Calendar") google_menu ;;
        Outlook)            outlook_menu ;;
        GitHub)             github_menu ;;
        "Web dashboard")    action_dashboard ;;
        "Browser sandbox")  run_sandbox ;;
        Backups)            backups_menu ;;
        Reinstall)          action_install ;;
        Uninstall)          action_uninstall ;;
    esac
}

main_menu
