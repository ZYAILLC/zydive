#!/bin/sh
# Render every onboarding step in English and Chinese, light and dark, to PNG files.
#
#   scripts/onboarding-shots.sh [OUTPUT_DIR]        default: build/onboarding-shots
#
# Builds ZyDive (Debug, unsigned) and runs it with --onboarding-shots, which
# draws each step into an off-screen bitmap with stand-in services: no
# window is shown, nothing is clicked, the screen is never captured, no
# service is contacted and no system permission is requested. The example
# data comes from scripts/shots/onboarding-samples.json.
#
# Output: one PNG per scene, language and appearance, index.html with the
# four variants side by side, and accessibility.json with every control's
# role and label. Fails when a button has no label (in the rendered views,
# when they expose one, and image-only buttons in App/Onboarding's sources).
set -eu
. "$(dirname "$0")/env.sh"
cd "$ROOT"

OUT="${1:-$ROOT/build/onboarding-shots}"
need xcodegen "install it with: brew install xcodegen"
xcodegen generate --quiet --spec project.yml

echo "==> building ZyDive (Debug, unsigned)"
xcbuild shots-app ZyDive Debug -derivedDataPath build/DerivedData-check CODE_SIGNING_ALLOWED=NO
APP="$ROOT/build/DerivedData-check/Build/Products/Debug/ZyDive.app/Contents/MacOS/ZyDive"
[ -x "$APP" ] || { echo "error: ZyDive was not built" >&2; exit 1; }

echo "==> rendering onboarding off screen"
rm -rf "$OUT"
mkdir -p "$OUT"
"$APP" --onboarding-shots "$OUT" "$ROOT/scripts/shots/onboarding-samples.json"

python3 - "$OUT" "$ROOT/App/Onboarding" <<'PY'
import html, json, re, sys
from pathlib import Path

out = Path(sys.argv[1])
problems = []

report = json.loads((out / "accessibility.json").read_text(encoding="utf-8"))
seen = sum(len(s["elements"]) for s in report)
for shot in report:
    for e in shot["elements"]:
        if e["role"] in ("AXButton", "AXTextField", "AXCheckBox", "AXPopUpButton", "AXMenuButton") and not e["label"].strip():
            problems.append("%s: a %s has no label" % (shot["shot"], e["role"]))
if seen == 0:
    print("SKIPPED rendered accessibility labels: the off-screen views expose no accessibility tree")

# Buttons whose label is only an image must carry an accessibility label.
icon_buttons = 0
for path in sorted(Path(sys.argv[2]).glob("*.swift")):
    text = path.read_text(encoding="utf-8")
    for m in re.finditer(r"\bButton\s*\{[^{}]*\}\s*label:\s*\{([^{}]*)\}", text):
        label = m.group(1)
        if "Image(" not in label or "Text(" in label:
            continue
        icon_buttons += 1
        tail = text[m.end():m.end() + 400]
        if ".accessibilityLabel(" not in tail.split("\n\n")[0]:
            line_no = text[:m.start()].count("\n") + 1
            problems.append("%s:%d: a button with only an image has no accessibility label" % (path.name, line_no))
print("    %d image-only buttons checked for accessibility labels" % icon_buttons)

names = sorted({re.sub(r"-(en|zh-Hans)-(light|dark)\.png$", "", s["shot"]) for s in report})
cells = lambda n: "".join(
    '<td><img src="%s-%s-%s.png"></td>' % (html.escape(n), lang, look)
    for lang in ("en", "zh-Hans") for look in ("light", "dark"))
rows = "\n".join("<tr><th>%s</th>%s</tr>" % (html.escape(n), cells(n)) for n in names)
(out / "index.html").write_text(
    "<!doctype html><meta charset=utf-8><title>Onboarding</title>"
    "<style>body{font:13px -apple-system;background:#f1f4f8;margin:24px}img{width:360px}"
    "th{text-align:left;padding-right:16px;vertical-align:top}td{padding:6px}</style>"
    "<table><tr><th></th><th>English, light</th><th>English, dark</th><th>简体中文, light</th><th>简体中文, dark</th></tr>%s</table>" % rows,
    encoding="utf-8",
)
for p in problems:
    print("onboarding-shots: " + p, file=sys.stderr)
print("    %d shots (%d scenes x 2 languages x 2 appearances)" % (len(report), len(names)))
sys.exit(1 if problems else 0)
PY
echo "==> $OUT/index.html"
