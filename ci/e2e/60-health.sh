#!/bin/bash
# Step 6: the health check on the fresh install. A hosted runner is not a
# quiet server, so findings about the machine itself are printed and allowed;
# findings about what this install controls are not.
# shellcheck source=ci/e2e/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

step "homelab-health --dry-run"
out=$(root "$BIN/homelab-health" --dry-run) || die "the health check itself failed:
$out"
echo "$out"
never "$out" '^PROBLEM \[(backups|containers|guards|config-drift|tls)/' "health check"
need "$out" '(all healthy|problem\(s\) in [0-9]+ of) ?' "health check summary"
