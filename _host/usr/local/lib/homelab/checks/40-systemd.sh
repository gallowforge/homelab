# shellcheck shell=bash
# units:  nothing failed, every installed homelab timer is active, and nobody
#         forgot the maintenance flag.
# reboot: a reboot has not been pending for more than a week.
category units
category reboot 168

failed=$(systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | tr '\n' ' ')
[ -n "${failed// /}" ] && problem units default "Failed systemd units: ${failed% }"

for tf in "$HL_ROOT"/etc/systemd/system/homelab-*.timer; do
  [ -e "$tf" ] || continue
  tname=$(basename "$tf")
  systemctl -q is-active "$tname" 2>/dev/null || problem units high "Timer $tname is installed but not active (sudo systemctl enable --now $tname)"
done

if [ -e "$HL_MAINT_FLAG" ]; then
  mage=$(( NOW - $(stat -c %Y "$HL_MAINT_FLAG" 2>/dev/null || echo "$NOW") ))
  [ "$mage" -gt 43200 ] && problem units default "The maintenance flag has been set for $(( mage / 3600 ))h: the heartbeat ignores the prober and the operator is not woken. Remove it: sudo homelab maintenance off"
fi

# Each distribution says "reboot needed" in its own way.
pending=""
if [ -e "$HL_ROOT/var/run/reboot-required" ]; then
  pending="packages asked for it"
elif command -v needs-restarting >/dev/null 2>&1 && ! needs-restarting -r >/dev/null 2>&1; then
  pending="needs-restarting -r says so"
elif [ -d "$HL_ROOT/usr/lib/modules" ] && [ ! -d "$HL_ROOT/usr/lib/modules/$(uname -r)" ]; then
  pending="the running kernel $(uname -r) is no longer installed"
fi
if [ -n "$pending" ]; then
  first=$(first_seen reboot-pending)
  days=$(( (NOW - first) / 86400 ))
  [ "$days" -ge 7 ] && problem reboot low "A reboot has been pending for $days days ($pending). Pick a quiet hour: every service comes back by itself."
else
  clear_seen reboot-pending
fi
