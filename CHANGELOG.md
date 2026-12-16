# Changelog

All notable changes to Aixle Insights are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.19.0] - 2026-12-16

Nineteenth minor release after 1.18.0. Headline is **role-scoped data and a new
sign-in**: events, prompt text and stats are scoped per role (viewers see only
the projects they view, members their own events, project owners their project),
email/password sign-in moves to the branded Keycloak page instead of the
in-app password grant, and OTLP moves to a personal otel token. It also removes
the AI gateway, redesigns Settings, drives dashboards from one organization
timezone, adds per-unit KPIs and tokens per provider, lets invoices replace
connector seat rows, and adds Sources health states, export limits, other-org
favorites and organization pagination.

**Migrations:** one data migration. `backfill_kiro_tool_account_token_hash`
gives Kiro tool accounts without a `token_hash` the digest of a random value, so
they keep saving; those accounts cannot authenticate until their owner
regenerates the token (FLOW-222). Its `down` is a no-op by design. Already
applied on staging.

**New production env:** none required. `EXPORT_MAX_ROWS` (default 25,000) caps
event exports and `TOOL_EVENT_EXPORT_CONCURRENCY` (default 2) caps parallel
exports. `keycloak/realm-import.json` turns off `directAccessGrantsEnabled` for
`db90-web`, but a realm import only applies when the realm is created: on the
existing production realm the password grant stays on until it is switched off
in the Keycloak admin.

### Added
- Personal otel token: OTLP routes accept it, the OTLP setup dialog creates it,
  and the installer and hook scripts use it; the organization token stays for
  the transition (`FLOW-222`).
- Email/password sign-in on the branded Keycloak-hosted page, with a rebranded
  login theme (`FLOW-227`).
- Settings section redesign; the Data & Retention tab stays hidden until its
  backend is ready (`AIX-744`).
- One organization timezone drives dashboard buckets, presets and labels, with
  a timezone picker in the header (`AIX-750`).
- Per-unit KPI tiles on Cost vs Output, monthly tokens per provider, member
  usage by model, and the Personal usage chart matched to the design
  (`AIX-877`).
- An invoice replaces connector seat rows for the same provider and period
  (`FLOW-43`).
- Sources health states derived from observable events and shown on the panel
  (`FLOW-50`).
- Profile Tools tab rebuilt with per-tool status and setup commands, backed by
  `users/me/tool_status` (`AIX-636`).
- GitHub logins are learned from history to attribute noreply commits, and
  OpenRouter billing events are attributed to key owners (`AIX-830`).
- Event exports are capped (25,000 rows by default) and the limit is shown in
  the UI (`AIX-847`).
- Repository filter with a "No repository" option on Events (`FLOW-105`).
- Other-org favorites in a separate sidebar section (`FLOW-326`), and a
  paginated Organizations list on the dashboard (`FLOW-336`).
- Org owners can reveal the project OTLP token (`FLOW-47`, `FLOW-300`), project
  owners can list available repos and tracker projects (`FLOW-57`), and project
  owners see the User column on the org Events page (`FLOW-237`).
- `flow_uat:seed` and `flow_uat:cleanup` rake tasks (`FLOW-144`).
- Smoke regression specs for staging (`FLOW-260`, `FLOW-331`, `FLOW-340`,
  `FLOW-341`, `FLOW-353`, `FLOW-363`, `FLOW-380`, `FLOW-381`).

### Changed
- Events, event text and the stats cache are scoped per role (`FLOW-59`);
  viewers see only events, names and prompt text of the projects they view
  (`FLOW-80`); org members see only their own events on the Events page
  (`AIX-867`); project per-repository usage is limited to owners and viewers
  (`FLOW-82`).
- Billing endpoints have a project-scope gate for project owners (`FLOW-49`).
- Only a Super Admin can create organizations (`FLOW-62`).
- The AI gateway (`/ai/:provider/completions`, `chat`, `models`) and its proxy
  service are removed (`FLOW-79`), and AI Gateway text is removed from the
  Gemini description (`FLOW-239`).
- Viewers no longer see the welcome dialog or init command (`AIX-616`).
- OTLP ingest ignores the body `user_id` and stores viewer usage unattributed
  (`FLOW-185`).
- The Events Download button is renamed Export (`FLOW-335`), and the project
  events Filter button matches the Events toolbar (`FLOW-334`).
- CI builds images once, adds path filters, skips deploy images off
  staging/main, and has job timeouts (`FLOW-119`, `FLOW-120`).
- Docs: Kiro cost design note (`AIX-873`), measured AI spend per ticket
  (`AIX-786`), and PRD and spec updates (`FLOW-235`, `FLOW-238`,
  `FLOW-365`, and no-ticket docs commits).

### Fixed
- Email/password sessions survive a page refresh and no longer share a refresh
  token between tabs (`FLOW-212`).
- All Time billing aggregates are unbounded and `tool_events` scans stay
  bounded without a start date (`AIX-831`).
- Closed billing periods are backfilled on first connect, with a retry on
  transient Copilot billing errors (`AIX-886`).
- Dashboard risk events no longer show NaN (`AIX-851`).
- Event display gaps: the Amazon Bedrock label, distinct tool chart colours and
  the nil cost display (`AIX-631`).
- Cost Trend, Cost vs Output and Usage Breakdown charts get their axes, the
  Seats line, monthly provider bars and sub-cent sizing (`FLOW-280`,
  `FLOW-281`, `FLOW-282`, `FLOW-283`), model names are shown instead of raw IDs
  (`FLOW-285`), and Usage Breakdown shows an error state with Retry
  (`FLOW-287`).
- Non-owners get a permission message on the Cost vs Output report
  (`AIX-781`), and lines by user fold non-contributor authors when
  project-scoped (`AIX-786`).
- Connector list and sync status are restored for any org member (`FLOW-179`),
  failed project connectors show outside Currently Connected (`FLOW-165`), and
  the viewer welcome persists on accept (`FLOW-240`).
- Jira/Linear connect sheets show an error when projects fail to load
  (`FLOW-317`), and the Connect Repository sheet scrolls (`FLOW-318`).

### Security
- Lockfile fixes for open Dependabot alerts (`FLOW-337`), `cross-spawn` and
  `glob` bumps (`FLOW-338`), and `hono` and `vite` bumps (`AIX-744`).

## [1.18.0] - 2026-12-07

Eighteenth minor release after 1.17.0. Headline is **more AI tools counted
through Aixle Flow**: Copilot CLI usage from Flow traces, Grok from Flow's
proxy records, Antigravity and Kiro session cost from Flow's transcripts, with
prompts and replies for Copilot CLI, Kiro and Gemini. Flow traces are now kept
as raw copies with content removed, and records Insights cannot read are
counted on the connection. Project members also see the OTLP block.

**Migrations:** none.

**New production env:** none required. `COPILOT_AI_CREDIT_USD` (default `0.01`)
sets the USD price of a Copilot AI credit.

### Added
- `/partner/v1/aixle_flow/traces` keeps a raw copy of Flow traces with content
  removed (at most 1,000 spans per request), and Flow records Insights cannot
  read are counted on the connection and shown to the owner next to the
  rejection summary (`FLOW-358`).
- Copilot CLI usage is counted from Flow traces, and Copilot CLI prompts and
  replies are shown from spans (`FLOW-358`).
- Grok and Antigravity activity is parsed from Flow; Grok usage is counted from
  Flow's proxy records and Antigravity usage from Flow's transcripts
  (`FLOW-358`).
- Kiro session cost is counted from Flow's transcripts, and Kiro hooks and
  replies are read (`FLOW-358`).
- Project-scoped OTLP status, so project members see the OTLP block
  (`AIX-868`).

### Changed
- Kiro and Gemini replies are recorded as events, Gemini's reply is read off the
  record itself, Codex titles are skipped, and Flow prompts are cleaned
  (`FLOW-358`).
- The Kiro session total is looked up via the dedup index (`FLOW-358`).
- Docs: Flow traces, session records and the new runtimes (`FLOW-358`).

### Fixed
- The ingest counter binds its config keys in SQL (`FLOW-358`).

## [1.17.0] - 2026-12-04

Seventeenth minor release after 1.16.1. Headline is **production stability
after the 2026-12-04 incident**: the signed-in API is protected from one
client's burst, Flow content scans hold back while Temporal is saturated, and
the Flow partner ingest answers retryable statuses so Flow re-sends instead of
dropping records. It also turns on Temporal payload encryption (rollout step 2).

**Migrations:** none.

**New production env:** none required. `API_USER_RATE_LIMIT_PER_10S` (default
`50`) tunes the per-user limit, and `WEB_DB_STATEMENT_TIMEOUT_MS` opts the web
server into a database statement timeout (unset = off). `TEMPORAL_PAYLOAD_ENCRYPTION=false`
on the ECS tasks turns encryption back off without a deploy.

### Added
- `GET /health/db` answers 200 only when the process can run a database query
  (503 otherwise), for the load balancer health check (`FLOW-356`).

### Changed
- Temporal payloads and failure messages are encrypted by default now that every
  process can decrypt (rollout step 2) (no ticket).
- The signed-in API answers 429 with `Retry-After` once a user exceeds the
  per-user limit in a 10 s window, checked before authentication; telemetry
  ingest is exempt, and the web app waits for `retry_after` before retrying a
  429 (`FLOW-356`).
- The web server can run with an opt-in database statement timeout, so a slow
  read fails fast and frees its pool slot (`FLOW-356`).
- Flow content scans check whether Temporal accepts workflows before each start
  and, when it is saturated, hold the bundle and run again later without
  spending a Sidekiq retry, giving up after six hours (no ticket).

### Fixed
- The Flow partner ingest answers 503 with `Retry-After` when the database,
  Redis or network is unavailable, and 413 for more than 1,000 records, instead
  of rejecting the records as final (no ticket).

## [1.16.1] - 2026-12-03

Hotfix for 1.16.0. With Temporal payload encryption off (the 1.16.0 default),
the payload codec returned the SDK's protobuf `RepeatedField` instead of an
Array, so every Temporal workflow start with arguments failed in production:
Flow content scans died in Sidekiq and no prompt text was captured. Also stops
the Slack post on app releases and adds prod exec targets.

**Migrations:** none.

**New production env:** none.

### Fixed
- The Temporal payload codec returns an Array when encryption is off, so
  workflow starts no longer fail with `TypeError` (no ticket).

### Changed
- The app release job no longer posts "App release published" to Slack; the
  GitHub Release is still created (`FLOW-351`).
- Prod exec targets for sidekiq and temporal-worker in the Makefiles (no ticket).

## [1.16.0] - 2026-12-03

Sixteenth minor release after 1.15.0. Headline is the **Aixle Flow
integration**: Flow deployments pair with an organization through a pairing
code, the partner API accepts Flow's usage records and raw agent OTLP, and Flow
rows show up in the app as estimate-only usage with their own connect sheet,
connection panel, rejection counts and ingest backlog. It also encrypts Temporal
payloads (shipped off by default), keeps prompts and raw payloads out of logs,
adds a "no repository" filter to Events, and runs staging smoke and e2e
automatically.

**Migrations:** six migrations run on deploy, all already applied on staging.
`create_flow_deployments` and `create_flow_pairing_codes` create two new tables
(reversible). `add_aixle_flow_to_connector_type_enum` adds `aixle_flow` to
`connector_type` and `add_flow_values_to_tool_name_and_ingest_channel_enums` adds
`grok`, `antigravity`, `copilot_cli` to `tool_name` and `partner` to
`ingest_channel`; both are **irreversible** (`ALTER TYPE ... ADD VALUE IF NOT
EXISTS`, `down` raises `IrreversibleMigration`). `add_aixle_flow_connector_index`
rebuilds the single-instance connector index to exclude `aixle_flow` and adds a
unique index per Flow deployment and company (reversible).
`allow_null_cache_tokens_on_tool_events` drops `NOT NULL` on
`cache_read_tokens` and `cache_write_tokens` of the `timeseries.tool_events`
hypertable (defaults stay 0); its `down` backfills NULLs with 0 across the
hypertable, which can be heavy.

**New production env:** none required. `RAW_EVENT_ENCRYPTION_KEY` (already
required) now also derives the Temporal payload key. `TEMPORAL_PAYLOAD_ENCRYPTION`
is optional; encryption ships off by default (rollout step 1).

### Added
- Aixle Flow pairing: the `aixle_flow` connector type with pairing codes, Flow
  deployments with admin screens, a partner claim endpoint, connection auth and
  lifecycle, the partner contract, and `/partner` proxied to the API in nginx and
  Vite (`FLOW-135`).
- Flow usage ingest: a partner Flow logs endpoint and record ingest service, and
  the Flow tool names in the canonical tool list (`FLOW-136`).
- Aixle Flow connect sheet and panel in the web app (`FLOW-137`).
- Flow rows are shown as estimate-only usage: unknown tokens render as dashes
  and are excluded, risk shows a not-collected state, and Flow rows without a
  person show as Untracked in the event drawer and detail (`FLOW-140`).
- Aixle Flow connections show rejection counts and reasons (`FLOW-314`).
- Flow Deployments link in the admin sidebar (`FLOW-278`).
- `aixle_flow_*` actions in the audit log Actions filter (`FLOW-275`).
- Events API and export accept `repository_id=none` (`FLOW-102`).
- Flow's raw agent OTLP is accepted on partner logs, Flow's metrics and traces
  are accepted without being stored, prompts relayed by Flow are classified and
  captured, events received from Flow are marked, and the Flow ingest backlog
  and new reject reasons are shown (no ticket).
- Staging smoke runs automatically, with a Smoke assist sandbox seed that resets
  hourly, a staging Playwright mode and a regression spec step (`FLOW-315`).

### Changed
- The Repository filter is removed from the Team tab dashboard (`FLOW-103`).
- The aixle_flow connector summary includes the deployment name and kind
  (`FLOW-163`).
- Flow's raw agent ingest puts less load on the database (no ticket).
- Product and spec docs: PRD v1.5 with the Aixle Flow integration decisions, the
  Flow contract and data pipeline for raw OTLP, and Cost vs Output and Usage
  Breakdown specs (`AIX-877`, and no-ticket docs commits).

### Fixed
- The pairing code stays on one line at 375 px (`FLOW-252`).
- Safe Flow ingest reasons are annotated for the exception-leak guard
  (`FLOW-169`); the `error.message` content key is annotated too (no ticket).
- Partner log rejections are recorded for 422, 413 and 429 responses
  (`FLOW-316`).

### Security
- Temporal payloads and failure messages are encrypted, shipped off by default
  as rollout step 1, with a payload codec thread pool in the worker (no ticket).
- Prompts and raw payloads are kept out of logs (no ticket).
- Bump `cross-spawn` and `glob` in `packages/tools` to patch audit advisories
  (lockfile only).

## [1.15.0] - 2026-11-26

Fifteenth minor release after 1.14.0. Headline is the **org dashboard redesign**
on a new Chart Color System (Cost Trend, Cost vs Output, Usage Breakdown, Team
and Personal views) together with **PRs and changed lines** from GitHub, GitLab
and Bitbucket in billing and a new project Features tab. It also tightens the
role model (project owners can manage members, view member dashboards and the
full project audit log; viewers and PMs see less), brands the Keycloak pages as
Aixle Insights, adds project-level connector sync, caps in-flight Temporal
ingest workflows, and cuts Rollbar noise.

**Migrations:** none.

**New production env:** none required. `TEMPORAL_MAX_INFLIGHT` (default `1000`)
and `TEMPORAL_INFLIGHT_PROBE_TIMEOUT` (default `0.5` s) are optional tuning knobs
for the Temporal ingest cap.

### Added
- PRs and changed lines: GitHub PRs and budgeted per-commit line stats are
  synced, GitLab and Bitbucket commit line stats are collected, a bounded
  backfill covers historical commits, and a twice-daily SCM activity sync runs.
  PR count and changed lines show on the billing dashboard, in Spend Breakdown
  and as day series in Cost x Commits, with new billing endpoints. GitHub PR
  webhook events are deduplicated per repository and attributed to all PR
  authors (`AIX-781`).
- Project Features tab with ticket-ref feature rollups, activity and a spend
  proxy (`AIX-781`).
- Org dashboard redesign: Chart Color System tokens with tool and model colors
  from provider hues, redesigned Cost Trend (lane toggle and totals) and Cost
  vs Output (spend breakdown), a rebuilt Usage Breakdown page with spend tables,
  the new layout for Team and Personal views, and Recent Activity removed
  (`AIX-877`).
- Sync connectors action in the project header menu, backed by a new project
  `sync_all` endpoint with a per-connector audit log (`AIX-833`); project-level
  AI connectors now sync usage and the page polls while a sync runs
  (`AIX-885`).
- Keycloak error, info, expired-login and OAuth consent pages are branded as
  Aixle Insights (`AIX-827`).
- Ingest caps in-flight Temporal workflows before starting new ones, falls back
  when Temporal is saturated, and reports backpressure to Rollbar
  (`AIX-856`).
- Project owners can view members' personal dashboards (`FLOW-45`), manage
  project members (`FLOW-63`) and see the full project audit log (`FLOW-61`).
- Log out button in organization onboarding (`FLOW-112`).
- The Claude Code, Cursor, Codex and Gemini helpers send the git remote header
  (`FLOW-54`).
- Kiro credits are priced at the included-credit rate as a derived estimate
  (`FLOW-53`).
- Recoverable share is shown as a percentage of spend with help text
  (`FLOW-75`).

### Changed
- Secondary repository links are marked as linked and count as visibility only;
  repository counts are split (`AIX-702`).
- The Policies tab is removed from org settings, keeping the attribution and
  retention editors (`AIX-625`); unreachable admin pages are removed and
  webhook deliveries are gated to owners (`AIX-632`).
- Cursor events resolve the project per item instead of per session
  (`AIX-538`).
- The OTLP setup tile stays hidden until the org connector is installed
  (`AIX-868`), and the outdated ingest-token notice is removed from OTel
  setup (`AIX-866`).
- Viewers no longer see the Personal tab or exports (`FLOW-60`); per-person
  figures are hidden from non-owners on the members list and commits by user
  (`FLOW-46`); usage panels are hidden from PM-only users on the project page
  (`FLOW-83`); the org connector list and sync status are owner-only
  (`FLOW-55`).
- CI: concurrency groups for branch runs and deploys (`FLOW-116`), capped
  parallel load with path-filtered installer jobs and a CI Gate that fails when
  change detection fails (`FLOW-118`), ghcr base-image preflight pulls
  (`FLOW-81`), a staging ops dispatch for allowlisted seeds (`FLOW-302`), and
  per-environment AWS accounts for every branch (no ticket). The npm audit job
  is non-blocking and reports findings as warnings (no ticket).
- Product and spec docs: Aixle Insights v1 PRD and its revisions, role x scope
  matrix, billing and metering PRD, board map, and Flow card conventions
  (`AIX-509`, `AIX-750`, `AIX-786`, `FLOW-51`, `FLOW-67`, `FLOW-134`,
  `FLOW-157`, `FLOW-185`, and no-ticket docs commits).
- `.claude/aixle-project-id` is untracked and ignored (`FLOW-101`).

### Fixed
- The projects index resolves the org from the route when `X-Organization-ID`
  is absent and aggregates stats across multiple orgs instead of raising
  (`AIX-700`).
- Deleting a connector nullifies its billing line items instead of failing
  with a 500 (`AIX-884`).
- Rollbar noise: benign OIDC silent-renew errors, orphaned Sidekiq jobs, Sidekiq
  fetch Redis timeouts and binary request bodies no longer flood Rollbar; a
  tool_event `StatementInvalid` returns a retryable 503, tool_events session
  dedup is bounded to the uncompressed window, CursorSyncJob is discarded on a
  dead API key, and GitHub commit-pulls 422 is treated as not found
  (`AIX-858`).
- Rollbar payloads are hardened for privacy and unreadable provider responses
  are rejected (`AIX-714`).
- Merge commits no longer double-count changed lines (`FLOW-145`).
- The Usage Breakdown Tool view is fed from filtered by-provider billing
  (`FLOW-156`).
- Project connector sync skips connectors still in testing (`FLOW-158`).
- Project viewers see project aggregates (`FLOW-226`).
- The event drawer shows Model once (`FLOW-261`).
- The welcome overlay stacks above the sticky header (`FLOW-110`).

### Security
- OpenRouter webhooks reject unknown `webhook_token`s and verify the HMAC
  signature before the body is parsed (`FLOW-48`).
- Viewers get 403 on telemetry writes (`FLOW-44`) and can no longer unlink tool
  accounts (`FLOW-58`).
- Bump `hono` and `@hono/node-server` to patched releases (`FLOW-164`), and add
  a time-boxed advisory allowlist to the npm audit gate with an eslint bump
  (`FLOW-229`).

## [1.14.0] - 2026-11-05

Fourteenth minor release after 1.13.0. Headline is **repositories as a
first-class entity**: projects can link local git remotes and multiple
repositories (primary and linked), OTLP and Kiro events are attributed to a
repository by git remote, and project detail shows a per-repository usage
breakdown with a repository filter on Overview. Also folds non-contributor
authors into an Unattributed bucket, and fixes Cursor cycle spend dating,
connector reconnect dedup, and connectors stuck in testing after a manual sync.

**Migrations:** three migrations run on deploy. `add_local_remote_origin_to_repositories`
adds nullable `git_remote_url`, `organization_id`, and `owner_id` to `repositories`,
relaxes `organization_connector_id`/`external_id` to nullable, backfills
`organization_id` from the connector, and rebuilds the connector/external-id
unique index as partial. `create_project_repositories` creates the
`project_repositories` join table and backfills one primary link per already
linked repository. `add_repository_index_to_tool_events` adds a partial index on
`timeseries.tool_events (repository_id, occurred_at DESC)`; like earlier
`tool_events` indexes it is a plain `CREATE INDEX` (hypertables do not support
`CONCURRENTLY`), so writes to `tool_events` wait while it builds. All three are
reversible.

**New production env:** none.

### Added
- Repositories can be created from a local git remote, linked to a project, and
  the link/unlink is audit-logged (`AIX-454`, `AIX-456`).
- Attribution resolves through repositories, backed by a new
  `tool_events.repository_id` index and `for_repository` scope (`AIX-455`).
- Multiple repositories per project: primary vs linked repos, linking a
  repository to additional projects, auto-provisioning a repository when a
  project is created with a git remote, a cross-account repo picker for
  multiple connector accounts, a per-repository usage breakdown in project
  detail, and the source repository in Events plus a repository filter on
  Overview (`AIX-457`).
- OTLP events are attributed to a repository by git remote; the received remote
  is kept in event metadata and `repository_id` is persisted on the Temporal
  ingest path and through the Kiro event builder (`AIX-859`).
- Event quick-preview drawer shows the repository, and the Kiro hook sends the
  repository git remote (`AIX-860`).
- Unattributed bucket for non-contributor authors across members, stats,
  commits, spend by user, and single-project Events views; Unattributed events
  can be assigned from the Members tab, and authors are no longer auto-added
  (`AIX-861`).

### Changed
- Record the AI-lines metric as not planned in the event contract docs
  (`AIX-780`).
- Remove the Bedrock routing helper scripts (`bin/aws-login`, `bin/dbp-ai`) and
  example AWS config (no ticket).
- Small wording improvement in the project detail table (no ticket).

### Fixed
- Connectors stuck in testing after a manual sync are reclaimed, and dead AI
  keys are classified as non-retryable auth errors (`AIX-793`).
- Provider-sync events are no longer duplicated across a connector reconnect
  (`AIX-842`).
- Cursor cycle spend is surfaced by period overlap and dated by the vendor's
  per-day charges (`AIX-844`).
- The project git remote is no longer shown as the event repository; the local
  OTel collector forwards `X-Aixle-Insights-Git-Remote`, and connector-backed
  repositories resolve by remote (`AIX-859`, `AIX-860`).
- The OpenAI connector key probe surfaces OpenAI's reason on failure
  (`AIX-865`).
- The repository external-link icon opens the repository (`AIX-870`).

## [1.13.0] - 2026-11-04

Thirteenth minor release after 1.12.0. Headline is **Kiro CLI telemetry**: a
telemetry hook, event builder, and installer for Kiro, including Kiro V3, with the
installer asking which Kiro version to configure. Also fixes the `init` command
for multi-org setups and hides the git-remote attribution banner from viewers.

**Migrations:** one migration runs on deploy. It adds a `kiro` value to the
`tool_name` enum via `ADD VALUE IF NOT EXISTS` — fast and additive, but
irreversible (Postgres cannot drop enum values; `down` raises
`IrreversibleMigration`).

**New production env:** none.

### Added
- Kiro CLI telemetry: hook, event builder, installer, and modal, with support
  for Kiro V3 and an installer prompt for the Kiro version (`AIX-871`).

### Fixed
- `init` command: add `--organization-id`, resolve the channel once from env,
  and pass the org id on invite (`AIX-634`).
- Hide the git-remote attribution banner for non-owners (`AIX-869`).

### Security
- Fix the `@hono/node-server` moderate advisory in `@aixle/insights`
  (lockfile-only) (`AIX-634`).
- Bump `glob` to 14 in `@aixle/insights` to clear npm audit (no ticket).

## [1.12.0] - 2026-10-28

Twelfth minor release after 1.11.1. Headline is the **email-invoice connector**:
provider invoices arrive over Action Mailbox, are origin-verified (DKIM/SPF/
DMARC), parsed into structured fields, and billed as usage — including
auto-recharge and seat-tier line items. Also ships an OTLP package-dedup join
key in the CLI and removes dead Bedrock cost code.

**Migrations:** ten migrations run on deploy. They create the Action Mailbox
tables and the `provider_invoices` table, add an `email_invoice` value to the
`connector_type` enum (via `ADD VALUE IF NOT EXISTS`, outside a transaction),
and progressively add origin-verification, raw-key, parsed, manual-verification,
source, and `invoiced_at` columns to `provider_invoices`. All run against the
newly created table; every column is nullable or defaulted, and no pre-existing
production table is altered destructively.

**New production env (email-invoice):** `RAW_INVOICE_ENCRYPTION_KEY`,
`INBOUND_AUTHSERV_ID`, and `RAILS_INBOUND_EMAIL_PASSWORD` are required for the
feature (the first two are now enforced by `production_readiness:check_env`).
They are read lazily by the invoice services, so a missing value does **not**
crash boot — but the connector will not function until they are set on the prod
task.

### Added
- Email-invoice connector: Action Mailbox ingress routing `invoices+<token>@…`
  to an org connector, dedup by `message_id`, raw-body encryption at rest, and a
  provider-invoices API/admin surface (`AIX-755`).
- Invoice origin verification and parsing: DKIM/SPF/DMARC trust evaluation,
  parsed invoice fields and line items, seat-tier detection, and billing
  auto-recharge as usage (`AIX-821`).
- Emit a `prompt_id` join key for package-OTLP dedup in the CLI (`AIX-724`).

### Changed
- Remove the dead Bedrock `CloudCostAdapter` and related cost remnants
  (`AIX-763`).

### Fixed
- Respect the `project_id` filter in personal-dashboard spend via
  `scoped_spend_query`, and drop the stale scope-hint caption (`AIX-823`).
- Fix the unattributed empty-state illustration in dark theme (`AIX-189`).
- Profile page redesign polish and the official Claude Code provider logo
  (`AIX-180`).

## [1.11.1] - 2026-10-22

Patch release on top of 1.11.0. A follow-up hardening of the dashboard
role-scoping work: close per-project aggregate-scoping and export-policy gaps
for non-owners, and fix copying the org OTLP token from the project setup
modal. No database migrations.

### Fixed
- Restrict aggregate stats, member spend, and exports to project/org owners;
  scope project show/index stats to the current user for non-owners; use
  `authorized_scope` in `authorize_overview!` to prevent probing unowned
  projects; and avoid an N+1 in project-index aggregate scoping (`AIX-853`).
- Populate `current_user_role` on the project show endpoint and allow copying
  the org OTLP token from the project setup modal, with the ingest-token reveal
  extracted into a shared service (`AIX-864`).

## [1.11.0] - 2026-10-22

Eleventh minor release after 1.10.0. A small, settings- and
dashboard-focused batch from `develop`: project-level OTLP setup instructions,
dashboard role scoping, a settings-toggle fix hardening
`organization_settings.value`, and removal of the dead Notifications section
from the profile.

**Migrations (AIX-181):** one migration runs on deploy. It backfills any
`NULL` `organization_settings.value` rows to `'{}'` and then adds a `NOT NULL`
constraint. `organization_settings` is a small, regular table (roughly one row
per org), so the `change_column_null` table scan and lock are brief. Fully
reversible.

### Added
- Project-level OTLP setup instructions, hidden from viewers (`AIX-854`).
- Dashboard role scoping: scope the Team tab by org/project role, expose
  `current_user_role` on the project index, and restrict org-wide stats to org
  owners (`AIX-843`).

### Changed
- Remove the Notifications section from the profile and drop the now-unused
  personal-settings hooks (`AIX-629`).

### Fixed
- Fix settings toggles: correct a falsy-read bug in `OrganizationSetting.get`,
  add a `NOT NULL` constraint on `organization_settings.value`, and gate
  `/settings/*` to the owner role (`AIX-181`).

## [1.10.0] - 2026-10-19

Tenth minor release after 1.9.0. A smaller follow-up focused on OTEL / ingest
polish and a fix for the risk-alerts "all time" timeout. Reworks the
`RiskAlertsQuery` to a JOIN-based CTE (dropping correlated subqueries) backed by
a partial index on `audit_logs`, adds an `unlink_issues` endpoint with a
Disconnect action, tracks rejected OTLP ingest per connector, removes the
Syncing state from push-based integrations, and ships an OTel installer script
with per-OS Claude Code 2.1.282+ setup. Also retries the Docker build in CI to
absorb the transient GHCR 401.

**Migrations (AIX-790):** one migration runs on deploy. It adds a partial
index on `audit_logs (tool_event_id) WHERE risk_level != 'none'`, built with
`CREATE INDEX CONCURRENTLY` (no `ACCESS EXCLUSIVE` lock, writes keep flowing),
and drops any pre-existing invalid index first so a prior failed concurrent
build can't leave an unusable index behind. `audit_logs` is a regular table, not
a hypertable. Fully reversible.

### Added
- `unlink_issues` endpoint and a Disconnect button, with a hardened unlink
  dialog and Linear coverage (`AIX-791`).
- Track rejected OTLP ingest per connector and surface dropped-insert counts on
  the connector card (`AIX-840`).
- Copy buttons for OTEL setup values and a project picker that substitutes the
  selected project id into the snippets (`AIX-838`).
- OTel installer script with a menu and setup command, with installer shell
  tests wired into the Makefile and CI (`AIX-846`).

### Changed
- Remove the Syncing state from push-based integrations and reject sync/test for
  them (`AIX-837`).
- Split Claude Code 2.1.282+ setup into Desktop and CLI paths by OS
  (`AIX-845`).
- Retry the Docker build in CI to absorb the transient GHCR 401 on base-image
  pulls (`AIX-850`).

### Fixed
- Fix the risk-alerts "all time" 504: rewrite `RiskAlertsQuery` with a
  JOIN-based CTE (`NOT MATERIALIZED`, `NOT EXISTS`), add a user_id filter and
  enrichment fields, and back it with a hardened partial index (`AIX-790`).

### Tests
- Add redacted billing API response fixtures (`AIX-720`).

## [1.9.0] - 2026-10-12

Ninth minor release after 1.8.0. Centered on the Billing Insights epic
(`AIX-719`): a consolidated billing pipeline with a projection layer, a read
API (`SpendQuery`), per-user drill-down with monthly budgets and month-end
forecasts, a premium/cache cost classifier, a cost x commit-density overlay, an
unattributed/dead-seat breakdown, and a billing-anomaly feed. Also adds api_key
grain to Anthropic ingest and user/project grain to OpenAI ingest, surfaces
Cursor in the integrations catalog, and refines the sidebar and OTEL setup docs.

**Migrations (AIX-719):** six additive migrations run on deploy. They create
two new tables (`billing_line_items`, `billing_anomalies`) with their indexes
and raw-SQL idempotency unique indexes, add a `monthly_budget_cents` column to
`user_personal_settings`, and add cache-token, token-breakdown, and
billing-model columns to `billing_line_items`. All are additive and fully
reversible. None touch the `tool_events` hypertable, run a backfill, or take a
long lock -- the index builds land on the new, empty billing tables.

### Added
- Billing Insights: consolidated billing projection layer (projector + adapters
  + job), read API (`SpendQuery` + controller + swagger), per-user drill-down,
  monthly budgets, month-end token forecast, premium/cache classifier, cost x
  commit-density overlay, unattributed/dead-seat breakdown, and a billing
  anomaly feed with health sweep (`AIX-719`).
- api_key grain on Anthropic ingest with pooled attribution; user and project
  grain on OpenAI ingest (`AIX-720`).
- Cursor in the org integrations catalog (`AIX-743`).
- Auto-download a queued events export when ready and resume it after reload
  (`AIX-777`).
- Let organization owners read the OTEL ingest token back, with Copy token /
  Copy command actions (`AIX-839`).

### Changed
- Move the org switcher to the sidebar footer and refine compact mode; fix
  compact sidebar overlap and a project card corner artifact (`AIX-826`).

### Fixed
- Clear the pending-invitation banner after an invite is accepted
  (`AIX-778`).

### Docs
- Split Claude Code OTEL setup by version, add the 2.1.282+ flow, and gate it on
  a repo marker with native helper scripts (`AIX-839`).

## [1.8.0] - 2026-10-07

Eighth minor release after 1.7.0. Centered on the canonical telemetry event
contract v2: new canonical columns on `tool_events` with a dual-write path, an
OTel connector that authenticates by a minted org ingest token, and Flow
attribution by user email / project name. Also moves per-repo activity jobs to
a dedicated, capped Sidekiq queue.

**Migrations (AIX-776):** seven migrations run on deploy. They add canonical
columns and enum types to the `tool_events` hypertable, add two supporting
indexes, backfill the canonical columns from existing metadata chunk by chunk,
then drop the column defaults and the old `prompt_id` metadata index. The
backfill can run long on large histories; the drop-defaults migration is gated
and will fail the deploy if the backfill has not fully completed (set
`SKIP_CANONICAL_BACKFILL` / `SKIP_CANONICAL_BACKFILL_CHECK` only deliberately).
Two additional additive migrations add a `token_hash` to
`organization_connectors` and attribution-run timestamps to `organizations`.

### Added
- Canonical event columns on `tool_events` (contract v2) with dual-write in
  `ToolEvents::Upsert` (`AIX-776`).
- Mint an org ingest token on the OTel connector and authenticate OTLP by the
  connector token, attributing by user id (`AIX-788`).
- Flow attribution: lift Flow attributes and resolvers, attribute OTel events
  by user email / project name (`AIX-789`).

### Changed
- Move per-repo activity jobs to a dedicated `repo_activity` queue and cap the
  fan-out with a Sidekiq capsule (`AIX-423`).
- Bump CLI dependencies (`brace-expansion`, `fast-uri`) and add baseline
  release publishing after a history rewrite (`AIX-824`, `AIX-829`).

### Docs
- Add the canonical telemetry event contract, schema, ERD, and gap analysis
  (`AIX-754`).
- Record the decision not to persist OTLP metrics and traces (`AIX-760`).

## [1.7.0] - 2026-09-29

Seventh minor release after 1.6.0. Centered on OTLP/OTel ingestion: an
authenticated OTLP receiver, a generic OTLP builder pipeline, and support for
new tools (Codex, Gemini CLI) plus Cursor spend ingestion via OTLP hooks. Also
a correlation-attribution pass and the Keycloak rebrand to
`aixle-insights-web`.

**Migrations:** eleven migrations run on deploy. Ten are additive enum
extensions (`ALTER TYPE ... ADD VALUE IF NOT EXISTS` on `event_type`,
`tool_name`, `connector_type`) — fast, idempotent, metadata-only. One adds a
partial expression index `idx_tool_events_prompt_id` on `tool_events`
(`metadata->>'prompt_id'`); it is built without `CONCURRENTLY`, so it takes a
brief write lock on the hypertable while building.

### Added
- Capture GitHub/Bitbucket resolved author identities and derive correlation
  method/confidence from the matching strategy (`AIX-637`).
- Authenticate the OTLP receiver via ingest token, drop hardcoded ids, and
  reject `user.email` / tool-content attributes at the receiver (`AIX-742`).
- Ingest Cursor spend/text via OTLP hooks (`AIX-753`).
- Generic OTLP builder detector with a default handler; accept unrecognised
  OTLP producers instead of returning 422 (`AIX-773`).
- Codex support: tool enum value, ingest token, pricing, and
  `OtelEvents::CodexEventBuilder` (`AIX-774`).
- Gemini CLI support: tool enum value, ingest token, pricing, and
  `OtelEvents::GeminiCliEventBuilder` (`AIX-775`).

### Changed
- Rename the Keycloak `db90-web` client and `db90` theme to
  `aixle-insights-web`, and route device login through the app `/login` UI
  (`AIX-594`).

### Fixed
- Expose pagination meta from `useUnattributedEvents` and fix the badge total
  in UnattributedEvents (`AIX-626`).
- Rewrite the unattributed help card with real attribution causes and show it
  on the Events "Not Assigned" tab (`AIX-638`).
- Fix OTEL priority in package-OTLP dedup via `prompt_id` (`AIX-724`).

## [1.6.0] - 2026-09-24

Sixth minor release after 1.5.0. Two threads land together: a set of UI
redesigns from `develop` (Dashboard, Alerts, and a first-join Welcome screen)
and the Bedrock AWS ingestion surface — CloudWatch model-invocation sync,
subproduct→project attribution, and a read-only admin cost dashboard.

**Migrations:** nine migrations run on deploy. They add the `bedrock` connector
type and a `bedrock_api` value to the `tool_name` enum, create the
`bedrock_subproduct_mappings` table and backfill it from connector config, seed
the dualboot-partners Bedrock connector, and add `welcomed_at` to
`organization_memberships`. The short-lived `bedrock_cost_records` table is
created and dropped within this same release (the CUR reconciliation approach
was reverted for `AIX-514`), so it never reaches production. All are additive
or reversible; no columns are dropped from pre-existing production tables.

### Added
- Dashboard redesign: Eng Lead Team and Personal tab alignment across web and
  API (`AIX-710`).
- Alerts redesign: sheet panel, badges, and table layout (`AIX-746`).
- Welcome screen on first org join, with `welcomed_at` tracked per membership
  and an acknowledge endpoint; admin-pre-created users auto-join on first login
  (`AIX-616`).
- Bedrock AWS ingestion: CloudWatch model-invocation sync, `bedrock_api` events,
  and subproduct→project attribution via git-time correlation
  (`AIX-512`, `AIX-533`, `AIX-534`, `AIX-515`).
- Read-only admin dashboard for Bedrock cost records (`AIX-535`).

### Fixed
- Schedule `AttributionJob`, which never had a cron entry (`AIX-621`).
- Batch `BedrockCloudwatchSyncJob` upserts to avoid OOM (`AIX-515`).
- Fix nil cache tokens on the all-time dashboard window (`AIX-710`).
- Fix dashboard token-card copy and stale UI tests (`AIX-755`).
- Remove cross-branch schema leakage from `structure.sql` (`AIX-512`).
- Renumber Bedrock subproduct migrations off a `develop` collision, and revert
  the CUR cost-reconciliation surface (`AIX-535`, `AIX-514`, `AIX-509`).

## [1.5.0] - 2026-09-22

Fifth minor release after 1.4.0. A large UI batch from `develop`: Members page
and Notification Center redesigns, an Events page redesign, and an
AvatarWithBadge component, plus a cache-token analytics breakdown that adds
cache read/write columns to `tool_events` and rebuilds the continuous
aggregates.

**Migrations (AIX-752):** four migrations run on deploy. They add
`cache_read_tokens` / `cache_write_tokens` to the `tool_events` hypertable,
drop and recreate the `hourly_token_usage` / `daily_token_usage` continuous
aggregates with the new columns, backfill cache tokens from event metadata
chunk by chunk (decompressing and recompressing as needed), and refresh the
aggregates. The backfill and refresh can run long on large histories, and
token-usage dashboards may show incomplete data until the refresh completes.

### Added
- AvatarWithBadge component and a shared `getInitials` util (`AIX-134`).
- Members page redesign: tabs, split Name/Email, hover actions, and an
  InviteModal with multi-invite and role descriptions (`AIX-711`).
- Notification Center redesign aligned with Figma (`AIX-712`).
- Events page redesign: tabs, badges, sort, assign modal, and toast, with
  `repository_url` href sanitization to prevent `javascript:` XSS
  (`AIX-745`).
- Cache-token breakdown: `cache_read_tokens` / `cache_write_tokens` on
  `tool_events` and rebuilt continuous aggregates with cache-token sums
  (`AIX-752`).

### Changed
- Rewrite the README as an OSS landing page and add a VitePress docs site with
  GitHub Pages CI (`AIX-428`).

### Fixed
- Hide the role-change menu on the current user's own Members row
  (`AIX-622`).
- Sort member Recent Activity by `occurred_at` (`AIX-751`).

## [1.4.0] - 2026-09-10

Fourth minor release after 1.3.0. A UI-focused batch from `develop`: the Member
profile aligned to Figma and a Notifications page dark-theme redesign, plus CLI
relicensing to Apache-2.0 and npm release-automation improvements. No database
migrations.

### Added
- Member profile: layout and typography aligned to Figma, with Members table
  style fixes and tests (`AIX-118`).
- Notifications page dark-theme redesign with keyboard accessibility on the
  mark-read action (`AIX-186`).

### Changed
- Relicense the `@aixle/insights` package to Apache-2.0 (README, badges, and
  `package.json`) (`AIX-701`).
- Add Slack notifications for the nightly npm build workflow, including a
  failure-notification step (`AIX-739`).
- Trigger a stable npm publish and GitHub Release from an app-release tag, with
  a version-alignment mode in `nightly-release-resolve.ts` (`AIX-756`).

### Fixed
- Align integration cards and the GitHub logo tile (`AIX-121`).
- Exit the MCP server when the parent process closes stdin (`AIX-557`).
- Render Top Users names as plain text for the Member role (`AIX-623`).
- Show "Xd ago" for 7–13 day-old events instead of "1w" (`AIX-749`).

## [1.3.0] - 2026-09-03

Third minor release after 1.2.0. A UI-focused batch from `develop`: the Events
table and Activity Heatmap aligned to Figma, team invite/invitations with dark
theme and route guards, plus a logging-hygiene pass that stops leaking PII and
upstream error text into logs and Rollbar. No database migrations.

### Added
- Align the Events table and toolbar with Figma, including filter layout and
  Not Assigned table typography (`AIX-115`).
- Activity Heatmap dashboard component with achromatic palette and accurate
  event counts (`AIX-130`).
- Team invite and invitations screens with dark-theme support, owner-gated
  routes, and route guard tests (`AIX-185`).

### Changed
- Logging hygiene: stop echoing upstream AI provider and internal exception
  text to clients, drop user identity/email from auth logs, and sync
  `filter_parameters` with Rollbar `scrub_fields` (`AIX-370`).

### Fixed
- Stop the Cost Trend 30-day labels from overlapping (`AIX-114`).
- Add missing command palette navigation items and icons (`AIX-133`).
- Rename the export filename prefix from `db90-` to `aixle-insights-`
  (`AIX-427`).

## [1.2.0] - 2026-08-26

Second minor release after 1.1.0. Adds the member personal dashboard with
Team/Personal tabs and team access for members, plus nightly npm build
automation for `@aixle/insights`. Ships the security-headers + admin CSP
hardening, and a batch of CLI/API/web fixes. No database migrations.

### Added
- Member personal dashboard: Team/Personal tabs, usage table with tool logos,
  All Projects filter, and Team access for members like viewers
  (`AIX-113`, `AIX-593`).
- Nightly npm build automation for `@aixle/insights`: nightly-release resolve
  logic and a build-orchestration workflow (`AIX-739`).

### Changed
- Add security headers middleware and a Content Security Policy for the admin
  interface (`AIX-371`).

### Fixed
- Redact the OpenRouter webhook token from logs and Rollbar (`AIX-716`).
- Guard the local Keycloak default against production hosts in the CLI
  (`AIX-337`).
- Show the selected time window for the Members list Events/Cost columns
  (`AIX-583`).
- Add a project-scope subtitle to the Usage by Tool/Model chart (`AIX-531`).
- Replace remaining Aixle Insights branding in user-facing CLI copy (`AIX-624`).
- Use a Textarea for the org description field to match Figma (`AIX-709`).
- Restore the `w-48` default width on `ProjectFilterDropdown` (`AIX-114`).

## [1.1.0] - 2026-08-18

First minor release after 1.0.0. A large batch from `develop`: CLI/MCP
(`@aixle/insights`) hardening and new telemetry, API auth and CORS hardening,
leave-org access enforcement, and connector stuck-sync detection. One additive
migration (`testing_started_at` on `organization_connectors`).

### Added
- Claude `tool_use` classify/summarize helpers and per-turn derivative payload
  sync in the CLI (`AIX-259`).
- Multi-org MCP init: resolve the default org on exchange or return an org
  picker with remediations; surface the bound `organization_id` in
  health/status (`AIX-606`).
- Stable/Staging channel selector in the connect sheet, hidden on production
  (`AIX-618`).
- Cursor model resolution via `state.vscdb` fallback, stamped on daily-stats /
  commit / transcript payloads (`AIX-540`).
- `testing_started_at` timestamp on connectors for reliable stuck-sync
  detection (`AIX-628`).
- `eslint-plugin-security` lint gate and supply-chain audit fixes in the CLI
  package (`AIX-559`).

### Changed
- Prefer the OS keychain over `credentials.json` and harden cross-OS credential
  storage, including Windows fallback ACLs (`AIX-336`).
- Enforce HTTPS end-to-end in the CLI (`postEvent`, `lookupProjectByRemote`),
  threading an explicit `insecureHttpAllowed` opt-in (`AIX-539`).
- Contain repo paths at the git spawn boundary and reject option-shaped
  git/ssh argv (`AIX-546`, `AIX-547`).
- Use per-turn Cursor transcript timestamps instead of a single batch time
  (`AIX-605`).

### Fixed
- Harden API auth: scope CORS origins per environment and stop exposing the
  Authorization header, reject ingest tokens from deactivated orgs, fail closed
  on a missing webhook secret, and add CSRF state to the admin OAuth callback
  (`AIX-369`).
- Block former organization members (including global admins) from direct
  project access and stop domain auto-join from resurrecting left orgs
  (`AIX-611`).
- Exempt `project_id`/`organization_id`/`user_id` from secret redaction and
  unwrap double-encoded payloads before sanitizing (`AIX-541`).
- Stop `invalid_json` from echoing secret content and log present-but-invalid
  credential/config/state shapes (`AIX-699`).
- Log security-relevant parse failures without warning when keytar is
  unavailable (`AIX-558`).
- Flag stale and stuck connectors in the health rollup while keeping
  `last_sync_at` unchanged on reconnect (`AIX-628`).
- Sort Top Users by event count with a stable tie-break and remove an N+1 in
  the lookup (`AIX-613`).
- Force stale tabs to reload on a new deploy, defer the service-worker reload
  until no mutation is in flight, and infer the environment from `keycloakUrl`
  when `APP_ENV` is unset (`AIX-610`).
- Correct stale CLI paths and the MCP tool name in the setup copy
  (`AIX-588`).
- Fix a flaky audit-log spec on apostrophe names (`AIX-718`).

## [1.0.0] - 2026-08-05

First stable release. Promotes the `1.0.0-alpha.*` series to a final `1.0.0`
and ships the remaining `develop` batch on top of `1.0.0-alpha.9`: prompt
capture (opt-in, off by default), a hardened sanitizer, server-side event
search, cross-tab logout, dashboard filter parity, CLI/MCP rebrand to Aixle
Insights, and the `@aixle/insights` npm distribution channels. No new database
migrations run on deploy — `event_texts` and the orphaned-membership cleanup
already shipped with `1.0.0-alpha.9`.

### Added
- Prompt capture pipeline: `event_texts` hypertable, capture service, and a
  Temporal `PersistPromptActivity`, gated behind the opt-in
  `AIXLE_INSIGHTS_PROMPT_CAPTURE` flag (off by default) (`AIX-263`,
  `AIX-264`).
- EventDetail prompt-text display with a metadata table and `event_text`
  authorization policy (`AIX-264`).
- Server-side event search with an indexed `ToolEventFilterable` scope
  (`AIX-589`).
- `@aixle/insights` npm distribution: version-channel dist-tag routing,
  fail-closed on bad versions/channels, and the 0.2.0 release (`AIX-614`,
  `AIX-157`).

### Changed
- Rebrand the CLI/MCP surface off the `db90` prefix to Aixle Insights: helper
  renames, onboarding copy sync, and MCP tool names (`AIX-588`,
  `AIX-569`).
- Unify dashboard filter chrome across Team and Personal tabs and reset the
  standalone project filter on org change (`AIX-607`).
- Show role-owned projects in the admin user detail (`AIX-592`).
- Hide Manage Catalog behind a feature flag until enforcement ships
  (`AIX-602`).
- Gate the Events User filter deep-link behind admin/owner (`AIX-609`).

### Fixed
- Harden the sanitizer: exempt structural IDs by key rather than UUID shape,
  cut secrets-pattern false positives, widen phone PII matching, and refresh
  detection_summary on text-scan escalation (`AIX-363`, `AIX-263`).
- Clear the admin session on main-app logout and fix cross-tab logout
  (`AIX-589`).

## [1.0.0-alpha.9] - 2026-07-27

Ninth alpha release. A large batch from `develop`: user avatars and data
exports on Active Storage, an inactive-organization access gate, and a round of
auth/impersonation and dashboard fixes. Two migrations: Active Storage tables
(additive) and a one-time cleanup that deletes orphaned project memberships
(irreversible data delete — deploy in a low-ingest window).

### Added
- User avatar upload backed by Active Storage, with a dedicated
  `UserAvatarsController`, validation, and upload-error surfacing
  (`AIX-317`).
- Exports UI and `ExportRecord` CRUD (`AIX-225`).
- Personal usage export endpoint and profile section, with CSV-injection and
  date-range guards (`AIX-226`).
- Inactive-organization gate: list filter, empty-state page, route guard, and
  header/path 403 enforcement (`AIX-590`).
- Time-range selector and period labels on the Project Members tab
  (`AIX-587`).

### Changed
- Brand scheduled report emails to match the Aixle Insights design and extract
  shared email styles (`AIX-466`).
- Clean up project memberships when a user leaves or is removed from an
  organization; one-time backfill deletes existing orphaned rows
  (`AIX-591`).

### Fixed
- Remove the doubled `/api/v1` prefix in the personal export download link
  (`AIX-505`).
- Harden impersonation token-expiry edge cases and prevent the admin profile
  from leaking during impersonation (`AIX-584`).
- Fix dashboard range toggles: selected state, radiogroup semantics, and roving
  focus so arrow keys work after the first press (`AIX-604`).
- Fix bar-chart tool colors to match Figma and give GitHub its own color
  instead of the same grey as "Other" (`AIX-586`).
- Clear the stored org on logout so `default_org_id` applies on re-login and
  silent-renew stops false-positiving (`AIX-318`).
- Stop searching the virtual `user_display` field in the admin audit-log
  controller (`AIX-570`).

## [1.0.0-alpha.8] - 2026-07-21

Eighth alpha release. Code-only batch from `develop` — no database migrations.
Secret-scanner hardening, admin `/admin` auth routing, Events user filter,
project delete/member error handling, and project overview UI polish.

### Added
- User filter sub-menu on the Events page, restricted to admin/owner
  (`AIX-564`).
- Auto-add event-contributing users to project members (`AIX-331`).

### Changed
- Route unauthenticated `/admin` through the app login instead of Keycloak, via
  a route helper (`AIX-568`).
- Drive the personal-dashboard Prompt Insights section from a runtime container
  flag and hide it on the Member Dashboard until the scorer ships (`AIX-572`).
- Project overview stat cards: readability, tokens, and Most Used Tool logo/type
  treatment; add `totalTokensIn/Out` to the project stats swagger schema
  (`AIX-131`).
- ProjectCard interaction rework — icon, star click, dropdown navigation, and
  click pass-through to the stretched link; navigate straight to settings from
  the Edit menu (`AIX-135`, `AIX-578`).
- Unify the admin org-delete block message and move it to locales
  (`AIX-561`).
- Rename CSV export filenames from the `db90` prefix to `Aixle Insights`
  (`AIX-567`).

### Fixed
- Harden the secret scanner: anchored `api_key`/`openai_key` patterns, dedup
  matches, skip structural keys, and drop `sk-` false positives (`AIX-579`).
- Return 422 instead of 500 on project delete with dependents and surface the
  real server error (`AIX-562`).
- Show an error when downgrading or removing the last project owner/member
  (`AIX-383`).
- Deep-link Recent Activity's "View all" to the active filters (`AIX-565`).

## [1.0.0-alpha.7] - 2026-07-16

Hotfix on top of `1.0.0-alpha.6`. The alpha.6 production deploy failed in the
`Run DB Migrations` step: `BackfillContinuousAggregates` called
`refresh_continuous_aggregate()` inside the implicit migration transaction, which
TimescaleDB rejects (`cannot run inside a transaction block`). Same feature scope
as alpha.6 — this release only makes that migration runnable.

### Fixed
- Add `disable_ddl_transaction!` to `BackfillContinuousAggregates` so the CAGG
  refresh runs outside a transaction block (`AIX-421`).

## [1.0.0-alpha.6] - 2026-07-16

Sixth alpha release. Large accumulated batch from `develop`: TimescaleDB
continuous-aggregate–backed stats, Events server-side sorting, admin session
hardening, project team UI, and auth/Rollbar resilience. Three migrations on the
`tool_events` hypertable (two brief write-blocking index ops + a full CAGG
backfill — deploy in a low-ingest window).

### Added
- Stats served through TimescaleDB continuous aggregates with a hybrid
  recent-window reader + historical backfill (`AIX-421`).
- 20s Redis cache on all StatsController actions with a project-scoped cache key
  (`AIX-422`).
- ProjectTeamSection on the project overview and a reworked ProjectCard
  (`AIX-135`).
- Generic GroupedBarChart extracted from ToolUsageByDayChart (`AIX-131`).
- Project/period filters on the Recent Activity widget (`AIX-523`).
- Time-range selector on the member profile page (`AIX-566`).

### Changed
- Server-side Events sorting with composite hypertable indexes and a
  ToolEventSortScope; NULL cost/tokens sort as lowest value (`AIX-334`).
- Harden admin auth: server-side admin session (avoid cookie overflow), CSP
  form-action allowance for the Keycloak origin, full logout termination, and
  external_origin pinned to APP_HOST in staging/production (`AIX-563`).
- Gate project repo controls and redirect non-owners away from settings
  (`AIX-501`).
- Reject non-Admin Anthropic API keys before saving a connector; snapshot
  audit-log before-state (`AIX-441`).

### Fixed
- Add timeouts, bounded retry, and Rollbar reporting to Keycloak admin calls
  (`AIX-529`).
- Harden auth silent-renew / callback failure handling (`AIX-528`).
- Keep the web app rendering when the Rollbar client token is empty and move
  AppRollbarProvider out of main for Fast Refresh (`AIX-581`).
- Stop JwtAuth from masking downstream errors as 401 and allow disconnecting a
  connector with synced tool events (`AIX-465`).
- Make the ingest token setup panel scrollable so a wrapped setup tab no longer
  overlaps content (`AIX-518`).
- Gracefully handle events with no prompt text (`AIX-511`).
- Truncate long org names in invitation cards (`AIX-373`).

## [1.0.0-alpha.5] - 2026-07-13

Fifth alpha release. A large accumulated batch from `develop`: multi-Slack
connectors, export delivery fixes, token-accuracy normalization, access-control
tightening, and the release runbook. Two reversible migrations (multi-Slack
index + a batched token backfill on the `tool_events` hypertable).

### Added
- Multiple Slack connectors per project with fan-out delivery and connector
  rename/label UI (`AIX-362`).
- Release & hotfix runbook at `docs/RELEASE.md` (`AIX-169`).

### Changed
- Thread the dashboard project filter through per-tab tool-insights stats and
  scope them by `project_id` (`AIX-524`).
- Hide Library/Feedback nav stubs and remove Terms/Privacy links (`AIX-510`).
- Move export jobs to a dedicated `exports` queue and drop Aixle Insights branding from
  export emails and filenames (`AIX-401`).
- Bump Keycloak to 26.6.4 for jdbc-ping clustering (`AIX-527`).
- Restrict data contribution to Owners and Members (`AIX-503`).
- Hide project management actions and guard settings for viewers (`AIX-501`).

### Fixed
- Normalize cache-inflated `tokens_in` at ingest and backfill the post-350
  window on existing events (`AIX-519`).
- Fix scheduled export delivery and download URLs via direct S3 presigned links
  (`AIX-401`).
- Process the `mailers` queue so invitation emails actually deliver
  (`AIX-468`).
- Fix 500 errors on admin delete of an organization or user by covering the
  remaining foreign-key gaps (`AIX-372`).
- Align the audit-log admin dashboard with the real schema (`AIX-520`).
- Validate duplicate project names and extract create/update into form objects
  (`AIX-507`).
- Redirect detail pages on organization switch and reset the dashboard project
  filter on org switch (`AIX-346`, `AIX-530`).
- Paginate the project issues list (`AIX-494`).
- Keep the Cost Trend chart as a rolling window for the current month
  (`AIX-496`).
- Derive the ActionCable URL from the page origin (`AIX-497`).
- Use the local calendar date for Events date presets and apply the `user_id`
  filter on the Events page (`AIX-498`, `AIX-506`).
- Show the real event time and git author in the Event Drawer (`AIX-499`).
- Prevent connector icons from squishing in flex rows (`AIX-500`).
- Key the Events `risk_level` filter off the latest audit log rather than any
  historical match (`AIX-464`).
- Remove ActiveSupport `presence`/`present?` calls from the Temporal worker
  (`AIX-333`).

## [1.0.0-alpha.4] - 2026-07-07

Fourth alpha release. A focused production-readiness pass (`AIX-333`): make
the required-env contract explicit and fail fast, harden S3/SES/admin auth, and
add an environment audit task. No database migrations.

### Added
- `production_readiness` rake tasks: `check_env` (audits ~30 required prod/staging
  env vars and aborts on any missing), `send_test_email`, and `oauth_checklist`
  (`AIX-333`).

### Changed
- Storage uploads use the ECS task IAM role for S3 instead of relying on implicit
  credentials (`AIX-333`).
- Raw event store and the Temporal `fetch_raw_event` activity hardened around
  S3/SES access and error handling (`AIX-333`).

### Fixed
- Fail fast on a missing `SMTP_ADDRESS` in production/staging: drop the implicit
  `smtp.sendgrid.net` default so a misconfigured mailer surfaces at boot instead
  of silently mis-sending (`AIX-333`).
- Tighten admin authentication on the affected endpoints (`AIX-333`).

## [1.0.0-alpha.3] - 2026-07-06

Third alpha release. Ships product features and fixes cut from `develop` since
`1.0.0-alpha.2`, focused on production hardening (TLS/host allow-list), the
Aixle Insights rebrand, and timezone/Jira-sync/invitation fixes.

### Added
- "No Project" option in the dashboard project filter (`AIX-445`).
- Model column in the org Events list table and tokens in/out split in the Event
  Drawer (`AIX-393`, `AIX-394`).
- Admin invitation management: create, edit, and delete (`AIX-289`).
- Auto-enqueue provider sync after the first OAuth connect (`AIX-451`).

### Changed
- Rebrand admin panel and remaining API references from Aixle Insights to Aixle Insights
  (`AIX-495`).
- Relabel tool charts to remove the AI-only implication (`AIX-444`).
- Rename `client_time_zone` to `client_zone` (`AIX-447`).

### Fixed
- Enforce `force_ssl` and `config.hosts` in production and staging; move the host
  allow-list into a top-level module and allow the internal Cloud Map host
  (`AIX-367`).
- Anchor dashboard, project events, and export date ranges to the user timezone
  (`AIX-447`).
- Jira/Linear sync UX: reset `issues_synced_at` on re-link, delete stale issues,
  refetch on sync completion, and correct the syncing state (`AIX-450`).
- Invitation flow: apply invited role on existing membership, preserve redirect
  through OAuth login, idempotent accept, email delivery and SMTP settings
  (`AIX-289`).
- Normalize and harden `project_id=none` scoping in stats (`AIX-445`).
- Break the health/connectors invalidation loop and probe health on load
  (`AIX-419`).
- Respect the selected date range for Tool Insights active users (`AIX-502`).
- Remove the implicit 30-day cutoff from aggregated report exports (`AIX-449`).
- Use the ECS IAM role for S3 storage instead of explicit AWS keys (`AIX-289`).

## [1.0.0-alpha.2] - 2026-07-01

Second alpha release. Ships product features cut from `develop` since
`1.0.0-alpha.1`, plus security hardening and CI/deploy alignment for the new
staging AWS account.

### Added
- Aggregated report exports API (`AIX-223`).
- Scheduled report exports: CRUD, background job, and mailer delivery (`AIX-224`).
- Terms of Service and Privacy Policy pages with links on the login screen (`AIX-320`).
- Centralized frontend route paths via `AppRoutes` constants (`AIX-320`).

### Fixed
- Risk Alerts events filter: `not_none` returning zero results, drill-down hiding
  filtered events, and risk-level filtering via `audit_logs` for all levels
  (`AIX-414`).
- Scheduled exports: schedule drift, `deliver_later` handling, monthly clamp bug,
  and duplicate delivery (`SKIP LOCKED`) (`AIX-224`).
- Legal pages: return navigation and undefined project id in settings route calls
  (`AIX-320`).
- Timeseries schema bootstrap: `CREATE SCHEMA IF NOT EXISTS` in `structure.sql`
  (`AIX-368`).

### Security
- Admin JWT verification: close account-takeover path (missing signature check),
  add `iss`/`aud` validation in `Keycloak::JwtVerifier` (`AIX-366`).
- Authorization on nested project resources: scope `set_project` + `authorize!`,
  harden A01-3 existence leaks in project/org controllers (`AIX-368`).

### Changed
- Legal pages brand copy: Aixle Insights → Aixle Insights (`AIX-320`).
- CI/CD and remote deploy Makefile: unified `aixle-db90` project name and deploy
  role for staging and production (new staging AWS account).

## [1.0.0-alpha.1] - 2026-06-29

First tagged release. Scope is intentionally narrow: this alpha validates the
production infrastructure (image build, DB migrations, secrets/ENV wiring,
service boot, deploy pipeline, Rollbar) ahead of the full 1.0.0. Feature content
continues to land on `develop` and ships in subsequent `1.0.0-alpha.*` / `-rc.*`
tags cut from the same `release/1.0.0` branch.

### Added
- Initial Aixle Insights platform release cut from `develop` for production infrastructure validation.

[1.19.0]: https://github.com/AixleHQ/insights/releases/tag/v1.19.0
[1.18.0]: https://github.com/AixleHQ/insights/releases/tag/v1.18.0
[1.17.0]: https://github.com/AixleHQ/insights/releases/tag/v1.17.0
[1.16.1]: https://github.com/AixleHQ/insights/releases/tag/v1.16.1
[1.16.0]: https://github.com/AixleHQ/insights/releases/tag/v1.16.0
[1.15.0]: https://github.com/AixleHQ/insights/releases/tag/v1.15.0
[1.14.0]: https://github.com/AixleHQ/insights/releases/tag/v1.14.0
[1.13.0]: https://github.com/AixleHQ/insights/releases/tag/v1.13.0
[1.12.0]: https://github.com/AixleHQ/insights/releases/tag/v1.12.0
[1.11.1]: https://github.com/AixleHQ/insights/releases/tag/v1.11.1
[1.11.0]: https://github.com/AixleHQ/insights/releases/tag/v1.11.0
[1.10.0]: https://github.com/AixleHQ/insights/releases/tag/v1.10.0
[1.9.0]: https://github.com/AixleHQ/insights/releases/tag/v1.9.0
[1.8.0]: https://github.com/AixleHQ/insights/releases/tag/v1.8.0
[1.7.0]: https://github.com/AixleHQ/insights/releases/tag/v1.7.0
[1.6.0]: https://github.com/AixleHQ/insights/releases/tag/v1.6.0
[1.5.0]: https://github.com/AixleHQ/insights/releases/tag/v1.5.0
[1.4.0]: https://github.com/AixleHQ/insights/releases/tag/v1.4.0
[1.3.0]: https://github.com/AixleHQ/insights/releases/tag/v1.3.0
[1.2.0]: https://github.com/AixleHQ/insights/releases/tag/v1.2.0
[1.1.0]: https://github.com/AixleHQ/insights/releases/tag/v1.1.0
[1.0.0]: https://github.com/AixleHQ/insights/releases/tag/v1.0.0
[1.0.0-alpha.9]: https://github.com/AixleHQ/insights/releases/tag/v1.0.0-alpha.9
[1.0.0-alpha.8]: https://github.com/AixleHQ/insights/releases/tag/v1.0.0-alpha.8
[1.0.0-alpha.7]: https://github.com/AixleHQ/insights/releases/tag/v1.0.0-alpha.7
[1.0.0-alpha.6]: https://github.com/AixleHQ/insights/releases/tag/v1.0.0-alpha.6
[1.0.0-alpha.5]: https://github.com/AixleHQ/insights/releases/tag/v1.0.0-alpha.5
[1.0.0-alpha.4]: https://github.com/AixleHQ/insights/releases/tag/v1.0.0-alpha.4
[1.0.0-alpha.3]: https://github.com/AixleHQ/insights/releases/tag/v1.0.0-alpha.3
[1.0.0-alpha.2]: https://github.com/AixleHQ/insights/releases/tag/v1.0.0-alpha.2
[1.0.0-alpha.1]: https://github.com/AixleHQ/insights/releases/tag/v1.0.0-alpha.1
