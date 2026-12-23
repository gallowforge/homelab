# shellcheck shell=bash
# memory, storage, thermal: the machine itself, whatever it is. Nothing here
# assumes a board, a vendor or a filesystem; what a host does not have is skipped.
category memory
category storage
category thermal

PROC=${HOMELAB_PROC:-/proc}
SYS=${HOMELAB_SYS:-/sys}

# ---- memory -------------------------------------------------------------------
total_kb=$(awk '/^MemTotal:/ {print $2}' "$PROC/meminfo" 2>/dev/null)
avail_kb=$(awk '/^MemAvailable:/ {print $2}' "$PROC/meminfo" 2>/dev/null)
if [ -n "$total_kb" ] && [ -n "$avail_kb" ] && [ "$total_kb" -gt 0 ]; then
  if [ $(( avail_kb * 100 / total_kb )) -lt 5 ] || [ "$avail_kb" -lt 204800 ]; then
    problem memory high "Only $(( avail_kb / 1024 )) MB of memory available of $(( total_kb / 1024 )) MB: the server will start swapping and DNS slows for everyone"
  fi
fi

# ---- storage ------------------------------------------------------------------
read -r used iused < <(df -P --output=pcent,ipcent "${HL_ROOT:-/}" 2>/dev/null | awk 'NR==2 {gsub(/%/,""); print $1, $2}')
case "${used:-}" in ''|*[!0-9]*) used=0 ;; esac
case "${iused:-}" in ''|*[!0-9]*) iused=0 ;; esac   # "-" on filesystems without inode counts
[ "$used" -ge 85 ] && problem storage high "Root filesystem ${used}% full"
[ "$iused" -ge 85 ] && problem storage high "Root filesystem inodes ${iused}% used"
bused=$(df -P --output=pcent "$(hl_path "$HOMELAB_BACKUP_DIR")" 2>/dev/null | awk 'NR==2 {gsub(/%/,""); print $1}')
case "${bused:-}" in ''|*[!0-9]*) bused=0 ;; esac
[ "$bused" -ge 90 ] && [ "$bused" != "$used" ] && problem storage high "The backup filesystem ($HOMELAB_BACKUP_DIR) is ${bused}% full: the next backup may not fit"
if findmnt -no OPTIONS "${HL_ROOT:-/}" 2>/dev/null | tr ',' '\n' | grep -qx ro; then
  problem storage urgent "Root filesystem is mounted READ-ONLY"
fi
# Kernel disk, I/O and filesystem errors since the last real run.
last_scan=$(read_state kernel-scan); case "$last_scan" in ''|*[!0-9]*) last_scan=$((NOW - 86400)) ;; esac
klines=$(journalctl -k -q --no-pager -o cat --since "@$last_scan" 2>/dev/null \
  | grep -iE 'I/O error|EXT4-fs error|BTRFS (error|critical)|XFS .*(error|corrupt)|nvme.*(timeout|reset)|ata[0-9.]+: .*(failed|error)|Under-voltage|usb .*reset|Remounting filesystem read-only' | tail -n 6)
if [ -n "$klines" ]; then
  problem storage high "The kernel reported $(grep -c . <<< "$klines") disk, filesystem or power event(s) since the last check:
$klines"
fi
save_state kernel-scan "$NOW"

# ---- thermal ------------------------------------------------------------------
maxt=0
for z in "$SYS"/class/thermal/thermal_zone*/temp; do
  [ -r "$z" ] || continue
  v=$(cat "$z" 2>/dev/null); case "$v" in ''|*[!0-9]*) continue ;; esac
  [ "$v" -gt "$maxt" ] && maxt=$v
done
[ "$maxt" -ge 85000 ] && problem thermal high "Temperature is $(( maxt / 1000 )) C (limit 85): check the fan and the airflow"
# Raspberry Pi boards report under-voltage and throttling through vcgencmd.
if command -v vcgencmd >/dev/null 2>&1; then
  thr=$(vcgencmd get_throttled 2>/dev/null | sed -n 's/^throttled=//p')
  if [[ $thr =~ ^0x[0-9a-fA-F]+$ ]]; then
    v=$(( thr ))
    if (( v & 0xF )); then
      problem thermal high "The board is throttled NOW (get_throttled=$thr: bit 0 under-voltage, bit 1 frequency capped, bit 2 throttled, bit 3 soft temperature limit)"
    elif (( v & 0xF0000 )); then
      problem thermal default "The board was throttled or under-voltage earlier this boot (get_throttled=$thr): check the power supply and cable"
    fi
  fi
fi
