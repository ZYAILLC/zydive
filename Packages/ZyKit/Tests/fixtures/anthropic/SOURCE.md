# Anthropic Messages samples

Event streams in the Anthropic Messages format (`POST /v1/messages` with
`stream: true`) and model-list pages (`GET /v1/models`), used by the
Anthropic planner and model-list tests. They were written by hand from the
event and field shapes in the vendor's API reference (`message_start`,
`content_block_start`, `content_block_delta` with `text_delta`,
`thinking_delta` and `signature_delta`, `message_delta` with `stop_reason`
and `usage`, `message_stop`, `ping`, `error`, the refusal fallback's
`fallback` block, and the models endpoint's `data`, `has_more`, `last_id`
and `capabilities`). No live server was called and no key was used, so ids,
signatures and counts are made up. Replace a file with a captured stream
when one is available; the tests only depend on the event types and the
text in them.

| File | What it shows |
|---|---|
| `completed.sse` | Usage with cache reads, a `ping`, an empty thinking block with a signature, text in six deltas (Chinese and an emoji included), `end_turn`, `message_stop` |
| `crlf-multiline.sse` | CRLF line ends, a comment line, and a `message_delta` whose JSON spans two `data:` lines |
| `interrupted.sse` | Text, then the stream ends without `message_delta` or `message_stop` |
| `overloaded.sse` | An `error` event (`overloaded_error`) before any text |
| `error-midstream.sse` | Text, then an `error` event (`api_error`) |
| `refusal.sse` | Text, then `stop_reason: "refusal"` with `stop_details` |
| `max-tokens.sse` | Text, then `stop_reason: "max_tokens"` |
| `fallback.sse` | A `fallback` block (the requested model declined before any output), then the fallback model's text |
| `models-page1.json` | First page of the model list (`has_more: true`) |
| `models-page2.json` | Last page: a model without `effort`, a model that sees no images |
