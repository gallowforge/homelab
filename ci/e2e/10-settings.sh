#!/bin/bash
# Step 1: write the one settings file, from the shipped example, and have
# `homelab doctor` accept it. Nothing is installed yet.
# shellcheck source=ci/e2e/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

step "a server's checkout is on a branch (a CI checkout is a detached HEAD)"
git -C "$CHECKOUT" symbolic-ref -q HEAD >/dev/null || git -C "$CHECKOUT" checkout -q -B main

step "write /etc/homelab/homelab.conf from homelab.conf.example"
tmp=$(mktemp)
sed -e "s|^HOMELAB_NAME=.*|HOMELAB_NAME=$NAME|" \
    -e "s|^HOMELAB_OPERATOR=.*|HOMELAB_OPERATOR=$(id -un)|" \
    -e "s|^HOMELAB_REPO=.*|HOMELAB_REPO=$E2E_REPO|" \
    -e "s|^HOMELAB_STACKS=.*|HOMELAB_STACKS=\"$E2E_STACKS\"|" \
    -e "s|^HOMELAB_DOMAIN=.*|HOMELAB_DOMAIN=$DOMAIN|" \
    -e "s|^HOMELAB_TLS=.*|HOMELAB_TLS=internal|" \
    -e "s|^HOMELAB_TAILNET=.*|HOMELAB_TAILNET=off|" \
    -e "s|^HOMELAB_TAILNET_IP=.*|HOMELAB_TAILNET_IP=|" \
    -e "s|^HOMELAB_DNS_FALLBACK=.*|HOMELAB_DNS_FALLBACK=|" \
    -e "s|^HOMELAB_NOTIFY=.*|HOMELAB_NOTIFY=webhook|" \
    -e "s|^HOMELAB_NOTIFY_URL=.*|HOMELAB_NOTIFY_URL=$NOTIFY_URL|" \
    -e "s|^HOMELAB_HEARTBEAT_URL=.*|HOMELAB_HEARTBEAT_URL=|" \
    -e "s|^HOMELAB_MIRRORS=.*|HOMELAB_MIRRORS=|" \
    "$CHECKOUT/homelab.conf.example" > "$tmp"
root install -D -m 0640 -g "$(id -gn)" "$tmp" "$CONF"
find "$tmp" -delete
grep -E '^HOMELAB_(NAME|STACKS|TLS|TAILNET|NOTIFY|DOCKER_GUARD|AGENT)=' "$CONF"

step "homelab doctor accepts it"
out=$(HOMELAB_LIB=$CHECKOUT/_host/usr/local/lib/homelab "$CHECKOUT/_host/usr/local/sbin/homelab" doctor) || die "homelab doctor failed:
$out"
echo "$out"
need "$out" '^RESULT: settings OK' "homelab doctor"
