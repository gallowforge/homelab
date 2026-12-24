# homelab: the README's look

**Straight captures.** Every image is a terminal session, shown flat: monospace text on a plain panel with 10 px corners and a 1 px hairline border (`#30363d` in the dark image, `#d0d7de` in the light one), transparent outside the corners. No perspective, no glow, no window decoration, no drawing.

**Real output.** The text is what this repository's scripts print. `scripts/readme-demo.sh` runs them on a throwaway server made of synthetic data and writes each session to `docs/readme/src/demo/`. A line is a prompt followed by the command exactly as it ran, then whatever it printed. Nothing is edited afterwards. Archive names would carry the day a capture was made, so the capture runs with `HOMELAB_STAMP_TIME` set to one fixed instant and every name reads `20300101_050000`; that variable changes names and nothing else, and a real server ignores it. The capture stops if any line names the machine it was made on, or the day.

**Colour says what the line already says.** Green for a result that passed, red for a problem, amber for drift, blue for the command, grey for prompts, comments and notes. Results that end a run are bold. The colours are GitHub's own for each theme, so a panel sits on the page like a code block.

**Dark and light.** Each image exists twice and the README picks by `prefers-color-scheme`. Dark panel `#0d1117`, light panel `#ffffff`.

**Size.** 1280 CSS px wide at twice the pixel density, lossless WebP. The hero is 1280 x 800; the others are as tall as their text. `social.png` is the 1280 x 640 preview card: the name, the promise and the short session, flat.

**Type.** JetBrains Mono 16 px for sessions, falling back to the system's monospace face. Inter for the two lines of words on the preview card, falling back to the system's sans.

**Rebuild.** `make shots`, which is `scripts/readme-demo.sh` then `scripts/readme-visuals.sh`. The typesetter is `docs/readme/src/render.py`; a headless Chromium photographs its page. The images are: `hero` (drift check, backup, restore drill, health check), `alert` (one problem, one alert, one all-clear) and `drift` (a hand edit found and put back).
