#!/bin/bash
# scripts/readme-visuals.sh - render the README images in docs/readme/.
#
# Every image is a straight capture of a terminal session: the text files in
# docs/readme/src/demo/ (written by scripts/readme-demo.sh from real runs on
# synthetic data), typeset by docs/readme/src/render.py as one flat panel and
# photographed by a headless Chromium at twice the pixel density. Dark and
# light, lossless WebP, transparent outside the panel's corners.
#
#   scripts/readme-demo.sh        # first: capture fresh sessions
#   scripts/readme-visuals.sh     # then: every image, and social.png
#   scripts/readme-visuals.sh DIR # the same, and the hero as PNG into DIR
#
# Needs python3, ImageMagick 7 (magick, with WebP) and a Chromium. The browser is
# $CHROMIUM if set, else the first of: chromium, chromium-browser,
# google-chrome-stable, google-chrome, chrome-headless-shell on PATH.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SRC=$REPO/docs/readme/src
OUT=$REPO/docs/readme
IMAGES="hero:run:800 alert:alert drift:drift"      # <image>:<session>[:fixed height]

for tool in python3 magick; do
  command -v "$tool" >/dev/null || { echo "readme-visuals: missing tool: $tool" >&2; exit 2; }
done
browser=${CHROMIUM:-}
if [ -z "$browser" ]; then
  for b in chromium chromium-browser google-chrome-stable google-chrome chrome-headless-shell; do
    if command -v "$b" >/dev/null; then browser=$b; break; fi
  done
fi
[ -n "$browser" ] || { echo "readme-visuals: no Chromium found; set CHROMIUM to one" >&2; exit 2; }
[ -s "$SRC/demo/run.txt" ] || { echo "readme-visuals: no captures yet; run scripts/readme-demo.sh first" >&2; exit 2; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/homelab-visuals.XXXXXX")
# shellcheck disable=SC2317,SC2329  # called by the trap
cleanup() { [ -d "${TMP:-}" ] && find "$TMP" -depth -delete 2>/dev/null; return 0; }
trap cleanup EXIT

shot() { # shot <page.html> <width> <height> <out.png> [background rrggbbaa]
  "$browser" --headless --disable-gpu --hide-scrollbars --no-first-run --user-data-dir="$TMP/profile" \
    --force-device-scale-factor=2 --window-size="$2,$3" --default-background-color="${5:-00000000}" \
    --screenshot="$4" "file://$1" >/dev/null 2>&1
  [ -s "$4" ] || { echo "readme-visuals: the browser wrote no image for $1" >&2; exit 1; }
}

for item in $IMAGES; do
  IFS=: read -r image session height <<< "$item"
  for theme in dark light; do
    # shellcheck disable=SC2046  # the height option is two words or none
    read -r w h < <(python3 "$SRC/render.py" "$SRC/demo/$session.txt" "$theme" "$TMP/$image-$theme.html" \
                      $([ -n "$height" ] && echo "--height $height"))
    shot "$TMP/$image-$theme.html" "$w" "$h" "$TMP/$image-$theme.png"
    magick "$TMP/$image-$theme.png" -strip -define webp:lossless=true -define webp:method=6 "$OUT/$image-$theme.webp"
    printf '%-18s %s  %s\n' "$image-$theme.webp" "$(magick identify -format '%wx%h' "$OUT/$image-$theme.webp")" \
      "$(du -h "$OUT/$image-$theme.webp" | cut -f1)"
  done
done

read -r w h < <(python3 "$SRC/render.py" "$SRC/demo/session.txt" social "$TMP/social.html")
shot "$TMP/social.html" "$w" "$h" "$TMP/social-2x.png" 0d1117ff
magick "$TMP/social-2x.png" -strip -resize 1280x640 -define png:compression-level=9 "$OUT/social.png"
printf '%-18s %s  %s\n' social.png "$(magick identify -format '%wx%h' "$OUT/social.png")" "$(du -h "$OUT/social.png" | cut -f1)"

# The hero as PNG too, when a directory is given (nothing in it is tracked)
if [ -n "${1:-}" ]; then
  mkdir -p "$1"
  for theme in dark light; do magick "$TMP/hero-$theme.png" -strip "$1/hero-$theme.png"; done
  echo "also wrote $1/hero-dark.png and hero-light.png"
fi
echo "total: $(du -ch "$OUT"/*.webp "$OUT"/social.png | tail -n 1 | cut -f1)"
