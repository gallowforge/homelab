# shellcheck shell=bash
# The restore drill: the pass path, and every way an archive can be useless.
D=$SBIN/homelab-restore-drill
fresh() { # a new estate with one verified backup of every set
  estate_new
  BK=$E/var/backups/homelab
  "$SBIN/homelab-backup" >/dev/null 2>&1
}
newest() { find "$BK/$1" -name "$1_*.tar.gz" | sort | tail -n 1; }
# repack <set> <command run inside the unpacked archive>: change what is in the newest archive
repack() {
  local a x; a=$(newest "$1"); x=$E/repack; mkdir -p "$x"
  tar -xzf "$a" -C "$x" && ( cd "$x" && eval "$2" ) || return 1
  # the whole listing is read: a reader that stops at the first line breaks the
  # pipe, and with pipefail that reads as "no ./ prefix"
  case "$(tar -tzf "$a" | sed -n 1p)" in
    ./*) tar -czf "$a" -C "$x" . ;;
    *) ( cd "$x" && find . -mindepth 1 -maxdepth 1 -printf '%P\0' | tar -czf "$a" --null -T - ) ;;
  esac
  find "$x" -depth -delete
}

fresh
t "every set restores and passes"
run "$D"
eq "$RC" 0 "exit status"
for s in adguard couchdb kuma vaultwarden homeassistant platform secrets; do like "$OUT" "^PASS $s \(0h old\): "; done
like "$OUT" "restore drill: 7 passed, 0 failed in [0-9]+s \(restored copies deleted\)"

t "the pass lines say what was proven"
like "$OUT" "PASS vaultwarden .*integrity_check ok, users=2 \(live now 2\), rsa_key.pem identical to live"
like "$OUT" "PASS kuma .*integrity_check ok, monitor=4 \(live now 4\)"
like "$OUT" "PASS adguard .*AdGuardHome.yaml has the expected content"
like "$OUT" "PASS platform .*git bundle clones .*0 commits behind live"
like "$OUT" "PASS homeassistant \(0h old\): Automatic_backup_two.tar opens, 2 members"

t "secret contents are compared, never printed"
like "$OUT" "PASS secrets \(0h old\): 6 files identical to live$"
hasnt "$OUT" "synthetic-not-a-secret"

t "nothing restored is left behind"
eq "$(find "$E/dev/shm" -mindepth 1 | wc -l)" 0 "entries left in the work directory"

t "the live data is not touched"
before=$(find "$E/srv/homelab" -type f -not -path '*/.git/*' -exec sha256sum {} + | sort | sha256sum)
run "$D"
after=$(find "$E/srv/homelab" -type f -not -path '*/.git/*' -exec sha256sum {} + | sort | sha256sum)
eq "$after" "$before" "checksum of every live file"

t "only the named sets are drilled when asked"
run "$D" vaultwarden kuma
like "$OUT" "restore drill: 2 passed, 0 failed"
run "$D" nosuchset
eq "$RC" 2 "exit status"
has "$OUT" "unknown set 'nosuchset'"

# ---- fail paths ---------------------------------------------------------------
t "FAIL: a set with no archive"
mv "$BK/kuma" "$BK/kuma.away"; mkdir "$BK/kuma"
run "$D"
eq "$RC" 1 "exit status"
has "$OUT" "FAIL kuma: no archive in /var/backups/homelab/kuma"
like "$OUT" "restore drill: 6 passed, 1 failed"
find "$BK/kuma" -depth -delete; mv "$BK/kuma.away" "$BK/kuma"

t "FAIL: an archive that does not extract"
a=$(newest couchdb); cp "$a" "$E/keep.tar.gz"
head -c 200 "$E/keep.tar.gz" > "$a"
run "$D" couchdb
eq "$RC" 1 "exit status"
like "$OUT" "FAIL couchdb: couchdb_[0-9_]+\.tar\.gz does not extract"
cp "$E/keep.tar.gz" "$a"

t "FAIL: the database inside is corrupt"
fresh
repack vaultwarden 'python3 -c "
import sys
b = bytearray(open(\"db.sqlite3\", \"rb\").read())
for i in range(4096, min(len(b), 12288)): b[i] = 0x5a
open(\"db.sqlite3\", \"wb\").write(b)"'
run "$D" vaultwarden
eq "$RC" 1 "exit status"
like "$OUT" "FAIL vaultwarden: vaultwarden_[0-9_]+\.tar\.gz: (integrity_check says|table users cannot be counted)"

t "FAIL: the database still answers a count, but its pages are damaged"
fresh
# An index is cut out of the schema, which leaves its pages orphaned: every
# query still works, and only integrity_check notices.
repack vaultwarden 'sqlite3 db.sqlite3 "CREATE INDEX damaged ON ciphers(name);" &&
  sqlite3 -cmd ".dbconfig defensive off" db.sqlite3 "PRAGMA writable_schema=ON; DELETE FROM sqlite_master WHERE rowid = (SELECT max(rowid) FROM sqlite_master);" >/dev/null'
run "$D" vaultwarden
eq "$RC" 1 "exit status"
like "$OUT" "FAIL vaultwarden: vaultwarden_[0-9_]+\.tar\.gz: integrity_check says .*never used"

t "FAIL: the archive lost the signing key"
fresh
repack vaultwarden 'mv rsa_key.pem rsa_key.gone'
run "$D" vaultwarden
eq "$RC" 1 "exit status"
like "$OUT" "FAIL vaultwarden: vaultwarden_[0-9_]+\.tar\.gz: no member matching '.*rsa_key.*'"

t "FAIL: the signing key in the archive is not the live one"
fresh
repack vaultwarden 'echo "another key" > rsa_key.pem'
run "$D" vaultwarden
eq "$RC" 1 "exit status"
like "$OUT" "FAIL vaultwarden: .*rsa_key.pem"
hasnt "$OUT" "another key"

t "FAIL: the counted table is empty in the copy while live has rows"
fresh
repack vaultwarden 'sqlite3 db.sqlite3 "DELETE FROM users;"'
run "$D" vaultwarden
eq "$RC" 1 "exit status"
like "$OUT" "FAIL vaultwarden: .*users=0 in the restored copy, live has 2"

t "FAIL: a restored file no longer has its expected content"
fresh
repack adguard 'echo "truncated" > conf/AdGuardHome.yaml'
run "$D" adguard
eq "$RC" 1 "exit status"
like "$OUT" "FAIL adguard: .*AdGuardHome.yaml"

t "FAIL: a file differs from live and was not changed after the backup"
fresh
repack secrets 'echo "COUCHDB_PASSWORD=bit-rot" > srv/homelab/couchdb/.env'
run "$D" secrets
eq "$RC" 1 "exit status"
like "$OUT" "FAIL secrets: .*1 of [0-9]+ files differ from live and were not changed after the backup"
hasnt "$OUT" "bit-rot"

t "a file edited AFTER the backup is noted, not failed"
fresh
sleep 1
echo 'COUCHDB_PASSWORD=changed-on-purpose' > "$E/srv/homelab/couchdb/.env"
run "$D" secrets
eq "$RC" 0 "exit status"
like "$OUT" "PASS secrets .*1 changed after the backup ran"

t "a volatile file may differ without failing"
fresh
touch -d '1 hour ago' "$E/srv/homelab/homeassistant/config/.storage/backup"
repack secrets 'echo "{\"rewritten\": true}" > srv/homelab/homeassistant/config/.storage/backup'
run "$D" secrets
eq "$RC" 0 "exit status"

t "FAIL: the git bundle is not a bundle"
fresh
repack platform 'echo "not a bundle" > generated/repo.bundle'
run "$D" platform
eq "$RC" 1 "exit status"
has "$OUT" "the git bundle does not clone"

t "FAIL: the bundle's history is not the live history"
fresh
git -C "$E/srv/homelab" -c user.name=Alex -c user.email=alex@example.com commit -q --amend -m "Rewritten history"
run "$D" platform
eq "$RC" 1 "exit status"
like "$OUT" "FAIL platform: .*is not the live HEAD .* or an ancestor of it"

t "commits made after the backup are counted, not failed"
fresh
echo "# later" >> "$E/srv/homelab/.gitignore"
git -C "$E/srv/homelab" -c user.name=Alex -c user.email=alex@example.com commit -q -am "Later change"
run "$D" platform
eq "$RC" 0 "exit status"
like "$OUT" "PASS platform .*1 commits behind live"

t "FAIL: the linked Home Assistant backup is not a tar"
fresh
newest_ha=$(find "$BK/homeassistant" -name '*.tar' -printf '%T@ %p\n' | sort -n | tail -n 1 | cut -d' ' -f2-)
cp "$newest_ha" "$E/ha.keep"; rm -f "$newest_ha"; echo "not a tar" > "$newest_ha"
run "$D" homeassistant
eq "$RC" 1 "exit status"
like "$OUT" "FAIL homeassistant: .*does not open as a tar"

t "one failing set does not hide the others"
run "$D"
eq "$RC" 1 "exit status"
like "$OUT" "restore drill: 6 passed, 1 failed"

t "a set you add to the list is drilled without touching the drill"
fresh
mkdir -p "$E/srv/homelab/wiki/data"; echo "page one" > "$E/srv/homelab/wiki/data/home.md"
printf '\n[wiki]\ntype = dir\nkeep = 7\nroot = {repo}/wiki\ninclude = data\nrequire = ^data/home\\.md$\nexpect = data/home.md:^page\n' >> "$E/etc/homelab/backups.conf"
"$SBIN/homelab-backup" --only wiki >/dev/null 2>&1
run "$D" wiki
eq "$RC" 0 "exit status"
like "$OUT" "PASS wiki .*home.md has the expected content"

# ---- every FAIL line, one at a time --------------------------------------------
# Each test below breaks one thing and expects that thing's own sentence. A
# check that is switched off lets the drill go on, to a different sentence or
# to a PASS, so each of these fails when its check is removed.
#
# empty_set <set>: the set's folder is there and holds nothing
empty_set() { mv "$BK/$1" "$BK/$1.away"; mkdir "$BK/$1"; }
# cut_short <set>: the newest archive ends after 200 bytes
cut_short() { local a; a=$(newest "$1"); head -c 200 "$a" > "$a.cut"; mv -f "$a.cut" "$a"; }
# failing <set> <regex>: the drill of this one set failed with this sentence
failing() {
  run "$D" "$1"
  eq "$RC" 1 "exit status"
  like "$OUT" "^FAIL $1: $2"
  hasnt "$OUT" "PASS $1"
  like "$OUT" "restore drill: 0 passed, 1 failed"
  eq "$(find "$E/dev/shm" -mindepth 1 | wc -l)" 0 "entries left in the work directory"
}

fresh
t "FAIL: no archive, for a folder set, a files set and a linked set"
empty_set adguard; empty_set secrets; empty_set homeassistant
failing adguard "no archive in /var/backups/homelab/adguard$"
failing secrets "no archive in /var/backups/homelab/secrets$"
failing homeassistant "no linked backup in /var/backups/homelab/homeassistant$"

t "FAIL: a cut-off archive, for a database set and a files set"
cut_short vaultwarden; cut_short platform
failing vaultwarden "vaultwarden_[0-9_]+\.tar\.gz does not extract$"
failing platform "platform_[0-9_]+\.tar\.gz does not extract$"

t "FAIL: a required member is gone from a folder set"
fresh
repack couchdb 'mv couchdb-etc couchdb-gone'
failing couchdb "couchdb_[0-9_]+\.tar\.gz: no member matching '\^couchdb-etc/'$"

t "FAIL: a forbidden member is in the archive, even one that equals the live file"
# shellcheck disable=SC2016  # run inside the unpacked archive: expanded there
repack platform 'cp "$HOMELAB_ROOT/etc/homelab/homelab.conf" etc/homelab/homelab.conf'
failing platform "platform_[0-9_]+\.tar\.gz: contains a forbidden member matching '\^etc/homelab/homelab.*conf\\$'$"

t "FAIL: the linked backup opens, and what must be in it is not"
newest_ha=$(find "$BK/homeassistant" -name '*.tar' -printf '%T@ %p\n' | sort -n | tail -n 1 | cut -d' ' -f2-)
rm -f "$newest_ha"; tar -cf "$newest_ha" -C "$E/.ha" ./homeassistant.tar.gz
failing homeassistant "Automatic_backup_[a-z]+\.tar: no member matching 'backup.*json\\$'$"

t "FAIL: the database is in the member list and empty"
repack vaultwarden ': > db.sqlite3'
failing vaultwarden "no database in vaultwarden_[0-9_]+\.tar\.gz$"

t "FAIL: the database is sound and the counted table is gone"
fresh
repack vaultwarden 'sqlite3 db.sqlite3 "DROP TABLE users;"'
failing vaultwarden "vaultwarden_[0-9_]+\.tar\.gz: table users cannot be counted in the restored copy$"

t "FAIL: a folder archive that restores folders and no file"
mkdir -p "$E/srv/homelab/wiki/data"; echo "page one" > "$E/srv/homelab/wiki/data/home.md"
printf '\n[wiki]\ntype = dir\nkeep = 7\nroot = {repo}/wiki\ninclude = data\nrequire = ^data/\n' >> "$E/etc/homelab/backups.conf"
"$SBIN/homelab-backup" --only wiki >/dev/null 2>&1
run "$D" wiki
eq "$RC" 0 "exit status before the archive is emptied"
repack wiki 'find data -type f -delete'
failing wiki "wiki_[0-9_]+\.tar\.gz restored no files$"

t "FAIL: a files archive that restores folders and no file"
mkdir -p "$E/etc/notes"; echo "a note" > "$E/etc/notes/one.txt"
printf '\n[notes]\ntype = files\nkeep = 7\npaths = /etc/notes\n' >> "$E/etc/homelab/backups.conf"
"$SBIN/homelab-backup" --only notes >/dev/null 2>&1
run "$D" notes
eq "$RC" 0 "exit status before the archive is emptied"
repack notes 'find etc -type f -delete'
failing notes "notes_[0-9_]+\.tar\.gz restored no files$"

t "FAIL: a set's work folder cannot be made"
wrap mkdir '*/kuma) exit 1 ;;'
failing kuma "cannot create .*/kuma$"
nobin mkdir

t "FAIL: a set of a type the drill does not know"
printf '#!/bin/bash\nprintf "ghost\\tpaper\\t7\\t48\\n"\n' > "$FAKE/engine"; chmod +x "$FAKE/engine"
HOMELAB_BACKUP_ENGINE=$FAKE/engine failing ghost "unknown type ''$"

t "a drill that is given no sets says so, and that is not a pass"
printf '#!/bin/bash\nexit 0\n' > "$FAKE/engine"
HOMELAB_BACKUP_ENGINE=$FAKE/engine run "$D"
eq "$RC" 2 "exit status"
like "$OUT" "^FAIL drill: .* --list-sets returned no sets$"
hasnt "$OUT" "restore drill:"

t "a drill with nowhere to restore to says so, and that is not a pass"
fakebin mktemp 'exit 1'
run "$D"
eq "$RC" 2 "exit status"
like "$OUT" "^FAIL drill: cannot create a work directory in "
hasnt "$OUT" "restore drill:"
nobin mktemp
