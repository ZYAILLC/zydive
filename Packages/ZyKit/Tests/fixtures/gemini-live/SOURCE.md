# Gemini Live samples

Server messages of the Gemini Live API (`BidiGenerateContent` over a
WebSocket), one JSON object per line, written by hand from the API reference
and guides (checked 2026-12-18): `setupComplete`, `serverContent` with input
and output transcriptions, `modelTurn` audio (24 kHz PCM16 tones generated
for the samples, one tiny all-zero leading chunk, one thought part),
`interrupted`, `turnComplete` with `interactionStatus`, `usageMetadata` by
modality, `toolCall`, `toolCallCancellation`, `sessionResumptionUpdate` and
`goAway`.

They are synthesized, not recorded: no API key was available, so the adapter
has not been tested against the real service.
