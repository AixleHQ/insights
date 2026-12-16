# DATA-CODEX — Codex CLI OTLP attribute catalogue

Companion to [`DATA-CLAUDE.md`](./DATA-CLAUDE.md) and [`DATA-CURSOR.md`](./DATA-CURSOR.md).
Ticket: AIX-774. Builder: `packages/api/app/services/otel_events/codex_event_builder.rb`.

> **Everything below is observed, not documented.** Upstream's `docs/config.md` disagrees with
> the wire format in several places, and Codex's event vocabulary moves fast. When this document
> and upstream docs conflict, re-capture before trusting either.

## 1. How the capture was taken

Codex CLI `0.154.0`, macOS arm64, 2026-09-15.

1. Installed into a scratch directory (not globally).
2. Ran under an isolated `CODEX_HOME` that symlinks the real `auth.json`, so the developer's own
   `~/.codex/config.toml` was never modified.
3. Pointed `[otel]` at a local HTTP sink that dumped every request body verbatim.
4. Two `codex exec` sessions: one plain prompt, one that invokes a tool (to reach
   `codex.tool_decision` / `codex.tool_result`).

Result, merged to one record per `event.name` and scrubbed of the capturing developer's email,
account id, hostname and absolute paths:
[`packages/api/spec/fixtures/otel/codex-otlp-logs.json`](../../packages/api/spec/fixtures/otel/codex-otlp-logs.json).

## 2. Client configuration

```toml
# ~/.codex/config.toml
[otel]
environment = "production"
exporter = { otlp-http = { endpoint = "https://<api-host>/api/v1/otel/logs", protocol = "json", headers = { Authorization = "Bearer <token>", "X-Aixle-Insights-Project-Id" = "<project-uuid>" } } }
log_user_prompt = false
```

Three things the upstream docs get wrong or leave out:

- `exporter` is an **inline table**, not the bare string `"otlp-http"` with sibling keys.
- **The endpoint is used verbatim.** Codex POSTs to exactly the URL given — it does not append
  `/v1/logs`. A base-URL-shaped endpoint silently posts to the wrong path.
- `protocol = "json"` is required to reach `OtelController` directly; it parses JSON only.
  `otlp-grpc` and `protocol = "binary"` must go through `docker/otel-collector`, which re-encodes
  and forwards both headers.

`log_user_prompt` defaults to `false`. When enabled, the full prompt rides on
`codex.user_prompt` as the `prompt` attribute.

## 3. Envelope

| Where | Key | Observed value |
|---|---|---|
| resource | `service.name` | `codex_exec` (the `codex exec` entry point; the binary also ships `codex_tui` and `codex_mcp`) |
| resource | `service.version` | `0.154.0` |
| resource | `env` | whatever `[otel] environment` is set to |
| resource | `host.name` | the machine hostname |
| resource | `telemetry.sdk.{name,version,language}` | `opentelemetry` / `0.31.0` / `rust` |
| scope | `name` | `codex_otel.log_only` |
| record | `timeUnixNano` | **always `"0"`** |
| record | `observedTimeUnixNano` | real nanosecond timestamp |
| record | `severityNumber` / `severityText` | `9` / `INFO` |

Codex sets **no `project_id` resource attribute**, so project attribution must use the
`X-Aixle-Insights-Project-Id` header.

> **`timeUnixNano` is zero on every record.** The real event time is the `event.timestamp`
> attribute (ISO-8601 string). `CodexEventBuilder#codex_timestamp` reads `event.timestamp` first,
> then `observedTimeUnixNano`, then `timeUnixNano`, then `Time.current`. Using the shared
> `otel_timestamp` helper alone would stamp every Codex event with ingest time.

OTLP/JSON encodes int64 as a string, and Codex is inconsistent about which encoding it picks per
attribute — `input_token_count` arrives as `stringValue`, `cached_token_count` as `intValue`.
`EventBuilder.flat_record_attributes` normalises both.

## 4. Events

Ten `event.name` values observed. The ticket documented six; `startup_phase`, `turn_ttft`,
`websocket_connect` and `websocket_request` were not documented anywhere.

| `event.name` | Carries | → `event_type` |
|---|---|---|
| `codex.conversation_starts` | session config: `approval_policy`, `sandbox_policy`, `mcp_servers`, `reasoning_effort`, `provider_name`, `auth_mode` | `other` |
| `codex.user_prompt` | `prompt` (opt-in), `prompt_length` | `user_prompt`; a prompt Codex writes itself (the TUI's thread title turn, "Generate a concise, single-line task title…", `codex-rs/tui/src/app/thread_title.rs`) is `other` with `metadata.codex_internal_prompt = thread_title` and is not scanned (FLOW-358) |
| `codex.sse_event` | **all token counts**, gated on `event.kind = response.completed`; `ttft_ms` | `api_request` |
| `codex.turn_ttft` | `duration_ms` | `turn_ttft` (AIX-774 follow-up) — redundant with `codex.sse_event`'s own `ttft_ms`, kept as its own type because it is its own log record |
| `codex.tool_decision` | `tool_name`, `tool_namespace`, `call_id`, `decision`, `source` | `tool_decision` |
| `codex.tool_result` | `call_id`, `duration_ms`, `arguments`, `output`, `agent_name`, `mcp_server` | `tool_use` |
| `codex.startup_phase` | `startup.phase`, `duration_ms` | `startup_phase` (AIX-774 follow-up) |
| `codex.api_request` | `endpoint`, `http.response.status_code`, `attempt`, `duration_ms`, `success` | `api_error` on `success = false`, else `transport` |
| `codex.websocket_connect` | `endpoint`, `duration_ms`, `success`, `auth.*` | same rule |
| `codex.websocket_request` | `duration_ms`, `success`, `auth.connection_reused` | same rule |

`codex.api_request` is **not** the model call — it is a bare HTTP event (observed with
`endpoint = /models`) carrying no `conversation.id`, no `model` and no user attributes. The
token-bearing event is `codex.sse_event`.

`codex.api_request`, `codex.websocket_connect` and `codex.websocket_request` share a dedicated
`event_type: "transport"` (added AIX-774 follow-up) — they are connection-level (endpoint,
duration, success), not an application action, and lumping them under `other` alongside genuinely
unmapped events made them impossible to filter out of the Events view. `codex.startup_phase` and
`codex.turn_ttft` each got their own `event_type` too (AIX-774 follow-up, matching the
one-type-per-`event.name` convention `compaction`/`retention_sweep`/`skill_activated` already use
elsewhere in the enum) rather than joining `transport` — they are not connection-level:
`startup_phase` is internal CLI prewarm timing (multiple phases per session start), `turn_ttft` a
single latency metric on an already-recorded turn.

**No `assistant_response` mapping exists for Codex — confirmed against upstream source, not just
the live capture.** [PR #2103](https://github.com/openai/codex/pull/2103), which added this OTel
schema to `openai/codex`, introduces exactly five events (`codex.api_request`, `codex.sse_event`,
`codex.user_prompt`, `codex.tool_decision`, `codex.tool_result`) and none of them carries response
content — `codex.sse_event` is token counts and timing only; the only text-bearing field in the
whole schema is `codex.user_prompt`'s `prompt` (the user's input, redacted unless
`log_user_prompt` is set). Re-checked directly against the crate's current source on `main`
(commit `50d77959`, 2026-09-16) — `codex-rs/otel/src/events/{session_telemetry,mod,shared}.rs` and
`codex-rs/otel/src/tool_result.rs` — grepping every event-building function for a
`response`/`content`/`text`/`assistant`/`message` field turns up nothing; `ToolResultEvent.output`
is the invoked tool's stdout, not the model's reply. There is no "assistant replied" signal
anywhere in the schema, upstream or in our own capture — not a builder omission, nothing to map.

**Version drift, noted for a future pass, not acted on here:** `main` now defines five more event
names than the ten in our captured fixture — `codex.turn_cost`, `codex.plugin_install_elicitation_sent`,
`codex.plugin_install_suggestion`, `codex.auth_recovery`, `codex.sandbox_outcome`. Our fixture is
CLI `0.154.0`; these evidently shipped after it. `codex.turn_cost` is the one worth a follow-up
capture — it carries `usage.estimated_usd` directly (plus `turn.interrupted`, `speed`,
`reasoning_effort`), which would let `CodexEventBuilder` stop leaving `cost_usd` to
`ModelPricingService`'s estimate the same way `claude_code.api_request` already reports a real
`cost_usd`.

Common attributes on most events: `conversation.id`, `app.version`, `auth_mode`, `originator`,
`user.account_id`, `user.email`, `terminal.type`, `model`, `slug`, `event.timestamp`.

## 5. Token mapping

All on `codex.sse_event` where `event.kind = response.completed`.

| Codex attribute | Destination |
|---|---|
| `input_token_count` | `tokens_in` |
| `output_token_count` | `tokens_out` |
| `cached_token_count` | `cache_read_tokens` |
| `cache_write_token_count` | `cache_write_tokens` |
| `reasoning_token_count` | `metadata` — no column yet, AIX-754 owns that decision |
| `tool_token_count` | `metadata` |
| `ttft_ms` | `metadata` |

**Cached tokens are counted inside `input_token_count`** (OpenAI's convention), but the pipeline
prices `tokens_in` and `cache_read_tokens` additively. The builder therefore emits
`base_input_tokens = input_token_count - cached_token_count`, the existing contract
`ToolEvents::Upsert#normalize_cache_inflated_tokens!` reads to deflate `tokens_in` back to the
uncached remainder. Without it, the cached prefix is billed twice.

`cost_usd` is **not** set by the builder — Codex reports no cost attribute, and
`Upsert#enrich_cost!` already prices from tokens via `ModelPricingService`.

## 6. Privacy

Rejected outright (`CodexEventBuilder::REJECTED_ATTRIBUTE_KEYS`):

| Key | Why |
|---|---|
| `user.email` | present on nearly every event |
| `arguments` | the full tool call — observed carrying a shell command **and absolute workdir paths** |
| `output` | full command output, including file listings |
| `agent_name`, `mcp_server`, `mcp_server_origin` | internal topology |
| `ingest_channel`, `project_id` | server-stamped; a client value must never win |

`prompt` is renamed to `prompt_text` by the base class, leaving the org-level prompt-capture
decision downstream where it already lives. `prompt_length` is kept — it is a count, not content.

The Codex attribute literally named `tool_name` (the tool that ran, e.g. `exec_command`) is
renamed to `codex_tool_name` in metadata so it cannot be misread as our `tool_name` enum.

## 7. Join keys

- `conversation.id` — the Codex session; present on every event except `codex.api_request`.
- `call_id` — links a `codex.tool_decision` to its `codex.tool_result`.

Both are kept in metadata. There is no package channel for Codex, so `PackageOtlpDedupJob` does
not apply; `ingest_channel: "otlp"` is stamped so AIX-771 can pick it up later.

## 8. Detection

Codex registers `OTEL_SERVICE_NAMES = codex, codex_exec, codex_tui, codex_mcp` and
`OTEL_EVENT_NAME_PREFIXES = codex.` — steps 2a and 2b of the AIX-773 dispatch order
([`DATA-CURRENT.md` §16](./DATA-CURRENT.md#16-otlp-ingest--builder-dispatch-order)). The prefix
matters: it catches event names Codex adds after this was written, and it is the only signal when
a collector strips resource attributes.

Codex deliberately registers **no** `OTEL_PROVIDER_NAMES`. It reports `provider_name = OpenAI` —
the model vendor, not itself — and claiming that value would hijack every OpenAI-backed producer.
Same trap Claude Code avoids with `anthropic`.

## 9. Open questions

- **`codex_tui` / `codex_mcp` are unverified.** Both strings exist in the binary but only
  `codex_exec` was observed on the wire. Registered pre-emptively; confirm with a TUI capture.
- **Model slug pricing.** The capture ran `gpt-5.6-sol`, which substring-matches the `gpt-5` rate
  ($1.25/$10.00 per Mtok). If OpenAI prices the `-sol` tier differently, add an explicit
  `MODEL_PRICING` entry ahead of the `gpt-5` pattern.
- **Codex metrics** are out of scope here and follow AIX-760's storage decision.
- **`codex.turn_cost`** (upstream `main`, not yet in a released CLI we've captured) reports a real
  `usage.estimated_usd` — worth a follow-up capture once it ships, to stop estimating Codex cost
  client-side.

## 10. Sources

- [PR #2103](https://github.com/openai/codex/pull/2103) — introduced this OTel event schema to
  `openai/codex`.
- [`codex-rs/otel/src/events/session_telemetry.rs`](https://github.com/openai/codex/blob/main/codex-rs/otel/src/events/session_telemetry.rs) —
  every `event.name` this document maps, as string literals in the emitting crate.
- [`codex-rs/otel/src/tool_result.rs`](https://github.com/openai/codex/blob/main/codex-rs/otel/src/tool_result.rs) —
  `ToolResultEvent`, confirms `output` is the invoked tool's stdout, not model response text.
- [DeepWiki: openai/codex — Observability and Telemetry](https://deepwiki.com/openai/codex/9.4-observability-and-telemetry) —
  secondary, used only to locate the primary source files above.
