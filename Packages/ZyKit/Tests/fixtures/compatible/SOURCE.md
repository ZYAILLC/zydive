# Chat completions sample streams

Event streams and error bodies in the OpenAI-compatible chat completions
format (`POST /chat/completions` with `stream: true`), used by the chat
completions planner tests. They were written by hand from the chunk and
error shapes in the vendors' API references (OpenAI, OpenRouter, DeepSeek,
Kimi, Qwen, Zhipu, Ollama); no live server was called and no key was used,
so ids, model names and timings are made up. Replace a file with a captured
stream when one is available; the tests only depend on the chunk fields and
the text in them.

| File | What it shows |
|---|---|
| `completed.sse` | A role chunk, text in seven deltas (Chinese and an emoji included), `finish_reason: stop`, a usage chunk with no choices, then `[DONE]` |
| `crlf-reasoning.sse` | CRLF line ends, router keep-alive comments, `reasoning_content` deltas, content as a list of text parts, and a final chunk whose JSON spans two `data:` lines with DeepSeek-style cache counts |
| `usage-in-choice.sse` | Usage repeated in every chunk and inside the choice, plus a chunk for another choice index |
| `truncated.sse` | Text, then the stream ends inside an event (no blank line after it) without `[DONE]` |
| `stop-without-done.sse` | `finish_reason: stop`, then the stream ends without `[DONE]` |
| `length.sse` | `finish_reason: length` |
| `midstream-error.sse` | Text, then a router error chunk (numeric code 502, `finish_reason: error`) |
| `error-before-text.sse` | A router error chunk (numeric code 429) before any text |
| `content-filter.sse` | `finish_reason: sensitive` |
| `refusal.sse` | `delta.refusal` |
| `error-400-param.json` | A 400 naming the refused field in `param` |
| `error-400-nested-param.json` | A 400 whose `param` is a nested path (`stream_options.include_usage`) |
| `error-400-message.json` | A 400 naming the field only in its message, with a numeric code |
| `error-400-dashscope.json` | A 400 naming a nested field (`thinking.type`) only in its message |
| `error-400-unrelated.json` | A 400 about the messages, naming no optional field |
| `error-401.json` | A rejected key |
| `error-402-balance.json` | No balance left |
