# Responses sample streams

Event streams in the OpenAI Responses format (`POST /v1/responses` with
`stream: true`), used by the Responses planner tests. They were written by
hand from the event shapes in the vendor's API reference (event names,
`sequence_number`, `response`, `usage`, `incomplete_details`, `error`); no
live server was called and no key was used, so ids and timings are made
up. Replace a file with a captured stream when one is available; the tests
only depend on the event types and the text in them.

| File | What it shows |
|---|---|
| `completed.sse` | Text in seven deltas (Chinese and an emoji included), then `response.completed` with usage |
| `crlf-keepalive.sse` | CRLF line ends, a comment line, reasoning events, and a completion event whose JSON spans two `data:` lines |
| `truncated.sse` | Text, then the stream ends without a completion event |
| `incomplete.sse` | `response.incomplete` (reason `max_output_tokens`) |
| `server-error.sse` | `response.failed` (`server_error`) before any text |
| `usage-limit-midstream.sse` | Text, then `response.failed` with the ChatGPT plan's usage-limit code |
| `error-rate-limit.sse` | An `error` event (`rate_limit_exceeded`) |
| `refusal.sse` | `response.refusal.done` |
