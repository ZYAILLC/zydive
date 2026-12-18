# Gemini sample streams and error bodies

Event streams in the Gemini `streamGenerateContent?alt=sse` format (one
`GenerateContentResponse` per `data:` event) and error bodies of the Gemini
API, used by the Gemini planner tests. They were written by hand from the
shapes in the vendor's API reference and error guide (`candidates`,
`content.parts`, `thought`, `thoughtSignature`, `finishReason`,
`promptFeedback.blockReason`, `usageMetadata`, `error.status`, `details`
with `ErrorInfo`, `QuotaFailure`, `RetryInfo` and `BadRequest`); no live
server was called and no key was used, so ids, counts and messages are made
up. Replace a file with a captured one when available; the tests depend on
the field names, the finish reasons, the error statuses and the text.

| File | What it shows |
|---|---|
| `completed.sse` | CRLF events; text in five pieces (Chinese and an emoji included), usage in every event, `STOP` on the last with thinking and cached tokens |
| `lf-thoughts.sse` | LF events; a thought-summary part (skipped), a part with a thought signature, a comment line, and a `STOP` event whose JSON spans two `data:` lines |
| `truncated.sse` | Text, then the stream ends without a finish reason |
| `max-tokens.sse` | Text, then `MAX_TOKENS` on an event that still carries text |
| `safety.sse` | `SAFETY` with no text |
| `prompt-blocked.sse` | `promptFeedback.blockReason` `PROHIBITED_CONTENT`, no candidates |
| `error-midstream.sse` | Text, then an `error` event (`UNAVAILABLE`) |
| `error-first.sse` | An `error` event (`INTERNAL`) before any text |
| `malformed.sse` | `MALFORMED_RESPONSE` with no text |
| `errors/api-key-invalid.json` | 400 `INVALID_ARGUMENT` with `ErrorInfo` reason `API_KEY_INVALID` |
| `errors/location.json` | 400 `FAILED_PRECONDITION`: free tier not offered in the country |
| `errors/rate-limit-minute.json` | 429 `RESOURCE_EXHAUSTED`, per-minute quota id, `RetryInfo` 3 s |
| `errors/rate-limit-day.json` | 429 `RESOURCE_EXHAUSTED`, per-day quota id |
| `errors/prepay-depleted.json` | 402 `RESOURCE_EXHAUSTED`: prepaid credits spent |
| `errors/model-not-found.json` | 404 `NOT_FOUND` for a model name |
| `errors/permission-denied.json` | 403 `PERMISSION_DENIED` |
| `errors/overloaded.json` | 503 `UNAVAILABLE` |
| `errors/thinking-level.json` | 400 `INVALID_ARGUMENT` naming the thinking level |
| `errors/bad-field.json` | 400 `INVALID_ARGUMENT` with a `BadRequest` field violation |
