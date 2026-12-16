# EVENT-CONTRACT.md: the canonical event contract

> **Normative document.** This file defines the single canonical event shape every collector MUST produce and every aggregation / UI read MUST consume. It describes the target state, not the current code. When the code disagrees with this contract, the code is the gap, and the delta is tracked in [`EVENT-CONTRACT-GAP.md`](./EVENT-CONTRACT-GAP.md).
>
> This is the inverse of [`DATA-CURRENT.md`](./DATA-CURRENT.md), which is descriptive ("code wins"). Here the contract wins, and current-state / migration order / follow-up tickets live in the companion GAP document.
>
> Tickets: AIX-754 (contract), AIX-776 (v2 migration of `tool_events`). Related: AIX-719 (billing), AIX-742 (Claude Code OTLP receiver), AIX-724 (cross-channel dedup), AIX-725 (repository_ids), AIX-752 (cache tokens at ingest), AIX-640 (privacy).
>
> Keywords "MUST", "MUST NOT", "SHOULD", "MAY" follow RFC 2119.

---

## Table of contents

1. [Scope and principles](#1-scope-and-principles)
2. [Relationship to CloudEvents](#2-relationship-to-cloudevents)
3. [The canonical event, field by field](#3-the-canonical-event-field-by-field)
4. [Metadata: pinned keys](#4-metadata-pinned-keys)
5. [Privacy: forbidden content](#5-privacy-forbidden-content)
6. [OTLP conventions](#6-otlp-conventions)
7. [Per-channel mapping rules](#7-per-channel-mapping-rules)
8. [Deduplication identities](#8-deduplication-identities)
9. [Cost: weight versus truth](#9-cost-weight-versus-truth)
10. [Evolution rules](#10-evolution-rules)
11. [References](#11-references)

---

## 1. Scope and principles

One record type, regardless of source. A developer machine (npm package, MCP, local agent) speaks OTLP into the ingestion engine; server-side integrations (Anthropic Admin, Cursor Admin, Bedrock, OpenRouter, GitHub, Jira) follow vendor APIs. All normalization, attribution and calculation happen server-side. The engine MUST NOT care whether an event arrived via OTLP, the package, a webhook or a scheduled sync.

Five principles the contract enforces:

1. **One shape, many sources.** Every collector maps into the same 24-field event. New collectors produce these fields; they do not invent their own mapping.
2. **Server owns normalization.** Provenance (`ingest_channel`), principal resolution, cost class and aggregation level are stamped or resolved server-side, not trusted from the wire.
3. **Money comes from billing, not token math.** Client-supplied `cost_usd` is a usage signal and an allocation weight, never an invoice value. Billed cost lives in the billing plane, not on the event.
4. **Duplicates are resolved, not summed.** A user MAY be on the package and an OTLP exporter and a provider sync at once. The contract names a canonical dedup key so the same activity is counted once.
5. **Metadata, never content.** Commit hash, branch name and commit message MAY ride on the event. Prompt text, file contents, raw API bodies, absolute paths and secrets MUST NOT.

---

## 2. Relationship to CloudEvents

This contract already embodies the same design the industry converged on for multi-source event pipelines. The shape below was derived from our own requirements, and it independently lands on the principles that mature systems treat as the gold standard: a typed metadata envelope, idempotency via `id + source`, a versioned schema, and the rule that anything routing or dedup depends on is a first-class attribute rather than buried in a payload blob.

The CNCF [CloudEvents](https://cloudevents.io/) specification is the canonical statement of that pattern, and it is what production event buses build on: AWS EventBridge, Knative Eventing, Azure Event Grid, Google Cloud Eventarc, and Alibaba EventBridge all speak CloudEvents natively. Our contract is a domain specialization of the same model. The one place we deliberately differ is the physical layout: we keep a **flat relational shape** because the sink is an analytical Postgres table, not a message broker, so there is no transit envelope to route on.

Mapped onto that vocabulary, our fields cover every CloudEvents required attribute:

| CloudEvents attribute | Canonical field | Note |
|---|---|---|
| `specversion` | `schema_version` | contract/format version |
| `id` | `id` (row identity) + `prompt_id` (dedup identity) | server PK is the row id; `prompt_id` is the cross-channel idempotency key |
| `source` | `ingest_channel` | which channel produced the event |
| `type` | `event_type` | what happened |
| `time` | `occurred_at` | event time |
| `dataschema` | reference to [`event.v2.schema.json`](../../packages/api/schemas/event.v2.schema.json) | machine-readable payload schema |

We do not wrap the payload in a nested `data` object; the "envelope" attributes and the "data" attributes live on one flat record, validated by one JSON Schema. The takeaway is not that we follow CloudEvents, but that a contract built from our own needs matches what the CloudEvents ecosystem standardized, which is a signal the shape is sound.

---

## 3. The canonical event, field by field

24 fields. `SoT` = source of truth. `Privacy` classes: **P0** operational/non-personal, **P1** identifier that MAY be personal, **P2** sensitive, allowed only under explicit configuration.

### 3.1 Identity and provenance

| Field | Type | Required | Allowed values | SoT | Privacy | Description |
|---|---|---|---|---|---|---|
| `id` | uuid | yes | server-generated | server | P0 | Row identity. Server-assigned, not client-supplied. |
| `ingest_channel` | enum | yes | `package`, `mcp`, `otlp`, `provider_sync`, `webhook`, `cloudwatch`, `other` | server | P0 | Which channel produced the event. Server-stamped by every writer. MUST NOT be trusted from the wire. `other` = channel could not be determined; it is the only value legacy rows may carry when it cannot be inferred. New writers MUST NOT emit `other` except for sources with no dedicated channel yet. |
| `schema_version` | string | yes | `v2` (current), `v1` (legacy) | contract | P0 | Contract version. `v2` = this contract, stamped by every writer on every new event. `v1` = legacy: rows written before the contract existed. They are migrated in place (columns backfilled, see 10.1) and never rewritten to `v2`, so `v1` stays a permanent marker of pre-contract data. |
| `prompt_id` | string | no | opaque | collector | P1 | Canonical tool-agnostic dedup key. Single value on every channel. See section 8. |
| `occurred_at` | timestamptz | yes | RFC 3339 | collector | P0 | Event time. Part of the primary key. |

### 3.2 Principal

| Field | Type | Required | Allowed values | SoT | Privacy | Description |
|---|---|---|---|---|---|---|
| `organization_id` | uuid | yes | existing org | server | P0 | Owning organization. Always present. |
| `user_id` | uuid | no | existing user | server | P1 | Resolved actor. Absent for shared/service keys. |
| `principal_resolution` | enum | yes | `native`, `inferred`, `unresolved` | server | P0 | How `user_id` was resolved. `native` = direct id; `inferred` = correlated from a signal; `unresolved` = a signal was present but did not resolve, or none was present. |

### 3.3 Context

| Field | Type | Required | Allowed values | SoT | Privacy | Description |
|---|---|---|---|---|---|---|
| `project_id` | uuid | no | existing project | server | P0 | Project association. |
| `repository_id` | uuid | no | existing repository | server | P0 | Primary repository (singular). Multi-repo is a read-side filter, not a per-event array. |

### 3.4 Activity

| Field | Type | Required | Allowed values | SoT | Privacy | Description |
|---|---|---|---|---|---|---|
| `tool_name` | enum | yes | tool_name enum (single source of truth, section 10) | contract | P0 | Producing tool. |
| `event_type` | enum | yes | event_type enum (single source of truth, section 10) | contract | P0 | What happened. |
| `model` | string | no | normalized model id | server | P0 | Normalized model name. |
| `aggregation_level` | enum | yes | `raw`, `conversation` | server | P0 | `raw` = one measured event; `conversation` = collapsed by session or dialog id. Grains are never mixed in a read. |

### 3.5 Usage

Unit suffixes are part of the name: `_tokens`, `_ms`.

| Field | Type | Required | Allowed values | SoT | Privacy | Description |
|---|---|---|---|---|---|---|
| `tokens_in` | int | yes | >= 0 | collector | P0 | Base (uncached) input tokens. Cache reads are counted separately, not folded in. |
| `tokens_out` | int | yes | >= 0 | collector | P0 | Output tokens. |
| `tokens_total` | int | yes | >= 0 | server | P0 | Convenience total. |
| `cache_read_tokens` | int | yes | >= 0, default 0 | collector | P0 | Tokens served from the provider cache. |
| `cache_write_tokens` | int | yes | >= 0, default 0 | collector | P0 | Tokens written to the provider cache. Single authoritative counter. See the reserved TTL slots below. |
| `duration_ms` | int | no | >= 0 | collector | P0 | Wall-clock duration. |

**Reserved (not active in v2):** `cache_write_5m` and `cache_write_1h` (TTL-split of `cache_write_tokens`). No source emits a TTL breakdown today, and the OTLP semantic conventions do not split cache-write by TTL either, so these slots are reserved and `cache_write_tokens` stays authoritative. Rationale and the upstream dependency are tracked in the GAP document.

### 3.6 Cost

Unit suffix `_usd` is part of the name.

| Field | Type | Required | Allowed values | SoT | Privacy | Description |
|---|---|---|---|---|---|---|
| `cost_usd` | numeric(10,6) | no | >= 0 | collector or server | P0 | Usage signal and allocation weight. Never a billed value. See section 9. |
| `cost_source` | enum | yes | `client`, `server_estimated` | server | P0 | Whether `cost_usd` was client-supplied or server-computed. Distinct from the billing plane's own cost class (section 9). Reserved: a client MUST NOT be able to forge this. |

### 3.7 Envelope and lifecycle

| Field | Type | Required | Allowed values | SoT | Privacy | Description |
|---|---|---|---|---|---|---|
| `metadata` | object | no | closed set, section 4 | mixed | mixed | Pinned semi-structured keys. `additionalProperties: false`. |
| `created_at` | timestamptz | yes | RFC 3339 | server | P0 | Server ingest time. |

**Deliberately excluded** (with reason): `event_id` client-supplied (the server `id` is the identity), `cost_basis` (no meaning in the model), `collector` / `collector_version` (source is `ingest_channel`, format evolution is `schema_version`), `tool_category` (derivable from `tool_name` at read time), `repository_ids[]` per-event (multi-repo is a read-side filter), `observed_at` (no late-arrival case today; `occurred_at` covers event time and is in the primary key).

### 3.8 Entity relationships

The canonical event is `tool_events`. It carries the 24 fields above, references four owning entities, and is referenced by the content, dedup and audit tables. The billing plane consumes it by aggregation, not by a foreign key.

```mermaid
erDiagram
    organizations ||--o{ tool_events : "owns (required)"
    users |o--o{ tool_events : "actor (nullable)"
    projects |o--o{ tool_events : "context"
    repositories |o--o{ tool_events : "context (singular)"

    tool_events ||--o| event_texts : "opt-in content"
    tool_events ||--o{ audit_logs : "audited by"
    tool_events ||--o| connector_event_dedup : "self-dedup key"
    tool_events }o..o{ billing_line_items : "aggregated into (logical, not FK)"

    tool_events {
        uuid id PK "row identity"
        timestamptz occurred_at PK "event time"
        uuid organization_id FK "required"
        uuid user_id FK "nullable"
        uuid project_id FK
        uuid repository_id FK "singular"
        enum ingest_channel "package|mcp|otlp|provider_sync|webhook|cloudwatch|other"
        string schema_version "v2 current, v1 legacy"
        string prompt_id "canonical dedup key"
        enum principal_resolution "native|inferred|unresolved"
        enum tool_name
        enum event_type
        string model
        enum aggregation_level "raw|conversation"
        int tokens_in "base uncached"
        int tokens_out
        int tokens_total
        int cache_read_tokens
        int cache_write_tokens "single; 5m/1h reserved"
        int duration_ms
        numeric cost_usd "weight, not invoice"
        enum cost_source "client|server_estimated"
        jsonb metadata "closed set, additionalProperties:false"
        timestamptz created_at
    }

    event_texts {
        uuid tool_event_id PK "FK to tool_events"
        timestamptz occurred_at PK
        text user_text "opt-in only"
        text assistant_text "opt-in only"
    }

    connector_event_dedup {
        bigint id PK
        uuid organization_id
        string unique_key
        string unique_value
        uuid tool_event_id FK
    }

    billing_line_items {
        uuid id PK
        uuid organization_id FK
        string cost_source "billed|derived, distinct from the event cost_source"
        jsonb token_breakdown
    }
```

Notes: the primary key is composite (`id`, `occurred_at`). Content lives only in `event_texts` under the opt-in capture path, never on the event. The billing plane's `cost_source` (`billed`, `derived`) is a different field from the event's `cost_source` (`client`, `server_estimated`); see section 9.

---

## 4. Metadata: pinned keys

`metadata` is a **closed** object (`additionalProperties: false`). Every allowed key is listed here. A new key is an additive change that bumps `schema_version` and lands in the schema in the same change (section 10). Channel-specific extensions are not permitted as free-form keys.

### 4.1 Session and conversation identity

| Key | Type | Description |
|---|---|---|
| `session_id` | string | Session or dialog id; the basis for `aggregation_level: conversation`. |
| `parent_session_id` | string | Parent session for derivative events. |
| `tool_use_id` | string | Id of a specific tool use. |
| `tool_name_inner` | string | Nested tool (sub-agent or MCP call). |

### 4.2 Correlation and secondary dedup

| Key | Type | Description |
|---|---|---|
| `request_ids` | string[] | Provider request ids on the package channel; a secondary OTLP correlator. `prompt_id` is the primary key. |
| `message_ids` | string[] | Message ids for the Bedrock-to-package join. |
| `external_id` | string | Provider-sync natural key for connector self-dedup. |
| `identity_arn` | string | AWS ARN principal signal (Bedrock sources only). |

### 4.3 Risk and sanitization

| Key | Type | Description |
|---|---|---|
| `risk_level` | string | Classification result. |
| `risk_score` | number | Numeric risk score. |
| `risk_categories` | string[] | Matched risk categories. |
| `scannable` | boolean | Whether the event falls under server-side scanning (the trust boundary). |

### 4.4 Git context

| Key | Type | Description |
|---|---|---|
| `commit_hash` | string | Allowed on the wire. |
| `branch_name` | string | Allowed on the wire. |
| `commit_message` | string | Org-configurable sanitization: raw, truncated or hashed. Default truncated. |

### 4.5 Pricing detail and debug provenance

| Key | Type | Description |
|---|---|---|
| `cost_model` | string | Which pricing model was applied. |
| `otel_event_name` | string | Original OTLP `event.name`, retained for debugging. |

### 4.6 Keys that MUST NOT appear in metadata

> Implementation status (AIX-776): `ToolEvents::Upsert` removes `ingest_channel`, `cost_source`, `prompt_id` (and its OTLP spellings) and the cache token keys from `metadata` after promoting them. The retired keys below and the rest of the closed key set are not enforced yet.

- `ingest_channel`, `cost_source`, `prompt_id` are first-class columns. They MUST NOT be duplicated into `metadata`.
- `cache_read_tokens`, `cache_write_tokens` are first-class columns. They MUST NOT be mirrored into `metadata`.
- `prompt_text`, `assistant_text`, `prompt`, `response`, `system_prompt`, `messages` are content. They MUST NOT appear on the event (section 5).
- `transcript_source` is retired. The source is already carried by `ingest_channel`.

---

## 5. Privacy: forbidden content

The event carries metadata, never content. The following MUST NOT appear anywhere on the event, including inside `metadata`:

- Prompt text, assistant/response text, system prompts, raw message arrays.
- File contents, absolute filesystem paths.
- Raw API request or response bodies.
- Tokens, secrets, credentials, API keys.
- Personal email in a raw activity attribute (resolved to `user_id` server-side instead).

Content capture is a separate, explicit, opt-in path: user and assistant text are stored in the dedicated `event_texts` store, gated by configuration, and are never part of the canonical event. A receiver MUST reject or strip these attributes rather than rename and persist them.

---

## 6. OTLP conventions

OTLP is the client-side channel. The canonical namespace is **`aixle.*`** (owned, stable). `gen_ai.*` and vendor `claude_code.*` are **inbound dialects we coalesce from**, not the canonical shape: as of 2026-09 none of the OTLP GenAI attributes are Stable and several have been renamed more than once, so the contract MUST NOT treat them as a fixed reference.

### 6.1 Signals

| Signal | Carries | v2 posture |
|---|---|---|
| logs / events | per-occurrence activity | accepted and persisted |
| metrics | pre-aggregated counters | accepted, persistence posture is an open question |
| spans | LLM requests | accepted |

### 6.2 Attribute mapping

Reuse `gen_ai.*` where semconv covers it, coalescing into canonical fields; introduce `aixle.*` for everything semconv lacks (lines added or removed, tool calls, sub-agents, repository ids, cache tiers, session ids).

> **AI-authored lines — not planned (AIX-780).** The `aixle.*` lines-added/removed attributes stay in the contract for consumers that need them, but the billing dashboard is **not** one of them and is no longer a reason to require them. The only source for AI-authored line counts is a vendor estimate (`usage_report/claude_code`) that is Claude Code-only, not comparable across tools, and cannot be reconciled against billed cost — so it is deliberately not built, not ingested, and not shown next to spend. Changed-line counts on the dashboard come from our own SCM data instead (AIX-781), which is activity, never a dollar figure.

| Canonical field | Inbound OTLP attribute (coalesced) |
|---|---|
| `model` | `gen_ai.request.model` |
| `tokens_out` | `gen_ai.usage.output_tokens` |
| `cache_read_tokens` | `gen_ai.usage.cache_read.input_tokens` |
| `cache_write_tokens` | `gen_ai.usage.cache_write.input_tokens` (single; no TTL split) |
| `prompt_id` | `aixle.prompt.id` (canonical) coalesced from vendor `prompt.id` |
| `schema_version` | `aixle.schema.version` |
| `principal_resolution` | server-derived (not supplied by OTLP) |
| `aggregation_level` | server-derived (not supplied by OTLP) |

### 6.3 The input-token correction

`gen_ai.usage.input_tokens` is specified to include cached tokens. Canonical `tokens_in` is base/uncached. Therefore a collector or the receiver MUST compute:

```
tokens_in = gen_ai.usage.input_tokens - cache_read_tokens
```

Mapping `gen_ai.usage.input_tokens` straight into `tokens_in` double-counts cache reads and inflates both usage and derived cost.

### 6.4 Resource attributes and privacy at the receiver

Resource attributes resolve to principal and context: `user.email` and `user.id` resolve to `user_id` server-side, `organization.id` to `organization_id`, `session.id` to `metadata.session_id`. Project association arrives out of band (a request header) when the exporter cannot supply it as a resource attribute.

The receiver MUST reject the forbidden-content attributes from section 5 rather than rename and store them.

---

## 7. Per-channel mapping rules

Every collector maps into the canonical event with the same discipline: `source field -> canonical field -> transform`, and an explicit "dropped" list with the reason. Each channel MUST have the server stamp `ingest_channel`; the collector MUST NOT supply it.

The channels the contract covers:

- npm package / MCP JSON payload
- Claude Code hooks
- Claude Code OTLP
- OpenRouter OTLP
- Provider usage syncs (Anthropic, OpenAI, Copilot, Cursor Admin)
- Bedrock CloudWatch
- Source-control and issue-tracker webhooks (GitHub, GitLab, Bitbucket, Jira, Linear)

Each mapping table uses columns: `source field`, `canonical field`, `transform`, `dropped and why`. The server stamps `ingest_channel` for every channel, so it is omitted from the rows below.

### 7.1 npm package / MCP JSON payload

| Source field | Canonical field | Transform |
|---|---|---|
| `tool_name` | `tool_name` | direct |
| `event_type` | `event_type` | direct |
| `model` | `model` | normalize |
| `tokens_in` | `tokens_in` | base uncached; cache reads counted separately |
| `tokens_out` / `tokens_total` | `tokens_out` / `tokens_total` | direct |
| `cost_usd` | `cost_usd` | weight only; sets `cost_source: client` |
| `occurred_at` | `occurred_at` | direct |
| `project_id` / `repository_id` | `project_id` / `repository_id` | direct |
| `metadata.session_id` | `metadata.session_id` | direct |
| `metadata.prompt_id` | `prompt_id` | promote to first-class dedup key |
| `metadata.request_ids` | `metadata.request_ids` | secondary correlator |
| `metadata.message_ids` | `metadata.message_ids` | direct |
| `metadata.cache_read_tokens` / `cache_write_tokens` | `cache_read_tokens` / `cache_write_tokens` | promote to columns; stop mirroring in metadata |
| `metadata.risk_level` / `risk_categories` / `risk_score` / `scannable` | same keys in `metadata` | direct |

Dropped and why: `metadata.transcript_source` (source is carried by `ingest_channel`); `metadata.claude_session_id` (folded into `session_id`); `metadata.base_input_tokens` / `output_tokens` (duplicates of the token columns); `metadata.prompt_text` / `assistant_text` (content, routed to `event_texts` only, never on the event).

### 7.2 Claude Code hooks

| Source field | Canonical field | Transform |
|---|---|---|
| hook event name | `event_type` | map to the hook event_type values |
| tool name | `tool_name` | `claude_code` |
| tokens, model, duration | usage fields | direct |
| session id | `metadata.session_id` | direct |

Dropped and why: command strings, file paths, and any content attributes (forbidden).

### 7.3 Claude Code OTLP

| Source field | Canonical field | Transform |
|---|---|---|
| `event.name` | `event_type` | via the event-type map |
| (fixed) | `tool_name` | `claude_code` |
| `model` | `model` | normalize |
| `input_tokens` | `tokens_in` | direct: Claude Code reports Anthropic `usage.input_tokens`, which already excludes cache reads and writes (the 6.3 correction applies only to `gen_ai.usage.input_tokens`) |
| `output_tokens` | `tokens_out` | direct |
| `cache_read_tokens` | `cache_read_tokens` | direct |
| `cache_creation_tokens` | `cache_write_tokens` | single counter, no TTL split |
| `cost_usd` | `cost_usd` | weight only |
| `duration_ms` | `duration_ms` | direct |
| `prompt.id` | `prompt_id` | promote to dedup key |
| `session.id` | `metadata.session_id` | direct |

Dropped and why: `REJECTED_ATTRIBUTE_KEYS` at the receiver (user.email, bash_command, full_command, file_path, git_commit_id, body_ref); `prompt` / `response` MUST be rejected, not renamed and stored.

### 7.4 OpenRouter OTLP

| Source field | Canonical field | Transform |
|---|---|---|
| generation id | `prompt_id` | promote to dedup key |
| model | `model` | normalize |
| prompt/completion tokens | `tokens_in` / `tokens_out` | direct |
| reported cost | `cost_usd` | provider-reported; `cost_source: server_estimated` |
| (fixed) | `tool_name`, `event_type` | `openrouter_api`, `api_request` |

Dropped and why: raw request/response bodies (forbidden).

### 7.5 Provider usage syncs (Anthropic, OpenAI, Copilot, Cursor Admin)

| Source field | Canonical field | Transform |
|---|---|---|
| provider natural key | `metadata.external_id` | connector self-dedup key |
| aggregated tokens | `tokens_in` / `tokens_out` / `tokens_total` | direct |
| provider identity | `user_id` or `unresolved` | resolve, else `principal_resolution: unresolved` |
| period | `occurred_at` | period date |
| (fixed) | `tool_name`, `event_type` | per provider |

Dropped and why: seat and org rollup detail beyond the canonical fields; these syncs have no `prompt_id`, so cross-channel dedup relies on channel selection.

### 7.6 Bedrock CloudWatch

| Source field | Canonical field | Transform |
|---|---|---|
| invocation request id | `metadata.request_ids` | correlator |
| identity ARN | `metadata.identity_arn` | principal signal |
| model, tokens | `model`, usage fields | direct |
| (fixed) | `tool_name` | `bedrock_api` |

Dropped and why: CloudWatch envelope metadata not relevant to the event.

### 7.7 Source-control and issue-tracker webhooks (GitHub, GitLab, Bitbucket, Jira, Linear)

| Source field | Canonical field | Transform |
|---|---|---|
| provider natural key (sha, PR id, pipeline id, issue id) | `metadata.external_id` | connector self-dedup key |
| commit hash / branch | `metadata.commit_hash` / `branch_name` | direct |
| commit message | `metadata.commit_message` | org policy: raw, truncated or hashed |
| (fixed) | `tool_name`, `event_type` | per source (github, gitlab, bitbucket, jira, linear; issue, comment, commit, review) |

Dropped and why: file diffs and file contents (forbidden); these channels carry no tokens or cost.

#### 7.7.1 SCM pull/merge requests and changed lines (AIX-781)

Commits, PRs and lines are **activity, never spend**: no writer in this section sets `cost_usd`, and no consumer derives a cost per PR or per line from them.

**Pull/merge requests** are `tool_events` rows with `event_type = "review"` (GitHub PRs, GitLab MRs, Bitbucket PRs), written by the per-repository sync jobs and the PR webhooks through `Scm::PullRequestUpsert`, honouring the connector's `sync_pull_requests` flag.

| Field | Value |
|---|---|
| dedup key (`connector_event_dedup`) | `unique_key` = `pr_number` (GitHub) / `mr_iid` (GitLab) / `pullrequest_id` (Bitbucket); `unique_value` = `"<repository_id>:<number>"`, so PR #7 of two repositories is two rows. Legacy bare-number keys are re-keyed in place. |
| `repository_id`, `project_id` | required; rows without `repository_id` (pre-dedup raw webhook rows) are not counted |
| `occurred_at` | the PR's `created_at` — the period a PR counts in (falls back to `updated_at` only when the provider omits it). A row stored under another timestamp is re-dated by delete + re-insert under the same dedup key. |
| `user_id` | the author resolved to a member by `Scm::AuthorResolver`: the member's linked identity for that tool (`user_tool_accounts.external_username` / `external_user_id`: GitHub login or id, GitLab username or id, Bitbucket account_id or uuid), else a commit in the same sync carrying that identity and a member's git email. Unresolved authors stay `NULL` and surface as `unattributed_prs`, never dropped. A PR webhook carries no commits, so it writes `user_id` only when it resolves the author itself; otherwise it leaves the stored attribution (e.g. one the sync resolved through the commit path) untouched. |
| `metadata` | number (`pr_number` / `mr_iid` / `pullrequest_id`), title, state, `author`, `url`, `created_at`, `merged_at`, `closed_at`, and `additions` / `deletions` when the provider returns them. Bitbucket has no close timestamp: `closed_at` (and `merged_at` for MERGED) is `closed_on` when present, else `updated_on`. |

**Changed lines** ride on `event_type = "commit"` rows as `metadata.additions`, `metadata.deletions`, `metadata.changed_files`. A commit whose stats are not measured carries `metadata.lines_partial = true` and **no** line fields — never a fake `0`. Rollups (`Scm::ActivityQuery`) sum the fields and return `partial: true` on any row or bucket (including `unattributed_lines` / `no_project_lines`) that contains such a commit, so a lower bound is never shown as exact.

**Merge commits (FLOW-145).** A commit with more than one parent (`metadata.parent_count > 1`, including octopus merges) contributes **no** lines: the provider's per-commit diff for it repeats the lines of the merged branch's own commits, so counting both double-counts them. The sync jobs (`Scm::MergeCommit`) store it as an explicit `additions: 0, deletions: 0, changed_files: 0` plus `parent_count`; it still counts as a commit, costs no stats call and none of the 100-call budget, is never `lines_partial`, and stays out of the backfill (an explicit zero is a defined contribution, not a gap). The rule is applied at write time, so every reader of the line fields stays correct. A commit with no parent info (`parent_count` absent), 0 parents (root) or 1 parent (squash, rebase, regular) is unchanged. A merge row stored with real stats before this rule is rewritten to zero on the next sync inside the 30-day window; older rows are not re-read. Parent counts come from GitHub `parents`, GitLab `parent_ids` and Bitbucket `parents`.

| Provider | Source of line stats | Calls per commit |
|---|---|---|
| GitLab | inline `stats` on the commits list (`with_stats`) | 0 |
| GitHub | `GET /repos/{owner}/{repo}/commits/{sha}` | 1 |
| Bitbucket | `GET /repositories/{ws}/{slug}/diffstat/{sha}`, following `next` up to 5 pages (100 files each); more pages than that → `lines_partial` | 1 per page |

**Call budget.** Each sync run spends at most **100 stats calls per repository** (`MAX_STATS_CALLS_PER_REPO`, GitHub and Bitbucket; each diffstat page counts). The sync re-reads a 30-day window (`SYNC_WINDOW`), but a commit whose stats an earlier run already measured keeps them (`Scm::ExistingCommitMetadata`) and costs no call, so the budget is spent only on commits without stats; a re-sync never turns measured stats back into `lines_partial`. PR-correlation fields on commits (`pr_number`, `pr_url`, `pr_state`) are carried over the same way. Commits past the budget, or whose stats call fails, are written `lines_partial`.

**Backfill.** `ScmLineStatsBackfillAllJob` runs twice daily (05:30 and 17:30 UTC) and enqueues `ScmLineStatsBackfillJob` per organization for at most 50 repositories per run; each repository gets the same 100-call budget and only commits without `additions` (never measured, or `lines_partial`) are fetched. Rows still over budget stay `lines_partial` until a later run. Manual run for one organization: `bundle exec rake "backfill:scm_line_stats[<organization_id>]"`.

---

## 8. Deduplication identities

Duplicates across channels are resolved, not summed. For each channel pair the contract names a join key and a precedence rule.

- **Canonical join key: `prompt_id`.** It is a single value present on every channel, which makes it a deterministic, tool-agnostic key. It MUST be promoted to a first-class indexed field and populated by every collector.
- **Precedence.** When the same `prompt_id` appears on more than one channel, the contract defines which channel's row survives, so aggregation counts the activity once. Dedup MUST run before aggregation; an aggregator MUST NOT rely on summation to be duplicate-free.
- **Secondary correlators.** `request_ids[]` (package) and provider request ids (OTLP) MAY assist a match but are not the primary key.
- **Client channel selection.** When a client is configured to "pick one channel", that selection is represented so the event stream is unambiguous and the survivor rule is trivial.

Pairs with no natural key (a provider sync versus a client channel, or two unrelated syncs) rely on channel selection or an explicit "not joined, because" note; they MUST NOT be silently summed.

---

## 9. Cost: weight versus truth

The event's cost is a weight; the invoice is truth.

- The event carries `cost_usd` plus `cost_source` in `{client, server_estimated}`. `client` means the collector supplied a figure; `server_estimated` means the server computed it from a rate card.
- Billed cost lives in the billing plane, which keeps its own cost class in `{billed, derived}` derived from the provider, computed independently of the event's `cost_source`.
- These two same-named-but-different classes MUST be kept distinct. The contract's rule is that client-supplied cost is only a weight and never flows through as a billed value; the billing plane honors the event's `cost_source` flag rather than blindly summing client and server figures.

---

## 10. Evolution rules

- **Single source of truth for enums.** `tool_name` and `event_type` have one authoritative definition; the database enum, the application constant and any client union MUST stay in sync, enforced by an invariant check. Adding or retiring a value is a deliberate, gated change, not an ad-hoc edit.
- **Additive-only metadata.** Every new metadata key or field lands in this contract and in the JSON Schema in the same change. A field's type or meaning MUST NOT be silently changed or reused.
- **Versioning.** `schema_version` bumps on any additive change. Old collectors are tolerated: readers accept the last supported versions and treat missing new fields as absent, not invalid.
- **Ownership.** Each stream (collectors, ingestion/aggregation, UI/product) owns the part of the contract it produces or consumes; a change to a shared field is agreed across streams.
- **Legacy marker.** `schema_version = 'v1'` identifies rows from before the contract. They were migrated in place by AIX-776 with fixed rules (10.1). Readers MUST NOT assume legacy rows satisfy the same guarantees as `v2` rows.
- **Migration discipline.** During a schema change, both versions are supported until producers and historical windows converge; the new shape is dual-run beside the old before a reader switches over.

---

## 11. References

- CloudEvents specification: https://cloudevents.io/
- OpenTelemetry GenAI semantic conventions (Development status; treat as an inbound dialect): https://github.com/open-telemetry/semantic-conventions-genai
- Companion current-state and gap analysis: [`EVENT-CONTRACT-GAP.md`](./EVENT-CONTRACT-GAP.md)
- Machine-readable schema: [`event.v2.schema.json`](../../packages/api/schemas/event.v2.schema.json)
- Descriptive current capture: [`DATA-CURRENT.md`](./DATA-CURRENT.md)
- Collector onboarding checklist: [`COLLECTOR-CHECKLIST.md`](./COLLECTOR-CHECKLIST.md)

### 10.1 Legacy (`v1`) backfill rules

Applied once by the AIX-776 migration. Values are the column defaults at migration time, overridden only where the old `metadata` says otherwise.

| Field | Legacy value | Rule |
|---|---|---|
| `schema_version` | `v1` | constant |
| `ingest_channel` | `other` unless known | `metadata.ingest_channel` if it is a valid channel; unambiguous inference from `tool_name` and writer markers in metadata (`package` for claude_code / cursor rows carrying the package readers' `transcript_source` or `cost_model`); otherwise `other` |
| `prompt_id` | from metadata | `metadata.prompt_id`, else `metadata."prompt.id"`; empty string becomes null |
| `cost_source` | `server_estimated` | `client` only where `metadata.cost_source = 'client'`; the old `backfill` value and a missing key map to `server_estimated` |
| `principal_resolution` | `native` / `unresolved` | `unresolved` when `user_id` is null, otherwise `native` (`inferred` cannot be distinguished in old rows) |
| `aggregation_level` | `raw` | constant (session-collapsed rows are not distinguished in old data) |

Known inaccuracies, accepted: users that were originally correlated indirectly are labelled `native`, and `server_estimated` for a missing `cost_source` means "source unknown", not a verified estimate.
