# shellcheck shell=bash
# homeassistant: reachable through the front door, proxy trust intact, nobody banned.
# updates:       packages and :latest images that wait for a person.
# reminders:     dated things nothing else watches.
category homeassistant
category updates 168
category reminders 72

# ---- Home Assistant behind the front door -------------------------------------
haport=$(sed -n 's/^# site \([0-9][0-9]*\) homeassistant.*/\1/p' "$REPO/caddy/Caddyfile" 2>/dev/null | head -n 1)
if hl_has_stack homeassistant && hl_has_stack caddy && [ -n "$HOMELAB_DOMAIN" ] && [ -n "$haport" ]; then
  code=$(curl -sk -o /dev/null -w '%{http_code}' -m 15 --resolve "$HOMELAB_DOMAIN:$haport:127.0.0.1" "https://$HOMELAB_DOMAIN:$haport/manifest.json" 2>/dev/null)
  case "${code:-000}" in
    200) ;;
    400) problem homeassistant high "Home Assistant answers 400 through the front door: it no longer trusts the proxy. http.trusted_proxies must include $HOMELAB_PROXY_SUBNET" ;;
    403) problem homeassistant high "Home Assistant answers 403 through the front door: the proxy's address is banned (homeassistant/config/ip_bans.yaml)" ;;
    000) problem homeassistant high "Home Assistant does not answer through the front door at all (is the front door up?)" ;;
    *)   problem homeassistant high "Home Assistant answers HTTP $code through the front door (502 = Home Assistant itself is down)" ;;
  esac
  bans=$(sed -n 's/^\([0-9a-fA-F.:]*\):$/\1/p' "$REPO/homeassistant/config/ip_bans.yaml" 2>/dev/null | tr '\n' ' ')
  [ -n "${bans// /}" ] && problem homeassistant default "Home Assistant has banned: ${bans% } (too many failed logins; that device now gets 403). If it is yours, remove it from ip_bans.yaml and restart Home Assistant"
fi

# ---- packages that only a person installs -------------------------------------
upg=""
if command -v apt-get >/dev/null 2>&1; then
  upg=$(apt-get -s -o Debug::NoLocking=true upgrade 2>/dev/null | awk '/^Inst / {print $2}' | tr '\n' ' ')
elif command -v checkupdates >/dev/null 2>&1; then
  upg=$(timeout 120 checkupdates 2>/dev/null | awk '{print $1}' | tr '\n' ' ')
elif command -v dnf >/dev/null 2>&1; then
  upg=$(timeout 120 dnf -q check-update 2>/dev/null | awk 'NF==3 && $1 !~ /^(Obsoleting|Last)/ {print $1}' | tr '\n' ' ')
fi
if [ -n "${upg// /}" ]; then
  first=$(first_seen updates-waiting)
  days=$(( (NOW - first) / 86400 ))
  [ "$days" -ge 7 ] && problem updates low "$(wc -w <<< "$upg") package update(s) have waited $days days: $(cut -c1-300 <<< "$upg")"
else
  clear_seen updates-waiting
fi

# ---- an image that follows :latest has no major line to stay on ---------------
# Vaultwarden publishes no moving 1.x tag, so the updater would also apply a
# 2.0. Say so the first morning it exists, and say when a release is not applied.
if hl_has_stack vaultwarden; then
  run=$(timeout 20 docker inspect -f '{{index .Config.Labels "org.opencontainers.image.version"}}' vaultwarden 2>/dev/null)
  rel=$(curl -fsS -m 20 "${HOMELAB_GH_API:-https://api.github.com}/repos/dani-garcia/vaultwarden/releases/latest" 2>/dev/null)
  latest=$(jq -r '.tag_name // empty' <<< "$rel" 2>/dev/null); pub=$(jq -r '.published_at // empty' <<< "$rel" 2>/dev/null)
  if [[ $run =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]] && [[ $latest =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && [ "$run" != "$latest" ]; then
    age=$(( (NOW - $(date -d "$pub" +%s 2>/dev/null || echo "$NOW")) / 86400 ))
    if [ "${latest%%.*}" -gt "${run%%.*}" ]; then
      problem updates high "Vaultwarden $latest is a new MAJOR version (running $run), released $age day(s) ago. The updater applies it by itself after its cooldown: read the release notes now, or hold the version in vaultwarden/docker-compose.yml"
    elif [ "$age" -ge 7 ]; then
      problem updates default "Vaultwarden runs $run but $latest was released $age days ago and is still not applied (check: docker logs watchtower)"
    fi
  fi
fi

# ---- reminders ----------------------------------------------------------------
# /etc/homelab/reminders.conf:  YYYY-MM-DD | what | what to do about it
rf=$HL_ETC/reminders.conf
if [ -r "$rf" ]; then
  while IFS='|' read -r rdate rname rhint; do
    rdate=$(hl_trim "$rdate"); rname=$(hl_trim "$rname"); rhint=$(hl_trim "${rhint:-}")
    case "$rdate" in ''|'#'*) continue ;; esac
    if ! rep=$(date -d "$rdate" +%s 2>/dev/null); then
      problem reminders default "reminders.conf: '$rname' has an unreadable date '$rdate'"
      continue
    fi
    left=$(( (rep - NOW + 86399) / 86400 ))
    if [ "$left" -le 14 ]; then
      if [ "$left" -lt 0 ]; then when="was due $(( -left )) day(s) ago"; else when="is due in $left day(s)"; fi
      problem reminders "$([ "$left" -le 3 ] && echo high || echo default)" "$rname $when ($rdate). $rhint"
    fi
  done < "$rf"
fi
