# frozen_string_literal: true

# Persisted billing-health finding produced by Billing::HealthSweep. Modeled on the
# AlertState pattern: one active row per (org, kind, scope), race-safe upsert, resolved
# rows kept as history. Read by the /billing/health endpoint that backs the Health tab.
class BillingAnomaly < ApplicationRecord
  KINDS = %w[
    negative_cost orphan_user daily_spike unattributed_share billed_vs_derived_divergence
  ].freeze
  SCOPE_TYPES = %w[org user provider].freeze
  SEVERITIES = %w[info warn critical].freeze
  STATUSES = %w[active resolved].freeze

  belongs_to :organization

  validates :kind, presence: true, inclusion: { in: KINDS }
  validates :scope_type, presence: true, inclusion: { in: SCOPE_TYPES }
  validates :severity, presence: true, inclusion: { in: SEVERITIES }
  validates :status, presence: true, inclusion: { in: STATUSES }
  validates :detected_at, presence: true

  scope :for_organization, ->(org) { where(organization: org) }
  scope :active, -> { where(status: "active") }
  scope :by_kind, ->(kind) { where(kind: kind) }

  # Upserts the active anomaly for (org, kind, scope). Refreshes detail/cost/severity on an
  # existing active row; inserts a new one otherwise. Race-safe against the partial unique
  # index (a concurrent insert is retried as an update).
  def self.record!(organization:, kind:, scope_type:, scope_id: nil, detail: {}, cost_usd: nil, severity: "warn")
    attrs = { detail: detail, cost_usd: cost_usd, severity: severity, status: "active", detected_at: Time.current }
    anomaly = active.find_or_initialize_by(
      organization: organization, kind: kind, scope_type: scope_type, scope_id: scope_id
    )
    anomaly.assign_attributes(attrs)
    anomaly.detected_at = anomaly.detected_at_was || Time.current if anomaly.persisted?
    anomaly.save!
    anomaly
  rescue ActiveRecord::RecordNotUnique
    retry
  end

  # Resolves every active anomaly of a kind whose scope is NOT in the still-breaching set,
  # so cleared findings drop out of the feed. `live_scope_ids` are the scope_ids that are
  # still breaching (nil-safe via COALESCE-equivalent membership).
  def self.resolve_cleared!(organization:, kind:, live_scope_ids:)
    live = live_scope_ids.map { |id| id&.to_s }
    active.for_organization(organization).by_kind(kind).find_each do |anomaly|
      next if live.include?(anomaly.scope_id&.to_s)

      anomaly.update!(status: "resolved", resolved_at: Time.current)
    end
  end
end
