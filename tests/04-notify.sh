# shellcheck shell=bash
# The notifier: where a message goes, one push per incident, one all-clear,
# and never a failure of its own.
estate_new
N=$SBIN/homelab-notify
NS=$E/var/lib/homelab/notify
logged() { cat "$FAKE/logger.log" 2>/dev/null; }
# since <key> <seconds>: pretend the last delivery (and attempt) of <key> was that long ago
since() {
  local now; now=$(date +%s)
  sed -i "s/^last_ok=[1-9].*/last_ok=$((now - $2))/; s/^last_try=.*/last_try=$((now - $2))/" "$NS/$1"
}

# ---- ntfy -------------------------------------------------------------------
t "ntfy: one POST to the topic URL with title, priority and tags"
run "$N" high "Backup failed" "the vaultwarden set did not verify"
eq "$RC" 0 "exit status"
eq "$(posts)" 1 "posts"
c=$(fake_calls)
has "$c" "url=https://ntfy.example.com/homelab-alerts-example"
has "$c" "[Title: Backup failed]"
has "$c" "[Priority: high]"
has "$c" "[Tags: rotating_light]"
has "$c" "data=the vaultwarden set did not verify"
has "$(logged)" 'sent prio=high title="Backup failed" http=200 attempts=1'

t "the endpoint never reaches the journal"
hasnt "$(logged)" "ntfy.example.com"
hasnt "$(logged)" "homelab-alerts-example"

t "the endpoint is handed to curl on stdin, never as an argument"
cat > "$FAKE/bin/curl" <<'SH'
#!/bin/bash
printf '%s\n' "$*" >> "$FAKE/curl-argv"
exec "$REPO/tests/fakes/curl" "$@"
SH
chmod +x "$FAKE/bin/curl"
run "$N" default "Argv check" "body"
hasnt "$(cat "$FAKE/curl-argv")" "example.com"
has "$(cat "$FAKE/curl-argv")" "--config -"
nobin curl

t "an unknown priority becomes default; a newline cannot split the title header"
fake_reset
run "$N" loudest $'Line one\nInjected: yes' "body"
c=$(fake_calls)
has "$c" "[Priority: default]"
has "$c" "[Title: Line oneInjected: yes]"

# ---- webhook ----------------------------------------------------------------
t "webhook: one JSON object with every field"
setting HOMELAB_NOTIFY webhook
setting HOMELAB_NOTIFY_URL https://hooks.example.com/homelab
fake_reset
run "$N" --key disk-full urgent "Disk full" 'root is 97% "full"'
c=$(fake_calls)
has "$c" "url=https://hooks.example.com/homelab"
has "$c" "[Content-Type: application/json]"
body=$(sed -n 's/.* data=//p' <<< "$c")
eq "$(jq -r .title <<< "$body")" "Disk full" "title"
eq "$(jq -r .message <<< "$body")" 'root is 97% "full"' "message"
eq "$(jq -r .priority <<< "$body")" urgent "priority"
eq "$(jq -r .key <<< "$body")" disk-full "key"
eq "$(jq -r .host <<< "$body")" homelab "host"
eq "$(jq -r .resolved <<< "$body")" false "resolved"

t "webhook: the all-clear says resolved"
fake_reset
run "$N" --resolve disk-full default "Disk fine again" "root is 40% full"
body=$(sed -n 's/.* data=//p' <<< "$(fake_calls)")
eq "$(jq -r .resolved <<< "$body")" true "resolved"

# ---- off, and broken settings -------------------------------------------------
t "off: nothing is sent, the line still reaches the journal"
setting HOMELAB_NOTIFY off
fake_reset; : > "$FAKE/logger.log"
run "$N" high "Quiet" "body"
eq "$RC" 0 "exit status"
eq "$(posts)" 0 "posts"
has "$(logged)" 'not sent (HOMELAB_NOTIFY=off) prio=high title="Quiet"'

t "a missing endpoint is logged and never fails the caller"
setting HOMELAB_NOTIFY ntfy; setting HOMELAB_NOTIFY_URL ""
run "$N" high "No endpoint" "body"
eq "$RC" 0 "exit status"
eq "$(posts)" 0 "posts"
has "$(logged)" "HOMELAB_NOTIFY_URL is empty"

t "an endpoint that is not a URL is refused"
setting HOMELAB_NOTIFY_URL "file:///etc/passwd"
run "$N" high "Bad endpoint" "body"
eq "$(posts)" 0 "posts"
has "$(logged)" "is not an http(s) URL"

t "a missing or invalid settings file never fails the caller"
mv "$E/etc/homelab/homelab.conf" "$E/etc/homelab/homelab.conf.away"
run "$N" high "No settings" "body"
eq "$RC" 0 "exit status"
has "$(logged)" "missing or invalid - NOT sent: No settings"
mv "$E/etc/homelab/homelab.conf.away" "$E/etc/homelab/homelab.conf"

# ---- one incident, one push ---------------------------------------------------
estate_new; NS=$E/var/lib/homelab/notify
t "the same key is sent once, however often the watchdog fires"
for _ in 1 2 3 4 5; do run "$N" --key vault-down --every 6 high "Vault down" "no answer"; done
eq "$(posts)" 1 "posts"
has "$(logged)" "suppressed key=vault-down"

t "a different key is a different incident"
run "$N" --key dns-down --every 6 urgent "DNS down" "no answer"
eq "$(posts)" 2 "posts"

t "the alert repeats after its interval while the problem persists"
since vault-down $((6 * 3600 + 5))
run "$N" --key vault-down --every 6 high "Vault down" "still no answer"
eq "$(posts)" 3 "posts"

t "--every 0 means once until resolved, whatever the time"
run "$N" --key once --every 0 high "Once" "body"
since once $((40 * 86400))
run "$N" --key once --every 0 high "Once" "body"
eq "$(posts)" 4 "posts"

# ---- the all-clear ------------------------------------------------------------
t "resolve sends exactly one all-clear for an incident that was delivered"
fake_reset
run "$N" --resolve vault-down default "Vault fine again" "answering"
eq "$(posts)" 1 "posts"
has "$(fake_calls)" "[Title: Vault fine again]"
has "$(fake_calls)" "[Tags: warning]"
refuses test -e "$NS/vault-down"
run "$N" --resolve vault-down default "Vault fine again" "answering"
eq "$(posts)" 1 "posts after a second resolve"

t "resolve with no open incident sends nothing and writes nothing"
fake_reset; : > "$FAKE/logger.log"
before=$(find "$NS" -type f | sort | xargs -r stat -c '%n %Y')
run "$N" --resolve never-opened default "Fine" "body"
eq "$(posts)" 0 "posts"
eq "$(logged)" "" "journal lines"
eq "$(find "$NS" -type f | sort | xargs -r stat -c '%n %Y')" "$before" "state files"

t "an alert that never arrived gets no all-clear"
echo 500 > "$FAKE/curl-code"
run "$N" --key lost --every 6 high "Lost" "body"
has "$(logged)" 'FAILED prio=high key=lost title="Lost" http=500 attempts=3'
echo 200 > "$FAKE/curl-code"; fake_reset
run "$N" --resolve lost default "Lost fine again" "body"
eq "$(posts)" 0 "posts"
has "$(logged)" "closed key=lost (its alert had never been delivered, so no all-clear sent)"
refuses test -e "$NS/lost"

t "after an all-clear the next failure is a new incident and is sent at once"
run "$N" --key flap --every 20 high "Flap" "down"
run "$N" --resolve flap default "Flap fine" "up"
fake_reset
run "$N" --key flap --every 20 high "Flap" "down again"
eq "$(posts)" 1 "posts"

# ---- delivery failures --------------------------------------------------------
estate_new; NS=$E/var/lib/homelab/notify
t "a server error is retried three times, then given up without failing"
echo 503 > "$FAKE/curl-code"
run "$N" --key retry --every 6 high "Retry" "body"
eq "$RC" 0 "exit status"
eq "$(posts)" 3 "attempts"

t "a failed alert is not retried on every call, only after 30 minutes"
run "$N" --key retry --every 6 high "Retry" "body"
eq "$(posts)" 3 "attempts"
has "$(logged)" "last attempt failed 0 min ago; retry after 30 min"
now=$(date +%s); sed -i "s/^last_try=.*/last_try=$((now - 1900))/" "$NS/retry"
echo 200 > "$FAKE/curl-code"
run "$N" --key retry --every 6 high "Retry" "body"
eq "$(posts)" 4 "attempts"
has "$(logged)" 'sent prio=high key=retry title="Retry" http=200 attempts=1'

t "a transient error followed by success is one delivered alert"
fake_reset; printf '502\n200\n' > "$FAKE/curl-seq"
run "$N" --key blip --every 6 high "Blip" "body"
eq "$(posts)" 2 "attempts"
has "$(logged)" 'sent prio=high key=blip title="Blip" http=200 attempts=2'

t "a rate limit (429) is not retried: retrying makes it worse"
fake_reset; echo 429 > "$FAKE/curl-code"
run "$N" --key limited --every 6 high "Limited" "body"
eq "$(posts)" 1 "attempts"
echo 200 > "$FAKE/curl-code"

t "no network at all never fails the caller"
: > "$FAKE/curl-down"; fake_reset
run "$N" --key offline --every 6 high "Offline" "body"
eq "$RC" 0 "exit status"
has "$(logged)" 'FAILED prio=high key=offline title="Offline" http=000 attempts=3'
find "$FAKE" -name curl-down -delete

t "a failing all-clear is retried later, and the incident stays open until it arrives"
run "$N" --key clear-later --every 6 high "Clear later" "down"
echo 503 > "$FAKE/curl-code"
run "$N" --resolve clear-later default "Fine" "up"
works test -e "$NS/clear-later"
has "$(logged)" "FAILED all-clear key=clear-later"
fake_reset
run "$N" --resolve clear-later default "Fine" "up"
eq "$(posts)" 0 "attempts within the 30 minutes"
echo 200 > "$FAKE/curl-code"
now=$(date +%s); sed -i "s/^clear_try=.*/clear_try=$((now - 1900))/" "$NS/clear-later"
run "$N" --resolve clear-later default "Fine" "up"
eq "$(posts)" 1 "attempts after 30 minutes"
refuses test -e "$NS/clear-later"

# ---- the key is a file name ---------------------------------------------------
t "a hostile key cannot leave the state directory"
run "$N" --key "../../../../escaped" --every 6 high "Path" "body"
run "$N" --key "/etc/absolute" --every 6 high "Path" "body"
refuses test -e "$E/escaped"
eq "$(find "$E" -name 'escaped' -not -path "$NS/*" | wc -l)" 0 "files outside the state directory"
eq "$(find "$NS" -maxdepth 1 -type f -name '*escaped*' | wc -l)" 1 "state file inside it"

t "state files hold four numbers and nothing else"
like "$(cat "$NS/offline")" "^opened=[0-9]+"
eq "$(cat "$NS"/* | grep -vcE '^(opened|last_ok|last_try|clear_try)=[0-9]+$')" 0 "unexpected lines"

# ---- the operator is woken only when there is one -----------------------------
t "with the AI operator off nothing is woken"
# shellcheck disable=SC2016  # the body of a script: expanded when it runs, not here
printf '#!/bin/bash\necho "WAKE $*" >> "$FAKE/wakes"\n' > "$E/wake"; chmod +x "$E/wake"
export HOMELAB_OPERATOR_WAKE=$E/wake
run "$N" --key no-agent --every 6 high "No agent" "body"; sleep 0.3
refuses test -e "$FAKE/wakes"

t "with it on, a new alert wakes it once; a repeat and a low-priority note do not"
setting HOMELAB_AGENT on; setting HOMELAB_AGENT_CMD "agent --resume"
run "$N" --key agent-1 --every 6 high "Agent one" "body"; sleep 0.3
run "$N" --key agent-1 --every 6 high "Agent one" "body"; sleep 0.3
run "$N" --key agent-2 --every 6 low "Agent two" "body"; sleep 0.3
eq "$(cat "$FAKE/wakes")" "WAKE alert agent-1 Agent one" "wake-ups"
unset HOMELAB_OPERATOR_WAKE
