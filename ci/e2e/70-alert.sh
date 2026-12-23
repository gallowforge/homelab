#!/bin/bash
# Step 7: break something and count the alerts. One failure is exactly one
# alert, however often it repeats, and its repair is exactly one all-clear.
# shellcheck source=ci/e2e/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
KEY=$CHECKOUT/vaultwarden/data/rsa_key.pem
count_is() { [ "$(alerts)" = "$1" ]; }
archives() { root find "$E2E_ROOT/var/backups/homelab/vaultwarden" -name 'vaultwarden_*.tar.gz' | wc -l; }

step "a healthy install has sent nothing"
[ "$(alerts)" = 0 ] || die "expected 0 alerts so far, the endpoint has $(alerts):
$(cat "$E2E_ALERTS")"
before=$(archives)

step "inject a failure: the vault's signing key disappears"
root mv "$KEY" "$KEY.aside"
if root systemctl start homelab-backup.service; then die "the backup unit succeeded without the required key"; fi
out=$(unit_log homelab-backup.service)
need "$out" '^FAILED vaultwarden: required file .*rsa_key.pem is missing' "failed backup run"

step "exactly one alert arrives, and it quotes the failure"
wait_for "$E2E_WAIT" "the first alert" count_is 1
a=$(sed -n 1p "$E2E_ALERTS"); echo "$a"
need "$(jq -r .title <<< "$a")" "^homelab-backup.service failed on $NAME$" "alert title"
need "$(jq -r .message <<< "$a")" 'FAILED vaultwarden: required file' "alert message"
need "$(jq -r .resolved <<< "$a")" '^false$' "alert state"
need "$(jq -r .priority <<< "$a")" '^high$' "alert priority"

step "the failed set kept every older archive and wrote no new one"
[ "$(archives)" = "$before" ] || die "vaultwarden had $before archives, now $(archives)"

step "the same failure again is still one alert"
if root systemctl start homelab-backup.service; then die "the backup unit succeeded without the required key"; fi
sleep "$E2E_SETTLE"
[ "$(alerts)" = 1 ] || die "expected exactly 1 alert after the second failing run, the endpoint has $(alerts)"

step "repair it: the next run succeeds and sends exactly one all-clear"
root mv "$KEY.aside" "$KEY"
root systemctl start homelab-backup.service || { unit_log homelab-backup.service; die "the backup unit failed after the repair"; }
wait_for "$E2E_WAIT" "the all-clear" count_is 2
a=$(sed -n 2p "$E2E_ALERTS"); echo "$a"
need "$(jq -r .title <<< "$a")" '^homelab-backup.service OK again$' "all-clear title"
need "$(jq -r .resolved <<< "$a")" '^true$' "all-clear state"

step "a healthy run after that sends nothing"
root systemctl start homelab-backup.service
sleep "$E2E_SETTLE"
[ "$(alerts)" = 2 ] || die "expected the count to stay at 2, the endpoint has $(alerts)"

step "no alert carried a secret"
pass=$(sed -n 's/^COUCHDB_PASSWORD=//p' "$CHECKOUT/couchdb/.env")
if [ -n "$pass" ] && grep -qF -- "$pass" "$E2E_ALERTS"; then die "an alert contains the CouchDB password"; fi
echo "alerts received: $(alerts) (one failure, one all-clear)"
