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
count() { find "$BK/$1" -maxdepth 1 -type f -name "$1_*" 2>/dev/null | wc -l; }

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
has "$OUT" "FAILED vaultwarden: sqlite3 .backup failed: "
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

# ---- every refusal, one at a time ---------------------------------------------
# Each test below makes one step fail and expects that step's own sentence. A
# step that is switched off lets the run go on, to a different sentence or to
# an archive, so each of these fails when its step is removed.
#
# held <set>: remember the set before a run that must fail
held() { HELD_N=$(count "$1"); HELD_S=$(cat "$ST/$1" 2>/dev/null); }
# failed_set <set> <reason>: the run failed for exactly this reason, and it left
# no new archive, no partial file and no new "verified" status behind
failed_set() {
  eq "$RC" 1 "exit status"
  has "$OUT" "FAILED $1: $2"
  hasnt "$OUT" "ok   $1:"
  eq "$(count "$1")" "$HELD_N" "archives of $1"
  eq "$(find "$BK/$1" -name '*.partial' 2>/dev/null | wc -l)" 0 "partial files left behind"
  eq "$(cat "$ST/$1" 2>/dev/null)" "$HELD_S" "status file of $1"
}
conf_reset() { cp "$REPO/_host/etc/homelab/backups.conf" "$BC"; }
# conf_add <set> <line>: one more line in the set's section
conf_add() { sed -i "s|^\[$1\]\$|[$1]\n$2|" "$BC"; }
fresh() {
  estate_new
  BK=$E/var/backups/homelab; ST=$E/var/lib/homelab/backup-status; BC=$E/etc/homelab/backups.conf
  VW=$E/srv/homelab/vaultwarden/data; KU=$E/srv/homelab/uptime-kuma/data
  HA=$E/srv/homelab/homeassistant/config/backups
  run "$B"
}
# damage <database>: an index is cut out of the schema, which leaves its pages
# orphaned. Every query still answers, the online backup copies it without a
# word, and only a check of the pages notices.
damage() {
  sqlite3 "$1" "CREATE TABLE IF NOT EXISTS filler(x TEXT); CREATE INDEX damaged ON filler(x);
    WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<400) INSERT INTO filler SELECT 'row '||i FROM n;" &&
  sqlite3 -cmd ".dbconfig defensive off" "$1" "PRAGMA writable_schema=ON;
    DELETE FROM sqlite_master WHERE rowid = (SELECT max(rowid) FROM sqlite_master);" >/dev/null
}

fresh
t "a damaged database that still answers every query fails quick_check, and the set"
cp "$VW/db.sqlite3" "$E/db.keep"
damage "$VW/db.sqlite3"
eq "$(sqlite3 "$VW/db.sqlite3" 'SELECT count(*) FROM users;')" 2 "the damaged database still counts its users"
held vaultwarden
run "$B" --only vaultwarden
failed_set vaultwarden "quick_check of the copy: "
hasnt "$OUT" "sqlite3 .backup failed"
cp "$E/db.keep" "$VW/db.sqlite3"

t "a quick_check that cannot run at all fails the set"
wrap sqlite3 '*quick_check*) echo "Error: disk I/O error"; exit 1 ;;'
run "$B" --only vaultwarden
failed_set vaultwarden "quick_check could not run: Error: disk I/O error"
nobin sqlite3

t "a missing database fails the set, and no empty one is created in its place"
held kuma
mv "$KU/kuma.db" "$KU/kuma.db.away"
run "$B" --only kuma
failed_set kuma "database /srv/homelab/uptime-kuma/data/kuma.db is missing or empty"
refuses test -e "$KU/kuma.db"
mv "$KU/kuma.db.away" "$KU/kuma.db"

t "a copy step that writes nothing fails the set"
held vaultwarden
wrap sqlite3 '*.backup*) exit 0 ;;'
run "$B" --only vaultwarden
failed_set vaultwarden "snapshot is empty"
nobin sqlite3

t "a counted table that is not there fails the set"
held kuma
sed -i 's|^count = monitor$|count = nosuch|' "$BC"
run "$B" --only kuma
failed_set kuma "row count of nosuch failed: "
conf_reset

t "a row count that is not a number fails the set"
held vaultwarden
wrap sqlite3 '*"SELECT count"*) echo many; exit 0 ;;'
run "$B" --only vaultwarden
failed_set vaultwarden "row count of users is not a number"
nobin sqlite3

t "a write-ahead log left next to the copy fails the set"
# shellcheck disable=SC2016  # the arm of a stand-in: expanded when it runs
wrap sqlite3 '*"SELECT count"*) "$PLAIN/sqlite3" "$@"; echo stray > "$1-wal"; exit 0 ;;'
run "$B" --only vaultwarden
failed_set vaultwarden "copy still has a WAL file after close"
nobin sqlite3

t "same: a value that must never change is compared with the live database"
conf_add vaultwarden "same = SELECT email FROM users WHERE uuid = 'u1'"
run "$B" --only vaultwarden
eq "$RC" 0 "exit status"
like "$OUT" "ok   vaultwarden: .*quick_check ok, same ok"
hasnt "$OUT" "alex@example.com"

t "same: a copy that answers differently from the live database fails the set"
held vaultwarden
wrap sqlite3 '*mode=ro*"SELECT email"*) echo sam@example.com; exit 0 ;;'
run "$B" --only vaultwarden
failed_set vaultwarden "same: the copy answers differently from the live database"
hasnt "$OUT" "@example.com"

t "same: a live database that cannot answer fails the set"
wrap sqlite3 '*mode=ro*"SELECT email"*) echo "Error: database is locked"; exit 1 ;;'
run "$B" --only vaultwarden
failed_set vaultwarden "same: the live database cannot answer it"
nobin sqlite3

t "same: an empty answer fails the set"
conf_reset; conf_add vaultwarden "same = SELECT email FROM users WHERE uuid = 'nobody'"
run "$B" --only vaultwarden
failed_set vaultwarden "same: the copy answers nothing"

t "same: a question the copy cannot answer fails the set"
conf_reset; conf_add vaultwarden "same = SELECT nosuch FROM users"
run "$B" --only vaultwarden
failed_set vaultwarden "same: the copy cannot answer it: "
conf_reset

# ---- more databases and files in a sqlite set -----------------------------------
t "extra_dbs: more databases are copied the same way, into their folder"
mkdir -p "$KU/extra" "$KU/more/extra"
sqlite3 "$KU/extra/e.db" "CREATE TABLE t(x); INSERT INTO t VALUES (1);"
conf_add kuma "extra_dbs = {repo}/uptime-kuma/data/extra/*.db {repo}/uptime-kuma/data/more/extra/*.db"
sleep 1
run "$B" --only kuma
eq "$RC" 0 "exit status"
like "$OUT" "ok   kuma: .*2 members"
arc=$(find "$BK/kuma" -name '*.tar.gz' | sort | tail -n 1)
has "$(tar -tzf "$arc")" "./extra/e.db"
mkdir -p "$E/x2" && tar -xzf "$arc" -C "$E/x2"
eq "$(sqlite3 "$E/x2/extra/e.db" 'SELECT count(*) FROM t;')" 1 "rows in the extra database"

t "extra_dbs: a damaged extra database fails the set"
held kuma
cp "$KU/extra/e.db" "$E/e.keep"
damage "$KU/extra/e.db"
run "$B" --only kuma
failed_set kuma "quick_check of extra/e.db: "
hasnt "$OUT" "failed:"

t "extra_dbs: a file that is not a database fails the set"
printf 'this is not sqlite\n' > "$KU/extra/e.db"
run "$B" --only kuma
failed_set kuma "sqlite3 .backup of extra/e.db failed: "
cp "$E/e.keep" "$KU/extra/e.db"

t "extra_dbs: a write-ahead log left next to an extra copy fails the set"
# shellcheck disable=SC2016  # the arm of a stand-in: expanded when it runs
wrap sqlite3 '*/extra/e.db*quick_check*) "$PLAIN/sqlite3" "$@"; echo stray > "$1-wal"; exit 0 ;;'
run "$B" --only kuma
failed_set kuma "copy of extra/e.db still has a WAL file"
nobin sqlite3

t "extra_dbs: two databases that would get the same member name fail the set"
cp "$KU/extra/e.db" "$KU/more/extra/e.db"
run "$B" --only kuma
failed_set kuma "two members named extra/e.db"
conf_reset

t "optional files ride along when they exist"
printf '{"domain": "https://vault.example.com"}\n' > "$VW/config.json"
sleep 1
run "$B" --only vaultwarden
eq "$RC" 0 "exit status"
like "$OUT" "ok   vaultwarden: .*3 members"
has "$(tar -tzf "$(find "$BK/vaultwarden" -name '*.tar.gz' | sort | tail -n 1)")" "./config.json"

t "a required file that cannot be copied fails the set"
held vaultwarden
wrap cp '*/rsa_key.pem*) exit 1 ;;'
run "$B" --only vaultwarden
failed_set vaultwarden "copying "
like "$OUT" "FAILED vaultwarden: copying .*/rsa_key\.pem failed"

t "an optional file that cannot be copied fails the set"
wrap cp '*/config.json*) exit 1 ;;'
run "$B" --only vaultwarden
failed_set vaultwarden "copying "
like "$OUT" "FAILED vaultwarden: copying .*/config\.json failed"
nobin cp

t "two required files of one name fail the set"
mkdir -p "$VW/old"; cp "$VW/rsa_key.pem" "$VW/old/rsa_key.pem"
conf_add vaultwarden "files = {repo}/vaultwarden/data/old/rsa_key.pem"
run "$B" --only vaultwarden
failed_set vaultwarden "two members named rsa_key.pem"

t "an optional file with the name of a required one fails the set"
conf_reset; conf_add vaultwarden "optional = {repo}/vaultwarden/data/old/rsa_key.pem"
run "$B" --only vaultwarden
failed_set vaultwarden "two members named rsa_key.pem"
conf_reset

# ---- the archive itself -------------------------------------------------------
t "a tar that fails while writing a database set fails the set"
wrap tar '-czf*) exit 2 ;;'
run "$B" --only vaultwarden
failed_set vaultwarden "tar failed - nothing pruned"

t "a tar that fails while writing a folder set fails the set, with tar's own status"
held adguard
run "$B" --only adguard
failed_set adguard "tar exit 2: "

t "a tar that fails while writing a files set fails the set"
held secrets
run "$B" --only secrets
failed_set secrets "tar exit 2: "

t "a tar that reports success and writes nothing fails the set"
held vaultwarden
wrap tar '-czf*) exit 0 ;;'
run "$B" --only vaultwarden
failed_set vaultwarden "no archive produced - nothing pruned"

t "an archive that cannot be listed again fails the set"
# shellcheck disable=SC2016  # the arm of a stand-in: expanded when it runs
wrap tar '-czf*) echo "not an archive" > "$2"; exit 0 ;;'
run "$B" --only vaultwarden
failed_set vaultwarden "archive vaultwarden_"
like "$OUT" "FAILED vaultwarden: archive vaultwarden_[0-9_]+\.tar\.gz is unreadable - nothing pruned"
nobin tar

t "files that change while tar reads them: one retry, then the archive counts"
held adguard
fake_reset
# shellcheck disable=SC2016  # the arm of a stand-in: expanded when it runs
wrap tar '-czf*) [ -e "$FAKE/tar-once" ] || { : > "$FAKE/tar-once"; echo "tar: conf: file changed as we read it" >&2; exit 1; } ;;'
sleep 1
run "$B" --only adguard
eq "$RC" 0 "exit status"
has "$OUT" "tar reported changing files (tar: conf: file changed as we read it"
like "$OUT" "ok   adguard: "
eq "$(count adguard)" "$((HELD_N + 1))" "archives of adguard"
eq "$(grep -c '^tar -czf' "$FAKE/calls.log")" 2 "times tar was asked to write"

t "files that still change on the second try fail the set"
held adguard
fake_reset
wrap tar '-czf*) echo "tar: conf: file changed as we read it" >&2; exit 1 ;;'
run "$B" --only adguard
failed_set adguard "tar exit 1: tar: conf: file changed as we read it"
eq "$(grep -c '^tar -czf' "$FAKE/calls.log")" 2 "times tar was asked to write: one retry, no more"
nobin tar

t "an archive that cannot be given its final name fails the set"
held vaultwarden
wrap mv '*.tar.gz) exit 1 ;;'
run "$B" --only vaultwarden
failed_set vaultwarden "could not give the archive its final name - nothing pruned"
nobin mv

# ---- the order: checked first, named second ------------------------------------
# The restore drill, the mirror push, the pruning and a person in a hurry all
# take an archive's final name to mean "verified". So the member list is read
# back from the temporary name, and the final name comes after that.
# seen: every time an archive is listed, write down which file was listed and
# what the set's folder held at that moment
# shellcheck disable=SC2016  # the body of the fake: expanded when it runs
seen() { : > "$FAKE/seen.log"; wrap tar '-tzf*) { echo "listed: $2"; find "$(dirname "$2")" -maxdepth 1 -type f -printf "present: %f\n"; } >> "$FAKE/seen.log" ;;'; }

t "the member list is checked while the archive still has its temporary name"
fresh
held adguard
seen
sleep 1
run "$B" --only adguard
eq "$RC" 0 "exit status"
like "$(cat "$FAKE/seen.log")" "^listed: .*/adguard/adguard_[0-9_]+\.tar\.gz\.partial$"
eq "$(grep -c '^present: adguard_[0-9_]*\.tar\.gz$' "$FAKE/seen.log")" "$HELD_N" "archives with a final name while the new one was checked"
eq "$(grep -c '^present: .*\.partial$' "$FAKE/seen.log")" 1 "archives with a temporary name while it was checked"
eq "$(count adguard)" "$((HELD_N + 1))" "archives once the run is over"
eq "$(find "$BK/adguard" -name '*.partial' | wc -l)" 0 "temporary names once the run is over"

t "an archive with a forbidden member never gets a final name"
sed -i 's|^paths = /etc/homelab/backups.conf /etc/homelab/reminders.conf$|paths = /etc/homelab/backups.conf /etc/homelab/reminders.conf /etc/homelab/homelab.conf|' "$BC"
held platform
seen
sleep 1
run "$B" --only platform
failed_set platform "archive contains a FORBIDDEN member"
like "$(cat "$FAKE/seen.log")" "^listed: .*/platform/platform_[0-9_]+\.tar\.gz\.partial$"
eq "$(grep -c '^present: platform_[0-9_]*\.tar\.gz$' "$FAKE/seen.log")" "$HELD_N" "archives with a final name while the forbidden one was checked"
nobin tar
conf_reset

# ---- folders, and the backups an app makes itself -------------------------------
t "a set whose folder cannot be created fails, whatever its type"
estate_new; BK=$E/var/backups/homelab; ST=$E/var/lib/homelab/backup-status; BC=$E/etc/homelab/backups.conf
HA=$E/srv/homelab/homeassistant/config/backups
mkdir -p "$BK"; chmod 700 "$BK"
fakebin install 'exit 1'
run "$B"
eq "$RC" 1 "exit status"
for s in adguard vaultwarden homeassistant platform; do    # one of each type
  has "$OUT" "FAILED $s: cannot create $BK/$s"
done
like "$OUT" "BACKUP RUN HAD FAILURES \(7 of 7 sets"
nobin install
run "$B"
eq "$RC" 0 "exit status once the folders can be made"

t "a folder set with a missing folder fails, and says which"
held adguard
mv "$E/srv/homelab/adguard/conf" "$E/srv/homelab/adguard/conf.away"
run "$B" --only adguard
failed_set adguard "/srv/homelab/adguard/conf/AdGuardHome.yaml is missing - nothing pruned"
mv "$E/srv/homelab/adguard/conf.away" "$E/srv/homelab/adguard/conf"

t "link: a missing source folder fails the set"
held homeassistant
mv "$HA" "$HA.away"
run "$B" --only homeassistant
failed_set homeassistant "source /srv/homelab/homeassistant/config/backups does not exist - nothing pruned"
mv "$HA.away" "$HA"

t "link: a finished backup that is not a readable tar is not linked, and the set is not verified"
echo "cut short" > "$HA/Automatic_backup_bad.tar"; touch -d '30 minutes ago' "$HA/Automatic_backup_bad.tar"
run "$B" --only homeassistant
failed_set homeassistant "Automatic_backup_bad.tar: tar listing unreadable (incomplete or corrupt) - not linked"
refuses test -e "$BK/homeassistant/Automatic_backup_bad.tar"
eq "$(find "$BK/homeassistant" -name '*.tar' | wc -l)" 2 "backups linked before are all still there"

t "link: a backup without its required member is not linked"
tar -cf "$HA/Automatic_backup_bad.tar" -C "$E/.ha" ./homeassistant.tar.gz; touch -d '30 minutes ago' "$HA/Automatic_backup_bad.tar"
run "$B" --only homeassistant
failed_set homeassistant "Automatic_backup_bad.tar has no member matching 'backup\.json\$' - not linked"
refuses test -e "$BK/homeassistant/Automatic_backup_bad.tar"
find "$HA" -name 'Automatic_backup_bad.tar' -delete

t "link: a backup that can be neither linked nor copied fails the set"
tar -cf "$HA/Automatic_backup_new.tar" -C "$E/.ha" ./backup.json; touch -d '20 minutes ago' "$HA/Automatic_backup_new.tar"
fakebin ln 'exit 1'; wrap cp '*Automatic_backup_new.tar*) exit 1 ;;'
run "$B" --only homeassistant
failed_set homeassistant "Automatic_backup_new.tar: could not link or copy it - nothing pruned"
refuses test -e "$BK/homeassistant/Automatic_backup_new.tar"
eq "$(find "$BK/homeassistant" -name '.*' -type f | wc -l)" 0 "half-made links left behind"
nobin ln; nobin cp
find "$HA" -name 'Automatic_backup_new.tar' -delete

t "link: a newest backup older than the limit fails the set"
touch -d '51 hours ago' "$HA"/*.tar
run "$B" --only homeassistant
failed_set homeassistant "newest finished backup is 51h old (limit 50h)"

t "link: no finished backup at all fails the set"
mkdir "$E/ha.away"; mv "$HA"/*.tar "$E/ha.away/"
run "$B" --only homeassistant
failed_set homeassistant "no finished backup found in /srv/homelab/homeassistant/config/backups - nothing pruned"
mv "$E/ha.away"/*.tar "$HA/"

# ---- files sets and their generated members -------------------------------------
t "a path that must exist and does not fails the set"
held platform
mv "$E/etc/fstab" "$E/etc/fstab.away"
run "$B" --only platform
failed_set platform "required path /etc/fstab is missing - nothing pruned"
mv "$E/etc/fstab.away" "$E/etc/fstab"

t "a path that tar would read as an option is refused"
: > "$E/-odd"
conf_add platform "paths = /-odd"
run "$B" --only platform
failed_set platform "refusing odd path '-odd' - nothing pruned"
conf_reset; find "$E" -maxdepth 1 -name '-odd' -delete

t "a files set whose paths match nothing fails"
printf '\n[nothing]\ntype = files\nkeep = 3\npaths = /nowhere/*\n' >> "$BC"
held nothing
run "$B" --only nothing
failed_set nothing "no path matched - nothing pruned"
conf_reset

t "no room for the generated members fails the set"
held platform
wrap mkdir '*/generated) exit 1 ;;'
run "$B" --only platform
failed_set platform "mkdir failed - nothing pruned"
nobin mkdir

t "no temporary folder fails a files set and a database set"
fakebin mktemp 'exit 1'
run "$B" --only platform
failed_set platform "mktemp failed - nothing pruned"
held vaultwarden
run "$B" --only vaultwarden
failed_set vaultwarden "mktemp failed - nothing pruned"
nobin mktemp

t "the repository bundle: a checkout that is no repository fails the set"
held platform
mv "$E/srv/homelab/.git" "$E/srv/homelab/.git.away"
run "$B" --only platform
failed_set platform "generator git-bundle failed: /srv/homelab is not a git repository"
mv "$E/srv/homelab/.git.away" "$E/srv/homelab/.git"

t "the repository bundle: a bundle that cannot be written fails the set"
wrap git '*"bundle create"*) exit 1 ;;'
run "$B" --only platform
failed_set platform "generator git-bundle failed: git bundle create failed"

t "the repository bundle: a bundle that does not verify fails the set"
wrap git '*"bundle verify"*) exit 1 ;;'
run "$B" --only platform
failed_set platform "generator git-bundle failed: git bundle verify failed"
nobin git

t "the package list: a package manager that fails halfway fails the set"
fakebin dpkg-query 'printf "bash\t5.2-1\tamd64\n"; exit 1'
run "$B" --only platform
failed_set platform "generator packages failed: "
for pm in pacman rpm apk; do
  nobin dpkg-query; nobin apt-mark
  fakebin "$pm" 'echo "bash 5.2-1"; exit 1'
  run "$B" --only platform
  failed_set platform "generator packages failed: "
  has "$(fake_calls)" "$pm "
  nobin "$pm"
done

t "the package list: an empty list fails the set"
fakebin dpkg-query 'exit 0'
run "$B" --only platform
failed_set platform "generator packages failed: "
fakebin dpkg-query 'printf "bash\t5.2-1\tamd64\ngit\t2.47-1\tamd64\n"'; fakebin apt-mark 'echo git'

t "the image list: a Docker that does not answer fails the set"
: > "$FAKE/docker-down"
run "$B" --only platform
failed_set platform "generator docker failed: docker ps did not answer"
find "$FAKE" -name docker-down -delete

t "the image list: a server with no container yet is fine"
find "$FAKE/inspect" -type f -delete
sleep 1
run "$B" --only platform
eq "$RC" 0 "exit status"
like "$OUT" "^ok   platform: "

t "what a killed run left behind is ignored, then deleted once it is stale"
fresh
: > "$BK/kuma/kuma_19990101_000000.tar.gz.partial"
held kuma
sleep 1
run "$B" --only kuma
eq "$RC" 0 "exit status"
like "$OUT" "ok   kuma: .*pruned 0"
works test -e "$BK/kuma/kuma_19990101_000000.tar.gz.partial"     # it may belong to a run that is still going
run "$SBIN/homelab-restore-drill" kuma
like "$OUT" "^PASS kuma \(0h old\): "
touch -d '7 hours ago' "$BK/kuma/kuma_19990101_000000.tar.gz.partial"
sleep 1
run "$B" --only kuma
eq "$RC" 0 "exit status"
refuses test -e "$BK/kuma/kuma_19990101_000000.tar.gz.partial"

# ---- the stamp in an archive's name ---------------------------------------------
stamp_of() { local f; f=$(find "$BK/$1" -name "$1_*.tar.gz" -printf '%f\n' | sort | tail -n 1); f=${f#"$1"_}; printf '%s' "${f%.tar.gz}"; }

t "an archive is named after the real clock"
estate_new; BK=$E/var/backups/homelab; ST=$E/var/lib/homelab/backup-status
t0=$(date +%Y%m%d_%H%M%S)
run "$B" --only adguard
t1=$(date +%Y%m%d_%H%M%S)
eq "$RC" 0 "exit status"
like "$(stamp_of adguard)" "^[0-9]{8}_[0-9]{6}$"
refuses test "$(stamp_of adguard)" \< "$t0"
refuses test "$(stamp_of adguard)" \> "$t1"

t "HOMELAB_STAMP_TIME gives a capture a fixed name, and changes nothing else"
HOMELAB_STAMP_TIME=1893474000 run "$B" --only kuma
eq "$RC" 0 "exit status"
has "$OUT" "homelab-backup 20300101_050000: 1 sets"
has "$OUT" "ok   kuma: kuma_20300101_050000.tar.gz"
works test -s "$BK/kuma/kuma_20300101_050000.tar.gz"
# when the set was verified is the real clock's business
age=$(( $(date +%s) - $(sed -n 's/^epoch=//p' "$ST/kuma") ))
works test "$age" -ge 0 -a "$age" -lt 600
run "$SBIN/homelab-restore-drill" kuma
like "$OUT" "^PASS kuma \(0h old\): "

t "a stamp that is not a number of seconds is refused, and nothing is written"
held adguard
HOMELAB_STAMP_TIME=tomorrow run "$B" --only adguard
eq "$RC" 78 "exit status"
has "$OUT" "HOMELAB_STAMP_TIME is 'tomorrow'. It must be seconds since the epoch"
eq "$(count adguard)" "$HELD_N" "archives of adguard"

t "on a real server the variable is ignored: only a stand-in root reads it"
d0=$(date +%Y%m%d)
real=$(unset HOMELAB_ROOT; HOMELAB_STAMP_TIME=1893474000 bash -c '. "$HOMELAB_LIB/common.sh"; hl_stamp %Y%m%d')
d1=$(date +%Y%m%d)
works test "$real" = "$d0" -o "$real" = "$d1"     # today, on either side of midnight
standin=$(HOMELAB_STAMP_TIME=1893474000 bash -c '. "$HOMELAB_LIB/common.sh"; hl_stamp %Y%m%d')
eq "$standin" 20300101 "the day in a name with HOMELAB_ROOT"

t "nothing that is installed on a server sets the variable"
eq "$(cd "$REPO" && grep -rl HOMELAB_STAMP_TIME _host homelab.conf.example | sort | tr '\n' ' ')" \
   "_host/usr/local/lib/homelab/common.sh " "files that name HOMELAB_STAMP_TIME"
