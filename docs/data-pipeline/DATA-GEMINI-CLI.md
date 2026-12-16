# DATA-GEMINI-CLI — Gemini CLI OTLP attribute catalogue

Companion to [`DATA-CLAUDE.md`](./DATA-CLAUDE.md), [`DATA-CURSOR.md`](./DATA-CURSOR.md) and
[`DATA-CODEX.md`](./DATA-CODEX.md). Ticket: AIX-775. Builder:
`packages/api/app/services/otel_events/gemini_cli_event_builder.rb`.

> **Grounded in a real live capture (2026-09-17), not just source reads.** An initial pass of this
> document was written from `google-gemini/gemini-cli` source alone — Gemini CLI's individual/free
> OAuth login was deprecated by Google on 2026-06-18 (see
> [the deprecation notice](https://developers.google.com/gemini-code-assist/docs/deprecations/code-assist-individuals)),
> which briefly made a live capture look unreachable. A `GEMINI_API_KEY` (a separate, still-active
> auth path) unblocked it. The capture **confirmed one finding from the source-only pass and
> corrected another that mattered for billing correctness** — see §1 and the callouts throughout.

## 1. How the capture was taken

1. **Source reads first** (`gh api` against `google-gemini/gemini-cli`, `main` branch, fetched
   2026-09-17): `packages/core/src/telemetry/{types,sdk,constants,telemetryAttributes,
   tool-call-decision}.ts`, `packages/cli/src/config/settingsSchema.ts`,
   `packages/core/src/telemetry/index.ts`. This grounded the mapping table before any live traffic
   existed, the same discipline AIX-774 (Codex) used.
2. **One empirical test that needed no real Gemini API access at all**, to settle the ticket's
   flagged auth-header blocker before attempting a capture: installed
   `@opentelemetry/exporter-logs-otlp-http@0.218.0` (the exact version gemini-cli's own
   `packages/core/package.json` pins), replicated gemini-cli's exact exporter construction call
   (`new OTLPLogExporterHttp({ url })`, no `headers` option) against a throwaway local server, and
   confirmed `OTEL_EXPORTER_OTLP_HEADERS` still arrives — see §2.
3. **The live capture itself**: `gemini-cli` installed via `npm install -g @google/gemini-cli`
   (v24.14.1 of the bundled Node runtime, per the resource attributes below), authenticated with a
   personal `GEMINI_API_KEY` (not OAuth). Telemetry was configured via a **project-level**
   `.gemini/settings.json` in this repo's root (gitignored, not committed) rather than an isolated
   `$HOME`, since Gemini CLI's `Workspace`-scope settings only apply once the folder is marked
   trusted (`GEMINI_CLI_TRUST_WORKSPACE=true`, or an interactive prompt — see §2). `otlpEndpoint`
   pointed at this repo's own `db90-otel-collector` (already proven against Claude Code/Cursor/Codex
   traffic) rather than a throwaway sink — its `file`/`debug` exporters captured every record even
   though the `otlp_http` exporter's forward to Rails 401'd (no ingest token was configured on the
   client side; irrelevant to capturing the raw shape). Two real user turns were sent
   interactively; Google's own API returned two transient `503` "high demand" errors and one
   internal call was aborted mid-flight, all captured faithfully (see §4).
4. Raw records were extracted from the collector's `debug` exporter console output (`docker compose
   logs otel-collector`, `verbosity: detailed`) rather than its `file` exporter's
   `otel-output.jsonl` — the file exporter's write buffer hadn't flushed by the time of the capture.

The fixture
([`packages/api/spec/fixtures/otel/gemini-cli-otlp-logs.json`](../../packages/api/spec/fixtures/otel/gemini-cli-otlp-logs.json))
is a **hybrid**: most records are real, scrubbed captures (host/path/username identifiers removed;
`request_text`/`response_text` truncated — see §6 for why those two fields are far larger than
"the prompt"). Three records — `gemini_cli.tool_call`, `gemini_cli.chat_compression`, `end_session`
— are still source-derived synthetic, because this short two-turn session never triggered a tool
call, a context compaction, or a clean session end. Each record's provenance is called out in the
fixture's own comments in the generation script; the important ones are noted per-finding below.

## 2. Client configuration

```json
// .gemini/settings.json — project-level in this repo, not ~/.gemini/settings.json
{
  "telemetry": {
    "enabled": true,
    "target": "local",
    "otlpEndpoint": "http://127.0.0.1:4318",
    "otlpProtocol": "http",
    "useCollector": true,
    "logPrompts": true
  }
}
```

```bash
export GEMINI_API_KEY="..."
export GEMINI_CLI_TRUST_WORKSPACE=true   # needed for project-level settings.json — see below
```

**The auth-header question the ticket flagged as a blocker, resolved:**

- Gemini CLI's `TelemetrySettings` schema (`packages/cli/src/config/settingsSchema.ts`) has **no
  `headers` property at all** — confirmed in source. `sdk.ts` constructs every OTLP exporter with
  only a `url` (+ `compression` for gRPC), never a `headers` option. Matches a real, still-open
  upstream issue: [`google-gemini/gemini-cli#11802`](https://github.com/google-gemini/gemini-cli/issues/11802).
- **But it works anyway, confirmed twice: once synthetically, once live.** The synthetic test
  (§1.2) proved the underlying `@opentelemetry/otlp-exporter-base` reads
  `OTEL_EXPORTER_OTLP_HEADERS` from `process.env` on its own. The live capture didn't need
  a personal token for this particular exercise (raw shape was captured via the collector's
  `debug`/`file` exporters regardless of the `otlp_http` exporter's own auth outcome), so it
  doesn't independently re-confirm the header mechanism — treat the synthetic test as the
  confirmation for that specific question.
- **Practical upshot:** setup instructions mirror **Claude Code's** pattern (env var), not Codex's
  (a `headers` key inline in the OTLP config) or Cursor's (a standalone relay script, AIX-753).
- **Not verified**: the gRPC exporter path — only HTTP was exercised, live or synthetically.

**Project-level (`Workspace`-scope) settings.json requires the folder to be trusted** — a finding
not in the ticket, discovered while setting up this capture. `packages/cli/src/config/settings.ts`:

```ts
const safeWorkspace = isTrusted ? workspace : ({} as Settings);
```

If the folder isn't trusted, the entire `Workspace`-scope config — including `telemetry` — is
silently dropped, the same class of surprise as Codex's project-local `.codex/` restriction
(DATA-CODEX.md §2), just gated on trust rather than path. Trust can come from an interactive
"Do you trust this folder?" prompt, a per-path entry in `~/.gemini/trusted_folders.json`, or the
`GEMINI_CLI_TRUST_WORKSPACE=true` / `false` env var (`packages/core/src/utils/trust.ts`) — the
latter is what made this capture scriptable without an interactive prompt. **This only matters for
project-level config** — a personal `~/.gemini/settings.json` is always trusted (`User` scope isn't
gated).

**Endpoint path handling** — also resolved differently than Codex, and version-sensitive:

- `sdk.ts`'s HTTP branch has a `buildUrl()` helper that appends `v1/traces`/`v1/logs`/`v1/metrics`
  to the configured `otlpEndpoint` automatically — so a bare collector base URL is correct, unlike
  Codex. **Confirmed live**: the capture's `otlpEndpoint` was the bare `http://127.0.0.1:4318` and
  the collector's receiver correctly saw `POST /v1/logs`.
- This is a fix for a real upstream bug,
  [`google-gemini/gemini-cli#15581`](https://github.com/google-gemini/gemini-cli/issues/15581),
  resolved on `main` as read 2026-09-17 — **don't assume every installed version has it.**

`logPrompts` defaults to `false`. The capture ran with it `true` deliberately, to observe the real
shape of the opt-in fields (§6) — that shape turned out to matter far more than expected.

## 3. Envelope

| Where | Key | Confirmed value |
|---|---|---|
| resource | `service.name` | `gemini-cli` |
| resource | `service.version` | `v24.14.1` — this is the **Node.js runtime version**, not gemini-cli's own version (source: `SemanticResourceAttributes.SERVICE_VERSION: process.version`). Confirmed live; do not read this as "gemini-cli 24.14.1". |
| resource | `host.name`, `process.executable.path`, `process.command_args`, `process.owner` | present, and identifying (hostname, absolute home-directory paths, OS username) — scrubbed from the fixture |
| per-event | `session.id`, `installation.id`, `interactive`, `auth_type` | confirmed present on every single record, not just some |
| per-event | `user.email` | **absent in this capture** — the session used `GEMINI_API_KEY` auth, and `getCommonAttributes()` only adds `user.email` when a cached Google account exists (source: `userAccountManager.getCachedGoogleAccount()`). OAuth-personal sessions would very likely still include it. `REJECTED_ATTRIBUTE_KEYS` rejects it unconditionally regardless of auth mode. |
| record | `timeUnixNano` / `observedTimeUnixNano` | real, non-zero nanosecond values in this capture — no evidence of a Codex-style zeroed `timeUnixNano`. The builder still prefers `event.timestamp` defensively (§5). |

Gemini CLI sets **no `project_id` resource attribute**, so project attribution must use the
`X-Aixle-Insights-Project-Id` header — same as Codex, not independently re-verified live (no
project-scoped ingest token was used for this capture) but unchanged from the source read.

## 4. Events

11 distinct `event.name` values observed live in a two-turn session (full list in the fixture); the
mapped subset plus the two previously-undocumented ones this capture surfaced:

| `event.name` | Carries | → `event_type` |
|---|---|---|
| `gemini_cli.config` | `model: "auto"` (the CLI reports the routing mode, not a resolved model — confirmed live), `approval_mode`, `sandbox_enabled`, `log_user_prompts_enabled`, `api_key_enabled` | `other` |
| `gemini_cli.user_prompt` | `prompt_length`, `prompt_id`, `prompt` (opt-in) | `user_prompt` |
| `gemini_cli.tool_call` *(synthetic — not triggered live)* | `function_name`, `decision`, `prompt_id`, `function_args` (opt-in) | `tool_use` |
| `gemini_cli.api_request` | `model`, `prompt_id`, `role`, `request_text` (opt-in — see §6) — a pre-flight event, **no tokens** | `transport` — same "connection-level, not an application action" reasoning as Codex's bare `codex.api_request` (AIX-774) |
| `gemini_cli.api_response` | **all token counts** (see §5), `role`, `finish_reasons`, `response_text` (opt-in — see §6) | `api_request` — **the only token-bearing event**. Since FLOW-358 the reply (the candidates' text parts, not thought parts) is read out of `response_text` as `assistant_text` for the risk scan, and `response_text` never reaches metadata; on Aixle Flow's relay the reply is also its own `assistant_response` row |
| `gemini_cli.api_error` | `error`/`error.message` (duplicated under both names, confirmed live), `error.type`, `status_code`, `duration_ms`, `prompt_id`, `role` | `api_error` |
| `gen_ai.client.inference.operation.details` | same-turn **duplicate** — see the double-emission finding below | `semantic_duplicate` — its own type, not `transport` or `other`, since it's not connection-level, it's a full attribute-mirror of the real call |
| `gemini_cli.model_routing` | `decision_model`, `decision_source`, `reasoning` (**rejected — see §6**) | `model_routing` — fires roughly once per turn, analytically useful, unlike the CLI's true one-shot lifecycle events below |
| `gemini_cli.file_operation` *(not in the ticket or the initial source pass — found live: a real file read)* | `operation`, `lines`, `mimetype`, `extension`, `programming_language`, `tool_name` → renamed `gemini_tool_name` in metadata | `edit` — matches the existing semantic already used elsewhere in the enum |
| `gemini_cli.keychain.availability` *(not in the ticket or the initial source pass — found live)* | `available: bool` | `other` |
| `gemini_cli.token_storage.initialization` *(same)* | `type`, `forced: bool` | `other` |
| `gemini_cli.chat_compression` *(synthetic — not triggered live)* | `tokens_before`, `tokens_after` | `compaction` |
| `end_session` *(synthetic — the session was never cleanly ended)* | `session_id` | `other` — ships without the `gemini_cli.` prefix |
| everything else (20+ more names cataloged from source: `slash_command`, `rewind`, `loop_detected`, extension events, `startup_stats` — confirmed live, `ripgrep_fallback` — confirmed live, etc.) | varies, none carry tokens | `other` (default fallback) |

**`transport`/`semantic_duplicate`/`model_routing`/`edit` were chosen from real distribution, not
guessed upfront.** A first live capture landed everything except `api_response`/`api_error`/
`user_prompt`/`tool_call`/`chat_compression` under generic `other`, and a second, longer session
showed the real shape of that bucket: `gen_ai.client.inference.operation.details` alone was half of
every `other` row (fires once per real API call, doubling total event volume), `gemini_cli
.api_request` and `.model_routing` each roughly once per turn, versus `config`/`startup_stats`/
`keychain.availability`/`token_storage.initialization`/`ripgrep_fallback` each firing once per
*session* — a real volume/value split, not a hypothetical one, that justified four events
graduating out of `other` and left the true one-shot lifecycle signals alone (AIX-775's own
enum migration adds `semantic_duplicate`/`model_routing`; `transport`/`edit` already existed from
AIX-774/earlier tools).

**The double-emission finding — confirmed live, exactly as source predicted.** A two-turn session
produced exactly 10 `gen_ai.client.inference.operation.details` records against 5
`gemini_cli.api_request` + 2 `gemini_cli.api_response` + 3 `gemini_cli.api_error` = 10 — a 1:1
match. One of the captured `gen_ai.*` records shares its `event.timestamp` with a captured
`gemini_cli.api_response` and carries `gen_ai.usage.input_tokens: 3029` /
`gen_ai.usage.output_tokens: 34`, identical to that response's `input_token_count`/
`output_token_count`. `GeminiCliEventBuilder#token_params` gates on `event_name ==
"gemini_cli.api_response"` exactly — confirmed this is the only thing standing between correct
billing and doubling every Gemini CLI org's tokens.

**`role` distinguishes internal calls from the user-facing response — not in the ticket or the
initial source pass, found live.** A single `prompt_id` can span multiple `gemini_cli.api_response`/
`.api_request`/`.api_error` events with different `role` values:

- `"main"` — the user-facing response.
- `"utility_router"` — gemini-cli's own internal numerical classifier deciding which real model
  should handle the turn (see `gemini_cli.model_routing`'s `decision_source:
  "agent-router/NumericalClassifier (Default)"`).
- `"utility_summarizer"` — an internal end-of-session summarizer call (captured mid-abort in this
  session, with `prompt_id: "session-summary-generation"` — see below).

`role` is not rejected; it rides into `metadata` and is a genuinely useful join/analysis field for
telling a cheap internal call apart from the turn a user actually waited on.

**`prompt_id` is not always `{session.id}########{n}`-shaped.** The aborted `utility_summarizer`
call used the semantic literal `"session-summary-generation"` instead. Nothing in the builder
parses or validates this format, so this is a documentation note, not a bug — but don't build
future tooling that assumes the shape is fixed.

`end_session` remains the un-prefixed wire-format quirk described in the source-only pass (no
`EVENT_*` constant for it, exact-match only in `EVENT_TYPE_MAP`) — not independently re-confirmed
live since the capture session was never cleanly ended.

## 5. Token mapping

All on `gemini_cli.api_response` only (§4).

| Gemini attribute | Destination |
|---|---|
| `input_token_count` | `tokens_in` (raw — see the cache-inflation correction below) |
| `output_token_count` | `tokens_out` |
| `cached_content_token_count` | `cache_read_tokens` |
| `thoughts_token_count` | `metadata` — no column yet, AIX-754 owns that decision |
| `tool_token_count` | `metadata` |
| `total_token_count` | `metadata` — sanity-check field, not billed directly |
| `finish_reasons`, `role` | `metadata` |

**Correction from the source-only pass: `cached_content_token_count` IS inflated inside
`input_token_count`, not additive — confirmed live, and this was a real, shipped bug until this
capture caught it.** A real captured turn: `input_token_count: 19752`,
`cached_content_token_count: 16301`, `output_token_count: 13`, `thoughts_token_count: 359`,
`total_token_count: 20124`. Note `19752 + 13 + 359 == 20124` exactly — the cached count is a
*subset* of the 19752, the same relationship as Codex's `cached_token_count`/`input_token_count`
(DATA-CODEX.md §5). The builder now emits `base_input_tokens = input_token_count -
cached_content_token_count` when cache is present, the contract
`ToolEvents::Upsert#normalize_cache_inflated_tokens!` reads to deflate `tokens_in` back to the
uncached remainder. **Before this fix, the builder would have double-priced the cached prefix as
soon as Gemini cache-read pricing was added to `ModelPricingService`** — it isn't yet (no
`cache_read` rate on any `gemini-3*` `MODEL_PRICING` entry), so the dollar-cost impact was latent,
not yet live, but the raw `tokens_in` column was already wrong for anyone reading it directly.

`cost_usd` is **not** set by the builder — `Upsert#enrich_cost!` prices from tokens via
`ModelPricingService`. **Real observed model slugs, neither of which matches the ticket's assumed
default:** `gemini-3.1-flash-lite` (an internal `utility_router` call) and `gemini-3.5-flash` (the
`main` response) — not `gemini-3-pro`. Both fall through to `MODEL_PRICING`'s generic `gemini-3`
catch-all (the Flash rate, $0.50/$3.00 per Mtok) rather than the more specific `gemini-3-pro`/
`gemini-3.1-pro`/`gemini-3-flash` patterns, since neither literal slug is a substring match for
those. The catch-all worked exactly as designed (avoided the "silently defaults to $1/$3" failure
Codex's gpt-5 family hit) but the per-slug accuracy is approximate — `flash-lite` tiers are
typically priced below standard `flash` at Google, and this hasn't been independently confirmed.

## 6. Privacy

Rejected outright (`GeminiCliEventBuilder::REJECTED_ATTRIBUTE_KEYS`):

| Key | Why |
|---|---|
| `user.email` | rides on every event via `getCommonAttributes()` when a Google account is cached (absent for `GEMINI_API_KEY` auth — confirmed live; expect it present for OAuth-personal sessions) |
| `function_args` | the tool call's arguments — opt-in upstream (`logPrompts`), rejected defensively regardless |
| `mcp_server_name` | internal topology, mirrors Codex's `mcp_server` precaution |
| `reasoning` | **found live, not anticipated from source**: `gemini_cli.model_routing`'s `reasoning` field is *not* gated behind `logPrompts` the way `prompt`/`response_text`/`function_args` are — a real captured value read `"This is a non-actionable test prompt requiring no work."`, directly paraphrasing prompt content even with prompt capture off. Rejected unconditionally. |
| `ingest_channel`, `project_id` | server-stamped; a client value must never win |

**`logPrompts` exposes far more than "the prompt" — confirmed live, a real finding this ticket
didn't anticipate.** With `logPrompts: true`:

- `gemini_cli.api_request`'s `request_text` is not the user's typed message — it's the **entire
  constructed model request**, including an auto-injected `<session_context>` block containing
  the **full workspace directory tree** (every file and folder name gemini-cli's own context
  builder discovered, up to 200 entries), OS platform, current date, and only then the actual user
  text. Enabling `logPrompts` on a real project leaks its file/folder structure into every
  captured request, not just chat content.
- `gemini_cli.api_response`'s `response_text` is the **entire raw Gemini API response JSON**
  (potentially an array of several stream chunks), including internal "thinking" text and a
  `thoughtSignature` field carrying a multi-kilobyte base64 blob per response — not just the final
  visible answer text.

This substantially strengthens the case for keeping `logPrompts: false` as the default in the
setup dialog (already the case) and for being explicit in that UI copy that enabling it captures
more than a literal prompt/response pair.

`prompt` is renamed to `prompt_text` by the base class. `prompt_id` and `prompt_length` are kept —
counts and join keys, not content. `gemini_cli.tool_call.metadata` can carry a tool's raw response
data wholesale when `logPrompts` is on (source: `ToolCallEvent` merges `call.response.data`); when
off, it's filtered upstream to a safe-keys allowlist. Not independently re-verified live (no tool
call fired in this session — that record in the fixture is still synthetic).

The Gemini attribute literally named `tool_name` (only on `gemini_cli.file_operation`) is renamed
to `gemini_tool_name` in metadata, mirroring `CodexEventBuilder`'s identical precaution. Not
observed live (no file-operation event fired), still source-derived.

## 7. Join keys

- `prompt_id` — the turn; present on `gemini_cli.api_response`/`.api_request`/`.api_error`/
  `.user_prompt`/`.tool_call`, absent on the `gen_ai.*` semantic duplicate. Not always
  `{session.id}########{n}`-shaped (§4).
- `session.id` — the CLI session; present on every event.
- `installation.id` — the machine/install, not the session.
- `role` — distinguishes `main`/`utility_router`/`utility_summarizer` calls sharing one `prompt_id`
  (§4) — a join/filter key worth using alongside the other three.

All kept in metadata. There is no package channel for Gemini CLI, so `PackageOtlpDedupJob` does not
apply; `ingest_channel: "otlp"` is stamped so AIX-771 can pick it up later.

## 8. Detection

Gemini CLI registers `OTEL_SERVICE_NAMES = gemini-cli` (confirmed live — a single, stable name) and
`OTEL_EVENT_NAME_PREFIXES = gemini_cli.` — steps 2a and 2b of the AIX-773 dispatch order
([`DATA-CURRENT.md` §16](./DATA-CURRENT.md#16-otlp-ingest--builder-dispatch-order)).
`EVENT_TYPE_MAP` doubles as `OTEL_EVENT_NAMES`, so the two exact-match exceptions the prefix would
miss (`end_session`, the `gen_ai.*` semantic duplicate) are still recognised.

Gemini CLI registers **no** `OTEL_PROVIDER_NAMES`. **Confirmed live**: `gen_ai.provider.name` is
set to `"gcp.gen_ai"` on the semantic-duplicate events — a value generic enough (GCP's own
umbrella gen-AI namespace, not Gemini-specific) that registering it would risk hijacking other
GCP-backed producers, the same trap Codex avoids with `provider_name = OpenAI`. Leaving it
unregistered was the right call.

## 9. Open questions

- **Only two turns from one short session were captured.** `gemini_cli.tool_call`,
  `gemini_cli.chat_compression`, and `end_session` remain source-derived synthetic in the fixture —
  no tool call, context compaction, or clean session end happened in this session. A longer capture
  (a multi-turn session that invokes a tool and runs long enough to compact context) would let
  these three graduate to confirmed.
- **Real per-slug pricing for `gemini-3.1-flash-lite` and `gemini-3.5-flash`** — currently priced
  via the generic `gemini-3` catch-all (Flash rate), not confirmed against Google's actual
  per-token rate for these specific sub-versions.
- **Does the `gen_ai.client.inference.operation.details` semantic duplicate fire on every gemini-cli
  version in the wild, or only recent ones?** Confirmed present in v24.14.1's bundled runtime; no
  version guard was found in the `loggers.ts` source, but that doesn't rule out an older release
  lacking `toSemanticLogRecord` entirely.
- **gRPC header passthrough is unverified** — only the HTTP exporter path was tested, live and
  synthetically.
- **`error.message`/`error`, `model_name`/`model`, `duration`/`duration_ms` are genuinely
  duplicated attribute pairs on `gemini_cli.api_error`** (confirmed live, matches source) — nothing
  reads or reconciles the pairs today; harmless redundancy, not a bug, but worth knowing before
  building anything that assumes one name is canonical.
- **`finish_reasons` may arrive as an OTLP `arrayValue`, which `EventBuilder.flat_record_attributes`
  does not parse** (it only reads `stringValue`/`intValue`/`doubleValue`/`boolValue`) — the debug
  exporter's console output showed it as a `Slice([...])`, which is ambiguous evidence for the
  actual wire encoding. If it is genuinely `arrayValue`-encoded, `metadata["finish_reasons"]` would
  silently come back `nil` rather than raising. Not billing-critical (no token/cost field depends
  on it), so not fixed here — flagged for whoever next touches `flat_record_attributes` for any
  producer, since a fix there is shared infrastructure, not Gemini-CLI-specific.

## 10. Sources

- [`packages/core/src/telemetry/types.ts`](https://github.com/google-gemini/gemini-cli/blob/main/packages/core/src/telemetry/types.ts),
  [`sdk.ts`](https://github.com/google-gemini/gemini-cli/blob/main/packages/core/src/telemetry/sdk.ts),
  [`loggers.ts`](https://github.com/google-gemini/gemini-cli/blob/main/packages/core/src/telemetry/loggers.ts) —
  event shapes and the dual-emission call sites.
- [`packages/cli/src/config/settingsSchema.ts`](https://github.com/google-gemini/gemini-cli/blob/main/packages/cli/src/config/settingsSchema.ts),
  [`packages/cli/src/config/settings.ts`](https://github.com/google-gemini/gemini-cli/blob/main/packages/cli/src/config/settings.ts),
  [`packages/core/src/utils/trust.ts`](https://github.com/google-gemini/gemini-cli/blob/main/packages/core/src/utils/trust.ts) —
  the `TelemetrySettings` shape and the workspace-trust gate on project-level config.
- [`google-gemini/gemini-cli#11802`](https://github.com/google-gemini/gemini-cli/issues/11802) —
  "Add OTLP headers for telemetry," open, unimplemented.
- [`google-gemini/gemini-cli#15581`](https://github.com/google-gemini/gemini-cli/issues/15581) —
  "OTLP HTTP Exporter sends to `/` instead of `/v1/{signal}` paths," fixed on `main`.
- **The live capture itself**: `gemini-cli` v24.14.1 (bundled Node runtime), macOS arm64,
  2026-09-17, `GEMINI_API_KEY` auth, via this repo's own `db90-otel-collector`. Raw records
  extracted from `docker compose logs otel-collector`'s `debug`-exporter output. Not published
  anywhere external; the scrubbed, merged result is
  [`packages/api/spec/fixtures/otel/gemini-cli-otlp-logs.json`](../../packages/api/spec/fixtures/otel/gemini-cli-otlp-logs.json).
