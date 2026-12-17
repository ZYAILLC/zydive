English | [简体中文](README-zh.md)

# ChatGPT plan spike (`chatgpt-spike`)

A small command-line tool that checks whether ZyDive can use a ChatGPT plan
directly through **Sign in with ChatGPT** for open-source apps (no Codex in
between), and how quickly a model answers with one ZyDive command line for a
1280-pixel screenshot.

The screenshot is a synthetic app window drawn off-screen with CoreGraphics
(`chatgpt-spike layout --out window.jpg` writes it). The real screen is never
captured or sent.

## Build

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcrun --sdk macosx swift build -c release
xcrun --sdk macosx swift test          # SSE parser and command detector
```

Requires macOS 26+ on Apple silicon. No third-party dependencies.

## Test against the local mock server

```sh
./mock-test.sh
```

This starts `MockServer/mock_server.py` (Python 3 standard library) on
127.0.0.1, then runs login → models → bench → probe-params → refresh → logout
against it and checks the results. The browser step is replaced by
`MockServer/fake-browser.sh`, which requests the authorize URL and follows the
redirect back to the loopback callback. The test uses its own Keychain service
name and deletes every item it created when it exits.

The mock covers: dynamic registration and reauthorization, PKCE, `state`,
`iss`, issued `client_id`, ID-token checks (signature, issuer, audience,
expiry, nonce), a missing `chatgpt.tokens.use.direct` scope, rotating refresh
tokens (single-flight in one process and across processes), `invalid_grant`,
`earliest_refresh_at`, revocation, the model list, and streamed responses
split into 1–9 byte chunks with LF or CRLF line endings, multi-line `data:`
fields, split UTF-8 characters, usage limit errors (HTTP 429 and mid-stream
`response.failed`) and truncated streams.

## Real sign-in and benchmark

Only the account owner can do this, in their own browser. Each benchmark run
uses the plan's usage (about 20 requests for two models, plus 13 small probe
requests).

```sh
B=.build/release/chatgpt-spike
$B login                      # opens the browser: Continue with ChatGPT
$B status                     # never prints tokens
$B models                     # pick two slugs from this list
$B probe-params --model SLUG1 # is reasoning.effort / image detail / service_tier accepted?
$B bench --model SLUG1 --runs 10
$B bench --model SLUG2 --runs 10
$B bench --model SLUG1 --runs 10 --effort low --detail low   # only if the probe accepted them
$B refresh --force            # after earliest_refresh_at (shown by status)
$B logout                     # optional: revokes the session, keeps client_id and host id
```

Results (timings, model replies, accepted/rejected parameters; never tokens)
are written as JSON to `~/Library/Application Support/zydive-dev/spikes/`.

`probe-authorize` sends one unauthenticated request to the real authorize
endpoint and reports only the HTTP status and redirect host and path.

## Notes

- Tokens are stored only in the login Keychain (generic password, not
  synchronizable, service `ai.zydive.dev.spike.chatgpt`). They are never
  printed or written to files. `reset` deletes the items.
- After rebuilding, macOS may ask once whether the new binary may read the
  Keychain item.
- Output is English by default; add `--lang zh` for Simplified Chinese.
- `--issuer` and `--api-base` point the tool at another server (the mock).
