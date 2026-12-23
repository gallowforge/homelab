# shellcheck shell=bash
# Settings: one file, parsed and never executed, with plain messages when it is
# wrong. Exit status 78 (EX_CONFIG) for every configuration error.
estate_new
CONF=$E/etc/homelab/homelab.conf
H=$SBIN/homelab

t "the shipped example file loads, with no key that nothing reads"
run "$H" doctor
has "$OUT" "RESULT: settings OK"
hasnt "$OUT" "nothing reads it"

t "the example lists every setting the scripts know"
missing=""
while IFS=';' read -r name _; do
  [ -n "$name" ] || continue
  grep -q "^$name=" "$REPO/homelab.conf.example" || missing+="$name "
done < <(sed -n "/^HL_SETTINGS='/,/^'/p" "$HOMELAB_LIB/common.sh" | grep '^HOMELAB_')
eq "$missing" "" "settings missing from homelab.conf.example"

t "a missing settings file is a clear message and exit 78"
mv "$CONF" "$CONF.away"
run "$SBIN/homelab-backup" --check-config
eq "$RC" 78 "exit status"
has "$OUT" "does not exist. Copy homelab.conf.example there"
mv "$CONF.away" "$CONF"

t "a required key that is empty names the key and the file"
setting HOMELAB_REPO ""
for cmd in "$SBIN/homelab-backup --check-config" "$SBIN/homelab-restore-drill" "$SBIN/homelab-health --dry-run" "$REPO/_host/install.sh"; do
  # shellcheck disable=SC2086
  run $cmd
  eq "$RC" 78 "exit status of $cmd"
  has "$OUT" "HOMELAB_REPO is not set in"
done
setting HOMELAB_REPO /srv/homelab

t "a value with the wrong shape is refused, and the message quotes it"
setting HOMELAB_TLS letsencrypt
run "$H" settings
eq "$RC" 78 "exit status"
has "$OUT" "HOMELAB_TLS has an unexpected value 'letsencrypt'"
setting HOMELAB_TLS tailscale
setting HOMELAB_LAN_SUBNET 192.0.2.0
run "$H" settings
eq "$RC" 78 "exit status"
has "$OUT" "HOMELAB_LAN_SUBNET has an unexpected value"
setting HOMELAB_LAN_SUBNET 192.0.2.0/24

t "a line that is not KEY=value is refused with its line number"
echo 'this is not a setting' >> "$CONF"
run "$H" settings
eq "$RC" 78 "exit status"
like "$OUT" "line [0-9]+ is not KEY=value"
sed -i '$d' "$CONF"

t "the file is parsed, never executed"
# shellcheck disable=SC2016  # the unexpanded $( ) is the point: it must stay text
setting HOMELAB_NAME 'x$(touch '"$E"'/executed)'
run "$H" settings
refuses test -e "$E/executed"
setting HOMELAB_NAME 'homelab'
echo 'HOMELAB_NOTIFY_URL=https://ntfy.example.com/t; touch '"$E"'/executed' >> "$CONF"
run "$H" settings
refuses test -e "$E/executed"
sed -i '$d' "$CONF"

t "quotes around a value are dropped, as docker compose does"
setting HOMELAB_STACKS '"caddy vaultwarden"'
run "$H" settings
like "$OUT" "HOMELAB_STACKS +caddy vaultwarden$"
setting HOMELAB_STACKS "'caddy vaultwarden'"
run "$H" settings
like "$OUT" "HOMELAB_STACKS +caddy vaultwarden$"

t "defaults apply to keys the file leaves out"
sed -i '/^HOMELAB_BACKUP_DIR=/d; /^HOMELAB_TLS=/d' "$CONF"
run "$H" settings
like "$OUT" "HOMELAB_BACKUP_DIR +/var/backups/homelab$"
like "$OUT" "HOMELAB_TLS +internal$"

t "settings never prints an endpoint"
run "$H" settings
hasnt "$OUT" "ntfy.example.com"
hasnt "$OUT" "hc.example.com"
like "$OUT" "HOMELAB_NOTIFY_URL +\(set, hidden\)"

t "doctor reports a typo in a key as a warning, not as silence"
echo 'HOMELAB_NOTFY=ntfy' >> "$CONF"
run "$H" doctor
has "$OUT" "HOMELAB_NOTFY is in /etc/homelab/homelab.conf but nothing reads it"
sed -i '$d' "$CONF"

t "doctor names what a switched-on part still needs"
estate_new; CONF=$E/etc/homelab/homelab.conf
setting HOMELAB_NOTIFY_URL ""
setting HOMELAB_TAILNET off
run "$H" doctor
eq "$RC" 1 "exit status"
has "$OUT" "HOMELAB_NOTIFY_URL is empty"
has "$OUT" "HOMELAB_TLS=tailscale needs HOMELAB_TAILNET=on"

t "doctor refuses a settings file other accounts can read"
estate_new
chmod 644 "$E/etc/homelab/homelab.conf"
run "$H" doctor
has "$OUT" "it holds the notifier endpoint: chmod 640"
chmod 640 "$E/etc/homelab/homelab.conf"
run "$H" doctor
eq "$RC" 0 "exit status"

t "the front address follows the tailnet switch"
run "$H" compose caddy config
has "$(fake_calls)" "front=100.64.0.10"
has "$(fake_calls)" "tls=/certs/homelab.example-tailnet.ts.net.crt /certs/homelab.example-tailnet.ts.net.key"
fake_reset
setting HOMELAB_TAILNET off; setting HOMELAB_TLS internal
run "$H" compose caddy config
has "$(fake_calls)" "front=192.0.2.10"
has "$(fake_calls)" "tls=internal "

t "compose for a stack that does not exist says so"
run "$H" compose nosuchstack up -d
eq "$RC" 78 "exit status"
has "$OUT" "there is no stack 'nosuchstack'"

t "up starts the resolver first and the prober last"
estate_new; fake_reset
run "$H" up
order=$(printf '%s\n' "$OUT" | sed -n 's/^== //p' | tr '\n' ' ')
eq "$order" "adguard caddy vaultwarden couchdb watchtower homeassistant uptime-kuma " "order"

t "the maintenance flag is one command each way"
run "$H" maintenance on
works test -e "$E/run/homelab/maintenance"
run "$H" maintenance off
refuses test -e "$E/run/homelab/maintenance"
