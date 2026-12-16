# Billing API response fixtures

Redacted sample responses for the provider billing/usage calls that the
`Oauth::*Provider` adapters consume. One file per provider per call.

**Provenance — read before trusting these.** These fixtures were **reconstructed
from the adapter code** (the exact fields each `fetch_usage` / `fetch_costs` /
`fetch_api_key_owners` parses), not captured from a live payload against our own
accounts. Each file records this in its `_fixture.derived_from` header. They are
accurate to what the code reads and to the shape asserted by the existing specs,
but they do **not** discharge the AIX-720 research question of whether the real
vendor payloads match those assumptions — that still needs a live capture under
admin credentials. Treat the `shape_notes` as "what the code assumes", not "what
the vendor confirmed".

## Header format

JSON has no comments, so the per-file header the ticket asks for lives under the
top-level `_fixture` key: `provider`, `call`, `request`, `credential_type`,
`derived_from`, `redaction`, and `shape_notes`. The actual payload is the sibling
of `_fixture` (`data` / `has_more` / `next_page` / etc.) — load that and ignore
`_fixture` when feeding a spec stub.

## Redaction rules applied

- Emails → `person-N@example.com`, format preserved.
- Key ids / hashes → stable fake ids of the same prefix and length.
- Monetary amounts are representative figures, never real invoice totals; units
  kept exactly as the API returns them (OpenAI `costs` = dollars).
- Field names, nulls, empty objects/arrays and nesting kept as the adapter expects.

## Files

| File | Adapter method | Grain |
| --- | --- | --- |
| `anthropic_usage_report.json` | `AnthropicProvider#fetch_usage` | model × workspace_id × api_key_id × day (api_key_id null → pooled) |
| `anthropic_api_keys.json` | `AnthropicProvider#fetch_api_key_owners` | api_key_id → created_by (owner email join, AIX-828) |
| `anthropic_users.json` | `AnthropicProvider#fetch_user_emails` | member id → email (also seat-count fallback) |
| `openai_usage_completions.json` | `OpenaiProvider#fetch_usage` | model × user_id × project_id × day |
| `openai_costs.json` | `OpenaiProvider#fetch_costs` | line_item × user_id × project_id × day (USD) |
