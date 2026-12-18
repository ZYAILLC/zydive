#!/bin/sh
# Render every settings page (and the add-key, consent and "Ask me first"
# sheets) in English and Chinese, light and dark, to PNG files.
#
#   scripts/settings-shots.sh [OUTPUT_DIR]        default: build/settings-shots
#
# Builds ZyDive (Debug, unsigned) and runs it with --settings-shots, which
# draws each page into an off-screen bitmap with stand-in services: no
# window is shown, nothing is clicked, the screen is never captured, and
# neither the keychain nor the network is used.
#
# Output: one PNG per page, language and appearance, index.html with them
# side by side, and accessibility.json with every control's role and label.
set -eu
. "$(dirname "$0")/env.sh"
cd "$ROOT"

OUT="${1:-$ROOT/build/settings-shots}"
need xcodegen "install it with: brew install xcodegen"
xcodegen generate --quiet --spec project.yml

echo "==> building ZyDive (Debug, unsigned)"
xcbuild settings-shots-app ZyDive Debug -derivedDataPath build/DerivedData-check CODE_SIGNING_ALLOWED=NO
APP="$ROOT/build/DerivedData-check/Build/Products/Debug/ZyDive.app/Contents/MacOS/ZyDive"
[ -x "$APP" ] || { echo "error: ZyDive was not built" >&2; exit 1; }

echo "==> rendering the settings off screen"
rm -rf "$OUT"
mkdir -p "$OUT"
"$APP" --settings-shots "$OUT"

python3 - "$OUT" <<'PY'
import html, json, re, sys
from pathlib import Path

out = Path(sys.argv[1])
report = json.loads((out / "accessibility.json").read_text(encoding="utf-8"))
problems = []
seen = sum(len(s["elements"]) for s in report)
for shot in report:
    for e in shot["elements"]:
        if e["role"] in ("AXButton", "AXTextField", "AXCheckBox", "AXPopUpButton", "AXMenuButton") and not e["label"].strip():
            problems.append("%s: a %s has no label" % (shot["shot"], e["role"]))
if seen == 0:
    print("SKIPPED rendered accessibility labels: the off-screen views expose no accessibility tree")

names = sorted({re.sub(r"-(en|zh-Hans)-(light|dark)\.png$", "", s["shot"]) for s in report})
cells = lambda n: "".join(
    '<td><img src="%s"></td>' % html.escape("%s-%s-%s.png" % (n, lang, look))
    for lang in ("en", "zh-Hans") for look in ("light", "dark"))
rows = "\n".join("<tr><th>%s</th>%s</tr>" % (html.escape(n), cells(n)) for n in names)
(out / "index.html").write_text(
    "<!doctype html><meta charset=utf-8><title>Settings</title>"
    "<style>body{font:13px -apple-system;background:#f1f4f8;margin:24px}img{width:520px}"
    "th{text-align:left;padding-right:16px;vertical-align:top}td{padding:8px;vertical-align:top}</style>"
    "<table><tr><th></th><th>English, light</th><th>English, dark</th><th>简体中文，浅色</th><th>简体中文，深色</th></tr>%s</table>"
    % rows,
    encoding="utf-8",
)
for p in problems:
    print("settings-shots: " + p, file=sys.stderr)
print("    %d shots (%d scenes x 2 languages x 2 appearances)" % (len(report), len(names)))
sys.exit(1 if problems else 0)
PY
echo "==> $OUT/index.html"
