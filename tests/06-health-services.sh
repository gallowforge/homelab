# shellcheck shell=bash
# The daily health check, second half: what it finds about the services
# (certificate, tailnet, resolvers, Home Assistant, updates, reminders) and the
# invariants it guards.
HC=$SBIN/homelab-health
check() { run "$HC" --dry-run; }
problems() { grep -c '^PROBLEM' <<< "$OUT" || true; }

# ---- certificate ------------------------------------------------------------------
estate_new; estate_healthy
t "the certificate is about to expire"
cert_pair 9; cp "$E/etc/homelab/certs/homelab.example-tailnet.ts.net.crt" "$FAKE/served.crt"; check
like "$OUT" "\[tls/high\] The certificate served on :8443 expires in [89] days"

t "renewed on disk, but the front door still serves the old one"
cert_pair 80; check
has "$OUT" "The front door serves an OLDER certificate"
has "$OUT" "sudo homelab-cert-renew --reload"

t "the front door is not serving TLS at all"
find "$FAKE" -name served.crt -delete; check
has "$OUT" "[tls/high] The front door is not serving TLS for homelab.example-tailnet.ts.net on :8443"

t "the certificate file is missing"
cert_pair 80; cp "$E/etc/homelab/certs/homelab.example-tailnet.ts.net.crt" "$FAKE/served.crt"
mv "$E/etc/homelab/certs/homelab.example-tailnet.ts.net.crt" "$E/crt.away"; check
has "$OUT" "The certificate file /etc/homelab/certs/homelab.example-tailnet.ts.net.crt is missing or unreadable"
mv "$E/crt.away" "$E/etc/homelab/certs/homelab.example-tailnet.ts.net.crt"

t "the port that is tested follows the stacks that are on"
setting HOMELAB_STACKS '"adguard caddy vaultwarden couchdb uptime-kuma watchtower"'; check
has "$(fake_calls)" "openssl s_client -connect 127.0.0.1:8445"

t "with Caddy's own CA there is no file to compare and no expiry to nag about"
setting HOMELAB_TLS internal; setting HOMELAB_TAILNET off
cert_pair 2; cp "$E/etc/homelab/certs/homelab.example-tailnet.ts.net.crt" "$FAKE/served.crt"; check
hasnt "$OUT" "[tls/"

# ---- tailnet ------------------------------------------------------------------------
estate_new; estate_healthy
t "the tailnet client is stopped"
printf '{"BackendState": "Stopped"}\n' > "$FAKE/tailscale-status.json"; check
has "$OUT" "[tailnet/high] The tailnet client's state is 'Stopped', not Running"
t "the node is offline"
printf '{"BackendState": "Running", "Self": {"Online": false}}\n' > "$FAKE/tailscale-status.json"; check
has "$OUT" "This node is not online on the tailnet"
t "the node key is about to expire"
printf '{"BackendState": "Running", "Self": {"Online": true, "KeyExpiry": "%s"}}\n' "$(date -u -d '+5 days' +%FT%TZ)" > "$FAKE/tailscale-status.json"; check
like "$OUT" "This node's tailnet key expires in [45] days"

# ---- the two resolvers ---------------------------------------------------------------
estate_new; estate_healthy
t "this server's resolver is silent: urgent"
mv "$FAKE/dig-127.0.0.1" "$FAKE/dig.away"; check
has "$OUT" "[dns/urgent] The resolver is not answering on 127.0.0.1:53"
mv "$FAKE/dig.away" "$FAKE/dig-127.0.0.1"

t "the second resolver is silent: this server is the only one"
mv "$FAKE/dig-192.0.2.1" "$FAKE/dig.away"; check
has "$OUT" "[dns/default] The second resolver (192.0.2.1) is not answering: this server is the only resolver right now"
mv "$FAKE/dig.away" "$FAKE/dig-192.0.2.1"

t "the two resolvers disagree about the front door's name"
echo 198.51.100.7 > "$FAKE/dig-192.0.2.1"; check
has "$OUT" "The two resolvers disagree about homelab.example-tailnet.ts.net (this server: 192.0.2.50; 192.0.2.1: 198.51.100.7"

t "one resolver by choice is not a finding"
setting HOMELAB_DNS_FALLBACK ""; check
eq "$(problems)" 0 "problems"

# ---- Home Assistant behind the front door ------------------------------------------
estate_new; estate_healthy
t "Home Assistant lost its trust in the proxy"
echo 400 > "$FAKE/curl-code"; check
has "$OUT" "Home Assistant answers 400 through the front door: it no longer trusts the proxy. http.trusted_proxies must include 172.30.0.0/24"
t "the proxy was banned"
echo 403 > "$FAKE/curl-code"; check
has "$OUT" "Home Assistant answers 403 through the front door: the proxy's address is banned"
t "Home Assistant itself is down"
echo 502 > "$FAKE/curl-code"; check
has "$OUT" "Home Assistant answers HTTP 502 through the front door"
echo 200 > "$FAKE/curl-code"
t "a banned address is listed"
printf '192.0.2.77:\n  banned_at: "2030-01-01T00:00:00"\n' > "$E/srv/homelab/homeassistant/config/ip_bans.yaml"; check
has "$OUT" "Home Assistant has banned: 192.0.2.77"

# ---- updates ---------------------------------------------------------------------
estate_new; estate_healthy
REL=$FAKE/body-$(printf '%s' 'https://api.github.com/repos/dani-garcia/vaultwarden/releases/latest' | tr -c 'A-Za-z0-9' '_')
t "a new MAJOR version of an image that follows :latest is announced at once"
printf '{"tag_name": "2.0.0", "published_at": "%s"}\n' "$(date -u -d '-1 day' +%FT%TZ)" > "$REL"; check
has "$OUT" "[updates/high] Vaultwarden 2.0.0 is a new MAJOR version (running 1.35.2), released 1 day(s) ago"
t "a minor release is quiet while the cooldown may still hold it"
printf '{"tag_name": "1.36.0", "published_at": "%s"}\n' "$(date -u -d '-4 days' +%FT%TZ)" > "$REL"; check
eq "$(problems)" 0 "problems"
t "a release that is still not applied after a week is reported"
printf '{"tag_name": "1.36.0", "published_at": "%s"}\n' "$(date -u -d '-9 days' +%FT%TZ)" > "$REL"; check
has "$OUT" "Vaultwarden runs 1.35.2 but 1.36.0 was released 9 days ago and is still not applied"
t "no network, no finding: an unreachable release feed is not an alert"
: > "$FAKE/curl-down"; check
hasnt "$OUT" "[updates/"
find "$FAKE" -name curl-down -delete
printf '{"tag_name": "1.35.2", "published_at": "2030-01-01T00:00:00Z"}\n' > "$REL"

for pm in "apt-get|echo 'Inst openssl [3.0-1] (3.0-2 stable [amd64])'" "checkupdates|echo 'openssl 3.0-1 -> 3.0-2'" "dnf|echo 'openssl.x86_64  3.0-2  updates'; exit 100"; do
  t "package updates that waited a week, on a host with ${pm%%|*}"
  estate_new; estate_healthy
  fakebin "${pm%%|*}" "${pm#*|}"
  run "$HC"
  eq "$(posts)" 0 "posts on the first day"
  echo $(( $(date +%s) - 8 * 86400 )) > "$E/var/lib/homelab/health/updates-waiting"; check
  has "$OUT" "[updates/low] 1 package update(s) have waited 8 days: openssl"
done

# ---- reminders -------------------------------------------------------------------
estate_new; estate_healthy
R=$E/etc/homelab/reminders.conf
t "a dated reminder is quiet until two weeks before"
printf '%s | domain example.com | renew at the registrar\n' "$(date -d '+20 days' +%F)" > "$R"; check
hasnt "$OUT" "[reminders/"
t "then it is an alert that says what to do"
printf '%s | domain example.com | renew at the registrar\n' "$(date -d '+10 days' +%F)" > "$R"; check
like "$OUT" "\[reminders/default\] domain example.com is due in (9|10) day\(s\) \([0-9-]+\)\. renew at the registrar"
t "and a loud one in the last three days and after"
printf '%s | domain example.com | renew at the registrar\n' "$(date -d '-2 days' +%F)" > "$R"; check
like "$OUT" "\[reminders/high\] domain example.com was due [12] day\(s\) ago"
t "a date nobody can read is itself reported"
printf 'next spring | plan | renew\n' > "$R"; check
has "$OUT" "reminders.conf: 'plan' has an unreadable date 'next spring'"
cp "$REPO/_host/etc/homelab/reminders.conf" "$R"

# ---- guards ----------------------------------------------------------------------
t "the settings file became readable by everyone"
chmod 644 "$E/etc/homelab/homelab.conf"; check
has "$OUT" "[guards/high] /etc/homelab/homelab.conf is mode 644"
chmod 640 "$E/etc/homelab/homelab.conf"
t "the archive directory became readable by others"
chmod 755 "$E/var/backups/homelab"; check
has "$OUT" "/var/backups/homelab is mode 755: the archives hold every database"
chmod 700 "$E/var/backups/homelab"
t "a stack's .env became readable by others"
chmod 644 "$E/srv/homelab/couchdb/.env"; check
has "$OUT" "Stack secrets readable by other accounts: couchdb/.env (644)"
chmod 600 "$E/srv/homelab/couchdb/.env"
t "the Docker port guard's rules were flushed"
: > "$FAKE/chain"; check
has "$OUT" "The Docker port guard's rules are missing from the DOCKER-USER chain"
"$SBIN/homelab-docker-guard" apply >/dev/null 2>&1

# ---- config drift ------------------------------------------------------------------
t "a host file edited by hand is drift"
echo "# edited on the server" >> "$E/usr/local/sbin/homelab-heartbeat"; check
has "$OUT" "[config-drift/low] Live host files differ from the repository"
has "$OUT" "DIFF    usr/local/sbin/homelab-heartbeat"
"$E/srv/homelab/_host/install.sh" --apply >/dev/null 2>&1
t "an uncommitted change in the checkout is drift too"
echo "# not committed" >> "$E/srv/homelab/caddy/Caddyfile"; check
has "$OUT" "/srv/homelab has 1 uncommitted change(s): the repository no longer says what is installed"
git -C "$E/srv/homelab" checkout -q -- caddy/Caddyfile

# ---- netprobe ----------------------------------------------------------------------
t "the connection samples stopped"
mkdir -p "$E/run/homelab"; echo x > "$E/run/homelab/netprobe.tsv"; touch -d '45 minutes ago' "$E/run/homelab/netprobe.tsv"; check
has "$OUT" "[netprobe/low] homelab-netprobe has written no sample for 45 min"
find "$E/run/homelab" -name netprobe.tsv -delete

