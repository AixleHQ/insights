# Aixle Flow partner contract

> Interface contract with Aixle Flow for the usage export (epic FLOW-134, implemented by FLOW-135 and FLOW-136). Agreed with Flow on 2026-11-11. Amended by FLOW-fix (2026-12-02): `logs` also takes the agents' own records ("Raw agent OTLP"), and `metrics` and `traces` exist. Amended by FLOW-358 (2026-12-06): Copilot CLI usage from `traces`, Grok and Antigravity parsed, Flow's session records (proxy entries and transcripts, "Session records") read for usage.

## Purpose and scope

This contract fixes the wire-level details both teams build against for exporting Flow usage into Aixle Insights. It complements Flow's design doc "Insights usage export — technical design" (2026-11-11, Flow baseline `30d8f1aec`) and fills the points that doc leaves open.

- **In scope:** environments, credentials, endpoints, request and response shapes, status codes, limits, rotation, change management.
- **Out of scope:** Flow's internal outbox and `llm_calls` design, Insights' internal storage. The record fields in §7 of the design doc are taken as is.
- **Base path:** all endpoints live under `{INSIGHTS_URL}/partner/v1/`. `INSIGHTS_URL` is the Insights API host, not the OTLP collector on port 4318.

## Environments and deployment registration

Each Flow environment pairs with exactly one Insights environment, and each pair gets its own deployment credential.

| Flow environment | Insights environment | `INSIGHTS_URL` | Deployment |
| --- | --- | --- | --- |
| Flow staging | Insights staging | *to confirm* | one deployment id + secret |
| Flow production (hosted) | Insights production | *to confirm* | one deployment id + secret |
| Self-hosted Flow | Insights production | same as production | one per self-hosted install, on request |

- Insights registers a deployment and issues `INSIGHTS_DEPLOYMENT_ID` (UUID) and `INSIGHTS_DEPLOYMENT_SECRET` (opaque string, about 43 characters).
- The secret is shown once and handed over out of band (a shared secrets vault). Never by email, chat or ticket.
- Registration is manual for now: Flow asks, Insights issues. Self-serve registration is deferred until a self-hosted customer needs it.
- Insights can disable a deployment. A disabled deployment cannot claim; existing connections keep working.

## Authentication

Two credentials, never interchangeable: the deployment credential only claims connections, the connection secret does everything else.

| Credential | Header | Accepted by | Scope |
| --- | --- | --- | --- |
| Deployment | `Authorization: Basic base64(<deployment_id>:<deployment_secret>)` | `POST /partner/v1/connections/claim` only | redeem a pairing code; nothing else |
| Connection | `Authorization: Bearer <connection_secret>` | every other `/partner/v1/` endpoint | write usage into one organization, list its projects, rotate or delete itself |

- **Connection secret format:** prefix `aixle_flow_` + opaque random part. The prefix lets secret scanners catch a leaked value. Flow treats the whole string as opaque.
- **Storage:** Insights keeps only a hash of each secret. A lost connection secret cannot be recovered, only replaced by re-pairing.
- **Pairing code:** 8 characters, Crockford base32, shown as `XXXX-XXXX`. Single use, valid 15 minutes, bound to one Insights organization. Flow may send it with or without the dash, in any case.
- **Transport:** HTTPS only, TLS 1.2 or newer.
- **Never logged:** neither side writes secrets, codes or the `Authorization` header to logs, Sentry, Rollbar or the UI.

## Endpoints

Seven endpoints. All JSON bodies use snake_case; errors are `{"error": "<message>"}` unless noted.

| Method and path | Auth | Request | Success | Errors |
| --- | --- | --- | --- | --- |
| `POST /partner/v1/connections/claim` | Deployment | `{"code", "company": {"id", "name"}}` | 201 `{"connection_id", "secret", "organization": {"id", "name"}}` | 401, 409, 422, 429 |
| `POST /partner/v1/aixle_flow/logs` | Connection | OTLP/HTTP JSON `ExportLogsServiceRequest`, gzip | 200 OTLP `ExportLogsServiceResponse` | 401, 413, 422, 429, 5xx |
| `POST /partner/v1/aixle_flow/metrics` | Connection | OTLP/HTTP JSON `ExportMetricsServiceRequest`, gzip | 200 `{}` (accepted, not stored) | 401, 413, 422, 429, 5xx |
| `POST /partner/v1/aixle_flow/traces` | Connection | OTLP/HTTP JSON `ExportTraceServiceRequest`, gzip, at most 1,000 spans | 200 OTLP `ExportTraceServiceResponse` (`{}` or `partialSuccess.rejectedSpans`) | 401, 413, 422, 429, 5xx |
| `POST /partner/v1/connection/rotate` | Connection | empty | 200 `{"secret"}` | 401, 429 |
| `DELETE /partner/v1/connection` | Connection | empty | 204 | 401 |
| `GET /partner/v1/connection/projects` | Connection | none | 200 `{"projects": [{"id", "name"}]}` | 401 |

## Claim

1. An owner (or Super Admin) of the Insights organization generates a pairing code in Insights.
2. A Flow company admin enters it in Flow.
3. Flow's server calls claim with the deployment credential, the code and the Flow company's id and name.
4. Insights returns the connection secret once. Flow stores it encrypted.

- An invalid, expired or already used code returns the same 422 `{"error": "invalid_code"}`. The response never says which.
- A claim for a deployment, company and organization that already have a connection replaces it in one transaction. The response carries the same `connection_id` and a new secret; the old secret stops working immediately.
- In v1 a Flow company connects to one Insights organization only. A claim for a company that already has an active connection to another organization returns 409 `{"error": "company_already_connected"}`; the existing connection has to be disconnected first.

## Projects

Returns the organization's active projects only. Flow uses `id` as `insights.project.id` when a project is mapped.

## Logs payload rules

The record and resource attributes are exactly those in §7 of Flow's design doc; this section adds the limits and which fields are required.

## Limits per request

| Limit | Value | Over the limit |
| --- | --- | --- |
| `resourceLogs` entries | exactly 1 (one session) | 422 |
| Log records | at most 1,000 | 413 (amended 2026-12-04, was 422) |
| Body, gzip-compressed | at most 5 MB | 413 |
| Body, decompressed | at most 50 MB | 413 |
| `Content-Encoding` | `gzip` (plain JSON also accepted) | — |

## Required resource attributes (chunk refused with 422 if missing or wrong)

- `service.name` = `aixle-flow`
- `aixle_flow.agent.type` — any non-empty string; values outside the list below are accepted (see Agent types)
- `aixle_flow.session.id`

## Required per record (record rejected via `partialSuccess` if missing or wrong)

- `event.name` = `aixle_flow.llm_call`
- `aixle_flow.llm_call.id` — a UUID, stable forever for that call. The deduplication key is (organization, `aixle_flow.llm_call.id`) and nothing else: re-sending a call always updates the same record.
- `gen_ai.request.model` — non-empty; the literal `unknown` is accepted when the runtime did not name a model (such a record is never priced by Insights)
- `timeUnixNano` — not more than 5 minutes in the future and not older than 90 days

## Agent types

| `aixle_flow.agent.type` | Shown in Insights as |
| --- | --- |
| `claude_code` | Claude Code |
| `codex` | Codex |
| `gemini_cli` | Gemini CLI |
| `kiro_cli` | Kiro |
| `cursor_cli` | Cursor |
| `copilot_cli` | Copilot CLI |
| `grok` | Grok |
| `antigravity_cli` | Antigravity |
| any other value | Other, with the raw value kept |

An unknown agent type never rejects a chunk. Insights stores those records as Other with the raw value and maps them to a named tool later; the mapping changes only how the records are shown, never their identity.

## Optional fields

- Token counts and `aixle_flow.cost.usd` are omitted when unknown, never sent as 0. Insights stores them as unknown.
- Without `aixle_flow.cost.usd`, Insights prices the record from its own price table when tokens are known.
- `user.email` that is not a member of the connected organization is stored unattributed, not rejected.

## Cost basis

Insights keeps `aixle_flow.cost.basis` on every record and treats the cost by its basis.

| `aixle_flow.cost.basis` | What Flow sends | What Insights does |
| --- | --- | --- |
| `reported` | cost reported by the vendor or the CLI | stores it as is, shown as reported cost |
| `priced` | Flow's estimate from public list prices, not a bill | treats it like its own server-side estimate; re-prices from its own table when it knows the model, otherwise keeps Flow's value; shown as estimated |
| `credits` | Kiro or Copilot credits × a rate configured in Flow | stores it as is, shown as credit-based cost; never re-priced from tokens |
| `unknown` | no cost | prices it from tokens when the model is known; otherwise the cost stays unknown |

## Responses to `logs` and what Flow does

Insights persists a chunk before answering, so a 2xx means the accepted records are stored and a session can be marked `delivered` once all its chunks got one.

| Response | Meaning | Flow does |
| --- | --- | --- |
| 200, no `partialSuccess` | all records stored | chunk accepted |
| 200, `partialSuccess.rejectedLogRecords` = 0 with `errorMessage` | all stored, warning | log the warning |
| 200, `partialSuccess.rejectedLogRecords` > 0 | other records stored; the named ones rejected | session `rejected` with the count; no automatic retry; manual re-send after the fix is safe |
| 401 | connection secret revoked or unknown | stop sending for this connection, ask for a new pairing code; other connections unaffected |
| 403 | the connection is not live (disconnected) | same as 401 |
| 413 | body over the size limit, or more than 1,000 records | halve the chunk and re-send; a single record that still does not fit is counted as rejected |
| 422 | chunk violates the contract (see Logs payload rules) | session `rejected`, no retry |
| 429 | rate limit or quota | retry after `Retry-After` seconds |
| 503 + `Retry-After` | Insights cannot take the chunk right now (database, Redis or network unavailable); nothing about the chunk is wrong | re-send after `Retry-After`, then as for 5xx |
| 5xx, timeout, network | transient | exponential backoff, 1 minute to 6 hours; `failed` after 7 days |

**Retryable vs final (amended 2026-12-04, requested by Flow before `INSIGHTS_RESEND=true`).** Insights answers a condition on its own side with 5xx or 429, never with 422 or a record in `partialSuccess`: those two mean the data itself is wrong and are final. In particular, a parser that fails because the database, Redis or the network is unavailable answers the whole chunk 503, not a rejected record; too many records answers 413, not 422. A skipped record (an unparsed runtime, see Raw agent OTLP) is answered 200 and is final by design.

Response body on 200, following OTLP/HTTP JSON (int64 written as a string):

```json
{"partialSuccess": {"rejectedLogRecords": "2", "errorMessage": "record 17: aixle_flow.llm_call.id is not a UUID; record 40: gen_ai.request.model missing"}}
```

- Field names in this body follow the OTLP JSON mapping (lowerCamelCase), unlike the other endpoints.
- `errorMessage` names records by their index in the chunk, 0-based.
- Re-sending any chunk or a whole session is always safe: records are upserted on `aixle_flow.llm_call.id`.

## Raw agent OTLP (v1, since FLOW-fix)

Flow did not ship the Flow-made `aixle_flow.llm_call` record. Since AixleHQ/flow#728 (merged 2026-11-16) it relays the agents' own OTLP as the agent wrote it, through an outbox, to `logs`, `metrics` and `traces` (Flow's design: `docs/design/insights-otlp-relay.md` in AixleHQ/flow). Insights accepts both formats on `/partner/v1/`: the change is additive on Insights' side, so no `v2`.

**What Flow sends** (Flow's `Insights::OtlpEnvelope`): one resource per request, at most 1,000 records, gzip. Resource attributes, all strings, each left out when unknown:

- `service.name` = `aixle-flow` (always); the agent's own name moves to `aixle_flow.agent.service.name`.
- `aixle_flow.agent.type`: Flow's runtime id (`claude_code`, `cursor_cli`, `codex`, `gemini_cli`, `antigravity_cli`, `grok`, `kiro_cli`, `copilot_cli`).
- `aixle_flow.version`, `aixle_flow.company.id`, `aixle_flow.project.id`, `aixle_flow.project.name`, `aixle_flow.session.id`, `aixle_flow.session.type`, `aixle_flow.workflow_run.id`, `aixle_flow.step_run.id`.
- `user.email` (the person the session ran for), `insights.project.id` (the project's mapping), `vcs.repository.url.full`.
- Everything else (the agent's other resource attributes, scopes and records) is the agent's, unchanged. The session token and key are removed and the session's known secrets masked.
- Each log record carries `aixle_flow.record.id`: a hash of its content, NOT a UUID, stable across re-sends.

**What Insights does with logs:**

- A record with `event.name` = `aixle_flow.llm_call`, or carrying `aixle_flow.llm_call.id`, is Flow-made and follows the rules above, unchanged.
- Every other record is parsed with the `/otel/logs` parser of its runtime, chosen by `aixle_flow.agent.service.name` (else derived from `aixle_flow.agent.type`) or by the record's event name. Parsed: `claude_code`, `codex`, `gemini_cli`, `kiro_cli`, `cursor_cli`, and since FLOW-358 `grok` (`grok_code.*` records, activity only, usage from the proxy) and `antigravity_cli` (hook records, activity only, usage from the transcript); since 2026-12-07 also Kiro's hook records (`kiro-cli`, Flow's hook script: `UserPromptSubmit` → prompt, `PostToolUse` → tool call, the rest skipped; activity only, cost and replies from the transcript). Codex's own thread-title prompt is not taken for the user's. Prompt text has the context agents add removed before it is scanned or captured: leading / trailing `<current_datetime>`, `<system_reminder>` and similar blocks (Copilot CLI) and a whole-prompt `<user_query>` wrapper (Grok). Gemini CLI's reply is read from `gemini_cli.api_response.response_text` (the candidates' text parts, not thoughts) and becomes its own reply record (`<record id>:response`, no usage) next to the usage record. `copilot_cli` has no logs (its usage is in `traces`). Records of an unknown runtime, or in a format the runtime's parser does not recognise, are **skipped**: not stored, not rejected, not in `partialSuccess`, and counted on the connection (FLOW-358).
- **Attribution is resource-only**, as for Flow-made records. A record's own identity is ignored: Claude Code's record `user.email` is the credential's account, which in Flow can be a company's shared login.
- **Deduplication:** (organization, `aixle_flow.record.id`). A re-send updates the row in place.
- **Rejected** (in `partialSuccess`): `aixle_flow.record.id` missing or longer than 256 characters; a time more than 5 minutes ahead or older than 90 days; a token count or cost out of range; a record the parser fails on because of its data (when the parser fails because the database, Redis or the network is unavailable, the whole chunk is answered 503 instead).
- **Usage and cost:** a runtime's reported cost is kept (`client`); a usage record with tokens and a model but no cost is priced by Insights (`server_estimated`). A missing token count stays unknown (NULL), never 0.
- **Activity without usage** (prompts, tool calls, other typed events) is stored as on `/otel/logs`, as Events. It is not usage: the billing projection leaves it out. A record its parser leaves untyped (`other`) and without usage, such as Claude Code's raw API body records, is skipped.
- **Content (amended by FLOW-fix, 2026-12-02).** Event rows and the raw copy of the chunk carry no content: tool arguments and output, request and response bodies, record-level emails and any free-text value over 256 characters are dropped (`AixleFlow::ContentFilter`). A record's prompt or reply text (`prompt` / `response`) is handled as on `/otel/logs`: classified for risk (an audit log on the event, high-risk alerts) and, when the deployment's prompt capture is on (`AIXLE_INSIGHTS_PROMPT_CAPTURE`), stored sanitized in the event's captured text (owner-only, its own retention). Decided with product on 2026-12-02: Flow's switch description already tells companies that a switched-on project sends its prompts.

**Metrics** are accepted (200 `{}`) and not stored, like `/otel/metrics`. **Traces (amended by FLOW-358):** a raw copy is kept without content, and each Copilot CLI span with `gen_ai.operation.name = chat` becomes one usage record: model (`gen_ai.response.model`, else `gen_ai.request.model`), input = `gen_ai.usage.input_tokens` minus the cache read and cache write it includes, `gen_ai.usage.output_tokens`, cache read and write (`cache_write` or the older `cache_creation`), duration, cost `github.copilot.nano_aiu / 10^9 × $0.01` (Flow's `COPILOT_AI_CREDIT_USD`; priced from tokens when absent). Deduplicated on (organization, `span:<traceId>:<spanId>`). `invoke_agent` (it repeats its turn), every other span and every other runtime's spans add no usage. A missing cache read or cache write on a span that reports input tokens is 0 (Copilot's input includes both). **Turn text (amended 2026-12-07):** the root `invoke_agent` span of a turn (no parent) with content capture on gives a prompt event (last user message of `gen_ai.input.messages`) and a reply event (text parts of `gen_ai.output.messages`), deduplicated on `span:<traceId>:<spanId>:prompt` / `:response`, without usage; their text is risk-classified and, with prompt capture on, stored as the event's captured text, as on `/otel/logs`, never in the event row. `chat` spans (the whole conversation on every call) and sub-agent `invoke_agent` spans are not read for text. A refused span is reported in `partialSuccess.rejectedSpans`; more than 1,000 spans answers 413. Same auth, size caps and resource checks as `logs`; the 60 requests per minute are shared by the three signals; no quota is consumed.

## Session records (since FLOW-358)

At the end of a session Flow sends two kinds of log lines on `logs`, one OTLP record per line, on the session's resource (same attribution as its raw records) with Flow's own service name (Flow `docs/design/insights-otlp-relay.md` §6). Attributes: `event.name`, `aixle_flow.log.name` (the stored file name), `aixle_flow.record.id`; `timeUnixNano` from the line; `body.stringValue` = the line unchanged.

| | Proxy entry | Transcript line |
| --- | --- | --- |
| `aixle_flow.agent.service.name` | `aixle-flow-proxy` | `aixle-flow-transcript` |
| `event.name` | `aixle_flow.http_log` | `aixle_flow.transcript` |
| `aixle_flow.log.name` | `http.log` | `<conversation id>.transcript.jsonl` (Antigravity), `sess_<id>.messages.jsonl` / `sess_<id>.sub-<uuid>.jsonl` (Kiro) |
| body | `ts`, `direction`, `host`, `path`, `url`, `method` or `status_code`, `headers` (credentials `<redacted>`), `content_length`, `body`, `body_encoding` (`text` / `base64`), `body_truncated`; a streamed reply is the whole SSE stream | the line as the CLI wrote it |

What Insights reads (nothing else from a body or line is kept or risk-scanned; prompts are scanned from the hook / `grok_code.*` records):

- **Grok proxy replies** (`direction = response`, 2xx, host `x.ai` / `grok.com` or a subdomain): one usage record each — model, input without its cached tokens, cached, output, and xAI's own cost `usage.cost_in_usd_ticks / 10^10` USD (priced from tokens when absent). Chat Completions and Responses API names, streamed or not. Deduplicated on (organization, `aixle_flow.record.id`).
- **Kiro and Codex proxy entries**, requests and other hosts: skipped by design (Kiro's cost comes from its transcript, Codex's usage from its own telemetry).
- **Antigravity transcript**: each `PLANNER_RESPONSE` line is one usage record — `model`, `input_tokens` (without cache reads), `cache_read_tokens`, `output_tokens` (thinking included), priced from tokens. A line with non-empty `content` also gives a reply record without usage (`<record id>:response`, amended 2026-12-07): Antigravity's hooks carry no model output. Its text is risk-scanned and, with prompt capture on, stored as the event's captured text, never in the event row. Other lines are skipped by design.
- **Kiro transcript** `sess_<id>.messages.jsonl`: the `session_metadata` entry with key `creditSplit` is the Kiro session's running credit total (`main` + `delegated` + `auxiliary`). Insights keeps one record per Kiro session (`kiro-session:<sess id>`) whose cost is the highest total received × the included-credit rate; a lower or equal total never replaces it, so re-sent or out-of-order lines and a restored Flow session continuing the Kiro session are safe. Sub-agent files are not added (their credits are `delegated`). An `assistant` line that is not `operationType: Reasoning` gives a reply record without usage (amended 2026-12-07), its text risk-scanned only; other lines (user, tools, thinking) are skipped.

**One usage source per runtime:**

| Runtime | Usage and cost | Activity |
| --- | --- | --- |
| Copilot CLI | `chat` spans | — |
| Grok | proxy replies | `grok_code.*` (its `api_request` adds no record) |
| Antigravity | transcript `PLANNER_RESPONSE` | hooks |
| Kiro | transcript `creditSplit` | hooks (prompt, tool calls); replies from the transcript |
| Codex, Claude Code, Gemini CLI, Cursor | their own records | their own records |

**Visibility:** records rejected in `partialSuccess` are recorded on the connection (`records_rejected: <first reason>`) and shown on the Aixle Flow connector panel, like a refused chunk. Records skipped because Insights cannot read them yet (an unknown runtime or format) are counted on the connection and shown there too (`unsupported_runtime: <agent type>`, FLOW-358); records skipped by design (no usage) are not.

**History:** Flow has no replay. What Flow sent before FLOW-fix was refused and dropped by Flow (`INSIGHTS_RESEND=false`); it is lost.

## Rotation and revocation

One `rotate` call replaces the connection secret; the previous one keeps working for 1 hour.

- **Rotate:** `POST /partner/v1/connection/rotate` with the current secret returns `{"secret"}`. In the same transaction the previous secret is set to expire in 1 hour. Nothing else is required from Flow.
- **Lost response:** if Flow never receives the new secret, it calls `rotate` again with the old one, which is still inside its hour. Insights issues another new secret and invalidates the one Flow never received.
- **Limit:** 5 rotations per connection per hour; the sixth returns 429. Every rotation is recorded in the organization's audit log and shown to its owners.
- **Revoke by the Insights owner:** immediate, no grace period. Flow then gets 401 and asks for a new pairing code.
- **Disconnect from Flow:** `DELETE /partner/v1/connection` returns 204 and revokes the secret immediately. A repeat call with the same secret returns 401; Flow treats 401 on `DELETE` as confirmed and then erases the secret.
- **Deployment secret rotation:** done by Insights on request. Two deployment secrets are valid for 24 hours during the switch. Existing connections are not affected.

## Rate limits and quota

Flow's records count against the connected organization's monthly ingest quota, and each connection has its own rate limit on top.

| Limit | Applies to | Value |
| --- | --- | --- |
| Ingest quota | the Insights organization, counted per log record | the organization's existing monthly quota |
| Request rate | one connection | 60 requests per minute |
| Claims | one deployment | 10 per minute |
| Rotations | one connection | 5 per hour |

- Every 429 carries `Retry-After` in seconds. Flow waits at least that long before the next attempt for that connection.
- One connection hitting its limit does not slow down other connections.

## Change management

Any change to this contract is agreed in writing before either side ships it; additive fields are the only exception.

- **New agent type:** Flow may start sending it at any time; Insights stores it as Other until it is mapped (see Agent types). Flow tells Insights about a new runtime so the mapping follows soon.
- **New optional attributes:** Flow may add them at any time. Insights ignores what it does not know. Requested by Insights: `aixle_flow.usage.credits` (credit count on `credits` rows) and `aixle_flow.credential.key_hint` (last 4 characters of the provider key on `api_key` rows).
- **Changing or removing a field, a status code or a limit:** needs a new version of this contract and a date both sides agree on.
- **Versioning:** a breaking change moves to a new path prefix (`/partner/v2/`). `v1` stays available until Flow confirms it has switched.

## Points to confirm

- [ ] `INSIGHTS_URL` for staging and production.
- [ ] Who receives the deployment secrets on Flow's side.
- [ ] Owners and contact channel for incidents and contract changes on both sides.

## Agreed

| Point | Answer |
| --- | --- |
| Deployment credential header | `Basic base64(deployment_id:secret)` |
| One Flow company → several organizations | not in v1; both sides enforce one connection per company |
| 413 | Flow halves the chunk and re-sends; also answered for more than 1,000 records (amended 2026-12-04) |
| Oldest accepted `timeUnixNano` | 90 days |
| Per-connection request rate | 60 per minute; Flow honours `Retry-After` |
| JSON naming for claim, rotate, projects | snake_case |
| Unknown agent type | stored as Other, never rejected |
| Deduplication key | (organization, `aixle_flow.llm_call.id`) for Flow-made records; (organization, `aixle_flow.record.id`) for raw agent records (amended by FLOW-fix) |
| Raw agent OTLP | accepted on `/partner/v1/` alongside Flow-made records; metrics and traces accepted, not stored (amended by FLOW-fix, 2026-12-02); traces stored and Copilot CLI `chat` spans counted (FLOW-358, 2026-12-06) |
| Flow-made records for usage missing from raw OTLP | not sent; Flow relays its proxy entries and transcripts instead ("Session records", agreed 2026-12-06) |
| Session record names | `aixle-flow-proxy` / `aixle_flow.http_log`, `aixle-flow-transcript` / `aixle_flow.transcript` (proposed by Flow, accepted 2026-12-06) |
| Sessions whose container died | still finish and export; usage parsed only inside the container (Cursor, Grok, Antigravity via MITM) is lost, OTLP-streamed usage is exported |
