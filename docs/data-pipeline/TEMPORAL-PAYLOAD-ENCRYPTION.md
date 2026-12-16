# Temporal payload encryption

Card FLOW-fix, step 2 of "Prompt and secret text outside its stores" (PRD v1.5, Security fixes). Step 1 (Rails logs and Rollbar) is PR #909.

## What and why

Temporal keeps every workflow input, activity input and activity result in its history (its database and the Temporal UI). The ingestion workflows (`IngestionSanitizationWorkflow`, `BatchIngestionSanitizationWorkflow`, `ExistingEventSanitizationWorkflow`) pass the raw event, prompt included, through about six activities, so the text before sanitization sat in the history in the clear, about six times per event.

`Temporal::PayloadEncryptionCodec` encrypts every payload before it leaves the process, on both sides:

- `packages/api/app/services/temporal/client.rb` (Rails starts the workflows);
- `temporal/workers/ingestion_worker.rb` (the worker runs them).

Each payload is compressed (zlib, fast) and sealed with AES-256-GCM (fresh IV, auth tag). Failure messages and stack traces of activities are moved into an encoded payload too (`FailureConverter encode_common_attributes`), since an error message can quote data.

The codec file exists twice, byte for byte (`packages/api/lib/temporal/` and `temporal/lib/temporal/`), because each image only ships its own directory. `spec/lib/temporal/payload_encryption_codec_spec.rb` fails when the two copies differ.

## Configuration

| Env | API | Worker | Meaning |
| --- | --- | --- | --- |
| `RAW_EVENT_ENCRYPTION_KEY` | required | required | Already used by RawEventStore. The codec derives its own key from it (`SHA-256("temporal-payload-v1:" + key)`), so the two uses never share a key. **Must be identical on the API and the worker.** |
| `TEMPORAL_PAYLOAD_ENCRYPTION` | optional | optional | `true` / `false` overrides the code default (`DEFAULT_ENABLED`) for encrypting new payloads. Decoding always works. |

## Rollout and rollback

Two releases, driven by code (no ECS change needed):

1. **This release: `DEFAULT_ENABLED = false`.** Every process gets the codec and can decrypt; nothing is encrypted yet. The deploy window and the key setup cannot hurt: there is nothing encrypted to read.
2. **Next release: `DEFAULT_ENABLED = true`** (a one-line PR, released only after step 1 is deployed everywhere). Encryption starts once the API, Sidekiq and the worker all run step 1. Check right after: an `/otel` event reaches Events and its workflow completes in Temporal (proves the keys match on all three).

Why two steps: a workflow of `/otel` or batch `/ingest` creates its event itself and times out after 5 minutes. If a worker cannot decrypt its input (an old worker during a deploy, or a key that differs between the API and the worker), the event is never written.

Rollback after step 2: revert the one-line PR, or set `TEMPORAL_PAYLOAD_ENCRYPTION=false` on the api, sidekiq and temporal-worker tasks. Do not revert the codec itself while encrypted workflows may be in flight: decoding keeps them readable.

## Cost

Measured on the API image (OpenSSL 3.5, AES-NI):

| Payload | encrypt | decrypt | compress | compressed size |
| --- | --- | --- | --- | --- |
| 1 KB | 2 µs | 1 µs | 6 µs | 34% |
| 10 KB | 5 µs | 3 µs | 22 µs | 27% |
| 100 KB | 25 µs | 15 µs | 240 µs | 26% |

About 12 encode / decode operations per event come to about 0.1 ms of CPU for a 10 KB prompt (0.4 ms with compression), which is negligible next to a workflow's network and database time. History size drops to about a quarter of its plain size because of the compression.

## Consequences

- The Temporal UI shows encrypted payloads. A codec server for the UI is a possible follow-up.
- What still grows with volume is the history itself: about six compressed copies of each prompt. If Temporal's database becomes the bottleneck, the next step is a claim-check, where activities pass RawEventStore keys instead of text.
