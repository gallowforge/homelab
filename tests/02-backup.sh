# shellcheck shell=bash
# The backup engine: write, verify, prune, and what happens when a set fails.
estate_new
B=$SBIN/homelab-backup
BK=$E/var/backups/homelab
ST=$E/var/lib/homelab/backup-status
VW=$E/srv/homelab/vaultwarden/data

# aged <set> <days>: a copy of the set's newest archive that looks <days> old
aged() {
  local newest name; newest=$(find "$BK/$1" -name "$1_*.tar.gz" | sort | tail -n 1)
  name=$(printf '%s_19990101_%06d.tar.gz' "$1" "$2")
  cp "$newest" "$BK/$1/$name"
  touch -d "$2 days ago" "$BK/$1/$name"
}
count() { find "$BK/$1" -maxdepth 1 -type f -name "$1_*" | wc -l; }

t "the list parses, and names its sets"
run "$B" --check-config
eq "$RC" 0 "exit status"
has "$OUT" "config OK: 7 sets (adguard couchdb kuma vaultwarden homeassistant platform secrets)"

t "a full run writes and verifies every set"
run "$B"
eq "$RC" 0 "exit status"
like "$OUT" "backup run OK: 7 sets in [0-9]+s"
for s in adguard couchdb kuma vaultwarden homeassistant platform secrets; do
  like "$OUT" "^ok   $s: "
  works test -s "$ST/$s"
done
like "$OUT" "ok   vaultwarden: vaultwarden_[0-9_]+\.tar\.gz .*users=2, quick_check ok"
like "$OUT" "ok   kuma: .*monitor=4, quick_check ok"

t "archives and their directories are private"
eq "$(stat -c %a "$BK")" 700 "mode of the backup directory"
eq "$(stat -c %a "$BK/vaultwarden")" 700 "mode of a set directory"
eq "$(find "$BK" -type f ! -perm 600 | wc -l)" 0 "archives that are not mode 600"

t "the vaultwarden archive holds the database AND the signing key"
arc=$(find "$BK/vaultwarden" -name '*.tar.gz' | head -n 1)
listing=$(tar -tzf "$arc")
has "$listing" "./db.sqlite3"
has "$listing" "./rsa_key.pem"

t "the copy is a consistent database, not a file copy of a live one"
mkdir -p "$E/x" && tar -xzf "$arc" -C "$E/x"
eq "$(sqlite3 "$E/x/db.sqlite3" 'PRAGMA integrity_check;')" ok "integrity_check"
eq "$(sqlite3 "$E/x/db.sqlite3" 'SELECT count(*) FROM ciphers;')" 412 "rows in ciphers"

t "the status file records what was verified"
has "$(cat "$ST/vaultwarden")" "rows_users=2"
like "$(cat "$ST/vaultwarden")" "^epoch=[0-9]+"
like "$(cat "$ST/vaultwarden")" "file=.*/vaultwarden/vaultwarden_[0-9_]+\.tar\.gz"

t "the platform set carries the repository as a bundle, and no secret"
arc=$(find "$BK/platform" -name '*.tar.gz' | head -n 1)
listing=$(tar -tzf "$arc")
has "$listing" "generated/repo.bundle"
has "$listing" "generated/packages.txt"
has "$listing" "generated/docker-images.txt"
hasnt "$listing" "homelab.conf"
hasnt "$listing" ".env"

t "the secrets set carries the settings file and every stack's .env"
listing=$(tar -tzf "$(find "$BK/secrets" -name '*.tar.gz' | head -n 1)")
has "$listing" "etc/homelab/homelab.conf"
has "$listing" "vaultwarden/.env"
has "$listing" "couchdb/.env"

t "Home Assistant's own finished backups are hardlinked, not copied"
eq "$(stat -c %h "$BK/homeassistant/Automatic_backup_one.tar")" 2 "link count"
eq "$(count homeassistant)" 0 "files named like an archive of ours"
eq "$(find "$BK/homeassistant" -name '*.tar' | wc -l)" 2 "linked backups"

t "an unfinished Home Assistant backup is left alone until it is finished"
tar -cf "$E/srv/homelab/homeassistant/config/backups/Automatic_backup_three.tar" -C "$E/.ha" ./backup.json
run "$B" --only homeassistant
refuses test -e "$BK/homeassistant/Automatic_backup_three.tar"
touch -d '30 minutes ago' "$E/srv/homelab/homeassistant/config/backups/Automatic_backup_three.tar"
run "$B" --only homeassistant
works test -e "$BK/homeassistant/Automatic_backup_three.tar"

# ---- prune ------------------------------------------------------------------
t "prune deletes archives older than keep, after this run was verified"
aged vaultwarden 40; aged vaultwarden 30; aged vaultwarden 10
sleep 1
run "$B" --only vaultwarden
eq "$RC" 0 "exit status"
like "$OUT" "ok   vaultwarden: .*pruned 2"
left=$(find "$BK/vaultwarden" -name 'vaultwarden_*' -printf '%f\n' | sort | tr '\n' ' ')
like "$left" "^vaultwarden_19990101_000010\.tar\.gz vaultwarden_2[0-9_]+\.tar\.gz vaultwarden_2[0-9_]+\.tar\.gz $"

t "prune never deletes the newest three, however old they are"
estate_new; BK=$E/var/backups/homelab
run "$B" --only kuma
aged kuma 90; aged kuma 80; aged kuma 70; aged kuma 60
find "$BK/kuma" -name 'kuma_2*' -exec touch -d '50 days ago' {} +
# five archives, all far older than keep = 7
mv "$E/srv/homelab/uptime-kuma/data/kuma.db" "$E/srv/homelab/uptime-kuma/data/kuma.db.away"
run "$B" --only kuma
eq "$RC" 1 "exit status of the failed run"
eq "$(count kuma)" 5 "a failed set prunes nothing"
mv "$E/srv/homelab/uptime-kuma/data/kuma.db.away" "$E/srv/homelab/uptime-kuma/data/kuma.db"
sleep 1
run "$B" --only kuma
like "$OUT" "ok   kuma: .*pruned 3"
eq "$(count kuma)" 3 "archives left"
left=$(find "$BK/kuma" -name 'kuma_*' -printf '%f\n' | sort | tr '\n' ' ')
like "$left" "^kuma_19990101_000060\.tar\.gz kuma_2[0-9_]+\.tar\.gz kuma_2[0-9_]+\.tar\.gz $"

# ---- a failed set keeps everything --------------------------------------------
estate_new; BK=$E/var/backups/homelab; ST=$E/var/lib/homelab/backup-status; VW=$E/srv/homelab/vaultwarden/data
run "$B"
aged vaultwarden 40; aged vaultwarden 30; aged vaultwarden 20
before=$(count vaultwarden)   # four, three of them older than keep
status_before=$(cat "$ST/vaultwarden")

t "a required file that is missing fails the set, with the reason"
mv "$VW/rsa_key.pem" "$VW/rsa_key.pem.away"
sleep 1
run "$B"
eq "$RC" 1 "exit status"
has "$OUT" "FAILED vaultwarden: required file /srv/homelab/vaultwarden/data/rsa_key.pem is missing"
like "$OUT" "BACKUP RUN HAD FAILURES \(1 of 7 sets"

t "the failed set keeps every older archive and writes no new one"
eq "$(count vaultwarden)" "$before" "archives"

t "the failed set's status still says when it was last VERIFIED"
eq "$(cat "$ST/vaultwarden")" "$status_before" "status file"

t "the other sets of the same run still succeed"
like "$OUT" "^ok   couchdb: "
like "$OUT" "^ok   secrets: "
mv "$VW/rsa_key.pem.away" "$VW/rsa_key.pem"

t "a database that is not a database fails the set and leaves no archive"
cp "$VW/db.sqlite3" "$VW/db.keep"
printf 'this is not sqlite\n' > "$VW/db.sqlite3"
sleep 1
run "$B" --only vaultwarden
eq "$RC" 1 "exit status"
like "$OUT" "FAILED vaultwarden: (sqlite3 .backup failed|quick_check)"
eq "$(count vaultwarden)" "$before" "archives"
eq "$(find "$BK/vaultwarden" -name '*.partial' | wc -l)" 0 "partial files left behind"
mv "$VW/db.keep" "$VW/db.sqlite3"

t "a table that had rows at the last verified backup and has none now fails the set"
sqlite3 "$VW/db.sqlite3" "DELETE FROM users;"
sleep 1
run "$B" --only vaultwarden
eq "$RC" 1 "exit status"
has "$OUT" "table users has 0 rows (the last verified backup had 2)"
eq "$(count vaultwarden)" "$before" "archives"

t "an empty table on a new install is fine"
mv "$ST/vaultwarden" "$ST/vaultwarden.away"
run "$B" --only vaultwarden
eq "$RC" 0 "exit status"
like "$OUT" "ok   vaultwarden: .*users=0"

# ---- require and forbid --------------------------------------------------------
estate_new; BK=$E/var/backups/homelab
BC=$E/etc/homelab/backups.conf

t "an archive without a required member is deleted and the set fails"
sed -i 's|^require = \^conf/AdGuardHome\\.yaml\$$|require = ^conf/AdGuardHome\\.yaml$ ^conf/never-there$|' "$BC"
run "$B" --only adguard
eq "$RC" 1 "exit status"
like "$OUT" "FAILED adguard: .*never-there"
eq "$(count adguard)" 0 "archives"

t "a forbidden member fails the set: a secret cannot ride along"
cp "$REPO/_host/etc/homelab/backups.conf" "$BC"
sed -i 's|^paths = /etc/homelab/backups.conf /etc/homelab/reminders.conf$|paths = /etc/homelab/backups.conf /etc/homelab/reminders.conf /etc/homelab/homelab.conf|' "$BC"
run "$B" --only platform
eq "$RC" 1 "exit status"
like "$OUT" "FAILED platform: archive contains a FORBIDDEN member matching .*homelab.*conf.* - archive deleted, nothing pruned"
eq "$(count platform)" 0 "archives"
cp "$REPO/_host/etc/homelab/backups.conf" "$BC"

# ---- the list itself ------------------------------------------------------------
t "an unknown key in the list is refused before anything runs"
printf '\n[extra]\ntype = dir\nroot = {repo}/adguard\ninclude = conf\nrequire = ^conf/\nkepe = 3\n' >> "$BC"
run "$B" --check-config
eq "$RC" 2 "exit status"
has "$OUT" "unknown key 'kepe'"
cp "$REPO/_host/etc/homelab/backups.conf" "$BC"

t "a set whose stack is switched off does not exist"
setting HOMELAB_STACKS '"adguard caddy vaultwarden couchdb uptime-kuma watchtower"'
run "$B" --check-config
has "$OUT" "config OK: 6 sets (adguard couchdb kuma vaultwarden platform secrets)"
run "$B" --list-sets
hasnt "$OUT" "homeassistant"
run "$B"
eq "$RC" 0 "exit status"
like "$OUT" "backup run OK: 6 sets"
refuses test -d "$BK/homeassistant"

t "the list holds no site value: paths follow the settings file"
mv "$E/srv/homelab" "$E/srv/elsewhere"; setting HOMELAB_REPO /srv/elsewhere
setting HOMELAB_BACKUP_DIR /mnt/backups
run "$B" --only adguard,vaultwarden
eq "$RC" 0 "exit status"
eq "$(find "$E/mnt/backups/vaultwarden" -name '*.tar.gz' | wc -l)" 1 "archive under the new directory"
mv "$E/srv/elsewhere" "$E/srv/homelab"; setting HOMELAB_REPO /srv/homelab; setting HOMELAB_BACKUP_DIR /var/backups/homelab

t "--only with a set that does not exist is an error, not a silent success"
run "$B" --only nosuchset
refuses test "$RC" = 0
has "$OUT" "nosuchset"

t "two runs cannot overlap"
( flock -n 9 || exit 1; run "$B" --only adguard; echo "$RC $OUT" > "$E/overlap" ) 9> "$E/run/homelab/backup.lock"
like "$(cat "$E/overlap")" "(already running|another)"

# ---- whichever package manager the host has ------------------------------------
for pm in pacman rpm apk; do
  t "the package list works with $pm"
  estate_new; BK=$E/var/backups/homelab
  nobin dpkg-query; nobin apt-mark
  fakebin "$pm" 'echo "bash 5.2-1"; echo "git 2.47-1"'
  [ "$pm" = rpm ] && fakebin dnf 'echo git'
  run "$B" --only platform
  eq "$RC" 0 "exit status"
  has "$(fake_calls)" "$pm "
  mkdir -p "$E/x" && tar -xzf "$(find "$BK/platform" -name '*.tar.gz' | head -n 1)" -C "$E/x"
  has "$(cat "$E/x/generated/packages.txt")" "git"
done

t "a host with no known package manager fails the set in plain words"
estate_new
nobin dpkg-query; nobin apt-mark
run "$B" --only platform
eq "$RC" 1 "exit status"
has "$OUT" "FAILED platform: generator packages failed: no known package manager"

t "a full run looks at the hand-made snapshots and leaves the keep-forever folder alone"
estate_new; BK=$E/var/backups/homelab
mkdir -p "$BK/adhoc/recent-before-upgrade" "$BK/archive/keep-forever"
run "$B"
has "$OUT" "ok   adhoc: expired 0 entries older than 30 days"
works test -d "$BK/adhoc/recent-before-upgrade"
works test -d "$BK/archive/keep-forever"
run "$B" --only adguard
hasnt "$OUT" "adhoc"
