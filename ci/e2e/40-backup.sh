#!/bin/bash
# Step 4: the first backup, through the real unit, and proof that every set
# was written AND verified.
# shellcheck source=ci/e2e/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

sets=$(root "$BIN/homelab-backup" --list-sets | cut -f1 | tr '\n' ' ')
n=$(wc -w <<< "$sets")
step "the backup list for these stacks: $n sets ($sets)"
[ "$n" -ge 4 ] || die "expected at least 4 sets, got $n"

step "systemctl start homelab-backup.service"
root systemctl start homelab-backup.service || { unit_log homelab-backup.service; die "the backup unit failed"; }
out=$(unit_log homelab-backup.service); echo "$out" | grep -E '^(ok|FAILED|backup run|BACKUP)' || true
need "$out" "^backup run OK: $n sets in [0-9]+s" "backup run"
need "$out" '^ok   vaultwarden: .*quick_check ok' "vaultwarden set"
need "$out" '^ok   couchdb: ' "couchdb set"
never "$out" '^FAILED' "backup run"

step "every set has a status file that names an archive which exists"
for s in $sets; do
  f=$(root sed -n 's/^file=//p' "$E2E_ROOT/var/lib/homelab/backup-status/$s")
  root test -s "$f" || die "set $s: its status names '$f', which does not exist"
  echo "verified: $s -> $(basename "$f")"
done
