# shellcheck shell=bash
# Optional parts are really optional: with one switched off the installer
# reports no drift, the health check reports healthy, and nothing of that part
# is called.
HC=$SBIN/homelab-health

# name | settings that switch it off (semicolon separated)
for part in "tailnet|HOMELAB_TAILNET=off;HOMELAB_TLS=internal" "notify|HOMELAB_NOTIFY=off" "heartbeat|HOMELAB_HEARTBEAT_URL=" \
            "mirror|HOMELAB_MIRRORS=" "agent|HOMELAB_AGENT=off" "guard|HOMELAB_DOCKER_GUARD=off" "second resolver|HOMELAB_DNS_FALLBACK=" \
            "homeassistant|HOMELAB_STACKS=\"adguard caddy vaultwarden couchdb uptime-kuma watchtower\""; do
  t "optional part off: ${part%%|*} - installs, checks and reports healthy"
  estate_new
  IFS=';' read -r -a kvs <<< "${part#*|}"
  for kv in "${kvs[@]}"; do setting "${kv%%=*}" "${kv#*=}"; done
  git -C "$E/srv/homelab" status --porcelain | grep -q . && fail "the estate checkout is dirty"
  estate_healthy
  case "${part%%|*}" in
    tailnet) find "$FAKE" -name tailscale-status.json -delete ;;
    guard) : > "$FAKE/chain" ;;
    mirror) find "$E/var/lib/homelab/mirror" -type f -delete ;;
    "second resolver") find "$FAKE" -name 'dig-192.0.2.1' -delete ;;
    homeassistant) find "$FAKE/inspect" -name homeassistant -delete ;;
  esac
  run "$E/srv/homelab/_host/install.sh"
  eq "$RC" 0 "exit status of the drift check"
  has "$OUT" "RESULT: no drift"
  run "$HC"
  eq "$RC" 0 "exit status of the health check"
  has "$OUT" "all healthy (17 categories checked)"
  run "$SBIN/homelab" doctor
  has "$OUT" "RESULT: settings OK"
done

t "everything optional off at once is still a healthy server"
estate_new
setting HOMELAB_TAILNET off; setting HOMELAB_TLS internal; setting HOMELAB_NOTIFY off; setting HOMELAB_HEARTBEAT_URL ""
setting HOMELAB_MIRRORS ""; setting HOMELAB_AGENT off; setting HOMELAB_DOCKER_GUARD off; setting HOMELAB_DNS_FALLBACK ""
setting HOMELAB_STACKS '"adguard caddy vaultwarden couchdb uptime-kuma watchtower"'
estate_healthy
find "$FAKE" \( -name tailscale-status.json -o -name 'dig-192.0.2.1' -o -name chain \) -delete
find "$FAKE/inspect" -name homeassistant -delete
find "$E/var/lib/homelab/mirror" -type f -delete
run "$HC"
has "$OUT" "all healthy (17 categories checked)"
has "$OUT" "mirror: off"
eq "$(posts)" 0 "posts"
eq "$(grep -c 'tailscale\|iptables' "$FAKE/calls.log")" 0 "calls to tools of parts that are off"

