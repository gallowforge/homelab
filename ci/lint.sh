#!/bin/bash
# ci/lint.sh - every static check, the same on a workstation and in CI.
#
#   ci/lint.sh             run the checks whose tool is installed; say which were skipped
#   STRICT=1 ci/lint.sh    a missing tool is a failure (what CI runs)
#
# Nothing here starts a container or touches the system: files are parsed,
# units are verified inside a throwaway root, and compose files are only read
# (`docker compose config` talks to no daemon).
#
#   scripts    bash -n and shellcheck on every shell script, found by shebang
#   python     py_compile
#   compose    docker compose config for every stack, with the example settings
#   units      systemd-analyze verify on the units as they would be installed
#   yaml       yamllint
#   workflows  actionlint
#   caddyfile  caddy adapt, once per certificate mode
#   site       no address, home path or tailnet name of a real site in any file
#   secrets    gitleaks over the whole history
set -uo pipefail
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$REPO" || exit 2
STRICT=${STRICT:-0}
TMP=$(mktemp -d "${TMPDIR:-/tmp}/homelab-lint.XXXXXX") || exit 2
# shellcheck disable=SC2317,SC2329  # called by the EXIT trap
cleanup() { find "$TMP" -depth -delete 2>/dev/null; }
trap cleanup EXIT
fails=0; skips=0

ok()   { printf 'ok    %-10s %s\n' "$1" "$2"; }
bad()  { printf 'FAIL  %-10s %s\n' "$1" "$2"; fails=$((fails + 1)); }
skip() { printf 'skip  %-10s %s is not installed\n' "$1" "$2"; skips=$((skips + 1)); }
have() { command -v "$1" >/dev/null 2>&1; }

# Tracked files plus new ones that are not ignored: what a commit would hold.
mapfile -t FILES < <(git ls-files -co --exclude-standard | sort -u)
shell=(); python=()
for f in "${FILES[@]}"; do
  [ -f "$f" ] || continue
  first=$(head -n 1 -- "$f" 2>/dev/null | tr -d '\0')
  case "$first" in
    '#!'*bash*|'#!'*/sh|'#!'*' sh') shell+=("$f") ;;
    '#!'*python*) python+=("$f") ;;
    *) case "$f" in
         *.py) python+=("$f") ;;
         tests/*.sh|_host/usr/local/lib/homelab/*.sh) shell+=("$f") ;;   # sourced files: no shebang
       esac ;;
  esac
done

# ---- scripts ------------------------------------------------------------------
n=0; e=0
for f in "${shell[@]}"; do
  n=$((n + 1)); bash -n "$f" 2> "$TMP/err" || { e=$((e + 1)); sed 's/^/      /' "$TMP/err"; }
done
if [ "$e" = 0 ]; then ok scripts "bash -n: $n shell scripts"; else bad scripts "bash -n: $e of $n scripts do not parse"; fi
if have shellcheck; then
  if shellcheck -x -P "$REPO/_host/usr/local/lib/homelab" -P "$REPO" "${shell[@]}" > "$TMP/sc" 2>&1; then
    ok scripts "shellcheck: $n shell scripts, no finding at any severity"
  else
    sed 's/^/      /' "$TMP/sc"; bad scripts "shellcheck has findings"
  fi
else skip scripts shellcheck; fi

# ---- python -------------------------------------------------------------------
if PYTHONPYCACHEPREFIX=$TMP/pyc python3 -m py_compile "${python[@]}" 2> "$TMP/err"; then
  ok python "py_compile: ${#python[@]} files"
else sed 's/^/      /' "$TMP/err"; bad python "py_compile failed"; fi

# ---- compose ------------------------------------------------------------------
if have docker && docker compose version >/dev/null 2>&1; then
  n=0; e=0
  cp homelab.conf.example "$TMP/homelab.conf"
  for cf in */docker-compose.yml; do
    stack=$(dirname "$cf"); n=$((n + 1)); d=$TMP/compose/$stack; mkdir -p "$d"
    cp "$cf" "$d/"; [ -f "$stack/.env.example" ] && cp "$stack/.env.example" "$d/.env"
    HOMELAB_FRONT_IP=192.0.2.10 HOMELAB_TLS_DIRECTIVE=internal \
      docker compose --env-file "$TMP/homelab.conf" --project-directory "$d" config -q 2> "$TMP/err" \
      || { e=$((e + 1)); echo "      $stack:"; sed 's/^/      /' "$TMP/err"; }
  done
  if [ "$e" = 0 ]; then ok compose "docker compose config: $n stacks parse with the example settings"
  else bad compose "$e of $n stacks do not parse"; fi
  # Without the settings every stack must refuse with a sentence, not start half-configured.
  n=0; e=0
  for cf in */docker-compose.yml; do
    stack=$(dirname "$cf"); n=$((n + 1))
    out=$(env -i PATH="$PATH" HOME="$TMP" docker compose --project-directory "$TMP/compose/$stack" config -q 2>&1)
    case "$out" in *"homelab.conf"*) ;; *) e=$((e + 1)); echo "      $stack: no clear message without the settings file" ;; esac
  done
  if [ "$e" = 0 ]; then ok compose "$n stacks name the settings file when it was not read"
  else bad compose "$e of $n stacks start without the settings file"; fi
else skip compose "docker compose"; fi

# ---- units --------------------------------------------------------------------
if have systemd-analyze; then
  r=$TMP/root; mkdir -p "$r/etc/systemd/system" "$r/usr/local/sbin"
  for u in _host/etc/systemd/system/*.service _host/etc/systemd/system/*.timer; do
    sed -e 's|@@REPO@@|/srv/homelab|g' -e 's|@@OPERATOR@@|alex|g' "$u" > "$r/etc/systemd/system/$(basename "$u")"
  done
  find _host/usr/local/sbin -maxdepth 1 -type f -exec cp {} "$r/usr/local/sbin/" \;
  chmod 755 "$r"/usr/local/sbin/*
  # the targets every unit hangs from (sysinit, basic, timers...) come from this
  # machine's systemd: older versions refuse a root that has none
  mkdir -p "$r/usr/lib/systemd/system"
  for d in /usr/lib/systemd/system /lib/systemd/system; do
    [ -d "$d" ] && { find "$d" -maxdepth 1 -name '*.target' -type f -exec cp {} "$r/usr/lib/systemd/system/" \; ; break; }
  done
  n=$(find "$r/etc/systemd/system" -type f | wc -l)
  mapfile -t names < <(find "$r/etc/systemd/system" -type f -printf '%f\n' | sort)
  if systemd-analyze verify --root="$r" "${names[@]}" > "$TMP/sa" 2>&1 && [ ! -s "$TMP/sa" ]; then
    ok units "systemd-analyze verify: $n units, no finding"
  else
    sed -e "s|$r||g" -e 's/^/      /' "$TMP/sa"; bad units "systemd-analyze verify has findings"
  fi
else skip units systemd-analyze; fi

# ---- yaml ---------------------------------------------------------------------
mapfile -t yamls < <(printf '%s\n' "${FILES[@]}" | grep -E '\.ya?ml$')
if have yamllint; then
  if yamllint -s -d '{extends: default, rules: {line-length: disable, document-start: disable, comments: {min-spaces-from-content: 1}, comments-indentation: disable, truthy: {check-keys: false}}}' \
       "${yamls[@]}" > "$TMP/yl" 2>&1; then
    ok yaml "yamllint: ${#yamls[@]} files"
  else sed 's/^/      /' "$TMP/yl"; bad yaml "yamllint has findings"; fi
else skip yaml yamllint; fi

# ---- workflows ----------------------------------------------------------------
if have actionlint; then
  if actionlint > "$TMP/al" 2>&1; then ok workflows "actionlint: $(find .github/workflows -name '*.yml' | wc -l) workflow file(s)"
  else sed 's/^/      /' "$TMP/al"; bad workflows "actionlint has findings"; fi
else skip workflows actionlint; fi

# ---- caddyfile ----------------------------------------------------------------
if have caddy; then
  e=0
  for directive in internal "/certs/homelab.example.com.crt /certs/homelab.example.com.key"; do
    HOME=$TMP XDG_DATA_HOME=$TMP/caddy-data XDG_CONFIG_HOME=$TMP/caddy-config \
    HOMELAB_DOMAIN=homelab.example.com HOMELAB_TLS_DIRECTIVE=$directive \
      caddy adapt --config caddy/Caddyfile --adapter caddyfile > "$TMP/caddy.json" 2> "$TMP/err" || { e=1; sed 's/^/      /' "$TMP/err"; }
  done
  sites=$(grep -c '^# site [0-9]' caddy/Caddyfile); ports=$(grep -cE '^ +- "[0-9]+:[0-9]+"' caddy/docker-compose.yml)
  [ "$sites" = "$ports" ] || { e=1; echo "      Caddyfile has $sites sites, docker-compose.yml publishes $ports ports"; }
  if [ "$e" = 0 ]; then ok caddyfile "caddy adapt: both certificate modes, $sites sites = $ports published ports"
  else bad caddyfile "the Caddyfile does not adapt, or its sites and the published ports differ"; fi
else skip caddyfile caddy; fi

# ---- site values ----------------------------------------------------------------
# The repository must describe any server, so no file may carry a real site's
# values: only the documentation ranges (192.0.2.0/24, 198.51.100.0/24,
# 203.0.113.0/24, 100.64.0.0/10 examples), example.com names, and the default
# Docker subnet. Home paths and tailnet names other than the example are refused.
if printf '%s\0' "${FILES[@]}" | xargs -0 grep -n -I -E \
     '(^|[^0-9.])(192\.168\.[0-9]+\.[0-9]+|10\.[0-9]+\.[0-9]+\.[0-9]+|172\.(1[6-9]|2[0-9]|31)\.[0-9]+\.[0-9]+)|/home/[a-z]|/Users/[A-Za-z]|[a-z0-9-]+\.ts\.net' 2>/dev/null \
   | grep -v -E '172\.30\.0\.0/24|172\.16\.0\.0/12|example-tailnet\.ts\.net|10\.77\.0\.0/24|10\.99\.0\.0/24|/Users/sam/backups|^ci/lint\.sh:' > "$TMP/site"; then
  sed 's/^/      /' "$TMP/site"; bad site "a file holds a value that belongs to one site"
else ok site "no private address, home path or real tailnet name in ${#FILES[@]} files"; fi

# ---- secrets ------------------------------------------------------------------
if have gitleaks; then
  if gitleaks git --no-banner --no-color --redact . > "$TMP/gl" 2>&1; then
    ok secrets "gitleaks: $(grep -oE "[0-9]+ commits scanned" "$TMP/gl" | tail -n 1), no leaks"
  else sed 's/^/      /' "$TMP/gl"; bad secrets "gitleaks found something"; fi
else skip secrets gitleaks; fi

if [ "$fails" -gt 0 ]; then echo "RESULT: $fails static check(s) FAILED"; exit 1; fi
if [ "$skips" -gt 0 ] && [ "$STRICT" = 1 ]; then echo "RESULT: $skips check(s) skipped, and STRICT=1 does not allow that"; exit 1; fi
if [ "$skips" -gt 0 ]; then echo "RESULT: static checks passed, $skips skipped (tool not installed)"; exit 0; fi
echo "RESULT: static checks passed"
