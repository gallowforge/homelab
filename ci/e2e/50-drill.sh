#!/bin/bash
# Step 5: the restore drill, through the real unit. Every set must PASS.
# shellcheck source=ci/e2e/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

step "systemctl start homelab-restore-drill.service"
root systemctl start homelab-restore-drill.service || { unit_log homelab-restore-drill.service; die "the restore drill failed"; }
out=$(unit_log homelab-restore-drill.service); echo "$out" | grep -E '^(PASS|FAIL|restore drill)' || true
need "$out" '^PASS vaultwarden \(0h old\): .*integrity_check ok.*rsa_key.pem identical to live' "vaultwarden drill"
need "$out" '^PASS couchdb \(0h old\): ' "couchdb drill"
need "$out" '^PASS platform \(0h old\): .*git bundle clones' "platform drill"
need "$out" '^restore drill: [0-9]+ passed, 0 failed' "drill result"
never "$out" '^FAIL ' "drill result"
