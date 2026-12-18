# Parity fixtures

The files in this folder (except `l10n/`, `update/` and `accepted.json`) are test data
derived from Freefall (MIT, see NOTICE): the differential test data that
Freefall generated from its Python reference for its Rust port. ZyDive's
command parser and safety rules must give the same answers.

They are written by `scripts/fixtures.py --freefall <Freefall source>` from
Freefall 0.2.0 (source tree of 2026-12-17). Inputs, by SHA-256:

| File | SHA-256 |
|---|---|
| `clients/brain/lines/tests/fixtures/lines_cases.json` | `cb63a29dcad04b073b0054491d6b104c8bf926006dae6aa959e6bfc527399477` |
| `clients/brain/gate/tests/fixtures/gate_cases.json` | `d55ba1f9837940931cb5bf96f8b1cb197688409819d96c696a407ec5248bca30` |
| `clients/brain/gate/tests/fixtures/backtracking.json` | `0a1ba2ccb99a46e14a91404f11fcb9dbf075f8fd3a5aa56a5b3fc225ea67618b` |
| `clients/brain/gate/tests/pending_rust.json` | `c43ee01ac2009145e4fd499468046fed8199c390eba0366a27bc1880460ebae5` |

The data was recorded with Python 3.13 (Unicode 15.1.0).

## lines.json

Everything in `lines_cases.json` that applies to macOS:

- `lines`: 20223 of 20313 parse cases. Freefall also parsed some lines
  with Windows key names (`k` true). The only key name Windows reads
  differently is `delete` (forward delete there), so 818 such lines
  whose text cannot spell `delete` are kept as Mac cases (the flag is
  removed); the 90 whose text contains `delete` are dropped.
- `sessions`: 332 of 332 streamed sessions (18 parsed
  with Windows key names never spell `delete` and are kept as Mac cases;
  0 dropped).
- `keys`: all 1706 key names and combos with the Mac answer only (the
  Windows column, which differs in 34 cases, is dropped).
- `tables`, `single_keys`, `texts`, `domain`, `categories`, `sweeps`, `act`:
  unchanged.

## gate.json

- `cases`: the 4183 rule cases with `p == "macos"` (of 11781; the
  Windows and Linux cases are dropped).
- `texts` (29105), `probes` (445), `fuzz` (8000): every text, with
  only bit 0 of the deny flags (the Unix deny pattern on the normalized
  text); bit 1, the Windows shell pattern, is cleared.
- `sweeps`: the 33 sweeps that are not Windows-only (of 49).
- `reported.names`: the Mac answer only; `reported.chars` and
  `reported.pad` (Mac readings) unchanged.
- `domain`, `fold`, `classes`: unchanged.
- `pending`: the 48 macOS rule entries of `pending_rust.json` (of
  50): cases where the Python rules were made stricter than Freefall's
  Rust port; ZyDive must answer them as Python does.

## backtracking.json

`backtracking.json`, unchanged.

## accepted.json

Cases where ZyDive deliberately answers differently, each with its reason.
Only differences in the stricter direction are allowed.

## update/latest.json

A signed update manifest written by `scripts/release/update_manifest.py`
with RFC 8032's published test key 2 (never a release key). Ed25519
signatures are deterministic, so `scripts/tests/test_update_manifest.py`
checks that the tool still writes exactly this file, and the Swift tests
check that CryptoKit accepts it.
