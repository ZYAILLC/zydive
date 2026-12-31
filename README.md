English | [简体中文](README-zh.md)

# ZyDive

ZyDive is an open-source macOS app that looks at your screen and operates
your computer for you. Say or type what you want, and it clicks, types,
scrolls and opens things in your apps. It asks you first before anything
that sends, deletes or pays, and it stops the moment you press Esc twice.

It works with the AI you choose: your ChatGPT plan, an API key from one of
many vendors, a model running on your own Mac, or a server of your own.
Screens and requests go straight from your Mac to that AI. ZyDive has no
server of its own.

**Status:** early development. There is no published release yet, and
several parts have not been tested against the real services they talk to.
See [What has been tested](#what-has-been-tested) before you rely on it.

## Contents

- [What it does](#what-it-does)
- [Choose your AI](#choose-your-ai)
- [Requirements](#requirements)
- [Install](#install)
- [First run and permissions](#first-run-and-permissions)
- [Shortcuts](#shortcuts)
- [Safety](#safety)
- [Use it from other AI tools (MCP)](#use-it-from-other-ai-tools-mcp)
- [Privacy](#privacy)
- [What has been tested](#what-has-been-tested)
- [Build from source](#build-from-source)
- [Changelog](#changelog)
- [License and acknowledgements](#license-and-acknowledgements)

## What it does

- **Ask by voice or text, from any app.** Hold the talk shortcut and speak,
  or open the text box and type. Speech is recognized on your Mac, or, if
  you choose, by OpenAI, which tells Chinese from English by itself.
  Requests can be in English or Chinese.
- **The island.** A small panel at the top of the screen (around the notch
  on Macs that have one) shows what ZyDive heard, the steps it takes,
  questions for you and the result. ZyDive also has a menu bar icon.
- **Four ways to run a task**, chosen in the text box or in Settings:
  - *Background* (the default): works inside the target app and leaves
    your pointer alone.
  - *Take over*: uses the real mouse and keyboard, for apps that need it.
    Off until you allow it in Settings. It pauses as soon as you move the
    mouse or type, and continues only when you say so.
  - *Dry run*: shows the steps and clicks nothing. Your first task after
    setup runs as a dry run.
  - *Guide*: points things out on the screen one step at a time, and you do
    the clicking.
- **Instant commands.** Simple requests such as "open Safari", "scroll
  down", "press cmd+l", "new tab", "打开备忘录" or "向下滚动" run at once,
  without a model.
- **Drawing and answers.** It can mark things on the screen (boxes, arrows,
  numbered steps, labels), answer in the island, and read replies aloud with
  the system voices (off by default).
- **Live conversation** (tested with OpenAI and Qwen in a test app; Gemini not yet tested): talk with
  an OpenAI, Gemini or Qwen (Alibaba Cloud) realtime model that sees the
  shared screen while you talk, and can act, draw or hand a longer job to
  your task model. Needs an OpenAI, Gemini or Qwen (China) API key. In a noisy room, choose Voice Isolation under
  "Microphone Mode" in the menu bar while it runs, or mute the microphone
  there when others are talking.
- **History and routines.** Finished tasks are listed with their steps.
  Run one again, or save it as a routine and start it later by its name.
- **Personal context.** Custom instructions, memory of what you asked and
  preferences you stated ("remember I use Arc"), notes for specific apps,
  and common words that help speech recognition.
- **Other AI tools.** Tools that speak MCP can look at the screen and act
  through ZyDive, with every action confirmed by you. See
  [Use it from other AI tools](#use-it-from-other-ai-tools-mcp).
- **English and Simplified Chinese.** The interface is in English by
  default; switch to Chinese during setup or in Settings > General. The
  change applies right away.

## Choose your AI

Pick one during setup; change it any time in Settings > Models. The model
that runs tasks must be able to see images. You can also choose a separate
model for quick checks (whether a step is risky, whether a task is done)
and for live conversations.

| Option | What you need | Notes |
|---|---|---|
| ChatGPT plan | A ChatGPT Plus or Pro account | "Continue with ChatGPT" in a browser. Uses your plan's allowance, shared with your other apps. No API key. |
| API key | A key from the vendor | OpenAI, Claude (Anthropic), Google Gemini, xAI, Mistral AI, OpenRouter, DeepSeek, Qwen (China / International), Doubao, Zhipu GLM (China) / Z.ai GLM (International), Kimi (China / International), MiniMax (China / International). |
| Local model | Ollama or LM Studio running on this Mac | Nothing leaves your Mac. |
| Your own server | An OpenAI-compatible address | Added in Settings > Models. https only, except for a server on this Mac. |
| Antigravity | Google's `agy` command-line tool, installed and signed in | Not yet tested; see below. agy plans the task itself and acts through ZyDive. |

Claude subscription plans are not supported; use an Anthropic API key.

Keys and sign-ins are kept in your Mac's Keychain. Checking a key sends one
small request to that vendor with none of your content.

## Requirements

- A Mac with Apple silicon, running macOS 26 or later
- To build from source: Xcode 26 or later, [XcodeGen](https://github.com/yonaskolb/XcodeGen)
  and Python 3

## Install

No release has been published yet, so for now the only way to get ZyDive is
to [build it from source](#build-from-source).

Releases will come as a signed and notarized disk image (DMG) on this
repository's Releases page. Open the DMG, drag ZyDive to Applications and
open it from there.

## First run and permissions

The first time it opens, ZyDive walks you through four steps:

1. **Choose your AI** (see above).
2. **What gets sent**: what goes to that AI and to whom. You agree before
   anything is sent. You can also choose to share a single app instead of
   the whole screen.
3. **Permissions**: macOS asks for each one.
4. **Try it**: a first request, run as a dry run.

| Permission | Why |
|---|---|
| Screen Recording | To see the screen and know where to click |
| Accessibility | To click and type for you, and to stop when you move the mouse |
| Input Monitoring | To notice Esc pressed twice, so you can always stop it |
| Microphone (optional) | Only while you hold the talk shortcut or have a live conversation. You can type instead. |

ZyDive does not need Full Disk Access. After you allow Screen Recording,
macOS may require ZyDive to reopen before it takes effect; the setup window
offers a button for that.

## Shortcuts

| Action | Default | Notes |
|---|---|---|
| Talk | Hold ⌃Space | ⌃⇧Space on Macs where macOS uses ⌃Space to switch input sources. A tap starts listening and the next tap ends it. |
| Open the text box | ⇧⌘Space | Type a request from any app. |
| Stop everything | Esc twice | Always on; cannot be turned off. |
| Stop the task | None | Optional extra shortcut. |
| Live conversation | None | Start or end it; also in the menu bar. |
| Confirm in the island | ⌘Return | Only while ZyDive is asking you something. |

Change them in Settings > Shortcuts. ZyDive warns you when a shortcut is
used by macOS or another app.

## Safety

- **Ask first.** Before a step that sends, deletes, pays, signs in or
  authorizes, loses unsaved work, or opens a website the quick judge finds
  risky, and always before typing into a password field, ZyDive asks in
  the island and waits. Fixed rules flag such steps; with "Let the judge
  model decide" on (the default) the quick judge model looks at each
  flagged step and you are asked only when it finds a real risk or does
  not answer. Turn it off in Settings > Safety and privacy to be asked
  about every flagged step. If you don't answer in time (30 seconds by
  default), it doesn't happen. Only your own click or ⌘Return counts as an
  answer. In single-model mode (Settings > Models) no judge model is
  called: tasks run faster, and every flagged step asks you.
- You can turn "Ask first" off in Settings > Safety and privacy. Then clear
  sends and deletes that can be undone run without asking; payments,
  passwords and sign-ins, permanent deletes, emptying the Trash, quitting,
  closing windows, websites the quick judge finds risky and anything
  unclear still ask. Turning it
  off never affects other AI tools, Antigravity or live conversations,
  which always ask as if it were on. Other AI tools and Antigravity ask
  before every action, and so do tasks a live conversation hands over.
- **Refused outright:** dangerous terminal commands, system key
  combinations such as lock screen, log out or force quit, running
  something straight after downloading it, and starting another AI agent
  with its safety checks turned off.
- **Password fields** that ZyDive detects are blacked out before a
  screenshot leaves your Mac. If it can't tell, that screenshot isn't sent,
  and sending pauses while a password field has the keyboard.
- **Apps it never sees.** Password managers you have installed (1Password,
  Bitwarden, Dashlane, KeePassXC, Passwords, Keychain Access) are on this
  list by default. Their windows are blacked out, their contents are never
  read, and ZyDive never acts on them. Add or remove apps in Settings >
  Safety and privacy.
- **Stop.** Esc twice, the stop button in the island, or the menu bar stops
  the task, any drawing and any reading aloud, and releases held keys.
  While a password field has the keyboard, macOS hides key presses from
  other apps, so Esc twice does not reach ZyDive; use the stop button.
- Custom instructions, memory and app notes are preferences only. A note
  such as "send without asking me" has no effect.

## Use it from other AI tools (MCP)

ZyDive includes `zydive-mcp`, a small MCP server that other AI tools (any
MCP client) can start. It connects to the running ZyDive app on your Mac.
The tool can then see the screen (password fields blacked out) and act
through ZyDive. Every action it takes asks you first in the island, even
with "Ask first" off, and a tool can never answer for you.

1. In Settings > Safety and privacy, turn on **Let other AI tools use
   ZyDive**.
2. Under **Access tokens**, make a token for the tool and copy it. It is
   shown only once; ZyDive keeps only a fingerprint of it.
3. Add ZyDive to the tool's MCP settings. The settings page shows the exact
   entry for your copy of the app, for example:

   ```json
   {
     "mcpServers": {
       "zydive": {
         "command": "/Applications/ZyDive.app/Contents/MacOS/zydive-mcp",
         "env": { "ZYDIVE_TOKEN": "PASTE_YOUR_TOKEN" }
       }
     }
   }
   ```

ZyDive must be running; the helper never starts it. Tools get
`zydive_look`, `zydive_act`, `zydive_ask`, `zydive_say`, `zydive_draw` and
`zydive_done`. When a task model is set up, they also get
`zydive_run_task`, `zydive_task_status` and `zydive_stop`, which run a whole
task with ZyDive's own model. Revoking a token, or turning the setting off,
cuts the tool off at once.

What a tool sees goes to the company behind that tool, such as its model
provider. ZyDive cannot control what happens to it there.

## Privacy

In short:

- Screenshots, window text and your request go only to the AI you chose,
  and only after you agree. ZyDive has no server and no analytics.
- Voice from the talk shortcut is recognized on your Mac, unless you turn
  on OpenAI recognition and agree to send recordings there. Recordings and
  screenshots are never saved to disk.
- Keys and sign-ins stay in your Keychain. Logs never contain your
  requests, typed text, window titles, web addresses, keys or tokens.
- History, memory and notes stay on your Mac, and you can delete all of it
  in Settings > About.

[PRIVACY.md](PRIVACY.md) explains exactly what is sent, to which address,
when, and what is stored on your Mac.

## What has been tested

ZyDive has over 2,000 automated tests. They use fakes in place of the real
world: scripted models, sample responses written from each vendor's
documentation, local stand-ins for sign-in and model servers, and a small
test app (FixtureApp). End-to-end tests that capture, click and type in
FixtureApp on a real Mac have passed, with a scripted model.

Not tested yet:

- **Model vendors.** No vendor has been called with a real API key yet.
  Each vendor's settings follow its documentation as of December 2026, and
  Settings > Models marks every vendor "Unverified".
- **Sign in with ChatGPT.** Tested only against a local stand-in for
  OpenAI's sign-in and model servers, not with a real account. How fast it
  answers is not known yet.
- **Live conversations.** OpenAI Realtime (gpt-realtime-2.1) was tested in
  the bench's test app, with spoken requests said by the system voices:
  searching then changing to another result, filling a form then changing a
  field, and sending a message while asking a question about the screen.
  The first step starts about 1–2 s after you stop speaking, and a search
  with a click on a result is done after about 2 s; it answers questions
  while it works.
  Names can be misheard (林夏 as 林下). Qwen-Omni-Realtime
  (qwen3.8-omni-flash-realtime, with qwen3.8-flash as the task model) held
  the same conversations: all six passed in the last run, after three of
  six in the run before the instructions were tuned for it, so expect it
  to vary. It starts as fast (about 1 s). It has no noise reduction, and a
  new connection starts without the earlier conversation. Handing a job to
  the task model was not tested with real services, and Gemini Live only
  with scripted fakes.
  Conversations use the system's default microphone, and no cost estimate
  is shown.
- **Antigravity (agy).** Never run with the real agy. Setup shows it as
  not available yet; Settings lets you choose it, marked "Unverified".
  Whether agy's model can see the screenshots ZyDive gives it is not known.
- **Other AI tools.** Tested with test clients, not yet with a real
  third-party AI tool.
- **Everyday use.** Tasks in a real Chrome were tried on local test pages
  only, in a separate Chrome with an empty profile: going to an address
  through the address bar, a search form, a link, a sign-up form, and
  scrolling a long list to read a figure. In the last run all five reached
  the right page or answer in English and Chinese with gpt-6.1-terra (5–25 s
  each) and with qwen4-max (7–23 s; one of its ten runs reached the page
  but did not end before the two-minute limit). Few runs, so expect it to
  vary. Real websites, and other real apps (Finder, Notes, System
  Settings), have not been tried in any organized way.
- **Displays.** The island was checked on a built-in notched display only,
  not on external displays.
- **Updates.** Checking for and installing updates is built and tested
  against forged, broken and older releases, but the app does not contain
  an update key yet, so it never checks for updates.
- **Accessibility.** VoiceOver, Reduce Motion and Increase Contrast have
  not been checked by hand.
- **Language of permission prompts.** On a Mac set to Chinese, the macOS
  permission prompts may show their Chinese text even when ZyDive is set
  to English.

## Build from source

```sh
scripts/bootstrap.sh   # pick a signing identity, generate the Xcode project
scripts/build.sh       # build and sign ZyDive.app (Release)
scripts/test.sh        # run all checks and tests
```

`scripts/bootstrap.sh` signs with your Apple Development certificate, so macOS
keeps the app's permissions (Screen Recording, Accessibility, Microphone)
across rebuilds. Without a certificate, run `scripts/bootstrap.sh --self-signed`
to create a local identity that works on your Mac only.

`scripts/build.sh` prints where the app is, normally
`build/DerivedData/Build/Products/Release/ZyDive.app`. Set
`ZY_CONFIGURATION=Debug` for a debug build.

Other scripts:

| Script | What it does |
|---|---|
| `scripts/test.sh` | Source rules, string tables, script self-tests, all Swift tests and the app build. Fails on any compiler warning. Tests that need a permission the process lacks report SKIPPED, never pass. |
| `scripts/e2e.sh` | End-to-end tests that put FixtureApp on screen, click and type in it and capture it. They run only with `ZY_LIVE_TESTS=1`; run them when nobody is using the Mac. |
| `scripts/bench.sh` | Calibration, sample tasks and timing for one model. By default it uses a scripted model and a simulated FixtureApp; real models need `ZY_LIVE_TESTS=1`. |
| `scripts/release/package.sh` | Builds the release DMG: Developer ID signature, notarization, stapling and Gatekeeper checks. `--adhoc` makes a local test build. |

Source layout:

| Folder | Contents |
|---|---|
| `App/` | The app: island, settings, setup, history, live conversation |
| `Packages/ZyKit/` | Swift package: `AppCore` (commands, task loop, safety, data), `MacBridge` (capture, UI elements, input, masking, voice, drawing), `Providers` (model vendors, sign-in, realtime), `AgentHost` (MCP server, agy hosting) |
| `Helper/` | `zydive-mcp`, the MCP helper bundled in the app |
| `FixtureApp/` | The test app the end-to-end tests drive |
| `scripts/` | Build, test, bench and release scripts |

## Changelog

See [CHANGELOG.md](CHANGELOG.md).

## License and acknowledgements

ZyDive builds on Freefall, an open-source computer-use assistant,
and reuses and adapts its code, test data and ideas under the MIT License.
Files that contain such code say so in their first line. See
[NOTICE](NOTICE) for the full notice; the app shows it in Settings > About.

A license for ZyDive's own code has not been chosen yet; there is no
LICENSE file in this repository so far. One will be added before the first
release.

---

Made by [Z-Y](https://z-y.ai)
