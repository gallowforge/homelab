#!/bin/bash
# Step 3: bring the stacks up through the compose wrapper, wait until Docker
# calls every container healthy, and reach an app through the TLS front door.
# shellcheck source=ci/e2e/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

step "each stack's own secrets (.env, mode 600, never in git)"
pw=$(head -c 18 /dev/urandom | base64 | tr -d '/+=')
( umask 077
  [ -e "$CHECKOUT/couchdb/.env" ] || printf 'COUCHDB_USER=admin\nCOUCHDB_PASSWORD=%s\n' "$pw" > "$CHECKOUT/couchdb/.env"
  [ -e "$CHECKOUT/vaultwarden/.env" ] || printf 'DOMAIN=https://%s:8452\n' "$DOMAIN" > "$CHECKOUT/vaultwarden/.env" )
stat -c '%A %n' "$CHECKOUT"/*/.env

step "homelab up"
"$BIN/homelab" up

step "wait until every container is healthy"
healthy() { [ "$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$1" 2>/dev/null)" = "$2" ]; }
for c in $E2E_STACKS; do
  wait_for "$E2E_WAIT" "container $c to be healthy" healthy "$c" healthy
  echo "healthy: $c"
done

step "the app answers through the front door, with TLS, on its own port"
code=$(curl -sk -o /dev/null -w '%{http_code}' -m 20 --resolve "$DOMAIN:8452:127.0.0.1" "https://$DOMAIN:8452/alive")
[ "$code" = 200 ] || die "Vaultwarden through the front door answered HTTP $code, want 200"
echo "https://$DOMAIN:8452/alive -> $code"

step "put something into CouchDB so the backup has a database to carry"
# shellcheck disable=SC1091  # the file was written a few lines above
user=$(sed -n 's/^COUCHDB_USER=//p' "$CHECKOUT/couchdb/.env"); pass=$(sed -n 's/^COUCHDB_PASSWORD=//p' "$CHECKOUT/couchdb/.env")
docker exec couchdb curl -fsS -o /dev/null -u "$user:$pass" -X PUT http://127.0.0.1:5984/notes
docker exec couchdb curl -fsS -o /dev/null -u "$user:$pass" -X PUT -H 'Content-Type: application/json' \
  -d '{"title": "first note"}' http://127.0.0.1:5984/notes/first
echo "database 'notes' created with one document"
