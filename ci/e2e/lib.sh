# shellcheck shell=bash
# ci/e2e/lib.sh - shared by the end-to-end steps.
#
# On a CI runner the steps act on the real machine: root through sudo, real
# Docker, real systemd, and a notifier endpoint that is a small local server
# (ci/fake-notifier.py). The local test suite runs the same files against the
# synthetic estate (tests/10-e2e.sh): there E2E_ROOT is the fake root and sudo,
# docker, systemctl and curl are recorders. The steps themselves do not know
# which of the two they are in.
#
#   E2E_ROOT    a directory standing in for "/" ("" on a runner)
#   E2E_REPO    the checkout's path as the server sees it (default: this checkout)
#   E2E_SUDO    how to become root ("sudo" on a runner, "" in the local suite)
#   E2E_ALERTS  the file the notifier endpoint appends one JSON line per alert to
#   E2E_STACKS  the stacks brought up (default: caddy vaultwarden couchdb)
#   E2E_WAIT    seconds to wait for containers and alerts (default 300)
#   E2E_SETTLE  seconds to wait before concluding that NO further alert came (default 8)
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
E2E_ROOT=${E2E_ROOT:-}
E2E_REPO=${E2E_REPO:-$(cd "$HERE/../.." && pwd)}
E2E_SUDO=${E2E_SUDO-sudo}
E2E_ALERTS=${E2E_ALERTS:-${RUNNER_TEMP:-/tmp}/homelab-alerts.jsonl}
E2E_STACKS=${E2E_STACKS:-caddy vaultwarden couchdb}
E2E_WAIT=${E2E_WAIT:-300}
E2E_SETTLE=${E2E_SETTLE:-8}
CHECKOUT=$E2E_ROOT$E2E_REPO
CONF=$E2E_ROOT/etc/homelab/homelab.conf
BIN=$E2E_ROOT/usr/local/sbin
NAME=ci
DOMAIN=homelab.example.com
NOTIFY_URL=http://127.0.0.1:8099/alerts

step()  { printf '\n== %s\n' "$*"; }
die()   { printf 'E2E FAILED: %s\n' "$*" >&2; exit 1; }
# need <text> <extended regex> <what>
need()  { grep -qE -- "$2" <<< "$1" || die "$3: no line matches /$2/ in:
$1"; }
never() { if grep -qE -- "$2" <<< "$1"; then die "$3: found /$2/ in:
$1"; fi; }
root()  { # root <cmd...>: run as root
  # shellcheck disable=SC2086  # E2E_SUDO is empty or one word
  $E2E_SUDO "$@"
}
alerts() { if [ -f "$E2E_ALERTS" ]; then grep -c . "$E2E_ALERTS" || true; else echo 0; fi; }
# wait_for <seconds> <what> <cmd...>: poll until the command succeeds
wait_for() {
  local limit=$1 what=$2 t=0; shift 2
  until "$@" >/dev/null 2>&1; do
    t=$((t + 2)); [ "$t" -le "$limit" ] || die "timed out after ${limit}s waiting for $what"
    sleep 2
  done
}
# unit_log <unit>: what the unit's latest run printed
unit_log() {
  root journalctl --sync >/dev/null 2>&1 || true
  root journalctl -u "$1" --no-pager -o cat -n 60
}
