#!/bin/bash
# tests/run.sh - run the suite: the real scripts against fakes and synthetic data.
#
#   tests/run.sh                all test files
#   tests/run.sh backup notify  only the files whose name contains one of the words
#   VERBOSE=1 tests/run.sh      print every check, not only the failures
#
# Needs bash, git, sqlite3, tar, jq, python3 and openssl. No root, no Docker,
# no network: see tests/lib.sh for how that is guaranteed. Everything is
# written under one temporary directory that is deleted at the end
# (KEEP=1 keeps it and prints where it is).
set -uo pipefail
# systemd starts a service with the broken-pipe signal ignored, and so do most
# CI runners: a writer whose reader has left gets an error instead of dying
# quietly. The suite runs every script that way, as its timer will.
trap '' PIPE
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
export REPO
ORIG_PATH=$PATH
export ORIG_PATH
TEST_TMP=$(mktemp -d "${TMPDIR:-/tmp}/homelab-tests.XXXXXX") || exit 2
export TEST_TMP
# shellcheck disable=SC2317,SC2329  # called by the EXIT trap
cleanup() {
  if [ "${KEEP:-0}" = 1 ]; then echo "kept: $TEST_TMP"; return; fi
  chmod -R u+rwX "$TEST_TMP" 2>/dev/null
  find "$TEST_TMP" -depth -delete 2>/dev/null
}
trap cleanup EXIT

for c in git sqlite3 tar jq python3 openssl; do
  command -v "$c" >/dev/null 2>&1 || { echo "tests need the command '$c'"; exit 2; }
done
# The suite must not depend on who runs it or on what that person has set.
unset HOMELAB_ROOT HOMELAB_CONF HOMELAB_LIB HOMELAB_UNPRIVILEGED HOMELAB_BACKUP_CONF HOMELAB_STAMP_TIME
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

# shellcheck source=tests/lib.sh
. "$REPO/tests/lib.sh"

# Each test file runs in its own shell and its own estates, so the files run
# side by side (JOBS=1 for one at a time) and are reported in name order.
tf_all=()
for tf_file in "$REPO"/tests/[0-9][0-9]-*.sh; do
  tf_name=$(basename "$tf_file" .sh); tf_name=${tf_name#[0-9][0-9]-}
  if [ $# -gt 0 ]; then
    tf_hit=0; for tf_word in "$@"; do case "$tf_name" in *"$tf_word"*) tf_hit=1 ;; esac; done
    [ "$tf_hit" = 1 ] || continue
  fi
  tf_all+=("$tf_file")
done
[ "${#tf_all[@]}" -gt 0 ] || { echo "no test file matches: $*"; exit 2; }

run_file() { # run_file <test file>: source it, leave its output and counts in $TEST_TMP/out
  local tf_file=$1 tf_base
  tf_base=$(basename "$tf_file" .sh)
  (
    T_PASS=0; T_FAIL=0
    [ "${VERBOSE:-0}" = 1 ] && echo "== ${tf_base#[0-9][0-9]-}"
    # shellcheck source=/dev/null
    . "$tf_file"
    if [ "$T_FAIL" = 0 ]; then printf 'ok    %-16s %3d checks\n' "${tf_base#[0-9][0-9]-}" "$T_PASS"
    else printf 'FAIL  %-16s %3d checks, %d failed\n' "${tf_base#[0-9][0-9]-}" "$((T_PASS + T_FAIL))" "$T_FAIL"; fi
    echo "$T_PASS $T_FAIL" > "$TEST_TMP/out/$tf_base.count"
  ) > "$TEST_TMP/out/$tf_base.log" 2>&1
}
mkdir -p "$TEST_TMP/out"
plain_path >/dev/null      # build the shared tool directory before anything runs side by side
tf_jobs=${JOBS:-$(nproc 2>/dev/null || echo 2)}
for tf_file in "${tf_all[@]}"; do
  while [ "$(jobs -rp | wc -l)" -ge "$tf_jobs" ]; do wait -n; done
  run_file "$tf_file" &
done
wait

tf_pass=0; tf_fail=0; tf_broken=0
for tf_file in "${tf_all[@]}"; do
  tf_base=$(basename "$tf_file" .sh)
  cat "$TEST_TMP/out/$tf_base.log"
  if read -r tf_p tf_f < "$TEST_TMP/out/$tf_base.count" 2>/dev/null; then
    tf_pass=$((tf_pass + tf_p)); tf_fail=$((tf_fail + tf_f))
  else
    echo "FAIL  ${tf_base#[0-9][0-9]-}: the test file did not finish"; tf_broken=$((tf_broken + 1))
  fi
done

if [ "$tf_fail" = 0 ] && [ "$tf_broken" = 0 ]; then
  echo "RESULT: $tf_pass checks in ${#tf_all[@]} files, all passed"
  exit 0
fi
echo "RESULT: $tf_fail of $((tf_pass + tf_fail)) checks FAILED$([ "$tf_broken" -gt 0 ] && echo ", $tf_broken file(s) did not finish")"
exit 1
