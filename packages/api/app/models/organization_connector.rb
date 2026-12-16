class OrganizationConnector < ApplicationRecord
  CONNECTOR_TYPES = %w[github gitlab bitbucket jira linear openrouter anthropic openai gemini slack github_copilot cursor bedrock otel email_invoice aixle_flow].freeze
  MULTI_INSTANCE_CONNECTOR_TYPES = %w[github gitlab bitbucket jira linear openrouter openai aixle_flow].freeze
  STATUSES = %w[connected testing error disconnected].freeze
  SCOPES = %w[org project persona].freeze

  TOKEN_BEARING_TYPES = %w[otel].freeze

  AIXLE_FLOW_SECRET_PREFIX = "aixle_flow_"
  AIXLE_FLOW_CONFIG_KEYS = %w[flow_deployment_id flow_company_id flow_company_name].freeze
  AIXLE_FLOW_GRACE = 1.hour
  AIXLE_FLOW_ROTATION_LIMIT = 5
  AIXLE_FLOW_ROTATION_WINDOW = 1.hour

  class RotationLimitExceeded < StandardError
    attr_reader :retry_after

    def initialize(retry_after)
      @retry_after = retry_after
      super("Rotation limit exceeded")
    end
  end

  ROTATED_TOKEN_HISTORY_LIMIT = 5
  REJECTION_WRITE_INTERVAL = 1.minute
  # Owner-facing counters kept the same way: exact in the cache, folded into config at
  # most once per REJECTION_WRITE_INTERVAL. Keys are fixed literals (they go into SQL).
  INGEST_COUNTERS = {
    rejection: { cache: "otel:rejected", count: "rejected_count", at: "last_rejected_at", reason: "last_reject_reason" },
    skipped: { cache: "otel:skipped", count: "skipped_count", at: "last_skipped_at", reason: "last_skip_reason" }
  }.freeze
  REJECTED_LOOKUP_MISS_TTL = 5.minutes

  # Max age of last_sync_at before a connected connector is considered stale.
  # Types absent here are event-driven (source-control/PM webhooks, slack) with no
  # sync schedule and are never flagged stale. Windows include grace over the cron
  # cadence (AI ~4h, copilot/cursor daily). See AIX-628.
  STALE_AFTER = {
    "openrouter" => 8.hours, "anthropic" => 8.hours, "openai" => 8.hours, "gemini" => 8.hours,
    "github_copilot" => 48.hours, "cursor" => 48.hours
  }.freeze

  # A connector left in `testing` longer than this is a wedged/abandoned sync.
  STUCK_TESTING_AFTER = 1.hour

  # Scope is fixed per provider — not user-configurable.
  SCOPE_BY_TYPE = {
    "github" => "project", "gitlab" => "project", "bitbucket" => "project",
    "jira" => "org", "linear" => "org", "slack" => "org",
    "anthropic" => "org", "openai" => "org", "openrouter" => "org",
    "gemini" => "org", "github_copilot" => "org", "cursor" => "org",
    "bedrock" => "org", "otel" => "org", "email_invoice" => "org", "aixle_flow" => "org"
  }.freeze

  # Inbound-invoice mailbox. Every org gets a unique local-part token embedded in
  # the forwarding address (invoices+<token>@<domain>); mail is routed back to the
  # connector by matching that token against webhook_token.
  INBOX_LOCAL_PART = "invoices"

  # Per-environment inbound domain. Deliberately fail-closed: with no
  # INBOUND_EMAIL_DOMAIN set we return nil so no address is ever generated on a
  # placeholder/foreign domain. Each environment (dev/staging/production) sets its
  # own domain so a staging test can never touch production billing.
  def self.inbound_email_domain
    ENV["INBOUND_EMAIL_DOMAIN"].to_s.strip.downcase.presence
  end

  # Draws a fresh 192-bit inbox token and guarantees it is not already in use.
  # SecureRandom collisions are astronomically unlikely, but the retry closes the
  # window against the unique index (and formally rules out ever re-issuing a token
  # that currently belongs to another connector).
  def self.generate_unique_inbox_token
    loop do
      token = SecureRandom.hex(24)
      return token unless exists?(webhook_token: token)
    end
  end

  belongs_to :organization
  has_many :repositories, dependent: :destroy
  has_many :webhook_deliveries, dependent: :destroy
  has_many :issues, dependent: :destroy
  has_many :connector_health_snapshots, dependent: :destroy
  # Preserve billing history when a connector is deleted — invoices carry their own
  # organization_id, so the record stays queryable with the connector link nulled out.
  has_many :provider_invoices, dependent: :nullify
  # prepend so the collision cleanup runs before the nullify callback this association adds.
  before_destroy :discard_colliding_orphan_billing_line_items, prepend: true
  has_many :billing_line_items, dependent: :nullify
  has_many :bedrock_subproduct_mappings, dependent: :destroy

  validates :connector_type, presence: true, inclusion: { in: CONNECTOR_TYPES }
  validates :connector_type, uniqueness: { scope: :organization_id, message: "already exists for this organization" },
            unless: :multi_instance?
  validates :external_org_id, uniqueness: { scope: [ :organization_id, :connector_type ] },
            if: -> { multi_instance? && external_org_id.present? }
  validates :is_active, inclusion: { in: [ true, false ] }
  validates :status, inclusion: { in: STATUSES }
  validates :connector_scope, inclusion: { in: SCOPES }

  validate :aixle_flow_config_present, if: :aixle_flow?

  before_validation :normalize_external_org_id
  before_validation :assign_scope, on: :create

  encrypts :access_token
  encrypts :refresh_token
  encrypts :webhook_secret

  # Pasted API keys often carry stray whitespace; strip on assignment so the pre-save
  # provider probe (test_connection) already sees the clean key.
  normalizes :access_token, with: ->(token) { token.strip }

  before_create :assign_webhook_token, if: :openrouter?
  before_create :assign_inbox_token, if: :email_invoice?

  attr_reader :plaintext_token

  before_validation :generate_ingest_token,
                    if: -> { token_bearing? && token_hash.blank? },
                    on: :create

  before_validation :generate_aixle_flow_secret,
                    if: -> { aixle_flow? && token_hash.blank? },
                    on: :create

  scope :active, -> { where.not(status: "disconnected") }
  scope :by_type, ->(type) { where(connector_type: type) }
  scope :by_webhook_token, ->(token) { where(webhook_token: token) }

  # Connectors wedged in `testing` past the stuck threshold (job died/never ran). Uses
  # testing_started_at, falling back to updated_at for rows predating that column.
  scope :stuck_testing, lambda {
    where(status: "testing")
      .where("COALESCE(testing_started_at, updated_at) < ?", STUCK_TESTING_AFTER.ago)
  }

  # Backstop for the stuck-in-testing wedge (AIX-793): flip stuck connectors to `error` so
  # the UI stops showing a permanent "Syncing". Per-row failures are isolated/logged, never
  # re-raised — a 15-min cron must not abort the sweep or spam Rollbar. Returns { reaped:, failed: }.
  def self.reap_stuck_testing!
    reaped = 0
    failed = 0
    stuck_testing.find_each do |connector|
      begin
        connector.mark_error!("Sync timed out — the previous run did not finish. Try again.")
        reaped += 1
      rescue StandardError => e
        failed += 1
        Rails.logger.warn("[OrganizationConnector] reap_stuck_testing! skipped connector #{connector.id}: #{e.message}")
      end
    end
    { reaped: reaped, failed: failed }
  end

  def token_expired?
    return false if token_expires_at.nil?
    token_expires_at < Time.current
  end

  def token_bearing?
    connector_type.in?(TOKEN_BEARING_TYPES)
  end

  def self.find_by_ingest_token(raw_token)
    return nil if raw_token.blank?
    active.by_type(TOKEN_BEARING_TYPES).find_by(token_hash: Digest::SHA256.hexdigest(raw_token))
  end

  # The plaintext ingest token, or nil when it cannot be read back: the stored copy
  # is missing, or no longer matches the hash that authenticates ingest.
  def retrievable_ingest_token
    return nil unless token_bearing?

    stored = access_token.presence
    return nil if stored.nil? || token_hash.blank?
    return nil unless ActiveSupport::SecurityUtils.secure_compare(Digest::SHA256.hexdigest(stored), token_hash)

    stored
  end

  def self.find_by_aixle_flow_secret(raw_secret)
    return nil if raw_secret.blank?

    digest = Digest::SHA256.hexdigest(raw_secret)
    live = active.by_type("aixle_flow").where(is_active: true)

    live.find_by(token_hash: digest) ||
      live.where("config ->> 'grace_token_hash' = ? AND (config ->> 'grace_token_expires_at')::timestamptz > ?", digest, Time.current).first
  end

  def self.find_by_rejected_aixle_flow_secret(raw_secret)
    return nil if raw_secret.blank?

    digest = Digest::SHA256.hexdigest(raw_secret)
    miss_key = "aixle_flow:rejected_lookup_miss:#{digest}"
    return nil if Rails.cache.exist?(miss_key)

    connector = by_type("aixle_flow").where("config -> 'rotated_token_hashes' @> ?::jsonb", [ { token_hash: digest } ].to_json).first
    if connector.nil?
      Rails.cache.write(miss_key, true, expires_in: REJECTED_LOOKUP_MISS_TTL)
      return nil
    end

    [ connector, connector.status == "disconnected" ? "connector_disconnected" : "rotated_token" ]
  end

  def aixle_flow_grace_secret?(raw_secret)
    grace_hash = config&.dig("grace_token_hash")
    expires_at = config&.dig("grace_token_expires_at")
    return false if raw_secret.blank? || grace_hash.blank? || expires_at.blank? || Time.zone.parse(expires_at) <= Time.current

    ActiveSupport::SecurityUtils.secure_compare(Digest::SHA256.hexdigest(raw_secret), grace_hash)
  end

  def rotate_aixle_flow_secret!(presented_secret)
    with_lock do
      now = Time.current
      recent = Array(config&.dig("rotations")).select { |at| Time.zone.parse(at) > now - AIXLE_FLOW_ROTATION_WINDOW }
      if recent.size >= AIXLE_FLOW_ROTATION_LIMIT
        retry_after = (Time.zone.parse(recent.min) + AIXLE_FLOW_ROTATION_WINDOW - now).ceil
        raise RotationLimitExceeded, [ retry_after, 1 ].max
      end

      raw = new_aixle_flow_secret
      presented_grace = aixle_flow_grace_secret?(presented_secret)
      cfg = (config || {}).dup
      retired = [ token_hash ]
      retired << cfg["grace_token_hash"] unless presented_grace
      cfg["rotated_token_hashes"] = rotated_history_with(cfg, retired)

      if presented_grace
        cfg["rotations"] = recent + [ now.iso8601 ]
      else
        cfg["grace_token_hash"] = token_hash
        cfg["grace_token_expires_at"] = (now + AIXLE_FLOW_GRACE).iso8601
        cfg["rotations"] = recent + [ now.iso8601 ]
      end
      cfg["last_rotated_at"] = now.iso8601

      update!(token_hash: Digest::SHA256.hexdigest(raw), config: cfg)
      @plaintext_token = raw
    end
  end

  def disconnect_aixle_flow!
    with_lock do
      cfg = (config || {}).dup
      cfg["rotated_token_hashes"] = rotated_history_with(cfg, [ token_hash, cfg["grace_token_hash"] ])
      cfg.delete("grace_token_hash")
      cfg.delete("grace_token_expires_at")
      cfg["disconnected_at"] = Time.current.iso8601

      update!(status: "disconnected", is_active: false, token_hash: nil, config: cfg, testing_started_at: nil)
    end
  end

  def touch_aixle_flow_seen!
    cache_key = "aixle_flow:last_seen:#{id}"
    return if Rails.cache.exist?(cache_key)

    Rails.cache.write(cache_key, true, expires_in: 1.minute)
    update_columns(last_sync_at: Time.current, status: "connected", last_error: nil)
  end

  # The paired deployment, disabled or not: a deployment disabled after pairing is still
  # reported by name and kind. nil when the row is gone.
  def flow_deployment
    id = config&.dig("flow_deployment_id")
    FlowDeployment.find_by(id: id) if id.present?
  end

  # Pass `deployment:` (preloaded by the caller) to avoid a lookup per connector on lists.
  def aixle_flow_summary(deployment: flow_deployment)
    cfg = config || {}
    {
      companyId: cfg["flow_company_id"],
      companyName: cfg["flow_company_name"],
      deploymentId: cfg["flow_deployment_id"],
      deploymentName: deployment&.name,
      deploymentKind: deployment&.kind,
      connectedAt: cfg["connected_at"] || created_at&.iso8601,
      lastSeenAt: last_sync_at&.iso8601,
      lastRotatedAt: cfg["last_rotated_at"]
    }
  end

  # Attributes a rejected (401) ingest token to the connector it belonged to, so
  # the org owner can see why data stopped flowing. Matches a disconnected
  # connector's current token or a previously rotated one. Returns
  # [connector, reason] or nil. Misses are negative-cached: this runs on an
  # unauthenticated path. See AIX-840.
  def self.find_by_rejected_token(raw_token)
    return nil if raw_token.blank?

    digest = Digest::SHA256.hexdigest(raw_token)
    miss_key = "otel:rejected_lookup_miss:#{digest}"
    return nil if Rails.cache.exist?(miss_key)

    result = locate_rejected_connector(digest)
    Rails.cache.write(miss_key, true, expires_in: REJECTED_LOOKUP_MISS_TTL) if result.nil?
    result
  end

  def self.locate_rejected_connector(digest)
    otel = by_type("otel")

    current = otel.find_by(token_hash: digest)
    return [ current, "connector_disconnected" ] if current&.status == "disconnected"

    rotated = otel.where("config -> 'rotated_token_hashes' @> ?::jsonb", [ { token_hash: digest } ].to_json).first
    rotated ? [ rotated, "rotated_token" ] : nil
  end
  private_class_method :locate_rejected_connector

  def reclaim_aixle_flow!(company_name:)
    raw = new_aixle_flow_secret
    cfg = config_with_rotated_hash(token_hash).except("grace_token_hash", "grace_token_expires_at")
    cfg["flow_company_name"] = company_name

    update!(
      token_hash: Digest::SHA256.hexdigest(raw),
      config: cfg,
      status: "connected",
      is_active: true
    )
    @plaintext_token = raw
  end

  def rotate_ingest_token!
    raw = new_raw_token
    update!(
      access_token: raw,
      token_hash: Digest::SHA256.hexdigest(raw),
      config: config_with_rotated_hash(token_hash)
    )
    @plaintext_token = raw
    self
  end

  # Records a rejected ingest request against this connector. The config write is
  # throttled to one per minute; every attempt is counted in the cache and the last
  # reason is kept there, so rejection_summary is exact even inside the window.
  def record_rejection!(reason)
    record_ingest_counter!(:rejection, reason, 1)
  end

  # Records Flow records Insights could not read (an unsupported runtime or format):
  # answered 200, not stored, so the owner would otherwise never know (FLOW-358).
  def record_skipped!(reason, count = 1)
    return if count.to_i <= 0

    record_ingest_counter!(:skipped, reason, count.to_i)
  end

  # Owner-facing summary for the serializer; nil when nothing was rejected. Adds the
  # attempts not yet folded into config and prefers the cached last reason.
  def rejection_summary
    summary = ingest_counter_summary(:rejection)
    summary && { lastRejectedAt: summary[:at], count: summary[:count], reason: summary[:reason] }
  end

  # Same shape for skipped records; nil when nothing was skipped.
  def skipped_summary
    summary = ingest_counter_summary(:skipped)
    summary && { lastSkippedAt: summary[:at], count: summary[:count], reason: summary[:reason] }
  end

  def stale?
    window = STALE_AFTER[connector_type]
    return false if window.nil? || status != "connected"
    return false if webhook_active? # webhook-driven ingest freezes last_sync_at legitimately
    last_sync_at.nil? || last_sync_at < window.ago
  end

  def stuck?
    return false unless status == "testing"
    (testing_started_at || updated_at) < STUCK_TESTING_AFTER.ago
  end

  def healthy?
    status == "connected" && !stale?
  end

  def multi_instance?
    connector_type.in?(MULTI_INSTANCE_CONNECTOR_TYPES)
  end

  def source_control?
    connector_type.in?(%w[github gitlab bitbucket])
  end

  def project_management?
    connector_type.in?(%w[jira linear])
  end

  def ai_provider?
    connector_type.in?(%w[openrouter anthropic openai gemini])
  end

  def copilot?
    connector_type == "github_copilot"
  end

  def cursor?
    connector_type == "cursor"
  end

  def bedrock?
    connector_type == "bedrock"
  end

  def otel?
    connector_type == "otel"
  end

  def aixle_flow?
    connector_type == "aixle_flow"
  end

  def openrouter?
    connector_type == "openrouter"
  end

  def slack_webhook?
    connector_type == "slack"
  end

  def email_invoice?
    connector_type == "email_invoice"
  end

  # invoices+<local_part>-<token>@<domain>, or invoices+<token>@<domain> when the
  # operator hasn't set a human-readable prefix. Routing always matches on token.
  def inbox_address
    return nil unless email_invoice? && webhook_token.present?

    domain = self.class.inbound_email_domain
    return nil if domain.nil? # fail-closed: no domain configured for this environment

    prefix = config&.dig("inbox_local_part").to_s.strip.presence
    tag = prefix ? "#{prefix}-#{webhook_token}" : webhook_token
    "#{INBOX_LOCAL_PART}+#{tag}@#{domain}"
  end

  # Extracts the routing token from a "invoices+<...>-<token>" / "invoices+<token>"
  # local part. The token is the last hyphen-delimited segment (base64url, no hyphens).
  def self.inbox_token_from_tag(tag)
    return nil if tag.blank?

    tag.to_s.rpartition("-").last.presence || tag.to_s
  end

  def sync_repositories?
    config&.fetch("sync_repositories", true) != false
  end

  def sync_pull_requests?
    config&.fetch("sync_pull_requests", true) != false
  end

  ERROR_KIND_AUTH_REVOKED = "auth_revoked"

  def mark_testing!
    update!(status: "testing", last_error: nil, testing_started_at: Time.current, config: config_without_error_kind)
  end

  # Restores connected status after a credential check. Does NOT touch last_sync_at —
  # only mark_synced! records a data sync. Otherwise a successful "Test connection"
  # would clear staleness while usage data remains outdated (AIX-628).
  def mark_connected!
    update!(status: "connected", last_error: nil, is_active: true, testing_started_at: nil,
            config: config_without_error_kind)
  end

  def mark_synced!(sync_started_at: nil)
    update!(status: "connected", last_sync_at: Time.current, last_error: nil, is_active: true, testing_started_at: nil,
            config: config_without_error_kind)
    record_health_snapshot!("success", sync_started_at) if sync_started_at
  end

  # +error_kind+ types the failure for the Sources panel health state. Only
  # +ERROR_KIND_AUTH_REVOKED+ is meaningful today (a dead vendor key, AIX-858); any other
  # error clears a previously stored kind so the row never carries a stale marker.
  def mark_error!(error_message, sync_started_at: nil, error_kind: nil)
    clean = self.class.sanitize_error_message(error_message)
    cfg = config_without_error_kind
    cfg["error_kind"] = error_kind if error_kind.present?
    update!(status: "error", last_error: clean, testing_started_at: nil, config: cfg)
    record_health_snapshot!("failure", sync_started_at, error_message: clean) if sync_started_at
  end

  # Vendor errors can arrive as a full HTTP body — including a multi-KB Cloudflare/HTML
  # challenge page (a 403 from OpenRouter). Never persist that verbatim: it bloats the row,
  # leaks into the dashboard, and buries the signal. Only rewrite when the body is actually
  # markup or oversized; a short, clean message (e.g. "Slack webhook error (HTTP 403)") is
  # left untouched. When rewriting, keep any "HTTP <code>", strip markup, collapse whitespace,
  # and cap length.
  MAX_ERROR_LENGTH = 300

  def self.sanitize_error_message(message)
    return message if message.blank?

    raw = message.to_s
    html = raw.match?(/<!doctype|<html|<head|<body|<script|<style/i)

    if html
      http = raw[/HTTP\s+(\d{3})/i, 1]
      case http
      when "403" then return "HTTP 403 · vendor blocked the request"
      when "429" then return "HTTP 429 · rate limited by vendor"
      when "401" then return "HTTP 401 · credentials rejected"
      when nil   then return "Vendor returned an error page"
      else return "HTTP #{http} · vendor returned an error page"
      end
    end

    # Non-HTML: keep the message, but strip any stray tags, collapse whitespace, and cap length.
    text = raw.gsub(/<[^>]*>/, " ").gsub(/\s+/, " ").strip
    text = "Error" if text.empty?
    text.length > MAX_ERROR_LENGTH ? "#{text[0, MAX_ERROR_LENGTH - 3]}…" : text
  end

  def mark_disconnected!
    update!(status: "disconnected", is_active: false, testing_started_at: nil)
  end

  # Re-enable a soft-disabled connector without touching credentials or the inbox
  # token, so the previously issued forwarding address keeps working.
  def reactivate!
    update!(status: "connected", is_active: true, last_error: nil, testing_started_at: nil,
            config: config_without_error_kind)
  end

  # True when the connector errored because the vendor rejected its key (401/403 on sync).
  def auth_revoked?
    status == "error" && config&.dig("error_kind") == ERROR_KIND_AUTH_REVOKED
  end

  # Returns the tool_name used in ToolEvent for AI/Copilot billing sync, or nil otherwise.
  # Project management events use +connector_type+ as +tool_name+ (+jira+, +linear+); see +synced_event_scope+.
  def tool_event_name
    return "github_copilot" if copilot?
    return "bedrock_api" if bedrock?
    "#{connector_type}_api" if ai_provider?
  end

  def synced_event_scope
    if source_control?
      organization.tool_events.where(repository_id: repositories.select(:id))
    elsif project_management?
      organization.tool_events.by_tool(connector_type)
    elsif (name = tool_event_name)
      organization.tool_events.by_tool(name)
    elsif token_bearing?
      # Push-based (OTLP): events carry the emitting tool's name, not the connector's.
      organization.tool_events.where(ingest_channel: "otlp")
    else
      ToolEvent.none
    end
  end

  # True when +synced_event_scope+ can observe this connector's events. Types with no
  # event mapping (slack, cursor, email_invoice, bedrock-less setups) always scope to none.
  def events_observable?
    source_control? || project_management? || tool_event_name.present? || token_bearing?
  end

  # True when a scheduled sync (see +STALE_AFTER+) is expected to stamp +last_sync_at+.
  def sync_scheduled?
    STALE_AFTER.key?(connector_type) && !webhook_active?
  end

  def synced_event_count
    synced_event_scope.count
  end

  def synced_event_last_occurred_at
    synced_event_scope.maximum(:occurred_at)
  end

  # Email-invoice ingest stats (real forwarded receipts, excluding self-tests).
  def invoice_count
    provider_invoices.inbound.count
  end

  def invoice_count_this_month
    provider_invoices.inbound
      .where(received_at: Time.current.beginning_of_month..Time.current.end_of_month)
      .count
  end

  def last_invoice_received_at
    provider_invoices.inbound.maximum(:received_at)
  end

  private

  def discard_colliding_orphan_billing_line_items
    Billing::CollidingOrphanLineItems.call(self)
  end

  def record_ingest_counter!(kind, reason, increment)
    prefix = INGEST_COUNTERS.fetch(kind)[:cache]
    Rails.cache.increment(ingest_counter_pending_key(kind), increment, expires_in: 1.day)
    Rails.cache.write("#{prefix}_last:#{id}", { reason: reason, at: Time.current.iso8601 }, expires_in: 1.day)

    gate_key = "#{prefix}_write:#{id}"
    return if Rails.cache.exist?(gate_key)

    Rails.cache.write(gate_key, true, expires_in: REJECTION_WRITE_INTERVAL)
    pending = ingest_counter_pending_count(kind)
    Rails.cache.delete(ingest_counter_pending_key(kind))

    write_ingest_counter(kind, increment: [ pending, increment ].max, at: Time.current.iso8601, reason: reason)
  end

  # Merged into config in SQL, never written back from this instance's copy: a request may
  # hold a connector loaded before a rotate or disconnect committed, and writing that stale
  # config would drop the grace token, the rotations or disconnected_at.
  def write_ingest_counter(kind, increment:, at:, reason:)
    keys = INGEST_COUNTERS.fetch(kind)
    # Key names are bound like the values: no SQL is built from strings.
    self.class.where(id: id).update_all([
      "config = COALESCE(config, '{}'::jsonb) || jsonb_build_object(" \
      "?::text, COALESCE((config->>?::text)::integer, 0) + ?, ?::text, ?::text, ?::text, ?::text)",
      keys[:count], keys[:count], increment, keys[:at], at, keys[:reason], reason
    ])

    merged = (config || {}).merge(
      keys[:count] => config&.dig(keys[:count]).to_i + increment,
      keys[:at] => at, keys[:reason] => reason
    )
    write_attribute(:config, merged)
    clear_attribute_change(:config)
  end

  def ingest_counter_summary(kind)
    keys = INGEST_COUNTERS.fetch(kind)
    last = Rails.cache.read("#{keys[:cache]}_last:#{id}")
    last_at = last&.dig(:at) || config&.dig(keys[:at])
    return nil if last_at.blank?

    {
      at: last_at,
      count: config&.dig(keys[:count]).to_i + ingest_counter_pending_count(kind),
      reason: last&.dig(:reason) || config[keys[:reason]]
    }
  end

  def ingest_counter_pending_key(kind) = "#{INGEST_COUNTERS.fetch(kind)[:cache]}_pending:#{id}"

  # The counter is written with Cache#increment, which stores a raw integer; a Redis
  # store returns nil for it unless it is read with raw: true.
  def ingest_counter_pending_count(kind) = Rails.cache.read(ingest_counter_pending_key(kind), raw: true).to_i

  def config_without_error_kind
    (config || {}).except("error_kind")
  end

  def record_health_snapshot!(status, sync_started_at, error_message: nil)
    duration_ms = ((Time.current - sync_started_at) * 1000).round
    connector_health_snapshots.create!(
      status: status,
      sync_duration_ms: duration_ms,
      error_message: error_message,
      snapshotted_at: Time.current
    )
  rescue => e
    Rails.logger.error("[ConnectorHealthSnapshot] Failed to record snapshot for connector #{id}: #{e.message}")
  end

  def assign_scope
    self.connector_scope = SCOPE_BY_TYPE.fetch(connector_type.to_s, "org")
  end

  def normalize_external_org_id
    self.external_org_id = external_org_id.to_s.strip.presence
  end

  def assign_webhook_token
    self.webhook_token = SecureRandom.hex(32)
  end

  # Hyphen-free token (hex) so the "<prefix>-<token>" address tag can be split
  # unambiguously on the last hyphen regardless of the operator-chosen prefix.
  def assign_inbox_token
    self.webhook_token = self.class.generate_unique_inbox_token
  end

  def generate_ingest_token
    raw = new_raw_token
    self.access_token = raw
    self.token_hash = Digest::SHA256.hexdigest(raw)
    @plaintext_token = raw
  end

  def rotated_history_with(cfg, hashes)
    now = Time.current.iso8601
    additions = hashes.compact.map { |hash| { "token_hash" => hash, "rotated_at" => now } }
    (Array(cfg["rotated_token_hashes"]) + additions).last(ROTATED_TOKEN_HISTORY_LIMIT)
  end

  def config_with_rotated_hash(old_hash)
    cfg = (config || {}).dup
    return cfg if old_hash.blank?

    history = Array(cfg["rotated_token_hashes"]) + [ { "token_hash" => old_hash, "rotated_at" => Time.current.iso8601 } ]
    cfg["rotated_token_hashes"] = history.last(ROTATED_TOKEN_HISTORY_LIMIT)
    cfg
  end

  def new_raw_token
    "aixle_otel_#{SecureRandom.hex(32)}"
  end

  def generate_aixle_flow_secret
    raw = new_aixle_flow_secret
    self.token_hash = Digest::SHA256.hexdigest(raw)
    @plaintext_token = raw
  end

  def new_aixle_flow_secret
    "#{AIXLE_FLOW_SECRET_PREFIX}#{SecureRandom.hex(32)}"
  end

  def aixle_flow_config_present
    %w[flow_deployment_id flow_company_id].each do |key|
      errors.add(:config, "#{key} is required") if config.blank? || config[key].blank?
    end
  end
end
