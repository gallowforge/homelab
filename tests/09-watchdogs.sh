# shellcheck shell=bash
# The small watchers: dead-man switch, unit-failure alerts, the off-server copy,
# certificate renewal, the Docker port guard, the operator's wake-up, and the
# connection probe.
logged() { cat "$FAKE/logger.log" 2>/dev/null; }

# ---- heartbeat: ping, or deliberately do not ------------------------------------
estate_new; estate_healthy
HB=$SBIN/homelab-heartbeat
"$SBIN/homelab-health" >/dev/null 2>&1; fake_reset

t "all well: one ping, and the URL goes to curl on stdin"
run "$HB"
eq "$RC" 0 "exit status"
has "$(fake_calls)" "curl GET url=https://hc.example.com/ping/00000000-0000-4000-8000-000000000000"
hasnt "$OUT" "hc.example.com"

t "the prober is unhealthy: the ping is withheld, with the reason"
container uptime-kuma running unhealthy 0; fake_reset
run "$HB"
eq "$RC" 1 "exit status"
has "$OUT" "uptime-kuma is 'unhealthy' - withholding heartbeat"
eq "$(grep -c '^curl' "$FAKE/calls.log")" 0 "pings"

t "planned work: with the maintenance flag the prober is not held against us"
: > "$E/run/homelab/maintenance"; fake_reset
run "$HB"
eq "$RC" 0 "exit status"
has "$OUT" "maintenance flag present - prober condition skipped"
eq "$(grep -c '^curl GET' "$FAKE/calls.log")" 1 "pings"
find "$E/run/homelab" -name maintenance -delete
container uptime-kuma running healthy 0

t "the daily health check stopped running: the ping is withheld"
touch -d '30 hours ago' "$E/var/lib/homelab/health/last-run"; fake_reset
run "$HB"
eq "$RC" 1 "exit status"
has "$OUT" "homelab-health has not completed a real run for 30h (limit 29h) - withholding heartbeat"
eq "$(grep -c '^curl' "$FAKE/calls.log")" 0 "pings"

t "a fresh install with no health run yet still pings"
find "$E/var/lib/homelab/health" -name last-run -delete; fake_reset
run "$HB"
eq "$RC" 0 "exit status"

t "without the prober stack there is nothing to gate on"
setting HOMELAB_STACKS '"adguard caddy vaultwarden"'; find "$FAKE/inspect" -name uptime-kuma -delete; fake_reset
run "$HB"
eq "$RC" 0 "exit status"
hasnt "$(fake_calls)" "docker inspect"

t "no URL: the switch is off, and that is not an error"
setting HOMELAB_HEARTBEAT_URL ""; fake_reset
run "$HB"
eq "$RC" 0 "exit status"
has "$OUT" "heartbeat is off"
eq "$(grep -c '^curl' "$FAKE/calls.log")" 0 "pings"

t "the ping cannot be sent: exit 1, so the unit shows it"
estate_new; estate_healthy; : > "$FAKE/curl-down"
run "$HB"
eq "$RC" 1 "exit status"
has "$OUT" "the heartbeat ping could not be sent"

# ---- a unit failed: one alert, quoting its own words ------------------------------
estate_new
FN=$SBIN/homelab-failure-notify
printf 'ok   adguard: adguard_x.tar.gz\nFAILED vaultwarden: required file /srv/homelab/vaultwarden/data/rsa_key.pem is missing - nothing pruned\nBACKUP RUN HAD FAILURES (1 of 7 sets, 2s).\n' > "$FAKE/journal"

t "the alert quotes the FAILED line and says where to read more"
run "$FN" homelab-backup.service
eq "$RC" 0 "exit status"
c=$(fake_calls)
has "$c" "[Title: homelab-backup.service failed on homelab]"
has "$c" "[Priority: high]"
has "$c" "FAILED vaultwarden: required file"
has "$c" "More: journalctl -u homelab-backup.service -n 80"
hasnt "$c" "ok   adguard"

t "the same unit failing again within 20 h is not a second push"
run "$FN" homelab-backup.service
eq "$(posts)" 1 "posts"

t "credentials in a failing unit's log never leave the server"
printf 'ERROR could not reach https://alex:hunter2hunter2@example.com/x\nERROR API_TOKEN=synthetic-not-a-secret rejected\n' > "$FAKE/journal"
fake_reset
run "$FN" homelab-health.service
hasnt "$(fake_calls)" "hunter2hunter2"
hasnt "$(fake_calls)" "synthetic-not-a-secret"
has "$(fake_calls)" "<redacted>"

t "a unit name that is not a unit name is refused"
fake_reset
run "$FN" 'x; touch /tmp/owned'
eq "$RC" 0 "exit status"
eq "$(posts)" 0 "posts"

t "the unit's next success sends the all-clear (what ExecStartPost runs)"
run "$FN" homelab-restore-drill.service; fake_reset
run "$SBIN/homelab-notify" --resolve unit-failed-homelab-restore-drill.service default "homelab-restore-drill.service OK again" "The latest run succeeded."
eq "$(posts)" 1 "posts"
has "$(fake_calls)" "[Title: homelab-restore-drill.service OK again]"

# ---- copies that leave the server ---------------------------------------------------
estate_new
P=$SBIN/homelab-backup-push
"$SBIN/homelab-backup" >/dev/null 2>&1; fake_reset

t "no mirror configured: nothing to do, and that is not an error"
run "$P"
eq "$RC" 0 "exit status"
has "$OUT" "HOMELAB_MIRRORS is empty: nothing to push"

t "every set travels except the ones held back"
setting HOMELAB_MIRRORS "alex@desktop.example.com:/srv/backups/homelab"
mkdir -p "$E/var/backups/homelab/adhoc/before-upgrade"
run "$P"
eq "$RC" 0 "exit status"
c=$(grep '^rsync' "$FAKE/calls.log")
has "$c" "/var/backups/homelab/vaultwarden"
has "$c" "/var/backups/homelab/platform"
hasnt "$c" "/var/backups/homelab/secrets"
hasnt "$c" "/var/backups/homelab/adhoc"
has "$c" "alex@desktop.example.com:/srv/backups/homelab/"
has "$OUT" "push: 1 destination(s) updated, 0 away, held back: secrets adhoc"

t "rsync is told to leave at home what is not a verified archive"
has "$c" " --exclude=*.partial "     # an archive that has not passed its checks yet
has "$c" " --exclude=.* "            # a link that is still being made

t "the copy never deletes at the destination, and arrives private"
hasnt "$c" "--delete"
has "$c" "--chmod=D700,F600"

t "a changed host key stops the push: strict checking is never switched off"
has "$(grep '^ssh' "$FAKE/calls.log")" "StrictHostKeyChecking=yes"

t "a successful push leaves the stamp the health check reads"
works test -s "$E/var/lib/homelab/mirror/alex@desktop.example.com"

t "a destination that is switched off is skipped, not failed"
setting HOMELAB_MIRRORS '"alex@desktop.example.com:/srv/backups/homelab sam@laptop.example.com:/Users/sam/backups"'
echo "sam@laptop.example.com" > "$FAKE/unreachable"; fake_reset
run "$P"
eq "$RC" 0 "exit status"
has "$OUT" "sam@laptop.example.com is not reachable: skipped"
has "$OUT" "push: 1 destination(s) updated, 1 away"

t "a reachable destination that fails is a failure"
: > "$FAKE/rsync-fail"
run "$P"
eq "$RC" 1 "exit status"
has "$OUT" "FAILED push: rsync to alex@desktop.example.com failed"
find "$FAKE" -name rsync-fail -delete

t "you choose which sets stay home"
setting HOMELAB_MIRROR_EXCLUDE '"secrets vaultwarden"'; fake_reset
run "$P"
c=$(grep '^rsync' "$FAKE/calls.log")
hasnt "$c" "/var/backups/homelab/vaultwarden"
has "$c" "/var/backups/homelab/couchdb"

t "a destination that is not user@host:/path is refused"
setting HOMELAB_MIRRORS "/mnt/usb"
run "$P"
eq "$RC" 1 "exit status"
has "$OUT" "'/mnt/usb' is not user@host:/path"

t "a machine that pulls records its copy with --stamp"
run "$P" --stamp nas.example.com
has "$OUT" "OK recorded a copy on 'nas.example.com'"
works test -s "$E/var/lib/homelab/mirror/nas.example.com"

# ---- certificate renewal --------------------------------------------------------------
estate_new
CR=$SBIN/homelab-cert-renew
t "tailscale: renew into the certificate directory, then force a reload"
run "$CR"
eq "$RC" 0 "exit status"
has "$OUT" "OK certificate for homelab.example-tailnet.ts.net renewed"
has "$OUT" "OK the front door reloaded its certificate"
eq "$(cat "$E/etc/homelab/certs/homelab.example-tailnet.ts.net.crt")" renewed-cert "certificate file"
eq "$(stat -c %a "$E/etc/homelab/certs/homelab.example-tailnet.ts.net.key")" 600 "mode of the key"
has "$(fake_calls)" "docker exec caddy caddy reload --config /etc/caddy/Caddyfile --force"

t "a failed renewal says why and does not reload"
: > "$FAKE/tailscale-cert-fail"; fake_reset
run "$CR"
eq "$RC" 1 "exit status"
has "$OUT" "FAILED cert: tailscale cert for homelab.example-tailnet.ts.net failed: tailscale cert: not logged in"
hasnt "$(fake_calls)" "caddy reload"
find "$FAKE" -name tailscale-cert-fail -delete

t "a reload that fails is a failure: an unloaded certificate is an expired one later"
: > "$FAKE/docker-exec-fail"
run "$CR"
eq "$RC" 1 "exit status"
has "$OUT" "FAILED cert: the front door did not reload"
find "$FAKE" -name docker-exec-fail -delete

t "files: nothing to renew here, and --reload is the one thing to run"
setting HOMELAB_TLS files; fake_reset
run "$CR"
eq "$RC" 0 "exit status"
has "$OUT" "renew the files in /etc/homelab/certs yourself, then run: homelab-cert-renew --reload"
hasnt "$(fake_calls)" "tailscale"
run "$CR" --reload
has "$(fake_calls)" "caddy reload --config /etc/caddy/Caddyfile --force"

t "internal: Caddy renews by itself"
setting HOMELAB_TLS internal; fake_reset
run "$CR"
eq "$RC" 0 "exit status"
eq "$(grep -c 'tailscale\|docker' "$FAKE/calls.log")" 0 "calls"

# ---- the Docker port guard --------------------------------------------------------------
estate_new
G=$SBIN/homelab-docker-guard
t "plan prints the four rules without touching anything"
run "$G" plan
eq "$(wc -l <<< "$OUT")" 4 "rules"
has "$OUT" "iptables -A DOCKER-USER -i eth0 -s 192.0.2.0/24 -m comment --comment homelab-docker-guard -j RETURN"
has "$OUT" "iptables -A DOCKER-USER -i eth0 -m conntrack --ctstate NEW -m comment --comment homelab-docker-guard -j DROP"
eq "$(grep -c '^iptables' "$FAKE/calls.log")" 0 "iptables calls"

t "the interface is detected from the default route, or set by hand"
FAKE_IFACE=enp5s0 run "$G" plan
has "$OUT" "-i enp5s0 -s 192.0.2.0/24"
setting HOMELAB_LAN_IFACE br0
FAKE_IFACE=enp5s0 run "$G" plan
has "$OUT" "-i br0 -s 192.0.2.0/24"
setting HOMELAB_LAN_IFACE ""

t "check fails before apply and passes after"
run "$G" check
eq "$RC" 1 "exit status"
has "$OUT" "FAILED guard: 0 of 4 rules in DOCKER-USER"
run "$G" apply
has "$OUT" "OK 4 guard rules in DOCKER-USER (LAN interface eth0, network 192.0.2.0/24)"
run "$G" check
eq "$RC" 0 "exit status"

t "apply is idempotent, keeps its rules on top, and leaves other people's rules alone"
echo "-A DOCKER-USER -s 198.51.100.9/32 -j DROP" >> "$FAKE/chain"
run "$G" apply; run "$G" apply
eq "$(grep -c 'homelab-docker-guard' "$FAKE/chain")" 4 "guard rules"
eq "$(grep -c '198.51.100.9' "$FAKE/chain")" 1 "someone else's rule"
eq "$(sed -n 5p "$FAKE/chain")" "-A DOCKER-USER -s 198.51.100.9/32 -j DROP" "order: ours first"
like "$(sed -n 1p "$FAKE/chain")" "RELATED,ESTABLISHED"
like "$(sed -n 4p "$FAKE/chain")" "ctstate NEW .* -j DROP"

t "clear removes only its own rules"
run "$G" clear
eq "$(grep -c 'homelab-docker-guard' "$FAKE/chain")" 0 "guard rules"
eq "$(grep -c '198.51.100.9' "$FAKE/chain")" 1 "someone else's rule"

t "switched off: apply does nothing"
setting HOMELAB_DOCKER_GUARD off; fake_reset
run "$G" apply
has "$OUT" "HOMELAB_DOCKER_GUARD is off: nothing applied"
eq "$(grep -c '^iptables' "$FAKE/calls.log")" 0 "iptables calls"

t "no LAN network in the settings: a clear message, not a broken rule"
setting HOMELAB_DOCKER_GUARD on; setting HOMELAB_LAN_SUBNET ""
run "$G" apply
eq "$RC" 78 "exit status"
has "$OUT" "HOMELAB_LAN_SUBNET is not set"

# ---- the AI operator: woken, never trusted with free text ---------------------------------
estate_new
OW=$SBIN/homelab-operator-wake; OS=$SBIN/homelab-operator-session
t "off by default: nothing is typed anywhere"
run "$OW" tick
eq "$RC" 0 "exit status"
eq "$(grep -c '^tmux' "$FAKE/calls.log")" 0 "tmux calls"
run "$OS"
has "$OUT" "HOMELAB_AGENT is off: no session wanted"
eq "$(grep -c '^tmux' "$FAKE/calls.log")" 0 "tmux calls"

setting HOMELAB_AGENT on; setting HOMELAB_AGENT_CMD "agent --resume"
echo "agent --resume" > "$FAKE/tmux-launch"
t "the session is created and the agent started with the configured command"
run "$OS"
eq "$RC" 0 "exit status"
has "$OUT" "created tmux session 'homelab-operator'"
has "$OUT" "started the agent in 'homelab-operator'"
has "$(fake_calls)" "tmux new-session -d -s homelab-operator -c $E/srv/homelab"
has "$(fake_calls)" "tmux send-keys -t homelab-operator -l -- agent --resume"

t "a second run finds it alive and does nothing"
fake_reset
run "$OS"
eq "$OUT" "" "output"
hasnt "$(fake_calls)" "send-keys"

t "on with no command: a plain configuration error"
setting HOMELAB_AGENT_CMD ""
run "$OS"
eq "$RC" 78 "exit status"
has "$OUT" "HOMELAB_AGENT is on but HOMELAB_AGENT_CMD is empty"
setting HOMELAB_AGENT_CMD "agent --resume"

t "the daily tick is one fixed line that points at the charter and says it is automated"
fake_reset
run "$OW" tick
c=$(grep 'send-keys' "$FAKE/calls.log" | head -n 1)
like "$c" "\[operator tick [0-9-]+\] Automated daily wake-up, not a message from the owner\. Follow /srv/homelab/docs/operator-charter\.md\."

t "an alert passes its key and title only, reduced to a safe character set"
fake_reset
# shellcheck disable=SC2016  # hostile text on purpose: it must arrive as harmless characters
run "$OW" alert 'health-dns' 'DNS down; $(reboot) `id` && rm -rf /'
c=$(grep 'send-keys' "$FAKE/calls.log" | head -n 1)
has "$c" "key=health-dns title=DNS down"
for ch in ';' '$' '`' '&' '(' ')'; do hasnt "${c#*title=}" "$ch"; done

t "an alert storm is one wake-up"
fake_reset
run "$OW" alert second-key "Second alert"
eq "$(grep -c 'send-keys' "$FAKE/calls.log")" 0 "lines typed"
has "$(logged)" "alert wake-up suppressed"

t "planned work: no alert wake-up while the maintenance flag is set"
find "$E/run/homelab" -name operator-last-alert-wake -delete
: > "$E/run/homelab/maintenance"; fake_reset
run "$OW" alert third-key "Third alert"
eq "$(grep -c 'send-keys' "$FAKE/calls.log")" 0 "lines typed"
find "$E/run/homelab" -name maintenance -delete

t "nothing is typed into a bare shell: the line would be executed"
echo bash > "$FAKE/tmux-session"; fake_reset
run "$OW" tick
eq "$(grep -c 'send-keys' "$FAKE/calls.log")" 0 "lines typed"
has "$(logged)" "the agent is not running in 'homelab-operator' (foreground: bash)"

t "no session at all: logged, never an error for the caller"
find "$FAKE" -name tmux-session -delete
run "$OW" tick
eq "$RC" 0 "exit status"
has "$(logged)" "no tmux session 'homelab-operator'"

t "--dry-run prints the line and sends nothing"
fake_reset
run "$OW" --dry-run tick
like "$OUT" "^\[operator tick "
eq "$(grep -c '^tmux' "$FAKE/calls.log")" 0 "tmux calls"

# ---- the connection probe: reading the evidence -------------------------------------------
estate_new
NP=$SBIN/homelab-netprobe
export NETPROBE_DATA=$E/np.tsv NETPROBE_IPS=$E/np-ips
history() { # history <days> <python body that may set lost, m, note for (t, n, g, ms)>
  python3 - "$NETPROBE_DATA" "$1" "$2" <<'PY'
import sys, time
path, days, body = sys.argv[1], int(sys.argv[2]), sys.argv[3]
now = int(time.time()); now -= now % 3600
base = {"router": ("lan", 1), "cloudflare": ("near", 17), "google": ("near", 37),
        "frankfurt": ("far", 146), "virginia": ("far", 220), "tokyo": ("far", 355)}
with open(path, "w") as f:
    for t in range(now - days * 86400, now, 120):
        for n, (g, ms) in base.items():
            lost, m, note = 0, ms, ""
            exec(body)
            f.write(f"{t}\t{n}\t{g}\t4\t{lost}\t{m}\t{note}\n")
PY
}
h3=$(date -d "@$(( $(date +%s) / 3600 * 3600 - 3 * 3600 ))" +%H:00)
h2=$(date -d "@$(( $(date +%s) / 3600 * 3600 - 2 * 3600 ))" +%H:00)

history 8 '
if now - 3 * 3600 <= t < now - 2 * 3600 and g == "far":
    lost, m = 1, (ms * 2 + 50 if n == "tokyo" else ms)
if now - 2 * 3600 <= t < now - 3600 and g == "lan":
    lost = 2'
t "loss only to far-away servers reads as the provider's long-distance routes"
run python3 "$NP" report 4
like "$(grep "^$h3 " <<< "$OUT")" "provider long-distance: far 25% loss"
like "$(grep "^$h3 " <<< "$OUT")" "slow: tokyo"
t "loss at the router reads as the home network or this server"
like "$(grep "^$h2 " <<< "$OUT")" "home network/server"
t "the summary names the last hour and the worst far hour"
run python3 "$NP" summary
has "$OUT" "last hour: all paths clean"
has "$OUT" "worst far hour $h3 25% loss"

t "history is trimmed to seven days"
python3 - "$NP" <<'PY'
import importlib.machinery, importlib.util, sys, time
loader = importlib.machinery.SourceFileLoader("np", sys.argv[1])
spec = importlib.util.spec_from_loader("np", loader); m = importlib.util.module_from_spec(spec); loader.exec_module(m)
m.trim(int(time.time()))
PY
eq "$(awk -v c=$(( $(date +%s) - 7 * 86400 - 10 )) '$1 < c' "$NETPROBE_DATA" | wc -l)" 0 "rows older than 7 days"
works test "$(wc -l < "$NETPROBE_DATA")" -gt 30000

history 2 '
if now - 3600 <= t < now - 1800 and g == "far":
    lost, m, note = 4, "", "dns"'
t "a failed lookup on this server is never counted as internet loss"
run python3 "$NP" summary
hasnt "$OUT" "provider"
has "$OUT" "24 h: all paths clean; own DNS failed 45x"

t "a hung lookup gives up fast, a dead one is no sample, a good one is remembered"
res=$(python3 - "$NP" <<'PY'
import importlib.machinery, importlib.util, socket, sys, time
loader = importlib.machinery.SourceFileLoader("np", sys.argv[1])
spec = importlib.util.spec_from_loader("np", loader); m = importlib.util.module_from_spec(spec); loader.exec_module(m)
class Conn:
    def close(self): pass
m.socket.create_connection = lambda addr, timeout=None: Conn()   # never opens a socket
def hang(*a, **k): time.sleep(30)
def fail(*a, **k): raise socket.gaierror("EAI_AGAIN")
m.RESOLVE_S = 0.2; m.GAP_S = 0
out = {}
m.socket.getaddrinfo = hang; t = time.time()
m.probe_one("frankfurt", "far", "far.example", 443, out, {"far.example": "192.0.2.1"})
print("hang", out["frankfurt"][3], out["frankfurt"][1], "fast" if time.time() - t < 2 else "slow")
m.socket.getaddrinfo = fail
m.probe_one("tokyo", "far", "far.example", 443, out, {})
print("noaddr", out["tokyo"][3], out["tokyo"][2])
m.socket.getaddrinfo = lambda *a, **k: [(0, 0, 0, "", ("192.0.2.9", 443))]
known = {}
m.probe_one("virginia", "far", "far.example", 443, out, known)
print("ok", repr(out["virginia"][3]), known.get("far.example"))
PY
)
has "$res" "hang dns-cached 0 fast"
has "$res" "noaddr dns None"
has "$res" "ok '' 192.0.2.9"

t "the router is the second resolver from the settings, else the default gateway"
router() { python3 -c "
import importlib.machinery, importlib.util, sys
l = importlib.machinery.SourceFileLoader('np', sys.argv[1]); s = importlib.util.spec_from_loader('np', l)
m = importlib.util.module_from_spec(s); l.exec_module(m); print(m.TARGETS[0][2])" "$NP"; }
eq "$(router)" 192.0.2.1 "router from HOMELAB_DNS_FALLBACK"
setting HOMELAB_DNS_FALLBACK 198.51.100.1
eq "$(router)" 198.51.100.1 "router after the setting changed"

t "planned work: no sample is written while the maintenance flag is set"
: > "$E/run/homelab/maintenance"; before=$(wc -l < "$NETPROBE_DATA")
run python3 "$NP" probe
eq "$RC" 0 "exit status"
eq "$(wc -l < "$NETPROBE_DATA")" "$before" "rows"
unset NETPROBE_DATA NETPROBE_IPS
