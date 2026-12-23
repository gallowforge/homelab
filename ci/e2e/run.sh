#!/bin/bash
# ci/e2e/run.sh - every end-to-end step, in order. The CI workflow runs the
# steps one by one so each has its own log section; this is the same list for
# running them on a throwaway machine of your own:
#
#   python3 ci/fake-notifier.py --port 8099 --log /tmp/homelab-alerts.jsonl &
#   E2E_ALERTS=/tmp/homelab-alerts.jsonl ci/e2e/run.sh
#
# It installs units, creates a Docker network and starts containers. Do not run
# it on a server you care about.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
for s in "$here"/[0-9][0-9]-*.sh; do
  printf '\n######## %s\n' "$(basename "$s")"
  "$s"
done
printf '\nE2E RESULT: all steps passed\n'
