#!/bin/bash
# Step 2: install from scratch. Bootstrap the state directories and the Docker
# network, install every host file the MANIFEST lists, and prove there is no
# drift left.
# shellcheck source=ci/e2e/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
I=$CHECKOUT/_host/install.sh

step "before: a new server is all drift"
out=$(root "$I" || true)
need "$out" '^MISSING usr/local/sbin/homelab-backup$' "first drift check"
need "$out" '^RESULT: DRIFT' "first drift check"

step "install.sh --bootstrap"
out=$(root "$I" --bootstrap); echo "$out"
need "$out" '^RESULT: bootstrap complete' "bootstrap"

step "install.sh --apply"
out=$(root "$I" --apply); echo "$out" | tail -n 15
need "$out" 'ENABLED homelab-backup.timer' "apply"

step "after: no drift, and the parts that are off were skipped"
out=$(root "$I") || die "the drift check found drift after --apply:
$out"
need "$out" '^RESULT: no drift' "second drift check"
need "$out" "^SKIP    etc/systemd/system/homelab-heartbeat.timer" "an optional part that is off"

step "the Docker port guard is in place"
out=$(root "$BIN/homelab-docker-guard" check); echo "$out"
need "$out" '^OK 4 guard rules in DOCKER-USER' "docker guard"
