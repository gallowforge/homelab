# shellcheck shell=bash
# tls:     the certificate on disk AND the one the front door actually serves.
# tailnet: the node is up and its key is not about to expire.
# dns:     this resolver answers, the second resolver answers, and they agree.
category tls
category tailnet
category dns

# ---- tls ----------------------------------------------------------------------
if hl_has_stack caddy && [ -n "$HOMELAB_DOMAIN" ]; then
  # The first "# site <port> <stack>" line of the Caddyfile whose stack is on.
  port=""
  while read -r sport sstack; do
    if hl_has_stack "$sstack"; then port=$sport; break; fi
  done < <(sed -n 's/^# site \([0-9][0-9]*\) \([a-z0-9-][a-z0-9-]*\).*/\1 \2/p' "$REPO/caddy/Caddyfile" 2>/dev/null)
  if [ -n "$port" ]; then
    served_end=$(timeout 20 openssl s_client -connect "127.0.0.1:$port" -servername "$HOMELAB_DOMAIN" </dev/null 2>/dev/null \
                 | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)
    file_end=""
    if [ "$HOMELAB_TLS" != internal ]; then
      crt=$(hl_path "$HOMELAB_CERT_DIR/$HOMELAB_DOMAIN.crt")
      file_end=$(openssl x509 -noout -enddate -in "$crt" 2>/dev/null | cut -d= -f2)
      [ -n "$file_end" ] || problem tls default "The certificate file $HOMELAB_CERT_DIR/$HOMELAB_DOMAIN.crt is missing or unreadable"
    fi
    if [ -z "$served_end" ]; then
      problem tls high "The front door is not serving TLS for $HOMELAB_DOMAIN on :$port"
    elif [ "$HOMELAB_TLS" != internal ]; then
      # (the internal CA issues short-lived certificates and renews them itself)
      se=$(date -d "$served_end" +%s 2>/dev/null || echo 0)
      sd=$(( (se - NOW) / 86400 ))
      [ "$sd" -lt 14 ] && problem tls high "The certificate served on :$port expires in $sd days"
      if [ -n "$file_end" ]; then
        fe=$(date -d "$file_end" +%s 2>/dev/null || echo 0)
        [ $(( fe - se )) -gt 86400 ] && problem tls high "The front door serves an OLDER certificate (until $served_end) than the renewed one on disk (until $file_end): reload it (sudo homelab-cert-renew --reload)"
      fi
    fi
  fi
fi

# ---- tailnet ------------------------------------------------------------------
if [ "$HOMELAB_TAILNET" = on ]; then
  ts=$(timeout 20 tailscale status --json 2>/dev/null)
  st=$(jq -r '.BackendState // empty' <<< "$ts" 2>/dev/null)
  if [ "$st" != Running ]; then
    problem tailnet high "The tailnet client's state is '${st:-unknown}', not Running"
  else
    [ "$(jq -r '.Self.Online // false' <<< "$ts")" = true ] || problem tailnet high "This node is not online on the tailnet"
    exp=$(jq -r '.Self.KeyExpiry // empty' <<< "$ts")
    if [ -n "$exp" ]; then
      days=$(( ($(date -d "$exp" +%s 2>/dev/null || echo "$NOW") - NOW) / 86400 ))
      [ "$days" -lt 14 ] && problem tailnet high "This node's tailnet key expires in $days days: renew it, or disable key expiry for this machine"
    fi
  fi
fi

# ---- dns ----------------------------------------------------------------------
if hl_has_stack adguard; then
  if ! timeout 10 dig +short +time=3 +tries=2 example.com @127.0.0.1 2>/dev/null | grep -q .; then
    problem dns urgent "The resolver is not answering on 127.0.0.1:53. Clients fall back to the second resolver if there is one, without ad blocking and without local names"
  elif [ -n "$HOMELAB_DNS_FALLBACK" ]; then
    if ! timeout 10 dig +short +time=3 +tries=2 example.com @"$HOMELAB_DNS_FALLBACK" 2>/dev/null | grep -q .; then
      problem dns default "The second resolver ($HOMELAB_DNS_FALLBACK) is not answering: this server is the only resolver right now"
    elif [ -n "$HOMELAB_DOMAIN" ]; then
      # Devices ask both resolvers and take the first answer. If the second one
      # says "no such name" for the front door, every local link breaks at random.
      mine=$(timeout 10 dig +short +time=3 +tries=2 "$HOMELAB_DOMAIN" @127.0.0.1 2>/dev/null | sort | tr '\n' ' ')
      theirs=$(timeout 10 dig +short +time=3 +tries=2 "$HOMELAB_DOMAIN" @"$HOMELAB_DNS_FALLBACK" 2>/dev/null | sort | tr '\n' ' ')
      if [ -n "${mine// /}" ] && [ "$mine" != "$theirs" ]; then
        problem dns default "The two resolvers disagree about $HOMELAB_DOMAIN (this server: ${mine% }; $HOMELAB_DNS_FALLBACK: ${theirs:-no answer}). Make the second resolver forward to this one first"
      fi
    fi
  fi
fi
