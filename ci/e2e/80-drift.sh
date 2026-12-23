#!/bin/bash
# Step 8: after all of that the machine still matches the repository, and the
# checkout is as clean as it was cloned.
# shellcheck source=ci/e2e/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

step "install.sh: no drift"
out=$(root "$CHECKOUT/_host/install.sh") || die "drift at the end of the run:
$out"
echo "$out" | tail -n 3
need "$out" '^RESULT: no drift' "final drift check"

step "the checkout holds no uncommitted file: data, .env and state are all ignored"
dirty=$(git -C "$CHECKOUT" status --porcelain)
[ -z "$dirty" ] || die "the run left uncommitted files in the checkout:
$dirty"
echo "clean"
