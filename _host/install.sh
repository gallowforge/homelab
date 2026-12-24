#!/bin/bash
# _host/install.sh - keep the server's host files in step with this repository.
#
#   _host/install.sh                 diff mode (default): compare every MANIFEST entry
#                                    with the live system; exit 0 = no drift, 1 = drift
#   _host/install.sh --apply [path]  install repo -> live (all drifted entries, or only
#                                    the given _host-relative paths). Copies, never
#                                    symlinks: root must not run files that live in a
#                                    user-writable directory. The previous live file is
#                                    saved under /var/backups/homelab-install/<ts>/.
#                                    Runs `systemctl daemon-reload` when a unit changed
#                                    and systemd-tmpfiles for tmpfiles.d entries, and
#                                    enables every installed timer. Never restarts or
#                                    reloads any other service: it prints the follow-up
#                                    command instead.
#   _host/install.sh --pull [path]   copy live -> repo (for a file a tool rewrote on the
#                                    server). Commit afterwards.
#   _host/install.sh --bootstrap     one-time host setup that is not a file copy.
#                                    Idempotent: it changes nothing that is already in
#                                    place. Creates the state directories and the Docker
#                                    network the front door shares with the apps
#                                    (HOMELAB_PROXY_SUBNET; an existing network with
#                                    another subnet is only reported).
#
# --apply refuses to run while _host/ has uncommitted changes (commit first, so the
# repository always says what is installed) unless --allow-dirty is given.
#
# Site values never live in this repository. Two tokens in a tracked file are
# filled in from /etc/homelab/homelab.conf when it is installed and compared:
#   @@OPERATOR@@  HOMELAB_OPERATOR        @@REPO@@  HOMELAB_REPO
# A MANIFEST entry can belong to an optional part (sixth column). While that part
# is switched off in the settings the entry is skipped, and the rest still ends
# with "no drift".
# Diffs are shown with credentials redacted.
set -uo pipefail

HOST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$HOST_DIR")"
MANIFEST="$HOST_DIR/MANIFEST"
# The library is read from the repository itself: on a new server nothing is
# installed yet.
HOMELAB_LIB="$HOST_DIR/usr/local/lib/homelab"
# shellcheck source=_host/usr/local/lib/homelab/common.sh
. "$HOMELAB_LIB/common.sh"

if [ "$(id -u)" != 0 ] && [ "${HOMELAB_UNPRIVILEGED:-0}" != 1 ]; then exec sudo "$0" "$@"; fi

mode="diff"; allow_dirty=0; only=()
while [ $# -gt 0 ]; do
  case "$1" in
    --apply) mode=apply ;;
    --pull) mode=pull ;;
    --allow-dirty) allow_dirty=1 ;;
    --bootstrap) mode=bootstrap ;;
    -h|--help) sed -n '2,35p' "$0"; exit 0 ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) only+=("${1#_host/}") ;;
  esac
  shift
done

hl_load HOMELAB_OPERATOR HOMELAB_REPO
UNPRIV=${HOMELAB_UNPRIVILEGED:-0}

git_() { git -c safe.directory="$REPO_DIR" -C "$REPO_DIR" "$@"; }

wanted() { # wanted <path>: is this entry selected?
  [ ${#only[@]} -eq 0 ] && return 0
  local o; for o in "${only[@]}"; do [ "$o" = "$1" ] && return 0; done; return 1
}

# part_on <part>: is this optional part switched on in the settings?
part_on() {
  case "$1" in
    ''|core) return 0 ;;
    cert)      [ "$HOMELAB_TLS" = tailscale ] ;;
    guard)     [ "$HOMELAB_DOCKER_GUARD" = on ] ;;
    heartbeat) [ -n "$HOMELAB_HEARTBEAT_URL" ] ;;
    mirror)    [ -n "$HOMELAB_MIRRORS" ] ;;
    agent)     [ "$HOMELAB_AGENT" = on ] ;;
    *) echo "ERROR   unknown part '$1' in the MANIFEST" >&2; return 1 ;;
  esac
}

render() { # render <src> <out>: fill in the two site tokens
  sed -e "s|@@OPERATOR@@|$HOMELAB_OPERATOR|g" -e "s|@@REPO@@|$HOMELAB_REPO|g" "$1" > "$2"
}

if [ "$mode" = apply ] && [ "$allow_dirty" = 0 ] && [ -n "$(git_ status --porcelain -- _host 2>/dev/null)" ]; then
  echo "REFUSING --apply: _host/ has uncommitted changes. Commit first (or --allow-dirty)." >&2
  git_ status --short -- _host >&2
  exit 2
fi

# ---- --bootstrap: host state that is not a file (idempotent) -----------------
PROXY_NET=proxy
bootstrap() {
  local rc=0 have d
  [ ${#only[@]} -eq 0 ] || { echo "--bootstrap takes no paths" >&2; return 2; }
  for d in "$HL_STATE" "$(hl_path "$HOMELAB_BACKUP_DIR")"; do
    if [ -d "$d" ]; then echo "OK      ${d#"$HL_ROOT"}"
    elif install -d -m 700 "$d"; then echo "CREATED ${d#"$HL_ROOT"} (mode 700)"
    else echo "ERROR   could not create ${d#"$HL_ROOT"}"; rc=1; fi
  done
  if have=$(docker network inspect -f '{{range .IPAM.Config}}{{.Subnet}} {{end}}' "$PROXY_NET" 2>/dev/null); then
    have=${have% }
    if [ "$have" = "$HOMELAB_PROXY_SUBNET" ]; then
      echo "OK      docker network $PROXY_NET ($HOMELAB_PROXY_SUBNET)"
    else
      echo "WARN    docker network $PROXY_NET exists with subnet '$have', the settings say $HOMELAB_PROXY_SUBNET - NOT changed"
      rc=1
    fi
  elif docker network create --driver bridge --subnet "$HOMELAB_PROXY_SUBNET" \
         --label homelab.purpose=front-door "$PROXY_NET" >/dev/null; then
    echo "CREATED docker network $PROXY_NET ($HOMELAB_PROXY_SUBNET)"
  else
    echo "ERROR   could not create docker network $PROXY_NET"; rc=1
  fi
  if [ "$rc" = 0 ]; then echo "RESULT: bootstrap complete"; else echo "RESULT: bootstrap INCOMPLETE (see above)"; fi
  return "$rc"
}
if [ "$mode" = bootstrap ]; then bootstrap; exit $?; fi

TS=$(hl_stamp %Y%m%d-%H%M%S) || exit $?
BK="$HL_ROOT/var/backups/homelab-install/$TS"
TMPD=$(mktemp -d "${TMPDIR:-/tmp}/homelab-install.XXXXXX") || exit 2
trap 'find "$TMPD" -depth -delete 2>/dev/null' EXIT
drift=0; reload_units=0; followups=(); units=()
declare -A tracked=()

while read -r path fmode owner group after part; do
  case "$path" in ''|'#'*) continue ;; esac
  if [ "$path" = ignore ]; then tracked["/$fmode"]=1; continue; fi
  src="$HOST_DIR/$path"; dest="$HL_ROOT/$path"; tracked["/$path"]=1
  wanted "$path" || continue

  if ! part_on "${part:-core}"; then
    if [ -e "$dest" ] && [ "$mode" = diff ]; then
      drift=1; echo "STALE   $path (the '$part' part is switched off, but the file is installed)"
      # Removing a file is a person's decision: say how, do not do it.
      case "$path" in
        etc/systemd/system/*.timer|etc/systemd/system/*.service)
          echo "        remove: sudo systemctl disable --now ${path##*/}; sudo rm /$path" ;;
        *) echo "        remove: sudo rm /$path" ;;
      esac
    elif [ "$mode" != pull ]; then
      echo "SKIP    $path ('$part' is switched off)"
    fi
    continue
  fi

  if [ "$mode" = pull ]; then
    if [ -e "$dest" ]; then
      install -D -m 644 "$dest" "$src"; [ "$UNPRIV" = 1 ] || chown --reference="$HOST_DIR" "$src"; echo "PULLED  $path"
    else
      echo "MISSING /$path (nothing to pull)"
    fi
    continue
  fi

  if [ ! -e "$src" ]; then echo "ERROR   $path is listed in the MANIFEST but missing from the repository"; drift=1; continue; fi
  want="$TMPD/want"; render "$src" "$want"
  state=OK; notes=""
  if [ ! -e "$dest" ]; then
    state=MISSING
  elif [ -L "$dest" ]; then
    state=DIFF; notes=" (live file is a symlink)"
  else
    cmp -s "$want" "$dest" || state=DIFF
    want_mode=$(printf '%o' "$((8#$fmode))")
    if [ "$UNPRIV" = 1 ]; then live_meta=$(stat -c '%a' "$dest"); want_meta=$want_mode
    else live_meta=$(stat -c '%a %U %G' "$dest"); want_meta="$want_mode $owner $group"; fi
    if [ "$live_meta" != "$want_meta" ]; then
      [ "$state" = OK ] && state=META
      notes=" (live $live_meta, want $want_meta)"
    fi
  fi
  # every unit that can be enabled (it has an [Install] section) must be
  case "$path" in
    etc/systemd/system/*.timer|etc/systemd/system/*.service)
      grep -q '^\[Install\]' "$src" && units+=("${path##*/}") ;;
  esac

  if [ "$state" = OK ]; then echo "OK      $path"; continue; fi
  drift=1
  echo "$state$(printf '%*s' $((8 - ${#state})) '')$path$notes"
  [ "$state" = DIFF ] && [ -e "$dest" ] && diff -u --label "live /$path" --label "repo _host/$path" "$dest" "$want" | hl_redact | sed 's/^/        /'

  if [ "$mode" = apply ]; then
    if [ -e "$dest" ]; then install -d -m 700 "$BK/$(dirname "$path")"; cp -a "$dest" "$BK/$path"; fi
    [ -d "$(dirname "$dest")" ] || install -d -m 755 "$(dirname "$dest")"   # never re-mode an existing dir
    tmp="$dest.homelab-install.$$"
    if [ "$UNPRIV" = 1 ]; then install -m "$fmode" "$want" "$tmp"; else install -m "$fmode" -o "$owner" -g "$group" "$want" "$tmp"; fi \
      && mv -f "$tmp" "$dest" \
      && echo "        installed$( [ -e "$BK/$path" ] && echo " (old saved to ${BK#"$HL_ROOT"}/$path)")"
    case "$after" in
      daemon-reload) reload_units=1 ;;
      tmpfiles) systemd-tmpfiles --create "$dest" && echo "        systemd-tmpfiles --create done" ;;
      -|'') ;;
      *) followups+=("$path: ${after//_/ }") ;;
    esac
  fi
done < "$MANIFEST"

# ---- homelab files that exist live but are not in the MANIFEST ---------------
if [ "$mode" = diff ] && [ ${#only[@]} -eq 0 ]; then
  while IFS= read -r f; do
    f=${f#"$HL_ROOT"}
    [ -n "${tracked[$f]:-}" ] && continue
    case "$f" in /etc/homelab/homelab.conf|/etc/homelab/certs/*) continue ;; esac
    drift=1; echo "UNTRACKED $f (add it to _host/MANIFEST, or an 'ignore' line)"
  done < <(find "$HL_ROOT/usr/local/sbin" "$HL_ROOT/usr/local/bin" "$HL_ROOT/etc/systemd/system" \
             -maxdepth 1 \( -type f -o -type l \) -name 'homelab*' 2>/dev/null
           find "$HL_ROOT/usr/local/lib/homelab" "$HL_ROOT/etc/homelab" \( -type f -o -type l \) 2>/dev/null | sort)
fi

if [ "$reload_units" = 1 ]; then systemctl daemon-reload && echo "systemctl daemon-reload done"; fi

# ---- every installed unit with an [Install] section must be enabled ----------
# A timer that is installed but not enabled is lost at the next boot, and one
# that was only started by hand looks fine until then. --apply enables and
# starts; the check reports.
if [ ${#only[@]} -eq 0 ] && [ "$mode" != pull ]; then
  for t in "${units[@]}"; do
    [ -e "$HL_ROOT/etc/systemd/system/$t" ] || continue        # MISSING was already reported above
    [ "$(systemctl is-enabled "$t" 2>/dev/null)" = enabled ] && continue
    if [ "$mode" = apply ]; then
      if systemctl enable --now "$t" >/dev/null 2>&1; then echo "ENABLED $t (and started)"
      else echo "ERROR   systemctl enable --now $t failed"; fi
    else
      drift=1; echo "DISABLED $t (installed but not enabled: lost at the next boot; --apply enables it)"
    fi
  done
fi
if [ ${#followups[@]} -gt 0 ]; then
  echo "Follow-up needed (NOT run automatically):"; printf '  %s\n' "${followups[@]}"
fi
if [ "$mode" = diff ]; then
  if [ "$drift" = 0 ]; then echo "RESULT: no drift"; else echo "RESULT: DRIFT (see above)"; fi
  exit "$drift"
fi
exit 0
