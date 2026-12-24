#!/bin/bash
# scripts/readme-demo.sh - capture the terminal sessions shown in the README by
# running the real scripts from _host/ on synthetic data.
#
#   scripts/readme-demo.sh [out-dir]     default: docs/readme/src/demo
#   scripts/readme-demo.sh --show        print the sessions, write nothing (make demo)
#
# Nothing touches the machine this runs on, and it needs no root, no Docker and
# no network. It uses the same throwaway estate as the test suite (tests/lib.sh):
# a directory that stands in for "/", with a settings file, a checkout of this
# repository at /srv/homelab, invented app data, and stand-ins for docker, curl,
# systemctl and the other commands that would reach outside. In a session,
# $ROOT is that directory and $ALERTS is the log of the webhook endpoint.
#
# Each session is a list of command lines. A line is written after a "$ " prompt
# and then run exactly as written; whatever it prints is the capture. Nothing is
# edited afterwards. The run stops if a capture names the machine it ran on, or
# the day it was made.
#
# The clock: an archive is named after the moment it was written, and a picture
# of that name would show the day the picture was taken. So the sessions run
# with HOMELAB_STAMP_TIME set to one fixed instant, 2030-01-01 05:00:00 UTC,
# and every name carries that. It is the only thing the variable changes (see
# hl_stamp in _host/usr/local/lib/homelab/common.sh): ages such as "0h old" are
# still measured with the real clock, and a real server ignores the variable.
#
# Needs bash, git, sqlite3, jq, tar, gzip, openssl and python3.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SHOW=0; [ "${1:-}" = --show ] && { SHOW=1; shift; }
OUT=${1:-$REPO/docs/readme/src/demo}
for tool in git sqlite3 jq tar gzip openssl python3; do
  command -v "$tool" >/dev/null || { echo "readme-demo: missing tool: $tool" >&2; exit 2; }
done

export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOMELAB_STAMP_TIME=1893474000      # 2030-01-01 05:00:00 UTC, in every name
ORIG_PATH=$PATH; export ORIG_PATH
TEST_TMP=$(mktemp -d "${TMPDIR:-/tmp}/homelab-demo.XXXXXX"); export TEST_TMP
# shellcheck disable=SC2317,SC2329  # called by the trap
cleanup() { [ -d "${TEST_TMP:-}" ] && { chmod -R u+w "$TEST_TMP" 2>/dev/null; find "$TEST_TMP" -depth -delete 2>/dev/null; }; return 0; }
trap cleanup EXIT
# shellcheck source=tests/lib.sh
. "$REPO/tests/lib.sh"
[ "$SHOW" = 1 ] && OUT=$TEST_TMP/sessions
mkdir -p "$OUT"

# estate [webhook]: a fresh healthy server. With "webhook", alerts go to a
# generic webhook whose log is $ALERTS.
estate() {
  estate_new
  if [ "${1:-}" = webhook ]; then
    setting HOMELAB_NOTIFY webhook
    setting HOMELAB_NOTIFY_URL https://alerts.example.com/hooks/homelab
  fi
  estate_healthy
  export ROOT=$E ALERTS=$FAKE/webhook.jsonl
  : > "$ALERTS"
  export PATH="$SBIN:$PATH"       # the scripts by name, as on a server
}

# session <name>: read command lines from stdin, run them in the checkout
session() {
  local name=$1 line
  : > "$OUT/$name.txt"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    printf '$ %s\n' "$line" >> "$OUT/$name.txt"
    ( cd "$E/srv/homelab" && eval "$line" ) >> "$OUT/$name.txt" 2>&1 < /dev/null || true
  done
  if [ "$SHOW" = 1 ]; then printf '\n# ---- %s ----\n' "$name"; cat "$OUT/$name.txt"
  else echo "wrote ${OUT#"$REPO"/}/$name.txt ($(wc -l < "$OUT/$name.txt") lines)"; fi
}

# ---- 1. the nightly path: no drift, backup, restore drill, health -------------
estate
session run <<'EOF'
./_host/install.sh | tail -n 1
homelab-backup
homelab-restore-drill
homelab-health
EOF

# ---- 2. the same, short: for a narrow terminal --------------------------------
session session <<'EOF'
./_host/install.sh | tail -n 1
homelab-backup | tail -n 1
homelab-restore-drill | grep -E 'couchdb|kuma|drill'
homelab-health | tail -n 1
EOF

# ---- 3. one problem is one alert, and its repair is one all-clear -------------
estate webhook
session alert <<'EOF'
chmod 644 couchdb/.env                 # a secret file becomes readable by everyone
homelab-health
homelab-health                         # still wrong: no second alert
chmod 600 couchdb/.env
homelab-health
jq -r '"\(.priority)\t\(.title)"' $ALERTS     # what the endpoint received
EOF

# ---- 4. drift: a file edited by hand on the server ----------------------------
estate
session drift <<'EOF'
echo '# quick fix, made by hand' >> $ROOT/usr/local/sbin/homelab-backup
./_host/install.sh | grep -v -E '^(OK|SKIP) '
echo '# not committed yet' >> _host/usr/local/sbin/homelab-health
./_host/install.sh --apply | tail -n 2
git checkout -q _host && ./_host/install.sh --apply | grep installed
./_host/install.sh | tail -n 1
EOF

# ---- 5. the settings file is checked before anything runs ---------------------
estate
session settings <<'EOF'
homelab doctor
sed -i 's/^HOMELAB_NOTIFY=.*/HOMELAB_NOTIFY=pigeon/' $ROOT/etc/homelab/homelab.conf
homelab-backup
sed -i 's/^HOMELAB_NOTIFY=.*/HOMELAB_NOTIFY=ntfy/; s/^HOMELAB_DOMAIN=.*/HOMELAB_DOMAIN=/' $ROOT/etc/homelab/homelab.conf
homelab doctor | grep -E '^(ERROR|RESULT)'
EOF

# ---- 6. the README's quickstart settings: three stacks, every optional part off
estate_new
setting HOMELAB_STACKS '"caddy vaultwarden couchdb"'
setting HOMELAB_DOMAIN homelab.example.com
setting HOMELAB_TLS internal
setting HOMELAB_DNS_FALLBACK ''
setting HOMELAB_TAILNET off
setting HOMELAB_TAILNET_IP ''
setting HOMELAB_NOTIFY off
setting HOMELAB_NOTIFY_URL ''
setting HOMELAB_HEARTBEAT_URL ''
setting HOMELAB_MIRRORS ''
find "$E/etc/homelab/certs" -type f -delete
find "$E/srv/homelab/watchtower" "$E/srv/homelab/adguard" -name .env -delete 2>/dev/null || true
chmod 600 "$E"/srv/homelab/*/.env
for c in caddy vaultwarden couchdb; do container "$c" running healthy 0; done
container vaultwarden running healthy 0 1.35.2
printf '{"tag_name": "1.35.2", "published_at": "2030-01-01T00:00:00Z"}\n' \
  > "$FAKE/body-$(printf '%s' 'https://api.github.com/repos/dani-garcia/vaultwarden/releases/latest' | tr -c 'A-Za-z0-9' '_')"
cert_pair 30 homelab.example.com
mv "$E/etc/homelab/certs/homelab.example.com.crt" "$FAKE/served.crt"
find "$E/etc/homelab/certs" -type f -delete
sed -n 's|^etc/systemd/system/\([^ ]*\) .*|\1|p' "$REPO/_host/MANIFEST" > "$FAKE/disabled"   # no unit is enabled yet
export ROOT=$E PATH="$SBIN:$PATH"
session quickstart <<'EOF2'
./_host/install.sh --bootstrap | tail -n 1
./_host/install.sh --apply | grep ENABLED
./_host/install.sh | tail -n 1
homelab doctor
homelab-backup
homelab-restore-drill
homelab-health --dry-run
EOF2

# ---- a capture must not name the machine it was made on, or the day ------------
me=$(id -un)
if grep -n -F -e "$TEST_TMP" -e "$HOME" -e "$(hostname)" "$OUT"/*.txt \
   || grep -n -w -F -e "$me" "$OUT"/*.txt; then
  echo "readme-demo: a capture names this machine or account (lines above). Not publishable." >&2
  exit 1
fi
# today and yesterday, as a name is stamped and as a person writes a date
if grep -n -E -e "$(date +%Y%m%d)|$(date +%F)|$(date -d yesterday +%Y%m%d)|$(date -d yesterday +%F)" "$OUT"/*.txt; then
  echo "readme-demo: a capture shows the day it was made (lines above). Not publishable." >&2
  exit 1
fi
echo "RESULT: $(find "$OUT" -name '*.txt' | wc -l) sessions on synthetic data, nothing outside ${TMPDIR:-/tmp} touched"
