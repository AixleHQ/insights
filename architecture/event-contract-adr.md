# ADR: Canonical Event Contract

- Status: Proposed (pending steering review)
- Date: 2026-08-28 (decisions), 2026-09-08 (recorded)
- Ticket: AIX-754
- Deciders: data team (steering), with collectors and ingestion streams
- Supersedes: none

## Context

Aixle Insights ingests coding-assistant and shadow-AI activity from many sources: an npm package and MCP on developer machines, Claude Code OTLP, OpenRouter OTLP, provider usage syncs (Anthropic, OpenAI, Copilot, Cursor Admin), Bedrock CloudWatch, and source-control and issue-tracker webhooks. Historically each receiver invented its own mapping into `tool_events`, and channel-specific fields accumulated in an untyped `metadata jsonb` grab-bag. Adding a collector meant another mapper and more undocumented keys.

The work is split into three streams: collectors, ingestion and aggregation, and UI and product. They can only run in parallel if there is one agreed event shape between them. On 2026-08-28 the team agreed on the shape of the collection architecture. This ADR records those decisions and their consequences for the event model, alongside the industry alignment that confirms the shape.

## Decision

1. **OTLP is the client-side ingestion protocol.** Anything on a developer machine speaks OTLP into the engine. Server-side integrations keep following vendor APIs.
2. **Normalization is server-side.** The engine does not care how an event arrived. Provenance, principal resolution, cost class and aggregation level are stamped or resolved on the server, not trusted from the wire.
3. **Billing is a separate plane.** Money comes from billing data, not token math. Client-supplied cost is a usage signal and an allocation weight, never a billed value. Billed cost lives in the billing plane.
4. **Duplicates are resolved, not summed.** A canonical, tool-agnostic dedup key (`prompt_id`) identifies the same activity across channels, and dedup runs before aggregation.
5. **Metadata, never content.** The event carries commit hash, branch name and commit message; it never carries prompt text, file contents, raw bodies, absolute paths or secrets. Content capture is a separate, explicit, opt-in store.
6. **One canonical event, 24 fields, flat relational shape.** The contract promotes provenance, identity and cost class out of `metadata` into typed columns and pins the residual metadata as a closed set. `aixle.*` is the canonical OTLP namespace; `gen_ai.*` and vendor namespaces are inbound dialects we coalesce from.

## Industry alignment

The shape was derived from our own requirements and independently matches the pattern the industry standardized for multi-source event pipelines: a typed metadata envelope, idempotency via `id + source`, a versioned schema, and routing or dedup attributes as first-class fields rather than payload blobs. The CNCF CloudEvents specification is the canonical statement of that pattern, and production event buses (AWS EventBridge, Knative Eventing, Azure Event Grid, Google Cloud Eventarc) build on it. We keep a flat relational layout because the sink is an analytical Postgres table, not a message broker. The OTLP GenAI conventions are treated as an inbound dialect because none of their attributes are Stable as of 2026-09.

## Consequences

- The event model moves from 18 columns plus an untyped metadata swamp to 24 typed fields plus a closed metadata set. Six promotions are migrations on a compressed hypertable, tracked as follow-up engineering.
- Dedup becomes deterministic and tool-agnostic once `prompt_id` is an indexed column, closing the double-counting risk at the Claude Code channel overlap.
- Billing can honor the event's cost class instead of recomputing from a provider allowlist, making the "client cost is a weight" rule enforceable.
- The `input_tokens` OTLP mapping must subtract cache reads, or usage and derived cost double-count.
- The 5m/1h cache-write TTL split stays reserved and blocked until a source emits it; the single `cache_write_tokens` remains authoritative.
- A contract without an enforcement gate rots, so the enum single-source-of-truth invariant must be enforced in CI.
- Content capture is isolated to the opt-in `event_texts` store; receivers must reject content attributes rather than rename and persist them.

## Related

- Normative contract: [`docs/data-pipeline/EVENT-CONTRACT.md`](../docs/data-pipeline/EVENT-CONTRACT.md)
- Current-state and gap analysis: [`docs/data-pipeline/EVENT-CONTRACT-GAP.md`](../docs/data-pipeline/EVENT-CONTRACT-GAP.md)
- Machine-readable schema: [`packages/api/schemas/event.v2.schema.json`](../packages/api/schemas/event.v2.schema.json)
- AIX-719 (billing), AIX-742 (Claude Code OTLP receiver), AIX-724 (dedup), AIX-725 (repository_ids), AIX-752 (cache tokens), AIX-640 (privacy).
