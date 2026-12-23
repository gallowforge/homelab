#!/usr/bin/env python3
"""render.py - typeset one captured terminal session as an HTML page.

  render.py <session.txt> <dark|light> <out.html> [--height PX]
  render.py <session.txt> social <out.html>          the 1280x640 preview card

The page is one flat panel: the session's text in a monospace face on a plain
background, 10 px corners, a 1 px hairline border, nothing outside it. Without
--height the panel is as tall as its text. The script prints "WIDTH HEIGHT" in
CSS pixels, which is the window size scripts/readme-visuals.sh gives the
browser that photographs the page.

Nothing in the session is rewritten. Colour marks what a line already says:
the prompt, a passing result, a problem, a comment.
"""
import html
import re
import sys

WIDTH = 1280
PAD_X, PAD_Y = 40, 34
FONT, LINE, GAP = 16, 25, 13          # font size, line height, space above a prompt

THEMES = {
    "dark": dict(bg="#0d1117", border="#30363d", fg="#e6edf3", dim="#8b949e",
                 good="#3fb950", bad="#ff7b72", warn="#d29922", cmd="#79c0ff"),
    "light": dict(bg="#ffffff", border="#d0d7de", fg="#1f2328", dim="#656d76",
                  good="#1a7f37", bad="#cf222e", warn="#9a6700", cmd="#0550ae"),
}

# (pattern at the start of a line, class for the matched word)
WORDS = [
    (r"(PASS|ok|OK)(?= )", "good"),
    (r"(FAILED|FAIL|PROBLEM|ERROR|REFUSING)(?= )", "bad"),
    (r"(DIFF|WARN|META|MISSING|UNTRACKED|DISABLED|STALE)(?= )", "warn"),
    (r"(SKIP)(?= )", "dim"),
]
# whole lines that are a verdict
VERDICT_GOOD = re.compile(
    r"^(RESULT: (no drift|settings OK.*|static checks passed|\d+ checks in \d+ files, all passed)"
    r"|backup run OK:.*|restore drill: \d+ passed, 0 failed.*|all healthy.*)$")
VERDICT_BAD = re.compile(r"^(RESULT: (DRIFT.*|\d+ error.*)|BACKUP RUN HAD FAILURES.*|\d+ problem\(s\).*)$")


def span(cls, text):
    return f'<span class="{cls}">{html.escape(text)}</span>'


def typeset(line):
    if line.startswith("$ "):
        body = line[2:]
        m = re.search(r"\s{2,}#.*$", body)          # a trailing comment
        cmd, note = (body[:m.start()], body[m.start():]) if m else (body, "")
        return span("dim", "$ ") + span("cmd", cmd) + span("dim", note)
    if VERDICT_GOOD.match(line):
        return span("good strong", line)
    if VERDICT_BAD.match(line):
        return span("bad strong", line)
    if re.match(r"^\s+-(?!-)", line):               # a removed line in a diff
        return span("bad", line)
    if re.match(r"^\s+\+(?!\+)", line):
        return span("good", line)
    if re.match(r"^\s+(---|\+\+\+|@@) ", line) or line.startswith("  "):
        return span("dim", line)
    if line.startswith("homelab-notify:"):
        m = re.match(r"^(homelab-notify: )(sent|resolved|suppressed)(.*)$", line)
        if m:
            cls = {"sent": "bad", "resolved": "good", "suppressed": "dim"}[m.group(2)]
            return html.escape(m.group(1)) + span(cls, m.group(2)) + html.escape(m.group(3))
    for pattern, cls in WORDS:
        m = re.match(pattern, line)
        if m:
            return span(cls, m.group(1)) + html.escape(line[m.end():])
    return html.escape(line)


def social(src, out):
    """The repository's preview card: the name, the promise, one short session."""
    c = THEMES["dark"]
    with open(src, encoding="utf-8") as fh:
        lines = fh.read().rstrip("\n").split("\n")
    rows = "\n".join(
        f'<div class="row{" first" if line.startswith("$ ") and i else ""}">{typeset(line)}</div>'
        for i, line in enumerate(lines))
    page = f"""<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>homelab</title>
<style>
  html, body {{ margin: 0; }}
  body {{ width: 1280px; height: 640px; box-sizing: border-box; padding: 0 64px; background: {c['bg']};
         color: {c['fg']}; display: flex; align-items: center; gap: 56px;
         font-family: Inter, "Adwaita Sans", "Noto Sans", "Liberation Sans", system-ui, sans-serif; }}
  .words {{ flex: 1; }}
  h1 {{ margin: 0 0 22px; font-size: 76px; line-height: 1; font-weight: 700; letter-spacing: -0.02em; }}
  p {{ margin: 0; font-size: 27px; line-height: 39px; color: {c['dim']}; }}
  p b {{ color: {c['fg']}; font-weight: 500; }}
  .panel {{ box-sizing: border-box; padding: 26px 30px; background: #010409; border: 1px solid {c['border']};
           border-radius: 10px; font: 14.5px/24px "JetBrains Mono", "JetBrainsMono Nerd Font", ui-monospace,
           "DejaVu Sans Mono", "Liberation Mono", monospace; font-variant-ligatures: none; }}
  .row {{ white-space: pre; height: 24px; }} .first {{ margin-top: 12px; }}
  .dim {{ color: {c['dim']}; }} .cmd {{ color: {c['cmd']}; }} .good {{ color: {c['good']}; }}
  .bad {{ color: {c['bad']}; }} .warn {{ color: {c['warn']}; }} .strong {{ font-weight: 700; }}
</style></head>
<body>
<div class="words"><h1>homelab</h1>
<p>A self-hosted server <b>managed as code</b>: backups verified every night, a restore drill
every week, and alerts that fire <b>once</b>.</p></div>
<div class="panel">
{rows}
</div>
</body></html>
"""
    with open(out, "w", encoding="utf-8") as fh:
        fh.write(page)
    print(1280, 640)


def main():
    args, fixed = sys.argv[1:], None
    if "--height" in args:
        at = args.index("--height")
        fixed = int(args[at + 1])
        del args[at:at + 2]
    if len(args) == 3 and args[1] == "social":
        return social(args[0], args[2])
    if len(args) != 3 or args[1] not in THEMES:
        sys.exit(__doc__)
    src, theme, out = args
    with open(src, encoding="utf-8") as fh:
        lines = fh.read().rstrip("\n").split("\n")
    rows, gaps = [], 0
    for i, line in enumerate(lines):
        cls = "row"
        if line.startswith("$ ") and i > 0:
            cls += " first"
            gaps += 1
        rows.append(f'<div class="{cls}">{typeset(line.expandtabs(9)) or "&nbsp;"}</div>')
    text_h = len(lines) * LINE + gaps * GAP
    height = fixed or text_h + 2 * PAD_Y
    pad_y = (height - text_h) // 2
    c = THEMES[theme]
    page = f"""<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>{html.escape(src.rsplit('/', 1)[-1])}</title>
<style>
  html, body {{ margin: 0; background: transparent; }}
  .panel {{ box-sizing: border-box; width: {WIDTH}px; height: {height}px; padding: {pad_y}px {PAD_X}px;
           background: {c['bg']}; border: 1px solid {c['border']}; border-radius: 10px; overflow: hidden;
           color: {c['fg']}; font: {FONT}px/{LINE}px "JetBrains Mono", "JetBrainsMono Nerd Font",
           ui-monospace, "DejaVu Sans Mono", "Liberation Mono", monospace;
           font-variant-ligatures: none; -webkit-font-smoothing: antialiased; }}
  .row {{ white-space: pre; height: {LINE}px; }}
  .first {{ margin-top: {GAP}px; }}
  .dim {{ color: {c['dim']}; }} .cmd {{ color: {c['cmd']}; }} .good {{ color: {c['good']}; }}
  .bad {{ color: {c['bad']}; }} .warn {{ color: {c['warn']}; }} .strong {{ font-weight: 700; }}
</style></head>
<body><div class="panel">
{chr(10).join(rows)}
</div></body></html>
"""
    with open(out, "w", encoding="utf-8") as fh:
        fh.write(page)
    print(WIDTH, height)


if __name__ == "__main__":
    main()
