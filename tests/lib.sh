#!/bin/bash
# tests/lib.sh - assertions, and a synthetic estate the real scripts run against.
#
# Nothing here touches the machine the suite runs on. Every script is started
# with HOMELAB_ROOT pointing at a throwaway directory that stands in for "/",
# HOMELAB_UNPRIVILEGED=1, and a PATH that holds only:
#   1. $FAKE/bin     fakes one test adds for itself (a package manager, vcgencmd)
#   2. tests/fakes   recorders for docker, curl, systemctl, journalctl, tailscale,
#                    dig, iptables, tmux, ssh, rsync, logger ...
#   3. a directory of links to the plain tools the scripts need (coreutils,
#      git, sqlite3, tar, jq ...), and nothing else
# So no test can reach Docker, the network, systemd, a package manager or a
# real notification endpoint, whatever is installed on the machine running it.
#
# shellcheck shell=bash
# shellcheck disable=SC2034  # variables set here are read by the test files

REPO=${REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
SBIN=$REPO/_host/usr/local/sbin
T_PASS=0; T_FAIL=0; T_NAME=""

t()     { T_NAME=$1; }
pass()  { T_PASS=$((T_PASS + 1)); [ "${VERBOSE:-0}" = 1 ] && printf '  ok   %s\n' "$T_NAME"; return 0; }
fail()  { T_FAIL=$((T_FAIL + 1)); printf '  FAIL %s\n       %s\n' "$T_NAME" "$1"; return 0; }
# eq <got> <want> [what]
eq()    { if [ "$1" = "$2" ]; then pass; else fail "${3:-value}: got '$1', want '$2'"; fi; }
# has <text> <fixed substring>
has()   { case "$1" in *"$2"*) pass ;; *) fail "missing '$2' in: $(head -c 600 <<< "$1")" ;; esac; }
hasnt() { case "$1" in *"$2"*) fail "unexpected '$2' in: $(head -c 600 <<< "$1")" ;; *) pass ;; esac; }
# like <text> <extended regex>
like()  { if grep -qE -- "$2" <<< "$1"; then pass; else fail "no match for /$2/ in: $(head -c 600 <<< "$1")"; fi; }
works()   { if "$@" >/dev/null 2>&1; then pass; else fail "expected success: $*"; fi; }
refuses() { if "$@" >/dev/null 2>&1; then fail "expected failure: $*"; else pass; fi; }
# run <cmd...>: run it, keep stdout+stderr in OUT and the exit status in RC
run()   { OUT=$("$@" 2>&1); RC=$?; }

# ---- a PATH with plain tools only ---------------------------------------------
PLAIN_TOOLS="bash sh env cat cp mv rm ln ls mkdir rmdir mktemp chmod chown touch stat date sleep
  head tail cut tr sort uniq wc tee basename dirname readlink realpath id uname hostname true false
  printf echo test expr seq nproc du install cmp diff sed awk gawk mawk grep find xargs tar gzip gunzip
  zcat sqlite3 git jq python3 flock timeout getent base64 sha256sum od comm paste tac kill ps
  df findmnt openssl"
plain_path() { # plain_path: build the tool directory once per run, print it
  local d=$TEST_TMP/plain-bin t real
  if [ ! -d "$d" ]; then
    mkdir -p "$d"
    for t in $PLAIN_TOOLS; do
      real=$(PATH=$ORIG_PATH command -v "$t" 2>/dev/null) || continue
      case "$real" in /*) ln -s "$real" "$d/$t" ;; esac
    done
  fi
  printf '%s' "$d"
}

# ---- the synthetic estate -----------------------------------------------------
# estate_new: a fresh fake root in $E with the settings file, a git checkout of
# "the repository" at /srv/homelab, and data for every stack the backup list
# knows. All values are invented.
estate_new() {
  E=$(mktemp -d "$TEST_TMP/estate.XXXXXX")
  FAKE=$E/.fake; mkdir -p "$FAKE/bin" "$FAKE/inspect"; : > "$FAKE/calls.log"
  export E FAKE
  export HOMELAB_ROOT=$E HOMELAB_UNPRIVILEGED=1
  export HOMELAB_LIB=$REPO/_host/usr/local/lib/homelab
  export HOMELAB_BACKUP_ENGINE=$SBIN/homelab-backup HOMELAB_BACKUP_RETRY_S=0
  export HOMELAB_NOTIFY_BIN=$SBIN/homelab-notify HOMELAB_NOTIFY_SLEEP=0
  export HOMELAB_DRILL_DIR=$E/dev/shm
  PLAIN=$(plain_path)
  export PLAIN
  export PATH="$FAKE/bin:$REPO/tests/fakes:$PLAIN"
  export HOMELAB_PROC=$FAKE/proc HOMELAB_SYS=$FAKE/sys
  mkdir -p "$FAKE/proc" "$FAKE/sys/class/thermal/thermal_zone0"
  printf 'MemTotal:       32000000 kB\nMemAvailable:   24000000 kB\n' > "$FAKE/proc/meminfo"
  printf 'processor\t: 0\nprocessor\t: 1\nprocessor\t: 2\nprocessor\t: 3\n' > "$FAKE/proc/cpuinfo"
  echo 41000 > "$FAKE/sys/class/thermal/thermal_zone0/temp"
  unset HOMELAB_CONF HOMELAB_BACKUP_CONF
  local op r
  # the estate is a Debian-like host until a test says otherwise
  fakebin dpkg-query 'printf "bash\t5.2-1\tamd64\ngit\t2.47-1\tamd64\n"'
  fakebin apt-mark 'echo git'
  op=$(id -un); r=$E/srv/homelab
  mkdir -p "$E/etc/homelab/certs" "$E/var/lib/homelab" "$E/run/homelab" "$E/dev/shm" "$r" \
           "$E/etc/systemd/system" "$E/etc/sysctl.d" "$E/etc/tmpfiles.d" "$E/usr/local/sbin" "$E/usr/local/lib/homelab"
  sed -e "s|^HOMELAB_OPERATOR=.*|HOMELAB_OPERATOR=$op|" \
      -e 's|^HOMELAB_STACKS=.*|HOMELAB_STACKS="adguard caddy vaultwarden couchdb uptime-kuma watchtower homeassistant"|' \
      -e 's|^HOMELAB_MIRRORS=.*|HOMELAB_MIRRORS=|' \
      "$REPO/homelab.conf.example" > "$E/etc/homelab/homelab.conf"
  chmod 640 "$E/etc/homelab/homelab.conf"
  cp "$REPO/_host/etc/homelab/backups.conf" "$E/etc/homelab/backups.conf"
  printf 'PRETTY_NAME="Example Linux 1"\nID=example\n' > "$E/etc/os-release"
  printf '# no reminders\n' > "$E/etc/homelab/reminders.conf"
  printf 'UUID=0000-0000 / ext4 defaults 0 1\n' > "$E/etc/fstab"
  printf 'homelab\n' > "$E/etc/hostname"
  printf 'cert\n' > "$E/etc/homelab/certs/homelab.example-tailnet.ts.net.crt"
  printf 'key\n'  > "$E/etc/homelab/certs/homelab.example-tailnet.ts.net.key"
  # AdGuard Home
  mkdir -p "$r/adguard/conf"
  printf 'http:\n  address: 127.0.0.1:3002\ndns:\n  port: 53\nschema_version: 29\n' > "$r/adguard/conf/AdGuardHome.yaml"
  # CouchDB
  mkdir -p "$r/couchdb/couchdb-data/shards" "$r/couchdb/couchdb-etc"
  printf 'couch\n' > "$r/couchdb/couchdb-data/_dbs.couch"
  printf 'notes\n' > "$r/couchdb/couchdb-data/shards/notes.1700000000.couch"
  printf '[couchdb]\nsingle_node = true\n' > "$r/couchdb/couchdb-etc/docker.ini"
  printf 'COUCHDB_USER=admin\nCOUCHDB_PASSWORD=synthetic-not-a-secret\n' > "$r/couchdb/.env"
  # Uptime Kuma
  mkdir -p "$r/uptime-kuma/data"
  sqlite3 "$r/uptime-kuma/data/kuma.db" "CREATE TABLE monitor(id INTEGER PRIMARY KEY, name TEXT);
    INSERT INTO monitor(name) VALUES ('Vaultwarden'),('CouchDB'),('AdGuard DNS'),('Front door TLS');"
  # Vaultwarden
  mkdir -p "$r/vaultwarden/data"
  sqlite3 "$r/vaultwarden/data/db.sqlite3" "CREATE TABLE users(uuid TEXT PRIMARY KEY, email TEXT);
    CREATE TABLE ciphers(uuid TEXT PRIMARY KEY, name TEXT);
    INSERT INTO users VALUES ('u1','alex@example.com'),('u2','sam@example.com');
    WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<412)
      INSERT INTO ciphers SELECT 'c'||i, 'item '||i FROM n;"
  head -c 1704 /dev/urandom | base64 > "$r/vaultwarden/data/rsa_key.pem"
  printf 'DOMAIN=https://homelab.example-tailnet.ts.net:8452\nADMIN_TOKEN=synthetic-not-a-secret\n' > "$r/vaultwarden/.env"
  # Home Assistant: two finished backups of its own, older than min_age_min
  mkdir -p "$r/homeassistant/config/backups" "$r/homeassistant/config/.storage" "$E/.ha"
  printf '{"name": "Automatic backup", "date": "2030-01-01T04:50:00", "protected": true}\n' > "$E/.ha/backup.json"
  printf 'payload\n' > "$E/.ha/homeassistant.tar.gz"
  tar -cf "$r/homeassistant/config/backups/Automatic_backup_one.tar" -C "$E/.ha" ./backup.json ./homeassistant.tar.gz
  tar -cf "$r/homeassistant/config/backups/Automatic_backup_two.tar" -C "$E/.ha" ./backup.json ./homeassistant.tar.gz
  touch -d '3 hours ago' "$r/homeassistant/config/backups/Automatic_backup_one.tar"
  touch -d '30 minutes ago' "$r/homeassistant/config/backups/Automatic_backup_two.tar"
  printf '{"data": {"config": {"create_backup": {"password": "synthetic"}}}}\n' > "$r/homeassistant/config/.storage/backup"
  # the repository itself: tracked files only, as on a real server
  cp -r "$REPO/_host" "$r/_host"
  cp "$REPO/homelab.conf.example" "$r/"
  for s in adguard caddy couchdb uptime-kuma vaultwarden watchtower homeassistant; do
    mkdir -p "$r/$s"; cp "$REPO/$s/docker-compose.yml" "$r/$s/" 2>/dev/null || true
  done
  cp "$REPO/caddy/Caddyfile" "$r/caddy/"
  printf '/*/.env\n/*/data/\n/adguard/conf/\n/couchdb/couchdb-*/\n/homeassistant/config/\n' > "$r/.gitignore"
  git -C "$r" init -q -b main
  git -C "$r" -c user.name=Alex -c user.email=alex@example.com add -A
  git -C "$r" -c user.name=Alex -c user.email=alex@example.com commit -q -m "Synthetic estate"
  # everything above is "older than the next backup"
  find "$E" -newermt '1 minute ago' -not -path "*/.git/*" -not -name '*.tar' -exec touch -d '2 minutes ago' {} + 2>/dev/null || true
}

# estate_healthy: everything the health check looks at is in order. Runs one
# real backup, so every set has a verified archive.
estate_healthy() {
  local c
  chmod 600 "$E"/srv/homelab/*/.env
  for c in adguard caddy vaultwarden couchdb uptime-kuma watchtower homeassistant; do
    container "$c" running healthy 0
  done
  container vaultwarden running healthy 0 1.35.2
  printf '{"tag_name": "1.35.2", "published_at": "2030-01-01T00:00:00Z"}\n' \
    > "$FAKE/body-$(printf '%s' 'https://api.github.com/repos/dani-garcia/vaultwarden/releases/latest' | tr -c 'A-Za-z0-9' '_')"
  printf '{"BackendState": "Running", "Self": {"Online": true, "KeyExpiry": "2099-01-01T00:00:00Z"}}\n' > "$FAKE/tailscale-status.json"
  echo 192.0.2.50 > "$FAKE/dig-127.0.0.1"; echo 192.0.2.50 > "$FAKE/dig-192.0.2.1"
  cert_pair 60
  cp "$E/etc/homelab/certs/homelab.example-tailnet.ts.net.crt" "$FAKE/served.crt"
  "$E/srv/homelab/_host/install.sh" --apply >/dev/null 2>&1
  "$SBIN/homelab-docker-guard" apply >/dev/null 2>&1
  HOMELAB_NOTIFY_BIN=true "$SBIN/homelab-backup" >/dev/null 2>&1
  "$SBIN/homelab-backup-push" --stamp desktop.example.com >/dev/null 2>&1
  fake_reset
}

fakebin() { # fakebin <name> <bash body>: a command that exists only for this estate
  # shellcheck disable=SC2016  # the body of the fake: expanded when it runs
  printf '#!/bin/bash\nprintf "%%s %%s\\n" "$(basename "$0")" "$*" >> "$FAKE/calls.log"\n%s\n' "$2" > "$FAKE/bin/$1"
  chmod +x "$FAKE/bin/$1"
}
nobin() { mv -f "$FAKE/bin/$1" "$FAKE/bin/.$1.off" 2>/dev/null; return 0; }
wrap() { # wrap <plain tool> <case arms on "$*">: the real tool, except for the calls the arms name
  # shellcheck disable=SC2016  # the body of the fake: expanded when it runs
  fakebin "$1" "$(printf 'case "$*" in\n%s\nesac\nexec "$PLAIN/%s" "$@"' "$2" "$1")"
}

container() { # container <name> <status> <health> <restarts> [version]
  printf '%s %s %s %s\n' "$2" "$3" "$4" "${5:-}" > "$FAKE/inspect/$1"
}

cert_pair() { # cert_pair <days> [name]: a self-signed certificate for the estate's domain, valid that long
  local d=$E/etc/homelab/certs n=${2:-homelab.example-tailnet.ts.net}
  mkdir -p "$d"
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days "$1" \
    -subj "/CN=$n" -keyout "$d/$n.key" -out "$d/$n.crt" >/dev/null 2>&1
}

setting() { # setting KEY VALUE: change one line of the estate's settings file
  local f=$E/etc/homelab/homelab.conf
  if grep -q "^$1=" "$f"; then sed -i "s|^$1=.*|$1=$2|" "$f"; else printf '%s=%s\n' "$1" "$2" >> "$f"; fi
}

fake_calls() { cat "$FAKE/calls.log" 2>/dev/null; }          # every fake invocation so far
fake_reset() { : > "$FAKE/calls.log"; }
posts()      { grep -c '^curl POST' "$FAKE/calls.log" 2>/dev/null || true; }   # notifications that left
