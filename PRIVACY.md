English | [简体中文](PRIVACY-zh.md)

# ZyDive privacy notice

This notice describes what ZyDive does with your data as of version 0.1.0,
which is still in development. When the code changes what is sent or
stored, this notice changes with it.

## In short

- ZyDive has no server, no account and no analytics. It sends nothing to
  its developers.
- To do a task, ZyDive sends screenshots, the text of the app it is using
  and your request to the AI you chose, straight from your Mac, and only
  after you agree. Password fields and apps you never want seen are
  blacked out first.
- Voice from the talk shortcut is recognized on your Mac, unless you turn
  on OpenAI recognition and agree to send recordings there. Recordings and
  screenshots are kept in memory only and never written to disk.
- API keys and sign-ins stay in your Mac's Keychain. Logs never contain
  what you asked, typed or saw.
- Everything ZyDive stores is on your Mac, and you can delete it.

## What goes to the AI you choose

While a task runs, each step sends the task model one request with:

| What | Details |
|---|---|
| Your request | As text: what you typed, or what was recognized from your voice. Later additions you make during the task are included too. |
| A screenshot | The current one only, never earlier ones. Of the whole screen, or of one app if you chose to share just that app. At most 1280 pixels on the long side. Password fields that ZyDive detects are blacked out; if it can't tell, the screenshot isn't sent. Apps on the "Apps it never sees" list are blacked out. ZyDive's own island is left out. |
| Window text | Names and values of buttons, fields, menus and other controls in the app being used (at most 150), the name of the app in front and the pointer position. Never the contents of password fields. Text from the screen is marked as untrusted, so the model is told not to follow instructions in it. |
| Your notes | Your custom instructions, your memory (up to 1,500 characters) and your notes for the app in front, when you have any. They are marked as preferences, not orders. |
| Progress | The steps taken so far in this task and their results. Text typed into password fields is left out. |

The model for quick checks (whether a step is risky, whether the task is
done) gets the same screenshot, with the target of the step circled, and
the step itself. If you don't choose a separate model, the task model does
these checks.

ZyDive never sends: recordings from the talk shortcut, your clipboard, the
names of the apps installed on your Mac (used only on your Mac, for
example to match "open X"), your common words, your history, or files on
your Mac (except what is visible on the screen). The one exception is
OpenAI recognition, if you turn it on (see Voice below).

Instant commands ("open Safari", "scroll down") run without any model, and
nothing is sent for them.

## Where it goes

Data goes directly from your Mac to the vendor's address, over HTTPS. Plain
HTTP is allowed only for a server on your own Mac.

| Choice | Address |
|---|---|
| ChatGPT plan | Sign-in: `auth.openai.com`. Requests: `api.openai.com/v1` |
| OpenAI | `api.openai.com/v1` |
| Claude (Anthropic) | `api.anthropic.com/v1` |
| Google Gemini | `generativelanguage.googleapis.com/v1beta` |
| xAI | `api.grok.com/v1` |
| Mistral AI | `api.mistral.ai/v1` |
| OpenRouter | `openrouter.ai/api/v1` (OpenRouter passes requests on to the provider of the model you pick) |
| DeepSeek | `api.deepseek.com` |
| Qwen (China) | `dashscope.aliyuncs.com/compatible-mode/v1` |
| Qwen (International) | `dashscope-intl.aliyuncs.com/compatible-mode/v1` |
| Doubao | `ark.cn-beijing.volces.com/api/v3` |
| Zhipu GLM (China) | `open.bigmodel.cn/api/paas/v4` |
| Z.ai GLM (International) | `api.z.ai/api/paas/v4` |
| Kimi (China) | `api.moonshot.cn/v1` |
| Kimi (International) | `api.moonshot.ai/v1` |
| MiniMax (China) | `api.minimax.cn/v1` |
| MiniMax (International) | `api.minimax.io/v1` |
| Ollama | `localhost:11434` on your Mac. Nothing leaves your Mac. |
| LM Studio | `localhost:1234` on your Mac. Nothing leaves your Mac. |
| Your own server | The address you enter |
| Live conversation, OpenAI | `api.openai.com/v1/realtime` |
| Live conversation, Gemini | `generativelanguage.googleapis.com/ws/…` |

Each vendor handles what it receives under its own terms and privacy
policy. Read them before you choose a vendor. ZyDive cannot see or change
what a vendor keeps.

## When you are asked

You agree per vendor, per address and per kind of content (your request,
the screen, window text, your notes, your voice). ZyDive shows what will be
sent and to whom, and sends nothing with your content until you agree.
You are asked again when:

- you switch to another vendor, or add a server at a new address;
- you start a live conversation, because it also sends your voice;
- you turn on OpenAI recognition, because it sends your recordings;
- a new kind of content would be sent;
- the wording of the notice changes.

Checking a key, listing a vendor's models, and opening a connection early
(see below) send none of your content, but still go only to a vendor you
agreed to contact. Removing a key or disconnecting ChatGPT withdraws your
agreement for that vendor.

Until you choose a model, nothing is sent anywhere.

## Voice

- **Talk shortcut.** Your voice is recognized by macOS on your Mac. The
  microphone is on only while you hold the shortcut. The audio stays in
  memory and is dropped afterwards; only the recognized text is used.
- **OpenAI recognition (optional).** In Settings > Voice you can choose
  OpenAI instead, which tells the language by itself. It needs an OpenAI
  API key and your agreement. After you release the talk shortcut, the
  recording goes straight to OpenAI (api.openai.com), with the names of
  your apps and your common words as hints so they come out right. While
  you speak, words are still recognized on your Mac and shown on the
  island; if OpenAI cannot be reached, that text is used. The recording is
  not saved.
- **Speech models.** If macOS does not yet have the speech model for your
  language, you can download it in Settings > Voice. macOS downloads it
  from Apple.
- **Reading aloud** uses the system voices on your Mac. It is off by
  default.
- **Live conversation.** While it is on, ZyDive streams what you say (as
  audio), screen frames of the shared area (password fields blacked out),
  window text, and what you ask for to OpenAI or Gemini, whichever you
  chose. The island shows "Your screen and voice are going to …" the whole
  time. It ends when you end it, when you press Esc twice, or after 10
  minutes in which nobody talks. Audio is not saved. If the live model
  needs to find something on the screen or hand over a longer job, your
  task model and quick-check model get the screenshot as in a normal task.

## Other AI tools and Antigravity

- **Other AI tools (MCP).** Off by default. When you turn it on and give a
  tool a token, that tool can get screenshots (password fields blacked out)
  and window text through ZyDive. What a tool gets goes to the company
  behind it, such as its model provider, under that company's terms.
  Tokens are shown once; your Mac keeps only a fingerprint of each, in the
  Keychain. The tool's helper connects to ZyDive through a local socket on
  your Mac, and only with a valid token.
- **Antigravity (agy).** If you choose it, ZyDive starts Google's `agy` on
  your Mac in a private working folder and gives it your request,
  screenshots and window text. agy sends them to Google under your
  Antigravity account. ZyDive never reads agy's sign-in; you sign in with
  `agy login` yourself. agy keeps its own files, such as caches, in its own
  folders.

## Other network connections

Apart from requests to the AI you chose, ZyDive connects to the internet
only in these cases:

- **Opening a connection early.** When you start talking or open the text
  box, ZyDive may ask your task model's vendor for its model list, so the
  first real request is faster. This carries your key or sign-in but none
  of your content, at most once a minute per vendor.
- **Signing in with ChatGPT.** Your browser opens OpenAI's sign-in page.
  OpenAI sends the result back to a temporary address on your Mac. When you
  disconnect, ZyDive deletes the sign-in from your Keychain and asks OpenAI
  to revoke it.
- **Update check.** Off by default. When on, at most once a day, ZyDive asks
  GitHub for the latest release, without any identifier. It never installs
  anything without your click, and checks the signature, the SHA-256 hash
  and the developer of a download before installing. Builds that contain no
  update key, which is every build so far, never check.
- **Links you click**, such as "Where to get a key" or "Manage usage", open
  in your browser.

## What is stored on your Mac

| Where | What |
|---|---|
| Keychain | API keys, the ChatGPT sign-in, tokens for local servers, and fingerprints of the tokens you gave other AI tools. Only on this Mac, not synced. |
| App settings (macOS preferences) | Language, appearance, model choices, your agreements (vendor, address, kinds of content, date), your server addresses, shortcuts and safety settings, and the apps it never sees. |
| `~/Library/Application Support/zydive-dev/` | History, routines, memory, app notes and common words (as JSON files); a record of keys held down, so they can be released after a crash; the local socket for other AI tools; Antigravity's working folder. The folder is readable only by you (0700, files 0600). |
| `~/Library/Logs/zydive-dev/` | The log, at most 7 days or 20 MB. |

Never stored: screenshots and recordings.

The folder names above are those of the current development builds; they
may change before the first release. Keychain items are named starting with
`ai.z-y.zydive.dev`.

**History** keeps the request, step names, results and your answers to
questions of finished tasks; never screenshots, recordings or what was
typed. A request part that looks like a password, code or key is hidden.
It is kept 30 days by default; choose 7 days, forever, or don't save in
Settings > General.

**Memory** is on by default. It keeps your last 12 requests and 12
preferences you stated, 200 characters each. It keeps only your own words:
never dry runs, setup, routines, or anything other AI tools, Antigravity or
a live model asked for, and never an entry that mentions a password, key or
code. View, delete or clear it in Settings > General, or turn it off.

## Logs and diagnostics

The log records state changes, the kind of each step, result codes, timing,
model names, token usage and error codes. It never records what you typed
or said, names or values from the screen, requests or replies, web
addresses, window titles, keys or tokens; for typed text only its length.

Settings > About > Diagnostics can save a file with the version, which
settings are on and the recent log. You see all of it before saving.
ZyDive does not send it anywhere.

## Permissions

| Permission | Used for |
|---|---|
| Screen Recording | Screenshots during tasks and live conversations. Capture also starts when you open the text box or press the talk shortcut, so an instant command can act at once; those pictures stay in memory and are sent only if a task uses a model. Capture pauses while a password field has the keyboard, while the Mac is locked and while an app you never want seen is on screen. |
| Accessibility | Reading the controls of the app being used, clicking and typing. |
| Input Monitoring | Noticing Esc pressed twice and noticing when you take back the mouse or keyboard. Your key presses are not recorded or sent. |
| Microphone | Only while you hold the talk shortcut or have a live conversation. |

## Deleting your data

- **Settings > About > Delete all local data** deletes history, memory, app
  notes, common words, logs and settings, including your agreements. It
  cannot be undone.
- Keys and sign-ins stay in the Keychain until you remove them in Settings >
  Models (remove a key, or disconnect ChatGPT).
- Tokens for other AI tools are revoked in Settings > Safety and privacy.
- Data already sent to a vendor is subject to that vendor's own policy.

## Questions

ZyDive is open source; the code that does all of the above is in this
repository. If something here does not match what the app does, please
open an issue.
