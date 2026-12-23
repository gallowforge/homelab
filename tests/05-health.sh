# shellcheck shell=bash
# The daily health check, first half: how findings become alerts, and what it
# finds about backups, containers and the machine itself.
HC=$SBIN/homelab-health
check() { run "$HC" --dry-run; }          # look, send nothing, write nothing
problems() { grep -c '^PROBLEM' <<< "$OUT" || true; }

estate_new; estate_healthy
t "a server in order is 'all healthy', and nothing is sent"
run "$HC"
eq "$RC" 0 "exit status"
has "$OUT" "all healthy (17 categories checked)"
eq "$(posts)" 0 "posts"

t "every category names the check file it lives in"
run "$HC" --list
eq "$(wc -l <<< "$OUT")" 17 "categories"
like "$OUT" "^backups +10-backups.sh"
like "$OUT" "^config-drift +70-guards.sh"

t "a real run stamps itself, a dry run writes nothing"
works test -s "$E/var/lib/homelab/health/last-run"
before=$(find "$E/var/lib/homelab/health" -type f -exec stat -c '%n %Y %s' {} + | sort)
sleep 1; check
eq "$(find "$E/var/lib/homelab/health" -type f -exec stat -c '%n %Y %s' {} + | sort)" "$before" "state after a dry run"

# ---- aggregation: one push per category ---------------------------------------
t "several findings in one category are ONE push, with the highest priority"
container vaultwarden exited none 0
container couchdb running unhealthy 0
find "$E/var/backups/homelab/kuma" -name 'kuma_*' -delete
fake_reset
run "$HC"
has "$OUT" "PROBLEM [containers/high] Container vaultwarden is exited"
has "$OUT" "PROBLEM [containers/high] Container couchdb is unhealthy"
has "$OUT" "PROBLEM [backups/high] Backup set 'kuma': its newest archive"
has "$OUT" "3 problem(s) in 2 of 17 categories"
eq "$(posts)" 2 "posts"
c=$(fake_calls)
has "$c" "[Title: homelab: containers]"
has "$c" "[Title: homelab: backups]"
like "$c" "data=Container vaultwarden is exited\\\\nContainer couchdb is unhealthy"

t "the next run with the same findings sends nothing new"
fake_reset
run "$HC"
eq "$(posts)" 0 "posts"

t "when a category clears, it gets one all-clear and the other stays open"
container vaultwarden running healthy 0 1.35.2
container couchdb running healthy 0
fake_reset
run "$HC"
eq "$(posts)" 1 "posts"
has "$(fake_calls)" "[Title: homelab: containers is fine again]"
fake_reset
run "$HC"
eq "$(posts)" 0 "posts on the run after"

t "the dry run says what it would send"
check
has "$OUT" "WOULD SEND [high] homelab: backups"
eq "$(posts)" 0 "posts"

t "the alert title carries the server's name"
setting HOMELAB_NAME attic
check
has "$OUT" "WOULD SEND [high] attic: backups"

# ---- backups and mirror -------------------------------------------------------
estate_new; estate_healthy
ST=$E/var/lib/homelab/backup-status
t "a set that was never verified"
mv "$ST/vaultwarden" "$ST/vaultwarden.away"; check
has "$OUT" "Backup set 'vaultwarden' has never been verified"
mv "$ST/vaultwarden.away" "$ST/vaultwarden"

t "a set whose last verified run is too old"
sed -i "s/^epoch=.*/epoch=$(( $(date +%s) - 49 * 3600 ))/" "$ST/couchdb"; check
has "$OUT" "Backup set 'couchdb': last verified run 49h ago (limit 48h)"
t "each set has its own limit"
sed -i "s/^epoch=.*/epoch=$(( $(date +%s) - 49 * 3600 ))/" "$ST/homeassistant"; check
hasnt "$OUT" "homeassistant"

t "the nightly timer is not active"
echo homelab-backup.timer > "$FAKE/inactive"; check
has "$OUT" "homelab-backup.timer is not active: no nightly backups"
: > "$FAKE/inactive"

t "the newest copy that left the server is too old"
estate_new; estate_healthy
echo $(( $(date +%s) - 40 * 3600 )) > "$E/var/lib/homelab/mirror/desktop.example.com"; check
has "$OUT" "[mirror/default] No copy of the backups left this server in 40h (limit 36h; the last one went to 'desktop.example.com')"

t "mirrors are configured but nothing ever left"
find "$E/var/lib/homelab/mirror" -type f -delete
setting HOMELAB_MIRRORS "alex@desktop.example.com:/srv/backups"; check
has "$OUT" "[mirror/default] No copy of the backups has left this server yet"

# ---- containers -----------------------------------------------------------------
estate_new; estate_healthy
t "Docker itself is not answering"
: > "$FAKE/docker-down"; check
has "$OUT" "[containers/urgent] Docker is not answering"
find "$FAKE" -name docker-down -delete

t "a declared container does not exist"
mv "$FAKE/inspect/caddy" "$FAKE/caddy.away"; check
has "$OUT" "Container caddy is MISSING (declared by stack 'caddy', does not exist)"
mv "$FAKE/caddy.away" "$FAKE/inspect/caddy"

t "a crash-restart since the last check is reported once"
run "$HC"
container watchtower running healthy 3; check
has "$OUT" "Container watchtower crashed and was restarted 3x since the last check"
run "$HC"; check
hasnt "$OUT" "watchtower"

t "a stack in the settings with no compose file"
setting HOMELAB_STACKS '"adguard caddy vaultwarden couchdb uptime-kuma watchtower homeassistant wiki"'; check
has "$OUT" "Stack 'wiki' is in HOMELAB_STACKS but /srv/homelab/wiki/docker-compose.yml does not exist"

# ---- the machine ----------------------------------------------------------------
estate_new; estate_healthy
t "memory nearly gone"
printf 'MemTotal:       32000000 kB\nMemAvailable:     150000 kB\n' > "$FAKE/proc/meminfo"; check
has "$OUT" "[memory/high] Only 146 MB of memory available of 31250 MB"
printf 'MemTotal:       32000000 kB\nMemAvailable:   24000000 kB\n' > "$FAKE/proc/meminfo"

t "the disk is filling up, in bytes or in inodes"
echo "91 12" > "$FAKE/df"; check
has "$OUT" "[storage/high] Root filesystem 91% full"
echo "40 93" > "$FAKE/df"; check
has "$OUT" "Root filesystem inodes 93% used"
echo "40 -" > "$FAKE/df"; check       # a filesystem without inode counts
eq "$(problems)" 0 "problems"
find "$FAKE" -name df -delete

t "the root filesystem went read-only"
echo "ro,relatime" > "$FAKE/mount-options"; check
has "$OUT" "[storage/urgent] Root filesystem is mounted READ-ONLY"
find "$FAKE" -name mount-options -delete

t "the kernel logged disk errors since the last run"
printf 'nvme0n1: I/O error, dev nvme0n1, sector 123456 op 0x0:(READ)\nusb 1-1: new high-speed USB device\nBTRFS error (device dm-0): bdev errs: wr 0, rd 4\n' > "$FAKE/journal-kernel"; check
has "$OUT" "The kernel reported 2 disk, filesystem or power event(s) since the last check"
: > "$FAKE/journal-kernel"

t "the machine is too hot"
echo 91000 > "$FAKE/sys/class/thermal/thermal_zone0/temp"; check
has "$OUT" "[thermal/high] Temperature is 91 C (limit 85)"
echo 41000 > "$FAKE/sys/class/thermal/thermal_zone0/temp"

t "a host with no temperature sensor at all is not a finding"
mv "$FAKE/sys/class" "$FAKE/sys/class.away"; check
eq "$(problems)" 0 "problems"
mv "$FAKE/sys/class.away" "$FAKE/sys/class"

t "board-specific: without vcgencmd nothing about throttling is checked"
check
hasnt "$OUT" "throttled"
hasnt "$(fake_calls)" "vcgencmd"

t "board-specific: a Raspberry Pi that is throttled now"
fakebin vcgencmd 'echo "throttled=0x50005"'; check
has "$OUT" "[thermal/high] The board is throttled NOW (get_throttled=0x50005"
t "board-specific: a Raspberry Pi that was under-voltage earlier this boot"
fakebin vcgencmd 'echo "throttled=0x50000"'; check
has "$OUT" "[thermal/default] The board was throttled or under-voltage earlier this boot"
t "board-specific: a healthy Raspberry Pi"
fakebin vcgencmd 'echo "throttled=0x0"'; check
eq "$(problems)" 0 "problems"
nobin vcgencmd

# ---- units and reboot -----------------------------------------------------------
estate_new; estate_healthy
t "a failed unit"
echo "homelab-cert-renew.service loaded failed failed Renew" > "$FAKE/failed-units"; check
has "$OUT" "[units/default] Failed systemd units: homelab-cert-renew.service"
: > "$FAKE/failed-units"

t "an installed timer that is not active"
echo homelab-restore-drill.timer > "$FAKE/inactive"; check
has "$OUT" "Timer homelab-restore-drill.timer is installed but not active"
: > "$FAKE/inactive"

t "the maintenance flag was forgotten"
: > "$E/run/homelab/maintenance"; check
eq "$(problems)" 0 "problems while it is fresh"
touch -d '13 hours ago' "$E/run/homelab/maintenance"; check
has "$OUT" "The maintenance flag has been set for 13h"
find "$E/run/homelab" -name maintenance -delete

t "a reboot is pending: quiet for a week, then one low-priority note"
mkdir -p "$E/var/run"; : > "$E/var/run/reboot-required"
run "$HC"
eq "$(posts)" 0 "posts in the first week"
echo $(( $(date +%s) - 8 * 86400 )) > "$E/var/lib/homelab/health/reboot-pending"; check
has "$OUT" "[reboot/low] A reboot has been pending for 8 days (packages asked for it)"
find "$E/var/run" -name reboot-required -delete
run "$HC"
refuses test -e "$E/var/lib/homelab/health/reboot-pending"

t "a reboot is pending on a distribution with needs-restarting"
fakebin needs-restarting 'exit 1'
echo $(( $(date +%s) - 9 * 86400 )) > "$E/var/lib/homelab/health/reboot-pending"; check
has "$OUT" "A reboot has been pending for 9 days (needs-restarting -r says so)"
nobin needs-restarting

t "a reboot is pending because the running kernel was replaced"
mkdir -p "$E/usr/lib/modules/0.0.0-not-the-running-kernel"
echo $(( $(date +%s) - 9 * 86400 )) > "$E/var/lib/homelab/health/reboot-pending"; check
like "$OUT" "A reboot has been pending for 9 days \(the running kernel .* is no longer installed\)"
find "$E/usr/lib/modules" -depth -delete

# ---- the checker itself -------------------------------------------------------------
t "a check you add is run: one file, no change to the runner"
estate_new; estate_healthy
mkdir -p "$E/checks"; cp "$HOMELAB_LIB"/checks/*.sh "$E/checks/"
# shellcheck disable=SC2016  # the body of a check file: expanded when it is sourced
printf 'category printer\n[ -e "$HL_ROOT/printer-jam" ] && problem printer low "The printer is jammed"\n' > "$E/checks/80-printer.sh"
: > "$E/printer-jam"
HOMELAB_HEALTH_CHECKS=$E/checks run "$HC" --dry-run
has "$OUT" "PROBLEM [printer/low] The printer is jammed"
has "$OUT" "1 problem(s) in 1 of 18 categories"

t "no check files at all is a failure of the checker, not 'all healthy'"
mkdir -p "$E/empty"
HOMELAB_HEALTH_CHECKS=$E/empty run "$HC" --dry-run
eq "$RC" 2 "exit status"
