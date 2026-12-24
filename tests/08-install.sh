# shellcheck shell=bash
# The MANIFEST-driven installer: drift detection, and an --apply that cannot
# install what the repository does not say.
estate_new
I=$E/srv/homelab/_host/install.sh
R=$E/srv/homelab
commit() { git -C "$R" -c user.name=Alex -c user.email=alex@example.com commit -q -am "$1"; }

t "a new server is all drift: every file is MISSING"
run "$I"
eq "$RC" 1 "exit status"
has "$OUT" "MISSING usr/local/sbin/homelab-backup"
has "$OUT" "RESULT: DRIFT (see above)"

t "--apply installs everything, with the modes the MANIFEST names"
run "$I" --apply
eq "$RC" 0 "exit status"
eq "$(stat -c %a "$E/usr/local/sbin/homelab-backup")" 755 "mode of a script"
eq "$(stat -c %a "$E/etc/systemd/system/homelab-backup.timer")" 644 "mode of a unit"
works test -f "$E/usr/local/lib/homelab/checks/10-backups.sh"
has "$OUT" "systemctl daemon-reload done"
has "$(fake_calls)" "systemctl daemon-reload"

t "files are copies, never links into a directory a user can write"
eq "$(find "$E/usr/local" "$E/etc/systemd" -type l | wc -l)" 0 "symlinks installed"

t "after --apply there is no drift"
run "$I"
eq "$RC" 0 "exit status"
has "$OUT" "RESULT: no drift"
hasnt "$OUT" "MISSING"

t "site values are filled in at install time; the repository holds only tokens"
has "$(cat "$E/etc/systemd/system/homelab-backup.service")" "Documentation=file:///srv/homelab/docs/backups-and-restore.md"
has "$(cat "$R/_host/etc/systemd/system/homelab-backup.service")" "file://@@REPO@@/docs/"
eq "$(grep -rl '@@[A-Z]*@@' "$E/etc" "$E/usr/local" | wc -l)" 0 "installed files that still hold a token"

t "moving the checkout is one setting, and the installer sees the difference"
setting HOMELAB_REPO /srv/elsewhere; mv "$R" "$E/srv/elsewhere"
run "$E/srv/elsewhere/_host/install.sh"
eq "$RC" 1 "exit status"
has "$OUT" "DIFF    etc/systemd/system/homelab-backup.service"
has "$OUT" "+Documentation=file:///srv/elsewhere/docs/backups-and-restore.md"
mv "$E/srv/elsewhere" "$R"; setting HOMELAB_REPO /srv/homelab

t "a file edited on the server is DIFF, with the diff shown"
echo "# hand edit" >> "$E/usr/local/sbin/homelab-heartbeat"
run "$I"
eq "$RC" 1 "exit status"
has "$OUT" "DIFF    usr/local/sbin/homelab-heartbeat"
has "$OUT" "-# hand edit"

t "the diff never prints a credential"
printf 'Environment=API_TOKEN=synthetic-not-a-secret\nEnvironment=URL=https://alex:hunter2hunter2@example.com/x\n' >> "$E/etc/systemd/system/homelab-health.service"
run "$I"
hasnt "$OUT" "synthetic-not-a-secret"
hasnt "$OUT" "hunter2hunter2"
has "$OUT" "<redacted>"

t "a changed mode is META, with both modes"
chmod 700 "$E/usr/local/sbin/homelab-notify"
run "$I"
has "$OUT" "META    usr/local/sbin/homelab-notify (live 700, want 755)"

t "a live file replaced by a symlink is DIFF"
mv "$E/usr/local/sbin/homelab-netprobe" "$E/np.away"; ln -s "$E/np.away" "$E/usr/local/sbin/homelab-netprobe"
run "$I"
has "$OUT" "DIFF    usr/local/sbin/homelab-netprobe (live file is a symlink)"

t "--apply repairs all of it and keeps what it replaced"
run "$I" --apply
has "$OUT" "(old saved to /var/backups/homelab-install/"
saved=$(find "$E/var/backups/homelab-install" -name homelab-heartbeat | head -n 1)
has "$(cat "$saved")" "# hand edit"
run "$I"
eq "$RC" 0 "exit status"
has "$OUT" "RESULT: no drift"
refuses test -L "$E/usr/local/sbin/homelab-netprobe"

t "the folder of replaced files is named after the real clock"
t0=$(date +%Y%m%d-%H%M%S)
echo "# hand edit" >> "$E/usr/local/sbin/homelab-heartbeat"
run "$I" --apply
t1=$(date +%Y%m%d-%H%M%S)
folder=$(find "$E/var/backups/homelab-install" -mindepth 1 -maxdepth 1 -printf '%f\n' | sort | tail -n 1)
like "$folder" "^[0-9]{8}-[0-9]{6}$"
refuses test "$folder" \< "$t0"
refuses test "$folder" \> "$t1"

t "HOMELAB_STAMP_TIME gives that folder a fixed name in a capture"
echo "# hand edit" >> "$E/usr/local/sbin/homelab-heartbeat"
HOMELAB_STAMP_TIME=1893474000 run "$I" --apply
eq "$RC" 0 "exit status"
has "$OUT" "(old saved to /var/backups/homelab-install/20300101-050000/usr/local/sbin/homelab-heartbeat)"
has "$(cat "$E/var/backups/homelab-install/20300101-050000/usr/local/sbin/homelab-heartbeat")" "# hand edit"

t "a stamp that is not a number of seconds is refused, and nothing is installed"
echo "# hand edit" >> "$E/usr/local/sbin/homelab-heartbeat"
HOMELAB_STAMP_TIME=tomorrow run "$I" --apply
eq "$RC" 78 "exit status"
has "$OUT" "HOMELAB_STAMP_TIME is 'tomorrow'"
has "$(cat "$E/usr/local/sbin/homelab-heartbeat")" "# hand edit"
run "$I" --apply

t "--apply with a path touches only that path"
echo "# one" >> "$E/usr/local/sbin/homelab-heartbeat"; echo "# two" >> "$E/usr/local/sbin/homelab-notify"
run "$I" --apply usr/local/sbin/homelab-heartbeat
run "$I"
hasnt "$OUT" "DIFF    usr/local/sbin/homelab-heartbeat"
has "$OUT" "DIFF    usr/local/sbin/homelab-notify"
run "$I" --apply

# ---- --apply and uncommitted files ------------------------------------------------
t "--apply REFUSES while _host/ has uncommitted changes"
echo "# local experiment" >> "$R/_host/usr/local/sbin/homelab-heartbeat"
run "$I" --apply
eq "$RC" 2 "exit status"
has "$OUT" "REFUSING --apply: _host/ has uncommitted changes. Commit first (or --allow-dirty)."
has "$OUT" "_host/usr/local/sbin/homelab-heartbeat"
hasnt "$(cat "$E/usr/local/sbin/homelab-heartbeat")" "# local experiment"

t "a new untracked file under _host/ is refused too"
git -C "$R" checkout -q -- _host
echo "echo new" > "$R/_host/usr/local/sbin/homelab-new-thing"
run "$I" --apply
eq "$RC" 2 "exit status"
find "$R/_host" -name homelab-new-thing -delete

t "the plain check still works on a dirty checkout: looking is always allowed"
echo "# local experiment" >> "$R/_host/usr/local/sbin/homelab-heartbeat"
run "$I"
eq "$RC" 1 "exit status"
has "$OUT" "DIFF    usr/local/sbin/homelab-heartbeat"

t "--allow-dirty is the explicit way past the refusal"
run "$I" --apply --allow-dirty
eq "$RC" 0 "exit status"
has "$(cat "$E/usr/local/sbin/homelab-heartbeat")" "# local experiment"

t "once committed, --apply needs no flag"
commit "Heartbeat experiment"
echo "# edit" >> "$E/usr/local/sbin/homelab-heartbeat"
run "$I" --apply
eq "$RC" 0 "exit status"

t "changes outside _host/ do not block --apply"
echo "# compose edit" >> "$R/caddy/docker-compose.yml"
echo "# edit" >> "$E/usr/local/sbin/homelab-heartbeat"
run "$I" --apply
eq "$RC" 0 "exit status"
git -C "$R" checkout -q -- caddy

# ---- what the MANIFEST does not know ---------------------------------------------
t "a homelab file on the server that the MANIFEST does not list is UNTRACKED"
echo "echo stray" > "$E/usr/local/sbin/homelab-stray"
echo "[Unit]" > "$E/etc/systemd/system/homelab-stray.timer"
echo "x" > "$E/etc/homelab/extra.conf"
run "$I"
eq "$RC" 1 "exit status"
has "$OUT" "UNTRACKED /usr/local/sbin/homelab-stray"
has "$OUT" "UNTRACKED /etc/systemd/system/homelab-stray.timer"
has "$OUT" "UNTRACKED /etc/homelab/extra.conf"

t "the settings file, the certificates and other people's files are not ours to flag"
hasnt "$OUT" "UNTRACKED /etc/homelab/homelab.conf"
hasnt "$OUT" "UNTRACKED /etc/homelab/certs"
echo "x" > "$E/usr/local/sbin/someone-elses-tool"
run "$I"
hasnt "$OUT" "someone-elses-tool"

t "an 'ignore' line accepts a known extra file"
echo "ignore etc/homelab/extra.conf" >> "$R/_host/MANIFEST"
run "$I"
hasnt "$OUT" "UNTRACKED /etc/homelab/extra.conf"
git -C "$R" checkout -q -- _host
find "$E/usr/local/sbin" "$E/etc/systemd/system" "$E/etc/homelab" \( -name 'homelab-stray*' -o -name extra.conf \) -delete

t "a MANIFEST entry whose file is not in the repository is an error, not a skip"
echo "usr/local/sbin/homelab-ghost 0755 root root -" >> "$R/_host/MANIFEST"
run "$I"
eq "$RC" 1 "exit status"
has "$OUT" "ERROR   usr/local/sbin/homelab-ghost is listed in the MANIFEST but missing from the repository"
git -C "$R" checkout -q -- _host

# ---- units must be enabled -------------------------------------------------------
t "a timer that is installed but not enabled is drift"
echo homelab-restore-drill.timer > "$FAKE/disabled"
run "$I"
eq "$RC" 1 "exit status"
has "$OUT" "DISABLED homelab-restore-drill.timer (installed but not enabled: lost at the next boot; --apply enables it)"

t "--apply enables and starts it"
fake_reset
run "$I" --apply
has "$OUT" "ENABLED homelab-restore-drill.timer (and started)"
has "$(fake_calls)" "systemctl enable --now homelab-restore-drill.timer"
run "$I"
eq "$RC" 0 "exit status"

t "a service with an [Install] section is held to the same rule"
echo homelab-docker-guard.service > "$FAKE/disabled"
run "$I"
has "$OUT" "DISABLED homelab-docker-guard.service"
: > "$FAKE/disabled"

t "the installer never restarts or reloads a service by itself"
fake_reset
echo "# edit" >> "$E/usr/local/sbin/homelab-heartbeat"
run "$I" --apply
eq "$(grep -cE 'systemctl (restart|reload|stop|try-restart) ' "$FAKE/calls.log")" 0 "restart, reload or stop calls"
eq "$(grep -c '^docker' "$FAKE/calls.log")" 0 "docker calls"

# ---- optional parts ---------------------------------------------------------------
t "a part that is switched off is skipped, and that is not drift"
run "$I"
has "$OUT" "SKIP    etc/systemd/system/homelab-operator-tick.timer ('agent' is switched off)"
has "$OUT" "SKIP    etc/systemd/system/homelab-backup-push.timer ('mirror' is switched off)"
has "$OUT" "RESULT: no drift"
refuses test -e "$E/etc/systemd/system/homelab-operator-tick.timer"

t "switching a part on makes its files MISSING until --apply"
setting HOMELAB_AGENT on; setting HOMELAB_AGENT_CMD "agent --resume"
run "$I"
eq "$RC" 1 "exit status"
has "$OUT" "MISSING etc/systemd/system/homelab-operator-tick.timer"
run "$I" --apply
works test -e "$E/etc/systemd/system/homelab-operator-session.timer"

t "switching it off again makes the installed files STALE"
setting HOMELAB_AGENT off
run "$I"
eq "$RC" 1 "exit status"
has "$OUT" "STALE   etc/systemd/system/homelab-operator-tick.timer (the 'agent' part is switched off, but the file is installed)"
has "$OUT" "        remove: sudo systemctl disable --now homelab-operator-tick.timer; sudo rm /etc/systemd/system/homelab-operator-tick.timer"

t "each part follows its own setting"
estate_new; I=$E/srv/homelab/_host/install.sh
setting HOMELAB_TLS internal; setting HOMELAB_TAILNET off; setting HOMELAB_DOCKER_GUARD off; setting HOMELAB_HEARTBEAT_URL ""
setting HOMELAB_MIRRORS "alex@desktop.example.com:/srv/backups"
run "$I" --apply
refuses test -e "$E/etc/systemd/system/homelab-cert-renew.timer"
refuses test -e "$E/etc/systemd/system/homelab-docker-guard.service"
refuses test -e "$E/etc/systemd/system/homelab-heartbeat.timer"
# every file of a part that is off stays away, the service as well as its timer
for unit in homelab-cert-renew.service homelab-heartbeat.service homelab-operator-session.service homelab-operator-tick.service; do
  refuses test -e "$E/etc/systemd/system/$unit"
done
works test -e "$E/etc/systemd/system/homelab-backup-push.service"
works test -e "$E/etc/systemd/system/homelab-backup-push.timer"
works test -e "$E/etc/systemd/system/homelab-backup.timer"

t "a part name the installer does not know is an error"
echo "usr/local/sbin/homelab 0755 root root - telepathy" >> "$E/srv/homelab/_host/MANIFEST"
run "$I"
has "$OUT" "unknown part 'telepathy' in the MANIFEST"
git -C "$E/srv/homelab" checkout -q -- _host

# ---- --pull -------------------------------------------------------------------------
t "--pull copies a live file a tool rewrote back into the checkout"
estate_new; I=$E/srv/homelab/_host/install.sh; R=$E/srv/homelab
run "$I" --apply
echo "2031-01-01 | plan | renew" >> "$E/etc/homelab/reminders.conf"
run "$I" --pull etc/homelab/reminders.conf
has "$OUT" "PULLED  etc/homelab/reminders.conf"
has "$(cat "$R/_host/etc/homelab/reminders.conf")" "2031-01-01 | plan | renew"
has "$(git -C "$R" status --porcelain)" "_host/etc/homelab/reminders.conf"

# ---- --bootstrap --------------------------------------------------------------------
t "--bootstrap creates the state directories and the shared Docker network"
estate_new; I=$E/srv/homelab/_host/install.sh
find "$E/var/lib/homelab" -depth -delete
fake_reset
run "$I" --bootstrap
eq "$RC" 0 "exit status"
has "$OUT" "CREATED /var/lib/homelab (mode 700)"
has "$OUT" "CREATED docker network proxy (172.30.0.0/24)"
has "$OUT" "RESULT: bootstrap complete"
has "$(fake_calls)" "docker network create --driver bridge --subnet 172.30.0.0/24"

t "--bootstrap is idempotent: nothing that exists is changed"
echo "172.30.0.0/24 " > "$FAKE/network-proxy"; fake_reset
run "$I" --bootstrap
has "$OUT" "OK      docker network proxy (172.30.0.0/24)"
hasnt "$(fake_calls)" "network create"

t "an existing network with another subnet is reported, never recreated"
echo "10.99.0.0/24 " > "$FAKE/network-proxy"; fake_reset
run "$I" --bootstrap
eq "$RC" 1 "exit status"
has "$OUT" "WARN    docker network proxy exists with subnet '10.99.0.0/24', the settings say 172.30.0.0/24 - NOT changed"
hasnt "$(fake_calls)" "network create"
hasnt "$(fake_calls)" "network rm"

t "the subnet is a setting"
find "$FAKE" -name 'network-proxy*' -delete
setting HOMELAB_PROXY_SUBNET 10.77.0.0/24
run "$I" --bootstrap
has "$(fake_calls)" "--subnet 10.77.0.0/24"

t "every file in the MANIFEST exists, and every file under _host is in the MANIFEST"
missing=""; unlisted=""
while read -r path _; do
  case "$path" in ''|'#'*|ignore) continue ;; esac
  [ -e "$REPO/_host/$path" ] || missing+="$path "
done < "$REPO/_host/MANIFEST"
while IFS= read -r f; do
  rel=${f#"$REPO/_host/"}
  case "$rel" in MANIFEST|install.sh|git-hooks/*) continue ;; esac
  grep -q "^$rel " "$REPO/_host/MANIFEST" || unlisted+="$rel "
done < <(find "$REPO/_host" -type f -not -path '*/__pycache__/*')
eq "$missing" "" "MANIFEST entries without a file"
eq "$unlisted" "" "files under _host that the MANIFEST does not list"
