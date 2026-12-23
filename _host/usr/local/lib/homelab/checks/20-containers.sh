# shellcheck shell=bash
# containers: every container the switched-on stacks declare exists, runs, is
# healthy and has not been crash-restarted since the last check.
category containers

if ! timeout 30 docker info >/dev/null 2>&1; then
  problem containers urgent "Docker is not answering (docker info failed)"
  return 0
fi
counts=""
for stack in $HOMELAB_STACKS; do
  cf=$REPO/$stack/docker-compose.yml
  if [ ! -f "$cf" ]; then
    problem containers default "Stack '$stack' is in HOMELAB_STACKS but $HOMELAB_REPO/$stack/docker-compose.yml does not exist"
    continue
  fi
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    info=$(timeout 20 docker inspect -f '{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}|{{.RestartCount}}' "$c" 2>/dev/null)
    if [ -z "$info" ]; then
      problem containers high "Container $c is MISSING (declared by stack '$stack', does not exist)"
      continue
    fi
    IFS='|' read -r st hs rcount <<< "$info"
    [ "$st" = running ] || problem containers high "Container $c is $st"
    [ "$hs" = unhealthy ] && problem containers high "Container $c is unhealthy"
    case "$rcount" in ''|*[!0-9]*) rcount=0 ;; esac
    old=$(read_state restarts | sed -n "s/^$c=//p" | tail -n 1)
    case "$old" in ''|*[!0-9]*) old=$rcount ;; esac
    if [ "$rcount" -gt "$old" ]; then
      problem containers default "Container $c crashed and was restarted $(( rcount - old ))x since the last check (docker logs $c)"
    fi
    counts+="$c=$rcount"$'\n'
  done < <(sed -n 's/^[[:space:]]*container_name:[[:space:]]*\([A-Za-z0-9_.-]*\).*/\1/p' "$cf")
done
save_state restarts "${counts%$'\n'}"
