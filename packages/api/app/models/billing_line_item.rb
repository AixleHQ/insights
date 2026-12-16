# frozen_string_literal: true

# Normalized cross-provider billing line item: the single source of truth unifying
# usage spend (tool_events), seat spend (connector.config), and cloud cost-of-record
# (AWS Bedrock Cost Explorer). Provider-reported billed cost is authoritative;
# ModelPricingService-derived cost is the fallback -- every row stamps cost_source so
# the two are never confused.
class BillingLineItem < ApplicationRecord
  PROVIDERS = %w[anthropic openai openrouter cursor github_copilot gemini bedrock kiro aixle_flow].freeze
  # Providers whose cost is activity cost, never an invoice line: excluded from Accrued, the
  # billing-model ledger and the reconciliation (Aixle Flow rows are an AI-usage estimate).
  ESTIMATE_ONLY_PROVIDERS = %w[aixle_flow].freeze
  BILLING_MODELS = %w[usage seat cloud_cost pool overage].freeze
  PERIOD_GRAINS = %w[day cycle].freeze
  COST_SOURCES = %w[billed derived].freeze
  NATIVE_UNITS = %w[usd cents credits premium_requests seats].freeze

  # Typed token_type dimension (AIX-719). The five PDF cost dimensions plus `other`
  # for anything unclassified (never dropped -> alarmable). Carried as a jsonb map in
  # token_breakdown so the daily invoice can be split by the SAME token_type and cache
  # economics stay honest (1h cache is ~37.5% cheaper than 5m). 5m/1h is currently
  # collapsed upstream, so cache_write_1h is populated only when the ingest split lands.
  TOKEN_TYPES = %w[input_uncached output cache_read cache_write_5m cache_write_1h other].freeze

  belongs_to :organization
  belongs_to :organization_connector, optional: true
  belongs_to :user, optional: true
  belongs_to :project, optional: true

  alias_attribute :connector_id, :organization_connector_id
  alias_method :connector, :organization_connector
  alias_method :connector=, :organization_connector=

  validates :provider, presence: true, inclusion: { in: PROVIDERS }
  validates :billing_model, presence: true, inclusion: { in: BILLING_MODELS }
  validates :period_grain, presence: true, inclusion: { in: PERIOD_GRAINS }
  validates :cost_source, presence: true, inclusion: { in: COST_SOURCES }
  validates :native_unit, inclusion: { in: NATIVE_UNITS }, allow_nil: true
  validates :period_start, :period_end, presence: true
  validates :cost_usd, numericality: { greater_than_or_equal_to: 0 }
  validate :period_end_not_before_start

  scope :for_organization, ->(org) { where(organization: org) }
  scope :by_provider, ->(provider) { where(provider: provider) }
  scope :by_billing_model, ->(billing_model) { where(billing_model: billing_model) }
  # "In period" = the row's window OVERLAPS the range (not just period_start inside it), so a
  # cycle row surfaces whole for any month it spans, never sliced by the calendar (AIX-844).
  # A nil bound (beginless/endless range) leaves that side open (AIX-831); comparing against
  # NULL in SQL would match nothing.
  scope :in_period, lambda { |range|
    scope = all
    scope = scope.where("period_start <= ?", range.end) unless range.end.nil?
    scope = scope.where("period_end >= ?", range.begin) unless range.begin.nil?
    scope
  }

  CONNECTOR_FIXED_MODELS = %w[seat pool overage].freeze

  # US 24 / A1: a parsed, trusted invoice REPLACES the connector's figure for the same
  # provider and period, it never adds to it. Excludes a connector-derived seat/pool/overage
  # row when the same org + provider has an invoice `seat` row (billed, source email_invoice)
  # dated inside that connector row's window. Read-time on purpose: the rows stay (never
  # deleted), the result is independent of projection order and flips back if the invoice
  # row goes away. COALESCE keeps NULL metadata from turning the NOT(...) into NULL.
  scope :without_superseded_connector_rows, -> {
    where(<<~SQL.squish, CONNECTOR_FIXED_MODELS)
      NOT (
        billing_line_items.billing_model IN (?)
        AND COALESCE(billing_line_items.metadata->>'source', '') = 'connector_config'
        AND EXISTS (
          SELECT 1 FROM billing_line_items invoice_rows
          WHERE invoice_rows.organization_id = billing_line_items.organization_id
            AND invoice_rows.provider = billing_line_items.provider
            AND invoice_rows.billing_model = 'seat'
            AND invoice_rows.cost_source = 'billed'
            AND COALESCE(invoice_rows.metadata->>'source', '') = 'email_invoice'
            AND invoice_rows.period_start BETWEEN billing_line_items.period_start AND billing_line_items.period_end
        )
      )
    SQL
  }

  private

  def period_end_not_before_start
    return if period_start.blank? || period_end.blank?

    errors.add(:period_end, "must be on or after period_start") if period_end < period_start
  end
end
