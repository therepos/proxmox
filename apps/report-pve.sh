#!/usr/bin/env bash
# bash -c "$(wget -qLO- https://github.com/therepos/proxmox/raw/main/apps/report-pve.sh?$(date +%s))"
# Purpose: Dump a full Proxmox VE configuration/health report, including every running guest, to a text file (PVE host)
# =============================================================================
# Usage:
#   report-pve.sh [output-file]      # default: ./pve-report.txt (system map first)
#
#   find / -name pve-report.txt 2>/dev/null
# Environment:
#   SECTION_TIMEOUT=90   seconds any single section may run before it is
#                        abandoned (an unreachable NFS/CIFS storage otherwise
#                        hangs pvesm/df indefinitely)
#   GUEST_REPORTS=0      skip the guest sections (default: report-vm.sh is run
#                        inside each running guest and appended to this report)
#
# Re-running is safe: the report file is regenerated fresh each time.
# Progress is shown on the terminal; the full report is written to the file.
#
# The report aims for signal over volume: package lists, PCI bridges, CPU flag
# strings, device-mapper duplicates and repeated log lines are filtered out.
# =============================================================================

set -euo pipefail

# Parsing below greps for English keywords ("overall-health", "active",
# "Not affected"), so pin the locale rather than trusting the caller's.
export LC_ALL=C

# --- Helpers -----------------------------------------------------------------
# >>> admonition
if [[ -n "${FORCE_COLOR:-}" || -t 1 ]]; then
  _CK=$'\033[1;32m'; _CI=$'\033[1;36m'; _CW=$'\033[1;33m'; _CE=$'\033[1;31m'; _C0=$'\033[0m'
else
  _CK=''; _CI=''; _CW=''; _CE=''; _C0=''
fi
ok()   { printf '%s[ OK ]%s %s\n' "$_CK" "$_C0" "$*"; }
info() { printf '%s[INFO]%s %s\n' "$_CI" "$_C0" "$*"; }
warn() { printf '%s[WARN]%s %s\n' "$_CW" "$_C0" "$*" >&2; }
fail() { printf '%s[FAIL]%s %s\n' "$_CE" "$_C0" "$*" >&2; exit 1; }
banner() { local l='================================================='; printf '\n%s\n  %s\n%s\n' "$l" "$*" "$l"; }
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

is_proxmox_host() { [[ -f /etc/pve/.version ]] || command -v pveversion &>/dev/null; }

SECTION_TIMEOUT="${SECTION_TIMEOUT:-90}"

# Wait for a pid, giving up after N seconds. Returns the child's exit status,
# or 124 (the timeout(1) convention) if it had to be killed.
_await() {
    local pid="$1" limit="$2" ticks=0
    while kill -0 "$pid" 2>/dev/null; do
        if (( ticks >= limit * 5 )); then
            kill -TERM "$pid" 2>/dev/null || true
            pkill -TERM -P "$pid" 2>/dev/null || true
            return 124
        fi
        sleep 0.2
        ticks=$(( ticks + 1 ))
    done
    wait "$pid"
}

# Write a section banner into the report, then run a command/function and append
# its output. Tolerant by construction: the work runs in a background subshell
# with errexit off, so a failing or missing command is noted, not fatal, and a
# section that wedges on dead storage is abandoned rather than hanging the run.
# Output is staged in a temp file so a killed section cannot interleave itself
# into a later one.
section() { { echo ""; echo "========== $* =========="; } >>"$OUT"; }
collect() {
    local label="$1"; shift
    local tmp rc=0 pid
    section "$label"
    tmp=$(mktemp "$_WORKDIR/section.XXXXXX")
    { set +e; "$@" >"$tmp" 2>&1; } &
    pid=$!
    _await "$pid" "$SECTION_TIMEOUT" || rc=$?
    cat "$tmp" >>"$OUT"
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
    local running newest
    running=$(uname -r)
    newest=$(ls -1 /boot/vmlinuz-* 2>/dev/null | sed 's|.*/vmlinuz-||' | sort -V | tail -1)
    [[ -n "$newest" && "$newest" != "$running" ]] || return 1
    echo "running $running, newest installed $newest"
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
        cfg=$(pct config "$id" 2>/dev/null) || return 0
        name=$(sed -n 's/^hostname: //p' <<<"$cfg")
        state=$(pct status "$id" 2>/dev/null | awk '{print $2}')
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
        cfg=$(qm config "$id" 2>/dev/null) || return 0
        name=$(sed -n 's/^name: //p' <<<"$cfg")
        state=$(qm status "$id" 2>/dev/null | awk '{print $2}')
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
    for id in $( { pct list 2>/dev/null | awk 'NR>1 {print $1 " CT"}'; qm list 2>/dev/null | awk 'NR>1 {print $1 " VM"}'; } | sort -n | tr ' ' ':'); do
        _guest_line "${id#*:}" "${id%%:*}"
    done
    pvesm status 2>/dev/null | awk 'NR>1 {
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
    vms=$(qm list 2>/dev/null | awk 'NR>1' || true)
    cts=$(pct list 2>/dev/null | awk 'NR>1' || true)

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

    # No backup job defined
    grep -qs '^vzdump:' /etc/pve/jobs.cfg || issues+=("No vzdump backup job configured — see BACKUP & REPLICATION")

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
    hostnamectl 2>/dev/null | grep -vE 'Icon name|Machine ID|Boot ID|Product UUID' ||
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

sec_guest_configs() {
    local ids i
    echo "---- VIRTUAL MACHINES ----"
    if ! ids=$(qm list 2>/dev/null | awk 'NR>1{print $1}'); then
        echo "(qm unavailable)"
    elif [[ -z "$ids" ]]; then
        echo "(no VMs)"
    else
        for i in $ids; do
            echo ""
            echo "=== VM $i ==="
            qm config "$i" 2>&1 || echo "(config unavailable)"
        done
    fi

    echo ""
    echo "---- LXC CONTAINERS ----"
    if ! ids=$(pct list 2>/dev/null | awk 'NR>1{print $1}'); then
        echo "(pct unavailable)"
    elif [[ -z "$ids" ]]; then
        echo "(no containers)"
    else
        for i in $ids; do
            echo ""
            echo "=== CT $i ==="
            pct config "$i" 2>&1 || echo "(config unavailable)"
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
    body=$(apt list --upgradable 2>/dev/null | tail -n +2 || true)
    echo "${body:-(none — system up to date)}"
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
    dedup=$(journalctl -p 3 -b --no-pager -o short-iso 2>/dev/null |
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
    echo "---- Recent non-OK tasks (may include still-running) ----"
    recent=$(grep -v ':OK:' /var/log/pve/tasks/index 2>/dev/null | tail -25 || true)
    echo "${recent:-(none)}"
}

sec_users() {
    grep -Ev '^[[:space:]]*$' /etc/pve/user.cfg 2>/dev/null || echo "(unavailable)"
}

# --- Guest reports -----------------------------------------------------------
# Runs the latest report-vm.sh inside each running Linux guest (pct exec, or the
# QEMU guest agent for VMs) and appends its output to this report.
VM_REPORT_URL="https://github.com/therepos/proxmox/raw/main/apps/report-vm.sh"
# shellcheck disable=SC2016  # expanded inside the guest
_guest_cmd='u="$1?$(date +%s)"; f=$(mktemp)
src=$(wget -qO- "$u" 2>/dev/null || curl -fsSL "$u" 2>/dev/null) || { echo "(could not download report-vm.sh)"; exit 3; }
bash -c "$src" report-vm "$f" >/dev/null 2>&1; cat "$f"; rm -f "$f"'

_guest_report() { # type id file
    local t="$1" id="$2" file="$3" j
    if [[ "$t" == CT ]]; then
        timeout 600 pct exec "$id" -- bash -c "$_guest_cmd" _ "$VM_REPORT_URL" >"$file" 2>/dev/null || true
    else
        j=$(timeout 620 qm guest exec "$id" --timeout 600 -- bash -c "$_guest_cmd" _ "$VM_REPORT_URL" 2>/dev/null) || true
        printf '%s' "$j" | python3 -c '
import json, sys
try: print(json.load(sys.stdin).get("out-data", ""), end="")
except Exception: pass
' >"$file" 2>/dev/null || true
    fi
    grep -q '^==================== GUEST REPORT' "$file" 2>/dev/null
}

run_guest_reports() {
    local t id name ostype file label
    GUEST_DONE=(); GUEST_SKIPPED=()
    while read -r t id; do
        [[ -n "$id" ]] || continue
        if [[ "$t" == CT ]]; then
            [[ "$(pct status "$id" 2>/dev/null)" == *running* ]] || continue
            name=$(pct config "$id" 2>/dev/null | sed -n 's/^hostname: //p')
        else
            [[ "$(qm status "$id" 2>/dev/null)" == *running* ]] || continue
            ostype=$(qm config "$id" 2>/dev/null | sed -n 's/^ostype: //p')
            [[ "$ostype" == win* ]] && { info "VM $id: Windows guest, skipped."; GUEST_SKIPPED+=("VM $id: Windows guest"); continue; }
            if ! timeout 8 qm guest cmd "$id" ping &>/dev/null; then
                warn "VM $id: guest agent not answering, skipped (install qemu-guest-agent in the VM)."
                GUEST_SKIPPED+=("VM $id: guest agent not answering (install qemu-guest-agent in the VM)")
                continue
            fi
            name=$(qm config "$id" 2>/dev/null | sed -n 's/^name: //p')
        fi
        label="$([[ $t == CT ]] && echo LXC || echo VM) $id ${name:-?}"
        file="$_WORKDIR/guest-$id.txt"
        if _guest_report "$t" "$id" "$file"; then
            ok "Guest: $label"
            GUEST_DONE+=("$label")
            { echo ""; echo ""; echo "#################### GUEST: $label ####################"
              grep -v '^==================== END OF REPORT' "$file"; } >>"$_WORKDIR/guests.txt"
        else
            warn "$label: guest report failed (no internet in the guest, or not Debian/Ubuntu)."
            GUEST_SKIPPED+=("$label: report failed (no internet in the guest, or not Debian/Ubuntu)")
        fi
    done < <({ pct list 2>/dev/null | awk 'NR>1 {print "CT", $1}'; qm list 2>/dev/null | awk 'NR>1 {print "VM", $1}'; } || true)
}

# --- Pre-flight --------------------------------------------------------------
[[ $EUID -eq 0 ]] || fail "This script must be run as root (or via sudo)."
is_proxmox_host || fail "This must be run on a Proxmox VE host (pveversion not found)."

OUT="${1:-pve-report.txt}"
_OUTDIR=$(dirname -- "$OUT")
[[ -d "$_OUTDIR" ]] || fail "Output directory does not exist: $_OUTDIR"
[[ -w "$_OUTDIR" ]] || fail "Output directory is not writable: $_OUTDIR"
[[ ! -e "$OUT" || -w "$OUT" ]] || fail "Output file is not writable: $OUT"

_WORKDIR=$(mktemp -d)
trap 'rm -rf "$_WORKDIR"' EXIT

# --- Generate report ---------------------------------------------------------
info "Writing Proxmox report to: $OUT"
{
    echo "==================== PVE REPORT: $(date) ===================="
    echo "Hostname: $(hostname)"
} >"$OUT"

collect "SYSTEM MAP"           sec_map
collect "HEALTH SUMMARY"       sec_summary
collect "PVE / KERNEL VERSION" sec_versions
collect "HOST / BOOT / IOMMU"  sec_host
collect "CLUSTER STATUS"       sec_cluster
collect "COROSYNC CONFIG"      sec_corosync
collect "VIRTUAL MACHINES"     qm list
collect "LXC CONTAINERS"       pct list
collect "GUEST CONFIGS"        sec_guest_configs
collect "STORAGE STATUS"       pvesm status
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
collect "LOGS"                 sec_logs
collect "PERFORMANCE"          pveperf

if [[ "${GUEST_REPORTS:-1}" != 0 ]]; then
    info "Collecting reports from inside each running guest..."
    run_guest_reports
    section "GUEST REPORTS (appended below)"
    { printf 'included: %s\n' "${GUEST_DONE[@]}"; printf 'skipped:  %s\n' "${GUEST_SKIPPED[@]}"; } | grep -vE ':[[:space:]]*$' >>"$OUT" || true
    [[ -f "$_WORKDIR/guests.txt" ]] && cat "$_WORKDIR/guests.txt" >>"$OUT"
fi

{ echo ""; echo "==================== END OF REPORT ===================="; } >>"$OUT"

ok "Report complete: $OUT"
info "Contains hostnames, IPs, MACs and serials — review before sharing."
