English | [简体中文](CHANGELOG-zh.md)

# Changelog

All notable changes to ZyDive are listed here, newest first. Versions follow
[Semantic Versioning](https://semver.org/).

## Unreleased (0.1.0)

The first version. It has not been released yet. Parts that have not been
tested against the real services are marked *not yet tested*; see
[What has been tested](README.md#what-has-been-tested).

### Added

**Tasks**

- Ask by voice (hold ⌃Space) or text (⇧⌘Space) from any app; the island at
  the top of the screen shows what was heard, each step, questions and the
  result. Menu bar icon with Talk or Type, Live conversation, History,
  Settings, Stop and Quit.
- Four run modes: Background (the default, leaves your pointer alone), Take
  over (real mouse and keyboard, off until allowed, pauses when you move),
  Dry run (shows the steps, clicks nothing) and Guide (points things out one
  step at a time, you do the clicking).
- Instant commands in English and Chinese ("open Safari", "scroll down",
  "press cmd+l", "打开备忘录", "向下滚动") that run without a model.
- Drawing on the screen (boxes, circles, arrows, numbered steps, labels),
  answers in the island and optional reading aloud with system voices.
- History of finished tasks with their steps; run a task again or save it as
  a routine that starts by its name.
- Custom instructions, memory of your requests and stated preferences, notes
  per app, and common words for speech recognition.
- Optional OpenAI recognition for the talk shortcut (Settings > Voice): it
  tells Chinese from English by itself, shows this Mac's words while you
  speak, and falls back to them when OpenAI cannot be reached. Needs an
  OpenAI API key and your agreement.
- Live conversations were tested with OpenAI's realtime model in the test
  app, and what that found is fixed: the live model now clicks a search or
  submit button rather than pressing Return (which asks you first), changes
  a field's text instead of adding to it, and does a step you asked for,
  such as sending, itself, so ZyDive can ask you, rather than asking you to
  do it. "The first result" no longer picks some other list (for example
  the contacts of a chat) when no search results are on screen.
- A live conversation now gives the safety check its quick judge from the
  start, as a task does; before, a conversation opened on its own had none
  and asked you about steps the judge would have let through. The judge is
  warmed up when the conversation starts, so its first answer comes in time.
- When several things on screen have the same name (a sidebar button, a
  field and its button all called "Search"), a click followed by typing
  goes to the field, and a click after typing goes to the one beside it.
- Live conversations act sooner: the model is told to start with the step
  rather than announce it, and after each batch of steps it gets a frame of
  the screen as it now is, so it seldom needs a separate check. Typing into
  a field just clicked (also after Select All) no longer waits for the
  quick judge when the field is known by its placeholder only. Measured in
  the test app, the first step now starts about 1–2 seconds after you stop
  speaking instead of 2–3, and a search with a click on a result is done
  about 2 seconds after you stop. The focus check knows a field by the one
  name the focus reader reports, and a click on a button right after a
  field in the previous call still picks the button beside that field.
- On the ChatGPT plan the model's lowest thinking setting is now sent, as
  with an API key, so the first text does not wait for default thinking.
  Whether the route takes it is not documented: a refusal sends the
  request again without it and leaves it out from then on. Measured on
  GPT-6.1 Terra: accepted, and the first text came after a median 1.55 s
  against 2.18 s before.
- Single-model mode (Settings → Models, off by default): tasks use the
  task model alone. No judge calls check completion, the plan or risk; the
  model's `done` counts once its last action changed the screen. Risky
  steps are caught by the fixed rules, so you are asked more often where a
  model would have decided.
- A live conversation goes to a website by opening its address, not by
  typing it into the browser's address bar.
- Typing in Chrome works in the background. An address typed into Chrome's
  address bar now loads on Return: Chrome showed text written there through
  accessibility but did not take it as typed, so text fields in a window's
  toolbar now get key presses first. Fields on a web page, where Chrome
  accepted one kind of write and changed nothing, are now filled by setting
  their whole value. Tested in a separate Chrome with Chrome in front and
  behind another app.
- After a click that loads a new page, the next step is planned on the new
  page. Chrome can draw a page before its list of controls is current, and
  the capture does not always report the new page as a change in time; the
  model was then shown the old controls, or told its click did nothing, and
  tried again. Now the task waits until the screen is quiet (0.3 s without a
  change, 1.5 s at most), reads the controls again, and counts changed
  controls as a reaction when no frame showed one.
- A task in a web page no longer stops for good with "can't check this page
  for password fields". When the page would not say where its focus is, a
  check of the page counted for one second, and a frame that found it too
  old was held while a new check ran. A page that did nothing sends a frame
  about once a second, so every frame could find the check too old and the
  task paused after 30 seconds. The page is now checked for the frame at
  hand; a page that fails the check, or has a password field in focus, is
  held as before. Why frames are held is written to the local log.
- When a live model names a control that is not on screen, the result now
  lists the names that are, and the instructions tell it to pick one of
  them, never to say it did something without doing it, and to type names
  exactly as said.
- With "Let the judge model decide" on, a slow judge model no longer
  turns into a question after 2.5 s (its own limit cut the 5 s wait
  short), and a website's front page with nothing else in the address
  opens without asking: nothing can leave through it.
- Live conversations can use Alibaba Cloud's Qwen-Omni-Realtime models
  with a Qwen (China) API key: choose one under Settings > Models. Audio
  goes in at 16 kHz, screen frames are made to fit the service's 256 KB
  limit, and replies follow "Speak replies" as with OpenAI.
- Live conversations keep to the person at the computer in a noisy room:
  OpenAI's noise reduction runs before speech is detected, speech must be
  a little louder to start a turn, and the model is told to act only on
  the voice closest to the microphone and to ignore other people, calls,
  videos and music. The menu bar gains "Mute Microphone" and "Microphone
  Mode (Voice Isolation)…", which opens the system picker where Voice
  Isolation turns the room down further.
- "Let the judge model decide" (Settings > Safety and privacy, on by
  default): where a fixed rule used to ask you (Return that may send, a
  button with a risky name, a key combination, an unknown focus, text with
  line breaks), the quick judge model is asked first and told what the rule
  found. The step runs when it finds no risk; you are asked when it finds a
  real one (sending, deleting, paying), when it does not answer about a
  flagged step, and always before typing into a password field. Refusals,
  other AI tools and Antigravity are unchanged. Turn the switch off to have
  every flagged step ask as before.
- Opening a website you did not name no longer always asks. The quick
  judge is told the address and what you said, and you are asked only when
  it finds the address risky (it carries personal data or a long query,
  imitates another site, or nothing you said leads to it) or does not
  answer. Without a judge model, it still asks.
- A live conversation now answers in text on the island unless "Speak
  replies" is on in Settings > Voice, and says nothing after steps that
  worked. It opens apps, folders and web addresses directly ("open Chrome")
  instead of clicking for them.
- Live conversations open the microphone again on Macs where echo
  cancellation made the audio engine fail to start (error -10875): with
  voice processing on, the speaker is now joined in its real format. If it
  still fails, the microphone opens without echo cancellation a second
  later (headphones keep the model's voice out of it), and the island no
  longer blames the permission when the microphone is allowed but does not
  open.
- "Faster replies (OpenAI)" in Settings > Models: OpenAI's Fast mode for
  models on an OpenAI API key. Measured with GPT-6.1 Terra, the first reply
  came in about 1 s instead of about 2 s, at a higher price per token. Off by
  default.
- With the speaking language on Automatic, a Chinese interface listens in
  Chinese even when the system lists English first.

**Models**

- Sign in with ChatGPT to use a Plus or Pro plan without an API key
  (*not yet tested with a real account*).
- API keys for OpenAI, Claude (Anthropic), Google Gemini, xAI, Mistral AI,
  OpenRouter, DeepSeek, Qwen, Doubao, Zhipu GLM / Z.ai, Kimi and MiniMax,
  with China and International regions where a vendor has both
  (*no vendor tested with a real key yet; all marked Unverified*).
- Local models through Ollama or LM Studio, and OpenAI-compatible servers of
  your own.
- A separate, optional model for quick checks (is a step risky, is the task
  done).
- Live conversations with OpenAI Realtime or Gemini Live: talk while the
  model sees the shared screen, interrupt or change your mind, and let it
  act, draw or hand a longer job to the task model
  (*not yet tested with the real services*).
- Antigravity: run whole tasks with Google's `agy` command-line tool, which
  acts only through ZyDive (*not yet tested with the real agy; not offered
  during setup*).

**Safety and privacy**

- Asks first before sending, deleting, paying, typing into password fields,
  signing in, quitting or closing, and opening websites you didn't name; no
  answer in time means it doesn't happen. Refuses dangerous terminal
  commands, system key combinations such as log out, and running something
  straight after downloading it.
- Esc twice stops everything, from any app. While a password field has the
  keyboard, macOS hides key presses from other apps; use the island's Stop
  button then.
- Password fields are blacked out before a screenshot leaves the Mac, and
  sending pauses while a password field has the keyboard. Installed password
  managers are on the "Apps it never sees" list by default.
- Agreement per vendor, address and kind of content before anything is
  sent; nothing is sent until you choose a model.
- Keys and sign-ins only in the Keychain; a local log that never holds your
  requests, typed text, screen text, addresses, keys or tokens; diagnostics
  export that shows its contents before saving; delete all local data.

**Other AI tools**

- `zydive-mcp`, an MCP server bundled with the app, lets other AI tools see
  the screen and act through ZyDive, or hand it a whole task, with an access
  token per tool and every action confirmed by you. Off by default
  (*not yet tested with a real third-party tool*).

**App**

- First-run setup: choose your AI, see what gets sent, allow permissions,
  try a first request as a dry run.
- Settings: General, Models, Voice, Shortcuts (with conflict warnings),
  Safety and privacy, App notes, About.
- English interface by default, with Simplified Chinese; switch at any time
  without restarting.
- Update check and install from GitHub with a signed release manifest, hash,
  size and developer checks, and no downgrades. Off by default; builds so far
  contain no update key, so they never check.

**Development**

- Build, test, end-to-end, bench and release packaging scripts
  (`scripts/bootstrap.sh`, `build.sh`, `test.sh`, `e2e.sh`, `bench.sh`,
  `release/package.sh`).
- `scripts/bench.sh --web` runs five tasks (address bar, search form, link,
  sign-up form, scroll and read) with a real model in a Chrome it starts
  with a new, empty profile and local pages; your own browser is not opened.
- FixtureApp, a test app the end-to-end tests drive. Tests that put windows
  on screen, post input or capture the screen run only with
  `ZY_LIVE_TESTS=1`.
- Code, test data and ideas from Freefall (MIT License); see
  [NOTICE](NOTICE).

