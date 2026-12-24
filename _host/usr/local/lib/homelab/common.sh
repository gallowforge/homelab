#!/bin/bash
# common.sh - the one place that reads the site settings.
#
# Every homelab script sources this file and calls `hl_load`. Nothing else in
# the repository knows a host name, a user, a path or an address: they all come
# from ONE file, /etc/homelab/homelab.conf (template: homelab.conf.example).
#
# The file is KEY=value lines. It is parsed, never sourced: a value cannot run
# code, and the same file is a valid `docker compose --env-file`.
#
# Three switches exist for tests and for people who want to try the scripts
# without root. None is ever set by a shipped unit:
#   HOMELAB_ROOT          a directory that stands in for "/" (like DESTDIR):
#                         settings are read from $HOMELAB_ROOT/etc/homelab, state
#                         goes to $HOMELAB_ROOT/var/lib/homelab, and so on
#   HOMELAB_UNPRIVILEGED  1 = do not insist on root and do not chown anything
#   HOMELAB_STAMP_TIME    seconds since the epoch: the instant that archive
#                         names are stamped with, for captures that must not
#                         show the day they were made (see hl_stamp). Read
#                         only together with HOMELAB_ROOT; a real server
#                         always stamps with the real clock
#
# shellcheck shell=bash
# shellcheck disable=SC2034  # this is a library: the HL_* names are read by the scripts that source it

HL_ROOT=${HOMELAB_ROOT:-}
HL_CONF=${HOMELAB_CONF:-$HL_ROOT/etc/homelab/homelab.conf}
HL_CONF_NAME=${HL_CONF#"$HL_ROOT"}          # the path as messages show it
HL_ETC=$HL_ROOT/etc/homelab
HL_STATE=$HL_ROOT/var/lib/homelab
HL_RUN=$HL_ROOT/run/homelab
HL_LIB=${HOMELAB_LIB:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}
HL_MAINT_FLAG=$HL_RUN/maintenance
HL_EX_CONFIG=78   # sysexits.h EX_CONFIG: systemd shows it as "CONFIG"

# name ; default ; valid values (regex, empty = free text) ; what it is
# The order here is the order `homelab doctor` prints.
HL_SETTINGS='
HOMELAB_NAME;homelab;^[A-Za-z0-9][A-Za-z0-9._-]*$;short name of this server in alert titles
HOMELAB_OPERATOR;;^[a-z_][a-z0-9_-]*$;unix account that owns the checkout and the stack data
HOMELAB_REPO;;^/;absolute path of this repository on the server
HOMELAB_BACKUP_DIR;/var/backups/homelab;^/;where the backup archives are written
HOMELAB_TZ;Etc/UTC;^[A-Za-z0-9_+/-]+$;tz database name used by every container
HOMELAB_STACKS;adguard caddy vaultwarden couchdb uptime-kuma watchtower;^[a-z0-9 -]+$;stack directories that must be running
HOMELAB_DOMAIN;;^[A-Za-z0-9.-]+$;the one DNS name the TLS front door answers to
HOMELAB_TLS;internal;^(tailscale|files|internal)$;where the certificate comes from
HOMELAB_CERT_DIR;/etc/homelab/certs;^/;directory holding <domain>.crt and <domain>.key
HOMELAB_LAN_IP;;^[0-9.]+$;this server on the home network
HOMELAB_LAN_SUBNET;;^[0-9.]+/[0-9]+$;the home network, CIDR
HOMELAB_LAN_IFACE;;^[A-Za-z0-9._-]*$;network interface on the home network (empty = detect)
HOMELAB_DNS_FALLBACK;;^[0-9.]*$;second resolver that DHCP hands out, normally the router (empty = none)
HOMELAB_TAILNET;off;^(on|off)$;remote access through a tailnet
HOMELAB_TAILNET_IP;;^[0-9.]*$;this server on the tailnet
HOMELAB_PROXY_SUBNET;172.30.0.0/24;^[0-9.]+/[0-9]+$;subnet of the Docker network shared with the front door
HOMELAB_DOCKER_GUARD;on;^(on|off)$;keep Docker-published ports closed to everything but LAN and tailnet
HOMELAB_NOTIFY;off;^(ntfy|webhook|off)$;how alerts reach a person
HOMELAB_NOTIFY_URL;;;ntfy topic URL, or a webhook that accepts a JSON POST
HOMELAB_HEARTBEAT_URL;;;dead-man ping URL at an outside service (empty = off)
HOMELAB_MIRRORS;;;rsync destinations for the archives, space separated (empty = none)
HOMELAB_MIRROR_EXCLUDE;secrets;^[a-z0-9 -]*$;backup sets that never leave this server
HOMELAB_MIRROR_MAX_H;36;^[0-9]+$;alert when no copy left the server for this many hours
HOMELAB_AGENT;off;^(on|off)$;an AI operator session woken by alerts
HOMELAB_AGENT_CMD;;;command that starts the agent in its terminal session
'

hl_die() { # hl_die <message...>: a configuration error, in plain words
  printf 'homelab: %s\n' "$*" >&2
  exit "$HL_EX_CONFIG"
}

# hl_stamp <date format>: the time that goes into a NAME: an archive, the
# folder that keeps replaced host files. It is the real clock.
#
# One exception, for the README captures and the tests, so that no picture
# shows the day it was taken: with HOMELAB_ROOT set AND HOMELAB_STAMP_TIME
# holding seconds since the epoch, the name carries that instant, in UTC.
# Without HOMELAB_ROOT, which is every real server, the variable is ignored: a
# fixed stamp there would give every night's archive the same name, and each
# would replace the one before. Nothing else reads the variable. Ages, pruning,
# status files and every "how long ago" always come from the real clock.
hl_stamp() {
  if [ -z "${HOMELAB_STAMP_TIME:-}" ] || [ -z "$HL_ROOT" ]; then date "+$1"; return; fi
  case "$HOMELAB_STAMP_TIME" in
    *[!0-9]*) hl_die "HOMELAB_STAMP_TIME is '$HOMELAB_STAMP_TIME'. It must be seconds since the epoch, digits only, or unset" ;;
  esac
  date -u -d "@$HOMELAB_STAMP_TIME" "+$1"
}

hl_trim() { local s=$1; s=${s#"${s%%[![:space:]]*}"}; s=${s%"${s##*[![:space:]]}"}; printf '%s' "$s"; }

# hl_parse: read $HL_CONF into the associative array HL_RAW. Returns 1 with a
# message when the file is missing or a line cannot be read.
declare -gA HL_RAW=()
hl_parse() {
  local line key val n=0
  HL_RAW=()
  if [ ! -e "$HL_CONF" ]; then
    echo "homelab: the settings file $HL_CONF_NAME does not exist. Copy homelab.conf.example there and fill it in." >&2
    return 1
  fi
  if [ ! -r "$HL_CONF" ]; then
    echo "homelab: the settings file $HL_CONF_NAME is not readable by $(id -un). Run this as root, or as a member of its group." >&2
    return 1
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    line=$(hl_trim "$line")
    case "$line" in ''|'#'*) continue ;; esac
    case "$line" in
      [A-Z_]*=*) ;;
      *) echo "homelab: $HL_CONF_NAME line $n is not KEY=value: $line" >&2; return 1 ;;
    esac
    key=${line%%=*}; val=$(hl_trim "${line#*=}")
    case "$key" in *[!A-Z0-9_]*) echo "homelab: $HL_CONF_NAME line $n has a bad key: $key" >&2; return 1 ;; esac
    # one pair of matching quotes around the whole value is dropped, as compose does
    case "$val" in
      \"*\") val=${val#\"}; val=${val%\"} ;;
      \'*\') val=${val#\'}; val=${val%\'} ;;
    esac
    HL_RAW[$key]=$val
  done < "$HL_CONF"
  return 0
}

# hl_load [required key ...]: parse the file, apply defaults, check every value's
# shape, export the settings as shell variables, and fail in plain words when a
# setting this script needs is empty.
hl_load() {
  local name def re _what val bad=0 k
  hl_parse || exit "$HL_EX_CONFIG"
  while IFS=';' read -r name def re _what; do
    [ -n "$name" ] || continue
    val=${HL_RAW[$name]-$def}
    if [ -n "$val" ] && [ -n "$re" ] && ! [[ $val =~ $re ]]; then
      echo "homelab: $name has an unexpected value '$val' in $HL_CONF_NAME (see homelab.conf.example)" >&2
      bad=1
    fi
    printf -v "$name" '%s' "$val"
    # shellcheck disable=SC2163  # exporting the variable NAMED by $name is the point
    export "$name"
  done <<< "$HL_SETTINGS"
  [ "$bad" = 0 ] || exit "$HL_EX_CONFIG"
  for k in "$@"; do
    if [ -z "${!k:-}" ]; then
      hl_die "$k is not set in $HL_CONF_NAME. This command needs it (see homelab.conf.example)."
    fi
  done
  hl_derive
}

# hl_derive: values that follow from the settings. Scripts and the compose
# wrapper use these; nobody types them.
hl_derive() {
  if [ "$HOMELAB_TAILNET" = on ] && [ -n "$HOMELAB_TAILNET_IP" ]; then
    HOMELAB_FRONT_IP=$HOMELAB_TAILNET_IP
  else
    HOMELAB_FRONT_IP=${HOMELAB_LAN_IP:-127.0.0.1}
  fi
  case "$HOMELAB_TLS" in
    internal) HOMELAB_TLS_DIRECTIVE=internal ;;
    *)        HOMELAB_TLS_DIRECTIVE="/certs/$HOMELAB_DOMAIN.crt /certs/$HOMELAB_DOMAIN.key" ;;
  esac
  HOMELAB_OPERATOR_HOME=""
  if [ -n "$HOMELAB_OPERATOR" ]; then
    HOMELAB_OPERATOR_HOME=$(getent passwd "$HOMELAB_OPERATOR" 2>/dev/null | cut -d: -f6)
  fi
  export HOMELAB_FRONT_IP HOMELAB_TLS_DIRECTIVE HOMELAB_OPERATOR_HOME
}

# hl_unknown_keys: keys in the file that no script reads (a typo, most often).
hl_unknown_keys() {
  local k
  for k in "${!HL_RAW[@]}"; do
    grep -q "^$k;" <<< "$HL_SETTINGS" || printf '%s\n' "$k"
  done | sort
}

# hl_path <absolute path>: the same path under HOMELAB_ROOT (which is "" in
# production, so this is the path itself).
hl_path() { printf '%s%s' "$HL_ROOT" "$1"; }

hl_has_stack() { case " $HOMELAB_STACKS " in *" $1 "*) return 0 ;; esac; return 1; }

hl_need_root() {
  [ "${HOMELAB_UNPRIVILEGED:-0}" = 1 ] && return 0
  [ "$(id -u)" = 0 ] || hl_die "this command must run as root (sudo $(basename "$0"))."
}

# hl_as_operator <cmd...>: run as the operator account; a no-op wrapper when we
# already are that account or run unprivileged.
hl_as_operator() {
  if [ "${HOMELAB_UNPRIVILEGED:-0}" = 1 ] || [ "$(id -un)" = "$HOMELAB_OPERATOR" ]; then
    "$@"
  else
    runuser -u "$HOMELAB_OPERATOR" -- "$@"
  fi
}

# hl_lan_iface: the configured interface, else the one the default route uses.
hl_lan_iface() {
  if [ -n "$HOMELAB_LAN_IFACE" ]; then printf '%s\n' "$HOMELAB_LAN_IFACE"; return 0; fi
  ip -4 route show default 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "dev") {print $(i + 1); exit}}'
}

# hl_redact: strip what must never reach a log, a diff or a notification.
hl_redact() {
  sed -E \
    -e 's#(https?://)[^/[:space:]:@]+:[^/[:space:]@]+@#\1<redacted>@#g' \
    -e 's#(https?://(ntfy\.[^/[:space:]]+|[^/[:space:]]*hc-ping\.com|[^/[:space:]]*healthchecks\.[^/[:space:]]+)/)[^[:space:]"]+#\1<redacted>#g' \
    -e 's#([A-Za-z0-9_]*(PASSWORD|PASSWD|SECRET|TOKEN|API_?KEY|AUTH|NOTIFY_URL|HEARTBEAT_URL)[A-Za-z0-9_]*[[:space:]]*[=:][[:space:]]*)[^[:space:]]+#\1<redacted>#Ig' \
    -e 's#tskey-[A-Za-z0-9-]+#tskey-<redacted>#g'
}
