# Data-pipeline fixtures

Captured payloads that ingest builders are written and tested against.

**The files themselves live next to the specs**, not here:

| Producer | Fixture | Documented in |
|---|---|---|
| Codex CLI | `packages/api/spec/fixtures/otel/codex-otlp-logs.json` | [`../DATA-CODEX.md`](../DATA-CODEX.md) |
| Gemini CLI | `packages/api/spec/fixtures/otel/gemini-cli-otlp-logs.json` — a real live capture, merged with 3 synthetic records (`tool_call`, `chat_compression`, `end_session`) the short capture session never triggered | [`../DATA-GEMINI-CLI.md`](../DATA-GEMINI-CLI.md) |

The API container and the CI test image mount `packages/api` only — a fixture under `docs/` is
invisible to RSpec. Keeping one copy next to the specs that read it beats keeping two copies in
sync, so this directory holds the index and the prose lives in the `DATA-*.md` documents.
