# shellcheck shell=bash
# guards:       invariants whose loss is silent until it hurts.
# config-drift: the machine still matches the repository.
# netprobe:     the connection samples are still being written.
category guards
category config-drift
category netprobe

mode_of() { stat -c %a "$1" 2>/dev/null; }

# The settings file holds the notifier endpoint; the archives hold everything.
m=$(mode_of "$HL_CONF")
case "$m" in 600|640|400|440) ;; *) problem guards high "${HL_CONF#"$HL_ROOT"} is mode ${m:-unknown}: it holds the notifier endpoint and must not be world-readable (chmod 640)" ;; esac
bdir=$(hl_path "$HOMELAB_BACKUP_DIR")
if [ -d "$bdir" ]; then
  m=$(mode_of "$bdir")
  [ "$m" = 700 ] || problem guards high "$HOMELAB_BACKUP_DIR is mode $m: the archives hold every database and must stay root-only (chmod 700)"
fi
loose=""
for envf in "$REPO"/*/.env; do
  [ -f "$envf" ] || continue
  m=$(mode_of "$envf")
  case "$m" in 600|400) ;; *) loose+="${envf#"$REPO"/} ($m) " ;; esac
done
[ -n "$loose" ] && problem guards high "Stack secrets readable by other accounts: ${loose% }. They must be mode 600"

# Docker publishes ports with DNAT, past the host firewall. The guard's rules
# must still be in the DOCKER-USER chain (a firewall reload can flush them).
if [ "$HOMELAB_DOCKER_GUARD" = on ] && timeout 30 docker info >/dev/null 2>&1; then
  if ! iptables -w -S DOCKER-USER 2>/dev/null | grep -q 'homelab-docker-guard'; then
    problem guards high "The Docker port guard's rules are missing from the DOCKER-USER chain: published ports may be reachable from outside the LAN (sudo systemctl restart homelab-docker-guard)"
  fi
fi

# ---- config drift -------------------------------------------------------------
if [ -x "$REPO/_host/install.sh" ]; then
  drift=$("$REPO/_host/install.sh" 2>/dev/null | grep -E '^(DIFF|META|MISSING|UNTRACKED|DISABLED|STALE|ERROR)' | head -n 12)
  [ -n "$drift" ] && problem config-drift low "Live host files differ from the repository (sudo $HOMELAB_REPO/_host/install.sh):
$drift"
fi
dirty=$(hl_as_operator git -C "$REPO" status --porcelain 2>/dev/null | grep -c . || true)
[ "${dirty:-0}" -gt 0 ] && problem config-drift low "$HOMELAB_REPO has $dirty uncommitted change(s): the repository no longer says what is installed"

# ---- netprobe -----------------------------------------------------------------
np=$HL_RUN/netprobe.tsv
if systemctl -q is-active homelab-netprobe.timer 2>/dev/null && [ -e "$np" ]; then
  nage=$(( NOW - $(stat -c %Y "$np" 2>/dev/null || echo "$NOW") ))
  [ "$nage" -gt 1800 ] && problem netprobe low "homelab-netprobe has written no sample for $(( nage / 60 )) min: the evidence for 'is it the provider?' is not being collected"
fi
