# shellcheck shell=bash
# backups: every set in the ONE list was verified recently, and its archive exists.
# mirror:  a copy left this server recently.
category backups
category mirror

if sets=$("$BACKUP_ENGINE" --list-sets 2>&1); then
  while IFS=$'\t' read -r name _type _keep maxh; do
    [ -n "$name" ] || continue
    sf=$HL_STATE/backup-status/$name
    if [ ! -e "$sf" ]; then
      problem backups high "Backup set '$name' has never been verified (run: sudo homelab-backup --only $name)"
      continue
    fi
    ep=$(sed -n 's/^epoch=//p' "$sf" | tail -n 1); file=$(sed -n 's/^file=//p' "$sf" | tail -n 1)
    case "$ep" in ''|*[!0-9]*) problem backups high "Backup set '$name': its status file is unreadable"; continue ;; esac
    age_h=$(( (NOW - ep) / 3600 ))
    if [ "$age_h" -ge "$maxh" ]; then
      problem backups high "Backup set '$name': last verified run ${age_h}h ago (limit ${maxh}h)"
    elif [ ! -e "$file" ]; then
      problem backups high "Backup set '$name': its newest archive $(basename "$file") is gone"
    fi
  done <<< "$sets"
else
  problem backups high "homelab-backup --list-sets failed: $(head -c 200 <<< "${sets:-engine missing}")"
fi
systemctl -q is-active homelab-backup.timer 2>/dev/null \
  || problem backups high "homelab-backup.timer is not active: no nightly backups"

# A destination that received the archives writes a stamp (homelab-backup-push
# does it after a push; a machine that pulls ends with `homelab-backup-push --stamp <name>`).
newest=0; who=""
for st in "$HL_STATE"/mirror/*; do
  [ -f "$st" ] || continue
  t=$(head -n 1 "$st"); case "$t" in ''|*[!0-9]*) continue ;; esac
  if [ "$t" -gt "$newest" ]; then newest=$t; who=$(basename "$st"); fi
done
if [ "$newest" -eq 0 ]; then
  if [ -z "$HOMELAB_MIRRORS" ]; then
    # Switched off by the owner: said once a day in the log and by `homelab
    # doctor`, never pushed. It becomes an alert as soon as a mirror exists.
    note "mirror: off (HOMELAB_MIRRORS is empty and nothing pulls): the archives exist on this disk only"
  else
    problem mirror default "No copy of the backups has left this server yet (HOMELAB_MIRRORS is set; check: journalctl -u homelab-backup-push -n 20)"
  fi
elif [ $(( (NOW - newest) / 3600 )) -ge "$HOMELAB_MIRROR_MAX_H" ]; then
  problem mirror default "No copy of the backups left this server in $(( (NOW - newest) / 3600 ))h (limit ${HOMELAB_MIRROR_MAX_H}h; the last one went to '$who')"
else
  note "mirror: newest copy went to '$who' $(( (NOW - newest) / 3600 ))h ago"
fi
