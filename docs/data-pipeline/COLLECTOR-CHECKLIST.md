# COLLECTOR-CHECKLIST.md: adding a new source

> One page for the collectors stream. To add a source (a new tool, provider sync or webhook), produce the fields below and follow the checklist. The authoritative definitions are in [`EVENT-CONTRACT.md`](./EVENT-CONTRACT.md) and [`event.v2.schema.json`](../../packages/api/schemas/event.v2.schema.json).

## Produce these fields

### Required on every event

| Field | Note |
|---|---|
| `occurred_at` | event time (RFC 3339) |
| `organization_id` | owning org |
| `tool_name` | must be an existing enum value; propose an addition if yours is new |
| `event_type` | must be an existing enum value; propose an addition if yours is new |
| `tokens_in`, `tokens_out`, `tokens_total` | `tokens_in` is base (uncached) |
| `cache_read_tokens`, `cache_write_tokens` | default 0 if not applicable |

### Recommended when available

| Field | Note |
|---|---|
| `prompt_id` | the canonical dedup key; supply it if your source can, so cross-channel dedup is deterministic |
| `user_id` | leave absent for shared or service keys |
| `project_id`, `repository_id` | context association |
| `model` | normalized model id |
| `duration_ms` | wall-clock duration |
| `cost_usd` | a weight only; mark `cost_source: client` |
| `metadata.session_id` | enables conversation-level aggregation |

## The server stamps these; do not send them

- `id` (row identity), `created_at` (ingest time).
- `ingest_channel` (server derives it from the ingest route).
- `principal_resolution`, `aggregation_level` (server resolves).
- `schema_version` is set to the contract version you build against.

## Never send content

Prompt text, assistant/response text, system prompts, raw message arrays, file contents, absolute paths, raw API bodies, tokens, secrets. Content capture is a separate opt-in path (`event_texts`), never part of the event.

## OTLP sources

- Emit `aixle.*` attributes for anything the semantic conventions do not cover; reuse `gen_ai.*` where they do.
- `tokens_in = gen_ai.usage.input_tokens - cache_read_tokens`. The OTLP spec folds cache reads into input; the canonical `tokens_in` is base only. This applies to the `gen_ai.*` dialect only; vendor dialects whose `input_tokens` is already base (Claude Code, which forwards Anthropic `usage.input_tokens`) map directly.
- Do not emit a cache-write TTL split; send a single `cache_write_tokens`.

## Checklist

1. Map every source field to a canonical field. Record what you drop and why.
2. Reuse existing `tool_name` and `event_type` values. If none fit, propose an enum addition through the single-source-of-truth change, not an ad-hoc string.
3. Validate a sample payload against `event.v2.schema.json` (`ruby packages/api/schemas/validate_samples.rb` for the pattern).
4. Confirm no forbidden content leaves the host.
5. Supply `prompt_id` if the source has a per-request id, so dedup is deterministic.
6. Add your mapping table to `EVENT-CONTRACT.md` section 7 in the same change.
