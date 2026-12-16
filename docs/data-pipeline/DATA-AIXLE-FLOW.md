# Aixle Flow partner ingest

What Aixle Flow sends to Insights, where it lands in `tool_events`, and how it is deduplicated and attributed. Epic FLOW-134, card FLOW-136. The wire contract (limits, status codes, agent types) is **not repeated here**: see [`docs/integrations/aixle-flow-partner-contract.md`](../integrations/aixle-flow-partner-contract.md) and the `POST /partner/v1/aixle_flow/logs` entry in `packages/api/swagger/v1/swagger.yaml`.

## Path

```
Flow -> POST /partner/v1/aixle_flow/logs            (Bearer connection secret, gzip OTLP/HTTP JSON, one ResourceLogs)
     -> Partner::V1::AixleFlowLogsController        (auth, 60 req/min per connection, size caps, shape checks, monthly quota)
     -> AixleFlow::LogsIngest                       (resource checks, attribution once per chunk)
        -> AixleFlow::RecordMapper                  (Flow-made `aixle_flow.llm_call` records)
        -> AixleFlow::RawRecordMapper               (the agents' own records: OtelEvents builders + ContentFilter)
        -> AixleFlow::ProxyRecordMapper             (Flow's proxy entries, aixle-flow-proxy: Grok replies, FLOW-358)
        -> AixleFlow::TranscriptRecordMapper        (Flow's transcripts, aixle-flow-transcript: Antigravity, Kiro, FLOW-358)
        -> ToolEvents::BatchConnectorUpsert         (idempotent bulk upsert per format, dedup namespace `aixle_flow`)
     -> tool_events (ingest_channel = partner)

Flow -> POST /partner/v1/aixle_flow/traces -> Partner::V1::AixleFlowTelemetryController#traces
        (same auth, limit, caps and resource checks; raw copy; at most 1,000 spans)
     -> AixleFlow::TracesIngest -> AixleFlow::SpanMapper (Copilot CLI `chat` spans, FLOW-358)
        -> ToolEvents::BatchConnectorUpsert

Flow -> POST /partner/v1/aixle_flow/metrics -> Partner::V1::AixleFlowTelemetryController (200 {}, nothing stored)
```

`ToolEvents::Upsert` and `IngestionSanitizationWorkflow` are not used on this path: the rows are written here. Records that carried prompt or reply text are then scanned by `ExistingEventSanitizationWorkflow` (see "Prompts and risk"). The raw chunk is also written to `RawEventStore` (`source: aixle_flow`) after `AixleFlow::ContentFilter.scrub_logs_request` removed record bodies, content attributes of records and scopes, and every resource attribute but Flow's (`aixle_flow.*`, `service.name`, `service.version`, `user.email`, `insights.project.id`, `vcs.repository.url.full`); a storage failure never fails the request.

## Raw agent OTLP (FLOW-fix)

Since AixleHQ/flow#728 Flow relays the agents' own OTLP instead of Flow-made records. Both formats can share a chunk; `LogsIngest.llm_call_record?` routes each record.

- **Parser.** `RawRecordMapper.parser_resource` puts the agent's own `service.name` back (`aixle_flow.agent.service.name`, else derived from `aixle_flow.agent.type`: `claude_code` -> `claude-code`, `codex` -> `codex`, `gemini_cli` -> `gemini-cli`, `kiro_cli` -> `kiro`, `cursor_cli` -> `cursor`, `grok` -> `grok-cli`, `antigravity_cli` -> `antigravity-cli`), and `OtelEvents::EventBuilder.for` picks the builder as on `/otel/logs`. The builder must be the one `RawRecordMapper::AGENT_BUILDERS` names for the agent type; otherwise the record is skipped (logged as `event=raw_records_skipped` with its reasons, not stored), because an unknown format keeps arbitrary attributes. Since FLOW-358 Grok (`OtelEvents::GrokEventBuilder`), Antigravity hooks (`OtelEvents::AntigravityEventBuilder`) and Kiro hooks (`OtelEvents::KiroHookEventBuilder`, service `kiro-cli`; `kiro_cli` may use it or `KiroEventBuilder`), event JSON in the record body, are parsed; an `api_request` row whose record also carries the reply (Gemini CLI) gives the reply its own `assistant_response` row (`RawRecordMapper#split_reply`, `<record id>:response`, no usage, the scan goes with it); Copilot CLI has no logs and unknown agent types are skipped. `RawRecordMapper::Skipped#reason`: `unsupported_runtime` / `unsupported_format` are counted on the connection (`OrganizationConnector#record_skipped!`, shown to the owner as `skipped`); `no_usage` and the session-record reasons are by design and only logged.
- **Activity-only runtimes** (`RawRecordMapper::ACTIVITY_ONLY_AGENTS`, today `grok`): on this path their own records carry no usage or cost, and their `api_request` becomes `other` (skipped), because the call's usage comes from another record of the same call (Grok: the proxy reply). On direct `/otel` the same builder keeps the usage.
- **Row.** Builder columns, with Flow's overrides: `tool_name` from `RecordMapper.tool_name_for(agent_type)`, attribution from `AixleFlow::Attribution` (resource only), `occurred_at` as a `Time` within 5 minutes ahead / 90 days back, `prompt_id` from `prompt.id`. Every row has the same keys (`RawRecordMapper::ROW_KEYS`), because the bulk insert takes its column list from the first row.
- **Tokens and cost.** NULL stays NULL. A builder's uncached base (`base_input_tokens`) wins over an inflated input count, as in `ToolEvents::Upsert`. A reported cost > 0 is kept (`client`, basis `reported`, Kiro `credits`); a row with tokens and a model and no cost is priced with `ModelPricingService` (`server_estimated`, basis `priced`); otherwise cost stays NULL (basis `unknown`).
- **Metadata.** The builder's metadata minus `ToolEvents::Upsert` reserved and column-mirror keys, passed through `AixleFlow::ContentFilter` (content and identity keys of every runtime; keys ending in `text`, `prompt`, `response`, `message`, `args`, … and `email` / `command` / `path`-style keys; attribution and risk hints such as `project_name`, `machine_id`, `risk_level`; strings over 256 characters, with NUL or invalid UTF-8; nested values; at most 100 keys), plus the Flow keys of `RecordMapper` and `aixle_flow_agent_service_name`. Server-stamped last: `aixle_flow.record.id`, `aixle_flow_cost_basis`, `aixle_flow_ingest_format = raw_otlp`, `source_partner`, `aixle_flow_deployment_id`.
- **Events without usage** (prompts, tool calls, …) are stored as Events with NULL tokens and cost. `PartnerUsageAdapter::USAGE_ROWS` keeps raw rows without tokens and cost out of the billing projection. A record the builder leaves `other` with no usage (Claude Code's `api_request_body` / `api_response_body`, auth and internal events) is skipped: at Flow's volume it is 40% of a Claude Code chunk and carries nothing once content is dropped.
- **Load** (measured 2026-12-02 on a local test DB, 1,000-record Claude Code chunk of 200 model calls): a 40 MB JSON / 8 MB gzip chunk parses in ~170 ms and adds ~70 MB RSS; mapping takes ~0.1 ms per record; the write is 2 INSERTs and 4 SELECTs whatever the table size (~220-280 ms with 0 or 300k other rows); a re-send is ~0.5 s with no UPDATE when nothing changed. One model call becomes about 3 rows (`api_request`, `tool_use`, `tool_decision`) plus a `user_prompt` per prompt. `ToolEvents::BatchConnectorUpsert` takes the new rows' ids from the INSERT (no read-back by `metadata ->> key`) and looks existing rows up by id within the batch's `occurred_at` window first, so neither touches other hypertable chunks or decompresses compressed ones. Pricing checks the organization's overrides once per chunk.

## Traces (FLOW-358)

`/traces` keeps a raw copy (`RawEventStore`, `source: aixle_flow_traces`) after `ContentFilter.scrub_traces_request` removed span, event and scope content attributes (`gen_ai.input/output.messages`, system instructions, tool arguments and results, long or nested values), links and status messages. `TracesIngest` maps every span with `SpanMapper` (a `RawRecordMapper` that builds the row the same way): only a Copilot CLI (`aixle_flow.agent.type = copilot_cli`) span with `gen_ai.operation.name = chat` becomes an `api_request` row; `invoke_agent` repeats its turn's total and, like every other span and other runtimes' spans, is skipped by design. Input = `gen_ai.usage.input_tokens` − cache read − cache write (Copilot includes both); cost = `github.copilot.nano_aiu / 1e9 × COPILOT_AI_CREDIT_USD` (default 0.01, basis `credits`), else priced from tokens. A missing cache read / write on a span with input tokens is stored as 0. The root `invoke_agent` span of a turn (no `parentSpanId`) goes to `SpanMapper.turn` (task 08): a `user_prompt` row (last user message of `gen_ai.input.messages`, JSON string or structured value) and an `assistant_response` row (text parts of `gen_ai.output.messages`), keys `span:<trace>:<span>:prompt` / `:response`, no usage; the text (at most 200,000 characters) goes only to the scan payload (`prompt_text` / `assistant_text`) and `TracesIngest` starts `AixleFlow::ContentScan` after the write, as `LogsIngest` does. A refused span is answered in `partialSuccess.rejectedSpans` and recorded on the connection.

## Session records (FLOW-358)

Flow's proxy entries and transcripts arrive on `/logs` with their own resource service name; `LogsIngest::SESSION_RECORD_MAPPERS` picks the mapper (both subclass `RawRecordMapper`). Only counts, model, cost and ids are read; bodies and lines are never stored or scanned (the raw copy drops `body` anyway).

- **`ProxyRecordMapper`**: a Grok reply (`direction = response`, 2xx, host `x.ai` / `grok.com` or a subdomain; base64 decoded) gives one `api_request` row. Counts are matched by pattern, as Flow's `GrokAdapter` does, so SSE streams and truncated bodies work: input (`prompt_tokens` / `input_tokens`) minus cached (`cached_tokens`), output, reasoning (metadata only), model, `cost_in_usd_ticks / 1e10` (client, basis `reported`; priced when absent). Kiro / Codex entries, requests and other hosts: skipped by design.
- **`TranscriptRecordMapper`**, Antigravity (`<conversation id>.transcript.jsonl`): each `PLANNER_RESPONSE` line → one `api_request` row (`input_tokens`, `cache_read_tokens`, `output_tokens`, model), priced from tokens; with non-empty `content`, also an `assistant_response` row (`<record id>:response`, no usage) whose text goes only to the scan payload (task 09). `RawRecordMapper.map` returns `[row, scan_payload]` pairs, so one record may give several rows.
- **`TranscriptRecordMapper`**, Kiro (`sess_<id>.messages.jsonl` only; sub-agent files are the `delegated` share): a `session_metadata` / `creditSplit` line → one `other` row per Kiro session, `aixle_flow.record.id = kiro-session:<sess id>`, cost = total credits × `KiroEventBuilder::USD_PER_INCLUDED_CREDIT` (basis `credits`), `metadata.kiro_credits_total`. An `assistant` line (not `operationType: Reasoning`) → one `assistant_response` row keyed by its record id, no usage, `content` only in the scan payload (task 10; format from public Kiro session parsers, Kiro documents none). The mapper skips a total not above the stored one, and `LogsIngest#keep_last` keeps the highest total inside a chunk, so re-sends, out-of-order lines and restored sessions never double-count. No row lock: two simultaneous requests for one Kiro session could write the lower total last (Flow drains a connection sequentially).

## Prompts and risk (FLOW-fix)

As on `/otel/logs`, with the event already written:

1. `RawRecordMapper#scan_payload`: a record whose builder found `prompt` / `response` (renamed `prompt_text` / `assistant_text`; Gemini CLI's reply comes from the text parts of `response_text`; Codex's thread-title prompt is not a prompt) gets a scan payload in the `/otel` raw shape (the builder's scrubbed record plus its attributes as `metadata`, attribution hints removed). The text never reaches `tool_events.metadata`. `prompt_text` is passed through `AixleFlow::PromptText.clean` (also for Copilot turns): leading / trailing agent context blocks (`current_datetime`, `system_reminder`, `context_window`, …) are dropped and a whole-prompt `user_query` / `user_request` wrapper is unwrapped; markup elsewhere is kept, and a prompt that is only context stays as it is.
2. After the rows are written, `AixleFlow::ContentScan` stores one encrypted bundle of the chunk's scan payloads in `RawEventStore` (one PUT in the request) and enqueues `AixleFlow::ContentScanJob` (Sidekiq `ai`, 5 retries). The job stores each payload and starts `ExistingEventSanitizationWorkflow` with the event's id (workflow id `aixle-flow-scan-<tool_event_id>`, `ALLOW_DUPLICATE_FAILED_ONLY`). An event that already has an audit log is skipped; a refused start deletes its payload; an infrastructure error (no Temporal worker, MinIO, gRPC) deletes the payload it stored and retries the bundle; the bundle is deleted when done or when the retries are exhausted. Before each start the job checks `Temporal::Client.accepting_workflows?` (the `TEMPORAL_MAX_INFLIGHT` gate `/otel` and `/ingest` use); while Temporal is saturated it keeps the bundle and runs again in 60–90 s without spending a retry, and drops the bundle after 6 hours of waiting (the events stay, unscanned). The request never waits for Temporal.
3. The workflow (`temporal/workflows/existing_event_sanitization_workflow.rb`) runs the same activities as `IngestionSanitizationWorkflow` minus creating the event: fetch, policy, classification, sanitization, `AuditExistingEventActivity` (one audit log: the event's risk level; `/api/internal/audit_logs` is idempotent per event and workflow id, so a retried activity adds none), `PersistPromptActivity` (sanitized text in `event_texts`, only when `AIXLE_INSIGHTS_PROMPT_CAPTURE` is on), `AlertActivity` (high / critical).

## Attribute -> column

| Flow attribute | Column / metadata key |
|---|---|
| `aixle_flow.agent.type` (resource) | `tool_name` (see below); unknown types -> `custom` with `metadata.aixle_flow_agent_type` |
| `gen_ai.request.model` | `model` (outside the allowed format -> `unknown`; `unknown` is never priced) |
| `aixle_flow.usage.input_tokens` / `output_tokens` | `tokens_in` / `tokens_out`; `tokens_total` = their sum, NULL when both are omitted |
| `aixle_flow.usage.cache_read_tokens` / `cache_write_tokens` | `cache_read_tokens` / `cache_write_tokens` (NULL when omitted; the columns are nullable since FLOW-136) |
| `aixle_flow.duration_ms` | `duration_ms` |
| `timeUnixNano` | `occurred_at` |
| `aixle_flow.cost.usd`, `aixle_flow.cost.basis` | `cost_usd`, `cost_source`, `metadata.aixle_flow_cost_basis` (see below) |
| `aixle_flow.session.id`, `.session.type`, `.workflow_run.id`, `.step_run.id` | `metadata.aixle_flow_session_id`, `_session_type`, `_workflow_run_id`, `_step_run_id` (never a `session_id` key) |
| `aixle_flow.company.id`, `.project.id`, `.project.name` | `metadata.aixle_flow_company_id`, `_project_id`, `_project_name` |
| `aixle_flow.granularity`, `.source`, `.credential.kind`, `gen_ai.provider.name` | `metadata.aixle_flow_granularity`, `_source`, `_credential_kind`, `_gen_ai_provider` |
| `aixle_flow.llm_call.id` | `metadata["aixle_flow.llm_call.id"]` (lowercased UUID; the dedup key) |
| (server) | `metadata.source_partner = "aixle_flow"`, `metadata.aixle_flow_deployment_id` from the connector; a client can never override either |

Strings in metadata are truncated to 512 characters. `event_type` is always `api_request`.

### Agent type -> tool name

| `aixle_flow.agent.type` | `tool_name` |
|---|---|
| `claude_code` | `claude_code` |
| `codex` | `codex` |
| `gemini_cli` | `gemini_cli` |
| `kiro_cli` | `kiro` |
| `cursor_cli` | `cursor` |
| `copilot_cli` | `copilot_cli` |
| `grok` | `grok` |
| `antigravity_cli` | `antigravity` |
| anything else | `custom` |

### Cost basis -> `cost_source`

`cost_source` is a Postgres enum with `client` and `server_estimated` only.

| Basis | Result |
|---|---|
| `reported`, `credits` with a cost | Flow's value, `client` |
| `priced` | re-priced by `ModelPricingService` when it knows the model (`server_estimated`), otherwise Flow's value (`client`) |
| `unknown`, or no cost | priced by `ModelPricingService` when tokens and model are known (`server_estimated`), otherwise NULL (`client`) |
| model `unknown` | never priced; Flow's cost is kept when sent |

## Attribution (once per chunk)

- `user.email` -> an owner or member of the connected organization, matched case-insensitively. Viewers, non-members and unknown emails stay unattributed (Untracked bucket, `principal_resolution: unresolved`). Flow sets it to the email of the session's Flow user. An Untracked chunk logs `[AixleFlow] event=chunk_untracked connector_id=… flow_session_id=… user_email=missing|not_a_tracked_member` — never the address.
- `insights.project.id` -> an active project of the organization, otherwise ignored.
- Otherwise `vcs.repository.url.full` -> a repository linked to an active project, through `Repositories::RemoteResolver` (https remotes only).

## Deduplication and re-sends

The key is (organization, `aixle_flow.llm_call.id`) for Flow-made records and (organization, `aixle_flow.record.id`) for raw agent records and Grok / Antigravity session records; spans use `span:<traceId>:<spanId>` and Kiro session costs `kiro-session:<sess id>` under the same key, in `connector_event_dedup`, namespace `aixle_flow` (`dedup_tool_name:`), so a row whose `tool_name` changes later is still found. A re-send updates the row, including `user_id`, `project_id`, `principal_resolution` and `cost_source`; `tool_name`, `organization_id` and `repository_id` are kept. Within one chunk the last occurrence of an id wins. Records rejected one by one (`partialSuccess`) are recorded on the connector (`records_rejected: <first reason>`), so the connector panel shows them.

## Limits and quota

Per connection: 60 requests/min, shared by logs, metrics and traces. The organization's monthly event quota counts one unit per log record received (raw chunks included, so prompts and tool calls count too; metrics and traces count nothing), after the chunk passed parsing and the resource checks (a 413 or 422 consumes none). The organization's per-minute ingest limit is skipped on this path. Redis or S3 failures fail open; a database failure answers 5xx so Flow retries.

## Dashboards

How Insights treats Flow rows (`ingest_channel = partner`) on the existing panels (FLOW-140, PRD v1.4 US 12, 16, 17, 45).

- **Billing projection.** `Billing::Adapters::PartnerUsageAdapter` projects Flow rows into `billing_line_items` as provider `aixle_flow`, `usage` / `derived`, grouped by canonical model, person, project and day. An accepted chunk enqueues a debounced `BillingProjectionJob`, so Flow cost shows within about 5 minutes; the daily cron is the backstop. Re-projection is idempotent. `UsageAdapter` skips partner rows, so a Kiro Flow row is never also a `kiro` provider line.
- **Estimate only (US 12).** `BillingLineItem::ESTIMATE_ONLY_PROVIDERS` (`aixle_flow`) is excluded from Accrued, the billing-model ledger, `by_billing_model` and the reconciliation. Flow cost counts in AI usage and in the total, and is labelled Reported / Estimated / Credit-based from `metadata.aixle_flow_cost_basis` (`priced` and `unknown` read as Estimated). `summary` exposes `partner_usage_cost_usd`, `partner_cost_by_basis` and `untracked_partner_cost_usd`.
- **Unknown tokens (US 16).** NULL token columns mean unknown. They are summed over known values only, and the amounts that must stay out of the ratios travel in `metadata.unknown_tokens` (`rate_excluded_*`, `cache_excluded_*`, `premium_excluded_cost_usd`). Cache hit rate, blended $/Mtok and premium share subtract them from numerator and denominator; the cost still counts in totals. A nil ratio renders "—". A row counts in $/Mtok only when `tokens_in`, `tokens_out` and `cost_usd` are all known; in the cache hit rate only when `tokens_in` and `cache_read_tokens` are known; in premium share only when `tokens_in` and `tokens_out` are known.
- **Risk coverage (US 17).** `stats/risk_alerts` returns a row for every tool with events (zero-alert rows included) and a separate `source: aixle_flow` row for Flow events. Since FLOW-fix Flow events are scanned and follow the same `promptContent` rule as native ones (`off` / `none` / `captured`).
- **Untracked (US 45).** A Flow row without a matched person projects with `metadata.attribution = untracked` (never pooled) and lands in `__Untracked__`; the events API labels it `attribution: untracked`. A matched member who is not a project contributor stays "Unattributed (non-contributors)" in that project view.
- **Known limit.** An org that both syncs a provider key and runs Flow on the same key counts those calls twice. There is no dedup until Flow sends `aixle_flow.credential.key_hint`.
