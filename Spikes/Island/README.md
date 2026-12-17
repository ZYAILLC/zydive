English | [简体中文](README-zh.md)

# Island spike

A small AppKit + SwiftUI agent app that tests the ZyDive floating island:
notched and plain displays, full-screen apps, Spaces, display changes, focus,
mouse pass-through, Reduce Motion and keeping the island out of screen capture.

Requires macOS 26+ on Apple silicon and Xcode.

## Build

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./bundle.sh            # builds build/IslandSpike.app
```

`bundle.sh` signs with `ISLAND_SIGN_IDENTITY` if set, otherwise the first
"Apple Development" identity in the keychain, otherwise ad-hoc. A stable
identity keeps the Screen Recording grant across rebuilds.

## Run

```sh
APP=build/IslandSpike.app/Contents/MacOS/IslandSpike
$APP                      # island on the screen with the pointer; English
$APP --lang zh            # Simplified Chinese
$APP --cycle 2            # idle → listening → acting → confirm every 2 s
$APP --reduce-motion on   # force Reduce Motion (default: system setting)
$APP --send confirm       # from another shell: idle|input|listening|acting|confirm|next|focus-field|collapse|dump|quit
```

On the island itself: click the idle island to open the input, the
microphone to listen, the transcript to start the demo task (it reaches the
confirm step after 2.4 s), Stop / Don't send / Send to go back to idle.
Only clicking the text field gives the island the keyboard; Esc or leaving
the input state gives it back.

Commands arrive as distributed notifications, so no global event monitor
and no Input Monitoring permission is needed.

## Checks

```sh
$APP --selftest               # placement and hit-test math on synthetic displays
$APP --probe [--synthetic]    # JSON: every screen, notch rect, panel and island frames
$APP --render out/render      # offscreen PNGs of every state, en + zh, notch + capsule
./verify.py [--fullscreen]    # launches the app and checks it through window metadata only
$APP --capture-test           # capture exclusion (needs Screen Recording)
```

- `verify.py` reads window bounds, level and the frontmost app; it never
  takes screenshots. `--fullscreen` opens a helper window in a full-screen
  Space for about 5 seconds.
- `--capture-test` draws a magenta marker in the island, captures only the
  island's rectangle with and without the exclusion filter, and prints the
  marker pixel counts. No image is saved. Without Screen Recording it prints
  "not permitted" and exits with code 3; it never prompts.

## Layout rules

- Notched screen: flush to the top, as tall as the notch, width
  `max(notch width + 2 × 50, design width)`; the header row leaves the notch
  area empty.
- No notch: a capsule 12 pt below the menu bar (12 pt from the top when the
  menu bar is hidden), corner radius 22, 360 wide when idle.
- The panel is a fixed-size, transparent, non-activating `NSPanel` one level
  above status items. It ignores the mouse except while the pointer is over
  the island shape.
