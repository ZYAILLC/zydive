#!/bin/sh
# Render every island state in English and Chinese to PNG files.
#
#   scripts/shots.sh [OUTPUT_DIR]        default: build/shots
#
# Builds ZyDive (Debug, unsigned) and runs it with --island-shots, which
# draws each state into an off-screen bitmap: no window is shown, nothing is
# clicked and the screen is never captured. The example content comes from
# scripts/shots/samples.json.
#
# Output: one PNG per state, language and screen style (notch or capsule),
# index.html with English and Chinese side by side, and accessibility.json
# with every control's role and label. Fails when a button has no label
# (in the rendered views, when they expose one, and image-only buttons in
# App/Island's sources).
set -eu
. "$(dirname "$0")/env.sh"
cd "$ROOT"

OUT="${1:-$ROOT/build/shots}"
need xcodegen "install it with: brew install xcodegen"
xcodegen generate --quiet --spec project.yml

echo "==> building ZyDive (Debug, unsigned)"
xcbuild shots-app ZyDive Debug -derivedDataPath build/DerivedData-check CODE_SIGNING_ALLOWED=NO
APP="$ROOT/build/DerivedData-check/Build/Products/Debug/ZyDive.app/Contents/MacOS/ZyDive"
[ -x "$APP" ] || { echo "error: ZyDive was not built" >&2; exit 1; }

echo "==> rendering the island off screen"
rm -rf "$OUT"
mkdir -p "$OUT"
"$APP" --island-shots "$OUT" "$ROOT/scripts/shots/samples.json"

python3 - "$OUT" "$ROOT/App/Island" <<'PY'
import html, json, re, sys
from pathlib import Path

out = Path(sys.argv[1])
problems = []

# Every control in the rendered views has a label. The off-screen view may
# expose no accessibility tree (SwiftUI builds it only for windows on
# screen); then this part is reported as skipped, never as passed.
report = json.loads((out / "accessibility.json").read_text(encoding="utf-8"))
seen = sum(len(s["elements"]) for s in report)
for shot in report:
    for e in shot["elements"]:
        if e["role"] in ("AXButton", "AXTextField", "AXCheckBox") and not e["label"].strip():
            problems.append("%s: a %s has no label" % (shot["shot"], e["role"]))
if seen == 0:
    print("SKIPPED rendered accessibility labels: the off-screen views expose no accessibility tree")

# In the sources: a button whose label is only an image must carry an
# accessibility label (buttons with text are read by their text).
def closure(text, start):
    depth = 0
    for i in range(start, len(text)):
        if text[i] == "{":
            depth += 1
        elif text[i] == "}":
            depth -= 1
            if depth == 0:
                return i
    return len(text)

icon_buttons = 0
for path in sorted(Path(sys.argv[2]).glob("*.swift")):
    text = path.read_text(encoding="utf-8")
    for m in re.finditer(r"\bButton\b", text):
        head = text[m.end():m.end() + 200]
        brace = text.find("{", m.end())
        if brace < 0:
            continue
        end = closure(text, brace)
        if re.match(r"\s*\{", head):  # Button { action } label: { ... }
            after = text[end + 1:end + 40]
            lm = re.match(r"\s*label:\s*\{", after)
            if not lm:
                continue
            brace = end + 1 + lm.end() - 1
            end = closure(text, brace)
        label = text[brace:end]
        if "Image(" not in label or "Text(" in label:
            continue
        icon_buttons += 1
        chain = []
        for line in text[end + 1:].splitlines()[1:]:
            if not line.strip().startswith("."):
                break
            chain.append(line)
        if not any(".accessibilityLabel(" in c for c in chain):
            line_no = text[:m.start()].count("\n") + 1
            problems.append("%s:%d: a button with only an image has no accessibility label" % (path.name, line_no))
print("    %d image-only buttons checked for accessibility labels" % icon_buttons)

names = sorted({s["shot"].rsplit("-", 1)[0] for s in report if s["shot"].endswith("-en.png")})
rows = "\n".join(
    '<tr><th>%s</th><td><img src="%s-en.png"></td><td><img src="%s-zh-Hans.png"></td></tr>'
    % (html.escape(n), html.escape(n), html.escape(n))
    for n in names
)
(out / "index.html").write_text(
    "<!doctype html><meta charset=utf-8><title>Island states</title>"
    "<style>body{font:13px -apple-system;background:#f1f4f8;margin:24px}img{width:320px}"
    "th{text-align:left;padding-right:16px;vertical-align:top}td{padding:8px}</style>"
    "<table><tr><th></th><th>English</th><th>简体中文</th></tr>%s</table>" % rows,
    encoding="utf-8",
)
for p in problems:
    print("shots: " + p, file=sys.stderr)
print("    %d shots (%d states x 2 languages)" % (len(report), len(names)))
sys.exit(1 if problems else 0)
PY
echo "==> $OUT/index.html"
