/**
 * API Response Types
 *
 * These types match the Rails API responses.
 */

// User types
export interface User {
  id: string;
  email: string;
  name: string | null;
  avatarUrl: string | null;
  role: "owner" | "member" | "viewer";
  /** Platform-wide admin (API key `global_admin`, Alba camelCase `globalAdmin`). */
  globalAdmin?: boolean;
  /** Alternate naming used in some mocks / legacy code paths. */
  super_admin?: boolean;
  created_at: string;
  updated_at: string;
  lastSignInAt: string | null;
}

export interface CurrentUser extends User {
  organizations: Organization[];
  settings: Record<string, string>;
}

// Organization types
export interface Organization {
  id: string;
  name: string;
  slug: string;
  description?: string;
  logo_url: string | null;
  is_active?: boolean;
  user_role?: MemberRole;
  userRole?: MemberRole;
  /** IANA timezone for dashboard day buckets (AIX-750). Default UTC. */
  timezone?: string;
  created_at: string;
  updated_at: string;
}

export interface OrganizationWithStats extends Organization {
  member_count: number;
  project_count: number;
  connector_count: number;
}

// Organization member types
export interface OrganizationMember {
  id: string;
  /** API JSON uses camelCase (`userId`). */
  userId?: string;
  user_id?: string;
  organization_id: string;
  role: "owner" | "member" | "viewer";
  user: User;
  createdAt?: string;
  updatedAt?: string;
  /** Null when the caller may not see this member's per-person figures (US 10). */
  total_tokens?: number | null;
  total_events?: number | null;
  total_cost?: number | null;
  last_active_at?: string | null;
  cli_connected?: boolean;
}

// Project types
export interface Project {
  id: string;
  name: string;
  description: string | null;
  organization_id: string | null;
  organizationId?: string | null;
  repository_url: string | null;
  repositoryUrl: string | null;
  git_remote_url: string | null;
  gitRemoteUrl: string | null;
  is_active: boolean;
  isActive?: boolean;
  created_at: string;
  createdAt?: string;
  updated_at: string;
  updatedAt?: string;
}

export interface ProjectWithStats extends Project {
  event_count: number;
  eventCount?: number;
  total_cost_usd: number;
  totalCostUsd?: number;
  last_event_at: string | null;
  lastEventAt?: string | null;
  connectors: { id: string; provider: string }[];
  jiraProjectKey?: string | null;
  jiraConnectorId?: string | null;
  linearProjectId?: string | null;
  linearProjectName?: string | null;
  linearConnectorId?: string | null;
  issuesSyncedAt?: string | null;
  currentUserRole?: "owner" | "member" | "viewer" | null;
  sourceControlSummary?: SourceControlSummary[];
  issueThroughputSummary?: IssueThroughputSummary[];
}

export interface SourceControlSummary {
  provider: string;
  repositoryCount: number;
  linkedRepositoryCount?: number;
  commitCount: number;
  reviewCount: number;
  pipelineCount: number;
  lastActivityAt: string | null;
  lastSyncAt: string | null;
}

export interface IssueThroughputSummary {
  provider: string;
  issueCount: number;
  completedCount: number;
  stateChangeCount: number;
  cycleCount: number;
  lastActivityAt: string | null;
  lastSyncAt: string | null;
}

// Connector types
export type ConnectorProvider = "github" | "gitlab" | "bitbucket" | "jira" | "linear" | "anthropic" | "openai" | "openrouter" | "gemini" | "cursor" | "slack" | "github_copilot" | "bedrock" | "otel" | "email_invoice" | "aixle_flow";
export type ConnectorStatus = "connected" | "testing" | "error" | "disconnected";
export type ConnectorScope = "org" | "project" | "persona";

export type ConnectorRejectionReason =
  | "rotated_token"
  | "connector_disconnected"
  | "rate_limited"
  | "quota_exceeded"
  | "project_role_required"
  | "payload_too_large"
  | "ingest_backlog";

/** Rejected OTLP ingest summary. Returned to org owners and platform admins only. */
export interface ConnectorRejection {
  lastRejectedAt: string;
  count: number;
  /**
   * Aixle Flow refusals carry a detail after a prefix: `chunk_rejected: <reason>` (whole chunk),
   * `records_rejected: <first reason>` (records in partialSuccess), `records_dropped_async: <error class>`
   * (rows the database refused while writing a queued batch).
   */
  reason:
    | ConnectorRejectionReason
    | `chunk_rejected: ${string}`
    | `records_rejected: ${string}`
    | `records_dropped_async: ${string}`;
}

/**
 * Aixle Flow records Insights answered and did not store because it cannot read them yet
 * (owner view, FLOW-358). `reason` is `unsupported_runtime: <agent type>` or
 * `unsupported_format: <agent type>`.
 */
export interface ConnectorSkipped {
  lastSkippedAt: string;
  count: number;
  reason: string;
}

/** Aixle Flow ingest inbox of a connection (owner view): records accepted and not yet written. */
export interface IngestBacklog {
  pendingRecords: number;
  pendingBatches: number;
  oldestPendingAt: string | null;
  /** Batches that failed after every retry; kept 7 days for a manual retry. */
  failedBatches: number;
  /** Exception class of the most recent batch error, never a message. */
  lastError: string | null;
}

/** Flow-side facts for an `aixle_flow` connector. deploymentName/Kind land with bug #163. */
export interface AixleFlowSummary {
  companyId: string | null;
  companyName: string | null;
  deploymentId: string | null;
  deploymentName?: string | null;
  deploymentKind?: "hosted" | "self_hosted" | null;
  connectedAt: string | null;
  lastSeenAt: string | null;
  lastRotatedAt: string | null;
}

/** Response of POST /aixle_flow/pairing_codes (plaintext code is returned only once). */
export interface PairingCode {
  code: string;
  expiresAt: string;
}

export interface Connector {
  id: string;
  organizationId?: string;
  organization_id?: string;
  connectorType: ConnectorProvider;
  connector_type?: ConnectorProvider;
  isActive: boolean;
  is_active?: boolean;
  status: ConnectorStatus;
  scope: ConnectorScope;
  label?: string | null;
  externalAccountId?: string | null;
  external_account_id?: string | null;
  externalAccountName?: string | null;
  external_account_name?: string | null;
  lastSyncAt?: string | null;
  last_sync_at?: string | null;
  lastError?: string | null;
  last_error?: string | null;
  rejection?: ConnectorRejection | null;
  skipped?: ConnectorSkipped | null;
  repositoryCount?: number;
  repository_count?: number;
  syncedEventCount?: number;
  synced_event_count?: number;
  lastEventAt?: string | null;
  last_event_at?: string | null;
  tokenExpired?: boolean;
  token_expired?: boolean;
  createdAt?: string;
  created_at?: string;
  updatedAt?: string;
  updated_at?: string;
  // GitHub Copilot-specific fields (camelCase only — serialized by Alba with transform_keys :lower_camel)
  seatCount?: number | null;
  activeUsersCount?: number | null;
  copilotConnector?: boolean;
  // Anthropic claude.ai subscription seat rate (operator-entered; no price API)
  pricePerSeatUsd?: number | null;
  config?: Record<string, unknown>;
  // Webhook fields
  webhookActive?: boolean;
  webhookToken?: string;
  webhookSecretSet?: boolean;
  tokenSet?: boolean | null;
  ingestToken?: string;
  // Source-control configuration fields (null for non-source-control connectors)
  syncRepositories?: boolean | null;
  syncPullRequests?: boolean | null;
  // Email-invoice inbox fields (email_invoice only)
  inboxAddress?: string | null;
  inboxLocalPart?: string | null;
  invoiceCount?: number | null;
  invoiceCountThisMonth?: number | null;
  lastInvoiceReceivedAt?: string | null;
  // Aixle Flow connection facts (aixle_flow only)
  aixleFlow?: AixleFlowSummary | null;
  ingestBacklog?: IngestBacklog | null;
}

// Ingested provider invoice (AIX-821). Origin-verification posture + parsed facts.
export type InvoiceTrust = "verified" | "forwarded" | "unverified";
export type InvoiceParseStatus = "unparsed" | "parsed" | "needs_review";
export type InvoiceLineKind =
  | "subscription"
  | "seat_proration"
  | "extra_usage"
  | "prepaid_credits"
  | "tax"
  | "discount"
  | "other";

export type InvoiceSeatTier = "premium" | "standard";

export interface InvoiceLine {
  kind: InvoiceLineKind;
  description?: string;
  qty?: number;
  amount: number;
  unit_price?: number;
  // Seat tier for subscription / seat_proration lines (Anthropic Premium vs Standard).
  tier?: InvoiceSeatTier | null;
}

export interface InvoiceAttachmentRef {
  index: number;
  filename: string;
  contentType?: string;
  content_type?: string;
  byteSize?: number;
  byte_size?: number;
}

export interface ProviderInvoice {
  id: string;
  organizationId: string;
  provider: string;
  messageId: string;
  fromAddress?: string | null;
  subject?: string | null;
  receivedAt: string;
  trust: InvoiceTrust;
  dkimPass?: boolean | null;
  spfPass?: boolean | null;
  dmarcPass?: boolean | null;
  parseStatus: InvoiceParseStatus;
  invoiceNumber?: string | null;
  vendorAccountId?: string | null;
  currency?: string | null;
  total?: number | null;
  amountPaid?: number | null;
  parsedLines: InvoiceLine[];
  hasOriginal: boolean;
  attachments: InvoiceAttachmentRef[];
  manuallyVerifiedAt?: string | null;
  trustedForBilling: boolean;
}

export interface InvoiceSummary {
  month: string;
  billedTotal: number;
  billedSeatTotal: number;
  billedExtraTotal: number;
  heldTotal: number;
  invoiceCount: number;
  currency: string;
}

export type SeatsByTier = Partial<Record<InvoiceSeatTier | "untiered", number>>;

export interface SeatTimelineEntry {
  invoiceId: string;
  receivedAt: string;
  kind: "subscription" | "seat_proration";
  seatsBefore: number;
  delta: number;
  seatsAfter: number;
  seatsAfterByTier: SeatsByTier;
  consistent: boolean;
}

export interface SeatTimeline {
  finalSeats: number;
  finalSeatsByTier: SeatsByTier;
  consistent: boolean;
  entries: SeatTimelineEntry[];
}

// Project connector types
export type ProjectConnectorProvider = "anthropic" | "openai" | "openrouter" | "gemini" | "slack";

export interface ProjectConnector {
  id: string;
  projectId?: string;
  project_id?: string;
  connectorType: ProjectConnectorProvider;
  connector_type?: ProjectConnectorProvider;
  isActive: boolean;
  is_active?: boolean;
  status: ConnectorStatus;
  scope: ConnectorScope;
  label?: string | null;
  externalAccountId?: string | null;
  external_account_id?: string | null;
  externalAccountName?: string | null;
  external_account_name?: string | null;
  lastSyncAt?: string | null;
  last_sync_at?: string | null;
  lastError?: string | null;
  last_error?: string | null;
  tokenExpired?: boolean;
  token_expired?: boolean;
  createdAt?: string;
  created_at?: string;
  updatedAt?: string;
  updated_at?: string;
}

// Tool account types
export interface ToolAccount {
  id: string;
  toolName: string;
  connectionState: "inactive" | "active" | "waiting_for_connection";
  externalUserId: string | null;
  externalUsername: string | null;
  externalEmail: string | null;
  organizationMembershipId: string;
  tokenExpired: boolean;
  tokenExpiresAt: string | null;
  createdAt: string;
  updatedAt: string;
  lastUsedAt?: string | null;
  scope: ConnectorScope;
  ingestToken?: string; // one-time, only present immediately after create/regenerate
}

/** Current user's ingest tool rows from GET /users/me/tool_accounts (no persisted token). */
export interface MyToolAccountMetadata {
  id: string;
  toolName: string;
  displayName: string;
  connectionState: "inactive" | "active" | "waiting_for_connection";
  createdAt: string;
  updatedAt: string;
  lastUsedAt: string | null;
}

/** One row of GET /users/me/tool_status — setup status of a supported tool for the current user. */
export interface MyToolStatus {
  toolName: "claude_code" | "cursor" | "codex" | "gemini_cli" | "kiro";
  displayName: string;
  accountState: "inactive" | "active" | "waiting_for_connection" | null;
  lastEventAt: string | null;
}

/** Response body `data` from POST /integrations/mcp/exchange (subset used by Settings). */
export interface McpIngestExchangeData {
  ingestHost: string;
  organizationId: string;
  ingestToken?: string;
  toolName?: string;
  accounts?: Record<string, { ingestToken: string }>;
}

// Event types
export const RISK_LEVELS = ["none", "low", "medium", "high", "critical"] as const;
export type RiskLevel = (typeof RISK_LEVELS)[number];
export type EventType =
  | "chat"
  | "completion"
  | "edit"
  | "commit"
  | "review"
  | "test"
  | "debug"
  | "refactor"
  | "documentation"
  | "other"
  | "issue"
  | "comment"
  | "sprint"
  | "tool_use"
  | "tool_decision"
  | "api_request"
  | "user_prompt"
  | "assistant_response"
  | "mcp_server_connection"
  | "plugin_loaded"
  | "hook_registered"
  | "subagent_completed"
  | "api_error"
  | "api_retries_exhausted"
  | "compaction"
  | "hook_execution_start"
  | "hook_execution_complete"
  | "retention_sweep"
  | "skill_activated"
  | "transport"
  | "startup_phase"
  | "turn_ttft"
  | "semantic_duplicate"
  | "model_routing";

export interface ToolEvent {
  id: string;
  toolName: string;
  eventType: EventType;
  attribution: string;
  riskLevel: RiskLevel;
  // NULL for an Aixle Flow row whose cost is unknown: render with formatCostOrUnknown.
  costUsd: number | null;
  // Aixle Flow events only (reported / estimated / credit_based); null when cost is unknown.
  costBasis?: string | null;
  inputTokens: number | null;
  outputTokens: number | null;
  cacheReadTokens?: number | null;
  cacheWriteTokens?: number | null;
  // TODO: align list and detail serialisers to use the same token field names
  tokensIn?: number | null;
  tokensOut?: number | null;
  tokensTotal?: number | null;
  model: string | null;
  securityFindings: SecurityFinding[];
  user: { id: string; email: string; name: string | null; avatarUrl?: string | null } | null;
  project: { id: string; name: string; slug?: string; gitRemoteUrl?: string | null; repositoryUrl?: string | null } | null;
  repository?: { id: string; name?: string | null; fullName?: string | null; url?: string | null } | null;
  createdAt: string;
  occurredAt: string;
  correlationMethod?: string | null;
  correlationConfidence?: number | null;
  ingestChannel?: string | null;
  suggestedUser?: { id: string; email: string; name: string | null; avatarUrl?: string | null } | null;
  // Git author of an unattributed SCM event (null when the event has a user or is masked).
  unmatchedAuthor?: UnmatchedAuthor | null;
  // Detail-only fields (returned by the show endpoint, not the list endpoint)
  metadata?: Record<string, unknown> | null;
  durationMs?: number | null;
  auditLog?: AuditLog | null;
  // Owner-only captured prompt text. Key is omitted entirely for non-owners;
  // null when no captured text exists (capture off / not yet captured).
  eventText?: {
    userText: string | null;
    assistantText: string | null;
    sanitizedAt: string | null;
  } | null;
}

export interface EventsUnmappedActor {
  identifier: string;
  tool_name: string;
  event_count: number;
  candidate_user_id: string | null;
}

export type AttributionRunState = "idle" | "queued" | "running";

export interface AttributionRunStatus {
  status: AttributionRunState;
  requested_at: string | null;
  started_at: string | null;
  finished_at: string | null;
  last_result: {
    correlated: number;
    failed: number;
    projects_correlated: number;
    error: string | null;
  } | null;
  cooldown_until: string | null;
}

export interface SecurityFinding {
  type: string;
  severity: RiskLevel;
  description: string;
  location: { start: number; end: number } | null;
}

export interface EventAuditEntry {
  id: string;
  action: string;
  actor: { id: string; email: string; name: string | null } | null;
  changes: Record<string, unknown>;
  created_at: string;
}

// Stats types
export interface OverviewStats {
  total_events: number;
  total_cost_usd: number;
  events_today: number;
  cost_today_usd: number;
  active_users: number;
  risk_alerts: number;
  events_change_percent: number | null;
  cost_change_percent: number | null;
  // Token metrics
  total_tokens_in?: number;
  total_tokens_out?: number;
  total_tokens?: number;
  tokens_today?: number;
  total_cache_read_tokens?: number;
  total_cache_write_tokens?: number;
}

// Discriminated union for the dashboard period selector.
// type: "month" = a specific calendar month (value = "YYYY-MM")
// type: "all_time" = unbounded, all available history
export type DashboardPeriod =
  | { type: "month"; value: string }
  | { type: "all_time" };

export interface DailyStats {
  date: string;
  event_count: number;
  cost_usd: number;
  input_tokens: number;
  output_tokens: number;
}

export interface HourlyStats {
  hour: string;
  event_count: number;
  cost_usd: number;
}

export interface ToolUsageStats {
  tool_name: string;
  event_count: number;
  cost_usd: number;
  percentage: number;
}

// Alert types
export type AlertSeverity = "info" | "warning" | "error" | "critical";

export interface Alert {
  id: string;
  organization_id: string;
  severity: AlertSeverity;
  title: string;
  message: string;
  is_read: boolean;
  created_at: string;
  triggered_by?: string;
  project_name?: string;
  project_id?: string;
  event_id?: string;
  notification_status?: "sent" | "failed" | "pending";
}

// Audit log types (shared shape — both serializers output identical JSON)
export interface AuditLog {
  id: string;
  action: string;
  resourceType: string | null;
  resourceId: string | null;
  /** Present only for callers with full access (project owner, org owner); absent otherwise */
  trackedChanges?: Record<string, unknown>;
  metadata: Record<string, unknown>;
  /** Present only for callers with full access (project owner, org owner); absent otherwise */
  ipAddress?: string | null;
  userAgent?: string | null;
  createdAt: string;
  actor: { id: string; email: string; name: string | null } | null;
}

export type OrganizationAuditLog = AuditLog;
export type ProjectAuditLog = AuditLog;

export interface UnifiedAuditLog extends AuditLog {
  scope: "organization" | "project" | "admin";
  severity: "info" | "warning" | "critical" | null;
  outcome: "success" | "failure" | null;
}

export interface UnifiedPaginatedMeta {
  current_page: number;
  total_pages: number;
  total_count: number;
  per_page: number;
  truncated: boolean;
}

// Pagination types
export interface PaginatedResponse<T> {
  data: T[];
  meta: {
    current_page: number;
    total_pages: number;
    total_count: number;
    per_page: number;
  };
}

// Retention policy types — values match backend model constants
export type RawEventTtl = "6_hours" | "12_hours" | "24_hours" | "48_hours" | "72_hours";
export type ToolEventsRetention = "30_days" | "60_days" | "90_days" | "180_days" | "365_days" | "730_days";
export type HourlyAggregateRetention = "90_days" | "180_days" | "365_days" | "730_days";
export type DailyAggregateRetention = "365_days" | "730_days" | "1095_days" | "forever";

export interface RetentionPolicy {
  rawEventTtl: RawEventTtl;
  toolEventsRetention: ToolEventsRetention;
  hourlyAggregateRetention: HourlyAggregateRetention;
  dailyAggregateRetention: DailyAggregateRetention;
  costThresholdCents: number | null;
  tokenThreshold: number | null;
  alertEnabled: boolean;
}

export interface ProjectRetentionPolicy {
  id: string;
  projectId: string;
  rawEventTtl: RawEventTtl;
  toolEventsRetention: ToolEventsRetention;
  hourlyAggregateRetention: HourlyAggregateRetention;
  dailyAggregateRetention: DailyAggregateRetention;
  retentionReason?: string;
  updatedById?: string;
  costThresholdCents: number | null;
  tokenThreshold: number | null;
  alertEnabled: boolean;
  createdAt: string;
  updatedAt: string;
}

export interface NotificationRoute {
  id: string;
  organizationId: string;
  notificationType: "cost_alert" | "token_alert" | "retention_warning" | "risk_alert";
  recipientType: "role" | "user";
  recipientRole: MemberRole | null;
  recipientUserId: string | null;
  enabled: boolean;
  createdAt: string;
  updatedAt: string;
}

export interface RetentionPreview {
  cutoffDate: string | null;
  estimatedRecords: number | null;
}

export type RetentionPurgeStatus = "success" | "partial" | "failed";
export type RetentionPolicyType = "org" | "project";

export interface RetentionPurgeLog {
  id: number;
  organizationId: string;
  projectId: string | null;
  retentionPolicyType: RetentionPolicyType;
  retentionDaysApplied: number;
  cutoffTimestamp: string;
  recordsDeleted: number;
  jobRunAt: string;
  status: RetentionPurgeStatus;
  errorMessage: string | null;
  createdAt: string;
}

// Invitation types
export type InvitationStatus = "pending" | "accepted" | "revoked" | "expired";
export type MemberRole = "owner" | "member" | "viewer";

export interface Invitation {
  id: string;
  token: string;
  email: string;
  role: MemberRole;
  status: InvitationStatus;
  organization: {
    id: string;
    name: string;
    slug: string;
  };
  invitedBy: {
    id: string;
    name: string;
    email: string;
  };
  expiresAt: string;
  acceptedAt: string | null;
  createdAt: string;
  updatedAt: string;
}

export interface InvitationPublic {
  id: string;
  token: string;
  role: MemberRole;
  status: InvitationStatus;
  organization: {
    id: string;
    name: string;
    slug: string;
  };
  invitedByName: string;
  expired: boolean;
  expiresAt: string;
}

// Jira issue types
export interface Issue {
  id: string;
  key: string;
  summary: string;
  status?: string;
  statusCategory?: string;
  issueType?: string;
  priority?: string;
  assigneeName?: string;
  assigneeId?: string;
  reporterName?: string;
  jiraProjectKey: string;
  dueDate?: string;
  labels?: string[];
  externalCreatedAt?: string;
  externalUpdatedAt?: string;
  createdAt: string;
  updatedAt: string;
}

export interface JiraProject {
  externalId: string;
  key: string;
  name: string;
  avatarUrl?: string;
}

export interface IssueProviderProject {
  externalId: string;
  key?: string;
  name: string;
  avatarUrl?: string;
  state?: string;
}

// Tool analytics types (shared by Cursor & OpenRouter pages)
export interface ToolOverviewStats {
  tool: string;
  total_events: number;
  total_cost_usd: number;
  total_tokens_in: number;
  total_tokens_out: number;
  active_users: number;
  events_change_pct: number;
  cost_change_pct: number;
}

export interface ToolModelStat {
  name: string;
  provider?: string | null;
  model?: string | null;
  displayName?: string;
  eventCount: number;
  tokensIn: number;
  tokensOut: number;
  costUsd: number;
  price_per_million_input: number | null;
  price_per_million_output: number | null;
}

export interface ToolUserStat {
  userId: string;
  name: string;
  email: string;
  eventCount: number;
  totalTokens: number;
  costUsd: number;
}

export interface ToolDailyPoint {
  date: string;
  eventCount: number;
  tokensIn: number;
  tokensOut: number;
  costUsd: number;
}

export interface ToolEventTypeStat {
  name: string;
  eventCount: number;
  tokensIn: number;
  tokensOut: number;
  costUsd: number;
}

export interface ToolModelsResponse {
  tool: string;
  timeRange: { start: string; end: string };
  models: ToolModelStat[];
}

export interface ToolUsersResponse {
  tool: string;
  timeRange: { start: string; end: string };
  users: ToolUserStat[];
}

export interface ActiveUsersResponse {
  active_users: number;
  timeRange: { start: string; end: string };
}

export interface ToolDailyResponse {
  tool: string;
  timeRange: { start: string; end: string };
  period: "day" | "week" | "month";
  daily: ToolDailyPoint[];
}

export interface ToolEventTypesResponse {
  tool: string;
  timeRange: { start: string; end: string };
  eventTypes: ToolEventTypeStat[];
}

export interface ConnectorSyncStatus {
  connector_type: string;
  status: string;
  last_sync_at: string | null;
  last_error: string | null;
  total_events: number;
}

export interface ConnectorHealthStats {
  id: string;
  connector_type: string;
  status: ConnectorStatus;
  last_sync_at: string | null;
  last_error: string | null;
  stale: boolean;
  stuck: boolean;
  success_rate_7d: number | null;
  avg_sync_duration_ms_7d: number | null;
}

// stale/stuck/healthy are derived overlays on the status counts (stale ⊆ connected,
// stuck ⊆ testing), not a partition — they do not sum to total.
export interface ConnectorHealthSummary {
  total: number;
  connected: number;
  testing: number;
  error: number;
  disconnected: number;
  stale: number;
  stuck: number;
  healthy: number;
}

export interface ConnectorHealthRollup {
  summary: ConnectorHealthSummary;
  connectors: ConnectorHealthStats[];
}

export interface PricingEntry {
  name: string;
  input_per_mtok: number;
  output_per_mtok: number;
}

export interface ModelPricingResponse {
  models: PricingEntry[];
  tools: PricingEntry[];
}

export interface ModelPricingOverride {
  id: string;
  modelPattern: string;
  inputPerMtok: number;
  outputPerMtok: number;
  createdAt: string;
  updatedAt: string;
}

export interface ModelPricingOverrideInput {
  modelPattern: string;
  inputPerMtok: number;
  outputPerMtok: number;
}

export interface ModelPricingOverridesResponse {
  data: ModelPricingOverride[];
}

export type ExportStatus = "pending" | "generating" | "ready" | "failed";
export type ExportFormat = "csv" | "json";
export type ExportReportType =
  | "cost_by_user"
  | "cost_by_project"
  | "cost_by_tool"
  | "token_by_user"
  | "token_by_tool";
export type ExportFrequency = "daily" | "weekly" | "monthly";

export interface ExportUser {
  id: string;
  name: string | null;
  email: string;
}

export type ExportDateRange = "7d" | "30d" | "90d" | "all";

export interface ExportRecord {
  id: string;
  organizationId: string;
  reportType: ExportReportType;
  format: ExportFormat;
  frequency: ExportFrequency | null;
  status: ExportStatus;
  rowCount: number | null;
  fileSizeBytes: number | null;
  createdBy: ExportUser | null;
  downloadUrl: string | null;
  expiresAt: string | null;
  createdAt: string;
  updatedAt: string;
}

export interface ScheduledExport {
  id: string;
  organizationId: string;
  reportType: ExportReportType;
  format: ExportFormat;
  frequency: ExportFrequency;
  dayOfWeek: number | null;
  dayOfMonth: number | null;
  recipients: string[];
  groupBy: "day" | "week" | "month" | null;
  active: boolean;
  lastRunAt: string | null;
  nextRunAt: string;
  createdAt: string;
  updatedAt: string;
}

// ============================================
// PERSONAL EXPORT TYPES
// ============================================

export type PersonalReportType =
  | "my_cost_by_tool"
  | "my_token_by_tool"
  | "my_cost_by_project"
  | "my_events";

export type PersonalExportFormat = "csv" | "json";

// ============================================
// UNIFIED BILLING TYPES (AIX-719)
// Match packages/api/app/query_builders/billing/spend_query.rb exactly.
// ============================================

export interface BillingTokenTypeTotals {
  input_uncached: number;
  output: number;
  cache_read: number;
  cache_write_5m: number;
  cache_write_1h: number;
  other: number;
}

export interface BillingPoolVsOverage {
  pool_cost_usd: number;
  overage_cost_usd: number;
}

// Partition of the unattributed usage total by WHY it is unattributed. Keys match the
// backend bucket labels exactly (SpendQuery#unattributed_by_bucket).
export interface BillingUnattributedByBucket {
  __Untracked__: number;
  __Pooled__: number;
  __Deleted__: number;
}

export interface BillingSeatWaste {
  dead_seats: number;
  waste_usd: number;
}

export interface BillingSummary {
  total_cost_usd: number;
  billed_cost_usd: number;
  derived_cost_usd: number;
  unattributed_cost_usd?: number;
  org_level_cost_usd?: number;
  coverage_ratio?: number | null;
  no_project_cost_usd?: number;
  premium_cost_usd?: number;
  premium_pct?: number | null;
  cache_hit_rate?: number | null;
  blended_cost_per_mtok?: number | null;
  by_billing_model: Record<string, number>;
  pool_vs_overage?: BillingPoolVsOverage;
  unattributed_by_bucket?: BillingUnattributedByBucket;
  mappable_cost_usd?: number;
  unmapped_actor_count?: number;
  seat_waste?: BillingSeatWaste;
  by_token_type?: BillingTokenTypeTotals;
  // Insights tab (AIX-719) — populated by a later backend task. usage_cost_usd is the
  // metered-only lane (comparable to the invoice); accrued_cost_usd is consumed-but-not-
  // yet-invoiced (an accrual, not a forecast); coverage_ceiling caps attributable spend.
  usage_cost_usd?: number;
  accrued_cost_usd?: number;
  coverage_ceiling?: number | null;
  coverage_by_person?: number | null;
  coverage_by_project?: number | null;
  // C5 (AIX-719): per-lane invoiced (billed) vs accrued (derived estimate) split, plus a
  // reference repricing of all consumed tokens at list rates and the fixed-plan saving.
  billing_model_ledger?: BillingModelLedger;
  at_api_rates_usd?: number;
  pool_vs_api_savings_usd?: number;
  // Aixle Flow (FLOW-140): AI-usage estimate, never Billed or Accrued. Included in
  // usage_cost_usd / total_cost_usd; `unknown` basis is folded into Estimated by the UI.
  partner_usage_cost_usd?: number;
  partner_cost_by_basis?: {
    reported: number;
    estimated: number;
    credit_based: number;
    unknown: number;
  };
  // The Flow share of unattributed_by_bucket.__Untracked__ (Flow rows with no matched person).
  untracked_partner_cost_usd?: number;
}

export interface BillingModelLedgerLane {
  invoiced_usd: number;
  accrued_usd: number;
}

export interface BillingModelLedger {
  metered: BillingModelLedgerLane;
  fixed: BillingModelLedgerLane;
}

export interface BillingReconciliationRow {
  provider: string;
  billed_cost_usd: number;
  derived_cost_usd: number;
  variance_usd: number;
  variance_pct: number | null;
  status: "ok" | "warn" | "fail";
}

export interface BillingAnomaly {
  id: string;
  kind: string;
  scope_type: "org" | "user" | "provider";
  scope_id: string | null;
  detail: Record<string, unknown>;
  cost_usd: number | null;
  severity: "info" | "warn" | "critical";
  status: "active" | "resolved";
  detected_at: string;
}

export interface BillingHealthCheck {
  kind: string;
  status: "PASS" | "WARN" | "FAIL";
  count: number;
}

// Server-derived connector health for the Sources panel (billing/health `sources`).
export type SourceHealthState = "key_revoked" | "error" | "data_pending" | "no_usage_detected" | "healthy";

export interface SourceHealth {
  connector_id: string;
  provider: string;
  label: string | null;
  state: SourceHealthState;
  stale: boolean;
  last_sync_at: string | null;
  last_event_at: string | null;
  last_error: string | null;
}

export interface BillingHealth {
  reconciliation: BillingReconciliationRow[];
  anomalies: BillingAnomaly[];
  checks: BillingHealthCheck[];
  sources?: SourceHealth[];
}

// GET /organizations/:id/stats/tokens_by_provider: SUM(tokens_in + tokens_out) per month per
// provider. `providers` is ordered by period total, descending (legend order).
export interface TokensByProviderMonth {
  month: string; // "YYYY-MM"
  providers: Record<string, number>;
}

export interface TokensByProviderResponse {
  data: TokensByProviderMonth[];
  totals: Record<string, number>;
  providers: string[];
}

export interface BillingProviderSlice {
  provider: string;
  cost_usd: number;
  billed_cost_usd?: number;
  usage_cost_usd?: number;
  tokens_in?: number;
  tokens_out?: number;
  line_item_count: number;
  billing_models?: string[];
  /** Where the provider's fixed (seat/pool/overage) cost comes from; an invoice replaces the connector (US 24). */
  fixed_cost_source?: "invoice" | "connector" | null;
}

export interface BillingModelSlice {
  model: string;
  cost_usd: number;
  billed_cost_usd?: number;
  usage_cost_usd?: number;
  tokens_in: number;
  tokens_out: number;
  input_cached?: number;
  input_uncached?: number;
  requests?: number;
  forecast_tokens?: number | null;
  premium?: boolean;
}

export interface BillingUserSlice {
  user_id: string;
  name: string;
  email: string | null;
  cost_usd: number;
  billed_cost_usd?: number;
  usage_cost_usd?: number;
  seat_cost_usd?: number;
  tokens_in?: number;
  tokens_out?: number;
  identity_source?: string | null;
}

export interface BillingTrendPoint {
  date: string;
  billed_cost_usd: number;
  derived_cost_usd: number;
  fixed_cost_usd?: number;
  cost_usd: number;
}

export interface BillingUserForecast {
  month_to_date_usd: number;
  forecast_month_end_usd: number;
  prior_month_same_days_usd?: number;
  days_elapsed: number;
  days_in_month: number;
  budget_cents: number | null;
  budget_usd: number | null;
  projected_vs_budget_pct: number | null;
}

export interface BillingUserDetail {
  user: { id: string; name: string | null; email: string | null };
  summary: BillingSummary;
  trend: BillingTrendPoint[];
  by_model: BillingModelSlice[];
  by_provider: BillingProviderSlice[];
  by_project: BillingProjectSlice[];
  coverage_by_connector: BillingConnectorCoverage[];
  forecast: BillingUserForecast;
}

// Per-connector coverage row (shared shape used by the org coverage endpoint and the
// per-user Personal Sources view). Lives in types so BillingUserDetail can reference it
// without importing from the hooks layer.
export interface BillingConnectorCoverage {
  organization_connector_id: string | null;
  provider: string | null;
  label: string | null;
  unlinked: boolean;
  cost_usd: number;
  unattributed_cost_usd: number;
  coverage_ratio: number | null;
}

export interface CostCommitPoint {
  date: string;
  cost_usd: number;
  commit_count: number;
  // PR / changed-line counts arrive with AIX-781 (staging). Optional on develop so the
  // Cost vs Output toggle can feature-detect them.
  pr_count?: number;
  line_count?: number;
  // True when any commit that day ran past the per-repo line-stats budget (count is a floor).
  line_partial?: boolean;
  cost_index: number;
  commit_index: number;
  pr_index?: number;
  line_index?: number;
}

export interface CostCommitSeries {
  data: CostCommitPoint[];
  cost_source: "billing_line_items" | "tool_events";
}

export interface BillingProjectSlice {
  project_id: string;
  name: string;
  slug: string | null;
  cost_usd: number;
  billed_cost_usd?: number;
  usage_cost_usd?: number;
  tokens_in?: number;
  tokens_out?: number;
  project_source?: string | null;
}

export interface CommitProjectSlice {
  project_id: string;
  name: string;
  slug: string | null;
  commit_count: number;
  last_commit_at: string | null;
}

export interface CommitUserSlice {
  user_id: string;
  name: string;
  email: string | null;
  commit_count: number;
  last_commit_at: string | null;
}

export interface CommitsByProject {
  data: CommitProjectSlice[];
  no_project_commits: number;
}

export interface CommitsByUser {
  data: CommitUserSlice[];
  unattributed_commits: number;
}

export interface PrUserSlice {
  user_id: string;
  name: string;
  email: string | null;
  pr_count: number;
  last_pr_at: string | null;
}

export interface PrProjectSlice {
  project_id: string;
  name: string;
  slug: string | null;
  pr_count: number;
  last_pr_at: string | null;
}

export interface PrsByUser {
  data: PrUserSlice[];
  unattributed_prs: number;
}

export interface PrsByProject {
  data: PrProjectSlice[];
  no_project_prs: number;
}

export interface LineUserSlice {
  user_id: string;
  name: string;
  email: string | null;
  additions: number;
  deletions: number;
  changed_lines: number;
  commit_count: number;
  partial: boolean;
}

export interface LineProjectSlice {
  project_id: string;
  name: string;
  slug: string | null;
  additions: number;
  deletions: number;
  changed_lines: number;
  partial: boolean;
}

export interface LineBucket {
  additions: number;
  deletions: number;
  changed_lines: number;
  /** true when some bucket commits have no line stats yet — the figures are a lower bound. */
  partial: boolean;
}

export interface LinesByUser {
  data: LineUserSlice[];
  unattributed_lines: LineBucket;
}

export interface LinesByProject {
  data: LineProjectSlice[];
  no_project_lines: LineBucket;
}

export interface FeatureParticipant {
  user_id: string;
  name: string;
  commits: number;
  prs: number;
}

export interface FeatureSlice {
  ref: string;
  commits: number;
  prs: number;
  additions: number;
  deletions: number;
  changed_lines: number;
  lines_partial: boolean;
  participants: FeatureParticipant[];
}

export interface FeaturesByProject {
  data: FeatureSlice[];
}

export interface UnmatchedAuthor {
  name: string | null;
  login: string | null;
}
