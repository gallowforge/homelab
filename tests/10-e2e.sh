# shellcheck shell=bash
# The end-to-end steps CI runs on a hosted runner (ci/e2e/), run here as far as
# they can go without root and Docker: against the synthetic estate, with the
# fake systemctl executing the installed units. What this cannot prove - real
# containers, real systemd, a real HTTP endpoint - is exactly what the CI job
# adds.
estate_new
# A fresh machine: nothing installed, no settings file, no state.
find "$E/etc/homelab" -maxdepth 1 -type f -delete
find "$E/var/lib/homelab" -mindepth 1 -delete
find "$E/srv/homelab" -maxdepth 2 -name .env -delete
export E2E_ROOT=$E E2E_REPO=/srv/homelab E2E_SUDO="" E2E_ALERTS=$E/alerts.jsonl E2E_WAIT=6 E2E_SETTLE=0
# No unit is enabled yet.
sed -n 's|^etc/systemd/system/\([^ ]*\) .*|\1|p' "$REPO/_host/MANIFEST" > "$FAKE/disabled"
S=$REPO/ci/e2e
# "Docker brought the stacks up": the three containers are there and healthy,
# and the front door serves a certificate for the name.
for c in caddy vaultwarden couchdb; do container "$c" running healthy 0; done
cert_pair 30 homelab.example.com; mv "$E/etc/homelab/certs/homelab.example.com.crt" "$FAKE/served.crt"
find "$E/etc/homelab/certs" -type f -delete
# The webhook endpoint: whatever the notifier posts is appended to the alert log,
# as ci/fake-notifier.py does on a runner.
cat > "$FAKE/bin/curl" <<'SH'
#!/bin/bash
data=""; url=""; args=("$@")
while [ $# -gt 0 ]; do
  case "$1" in
    --data-raw) data=$2; shift ;;
    --config) IFS= read -r line; url=${line#url = }; url=${url//\"/} ;;
  esac
  shift
done
if [ -n "$data" ] && [ "$url" = "http://127.0.0.1:8099/alerts" ]; then
  printf '%s\n' "$data" >> "$E2E_ALERTS"
  printf 'url = "%s"\n' "$url" | "$REPO/tests/fakes/curl" "${args[@]}"
  exit $?
fi
exec "$REPO/tests/fakes/curl" "${args[@]}"
SH
chmod +x "$FAKE/bin/curl"

for s in 10-settings 20-install 30-stacks 40-backup 50-drill 60-health 70-alert 80-drift; do
  t "e2e step $s passes"
  run "$S/$s.sh"
  eq "$RC" 0 "exit status (output: $(tail -n 6 <<< "$OUT" | tr '\n' '|'))"
  case "$s" in
    10-settings)
      has "$OUT" "RESULT: settings OK"
      eq "$(stat -c %a "$E/etc/homelab/homelab.conf")" 640 "mode of the settings file" ;;
    20-install)
      has "$OUT" "RESULT: bootstrap complete"
      has "$OUT" "OK 4 guard rules in DOCKER-USER"
      works test -x "$E/usr/local/sbin/homelab-backup" ;;
    30-stacks)
      has "$OUT" "healthy: vaultwarden"
      has "$(fake_calls)" "docker compose --env-file $E/etc/homelab/homelab.conf --project-directory $E/srv/homelab/caddy up -d"
      has "$(fake_calls)" "compose-env domain=homelab.example.com tls=internal" ;;
    40-backup)
      like "$OUT" "backup run OK: 4 sets in [0-9]+s"
      has "$OUT" "verified: vaultwarden -> vaultwarden_" ;;
    50-drill)
      like "$OUT" "restore drill: 4 passed, 0 failed" ;;
    70-alert)
      has "$OUT" "alerts received: 2 (one failure, one all-clear)"
      eq "$(wc -l < "$E/alerts.jsonl")" 2 "lines at the endpoint"
      eq "$(jq -r .title "$E/alerts.jsonl" | tr '\n' '|')" "homelab-backup.service failed on ci|homelab-backup.service OK again|" "alert titles"
      eq "$(jq -r .resolved "$E/alerts.jsonl" | tr '\n' ' ')" "false true " "resolved flags" ;;
    80-drift)
      has "$OUT" "RESULT: no drift" ;;
  esac
done

t "the units did the alerting: failure -> OnFailure unit -> notifier, success -> ExecStartPost"
eq "$(sort -u "$FAKE/failed-runs" | tr '\n' ' ')" "homelab-backup.service " "units that failed during the run"
has "$(fake_calls)" "systemctl start homelab-backup.service"

t "a step that finds a problem stops with a sentence, not a stack trace"
mv "$E/var/backups/homelab/couchdb" "$E/couchdb.away"; mkdir "$E/var/backups/homelab/couchdb"
run "$S/50-drill.sh"
refuses test "$RC" = 0
has "$OUT" "E2E FAILED: the restore drill failed"
has "$OUT" "FAIL couchdb: no archive in /var/backups/homelab/couchdb"
find "$E/var/backups/homelab/couchdb" -depth -delete; mv "$E/couchdb.away" "$E/var/backups/homelab/couchdb"

t "the alert step fails when a second alert sneaks in"
: > "$E/alerts.jsonl"
echo '{"title":"stray","message":"x","priority":"low","key":"k","host":"ci","resolved":false}' >> "$E/alerts.jsonl"
run "$S/70-alert.sh"
refuses test "$RC" = 0
has "$OUT" "E2E FAILED: expected 0 alerts so far"
unset E2E_ROOT E2E_REPO E2E_SUDO E2E_ALERTS E2E_WAIT E2E_SETTLE

# ---- the endpoint CI counts alerts at ----------------------------------------------
t "the fake notifier logs a well-formed alert and refuses anything else"
res=$(PATH=$PLAIN python3 - "$REPO/ci/fake-notifier.py" "$TEST_TMP/notifier.$$.jsonl" <<'PY'
import json, subprocess, sys, urllib.error, urllib.request
script, log = sys.argv[1], sys.argv[2]
p = subprocess.Popen([sys.executable, script, "--port", "0", "--log", log], stdout=subprocess.PIPE, text=True)
port = p.stdout.readline().strip().rsplit(":", 1)[1]
def post(body):
    req = urllib.request.Request(f"http://127.0.0.1:{port}/alerts", data=body, headers={"Content-Type": "application/json"})
    try:
        return urllib.request.urlopen(req, timeout=5).status
    except urllib.error.HTTPError as e:
        return e.code
good = {"title": "t", "message": "m", "priority": "high", "key": "k", "host": "ci", "resolved": False}
print("good", post(json.dumps(good).encode()))
print("notjson", post(b"Title: x"))
bad = dict(good); del bad["resolved"]
print("missing", post(json.dumps(bad).encode()))
print("health", urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=5).status)
p.terminate(); p.wait(5)
print("lines", sum(1 for _ in open(log)))
PY
)
has "$res" "good 200"
has "$res" "notjson 400"
has "$res" "missing 400"
has "$res" "health 200"
has "$res" "lines 1"
