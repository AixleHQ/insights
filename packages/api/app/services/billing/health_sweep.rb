# frozen_string_literal: true

module Billing
  # Computes billing-health checks over billing_line_items and upserts persisted
  # BillingAnomaly rows (resolving ones that cleared). Idempotent: re-running with the
  # same data produces the same active set (dedup via BillingAnomaly.record!).
  #
  # Checks:
  # - negative_cost: any line item with cost_usd < 0 (org-scoped).
  # - orphan_user: usage attributed to a user_id with no active org membership (user-scoped).
  # - daily_spike: a user's daily usage+cloud > SPIKE_MULTIPLIER x their trailing baseline.
  # - unattributed_share: nil-user usage share of total over UNATTRIBUTED_SHARE_THRESHOLD.
  # - billed_vs_derived_divergence: a provider's reconciliation status == fail.
  class HealthSweep
    SPIKE_MULTIPLIER = 3.0
    SPIKE_MINIMUM_COST_USD = 1.0
    SPIKE_BASELINE_DAYS = 14
    UNATTRIBUTED_SHARE_THRESHOLD = 0.15 # 15% of total spend

    def initialize(organization:, lookback_days: 35)
      @organization = organization
      @end_date = Date.current
      @start_date = @end_date - lookback_days
    end

    def call
      check_negative_cost
      check_orphan_users
      check_daily_spikes
      check_unattributed_share
      check_billed_vs_derived
      nil
    end

    private

    attr_reader :organization, :start_date, :end_date

    def base
      BillingLineItem.for_organization(organization).in_period(start_date..end_date).without_superseded_connector_rows
    end

    def spend_query
      @spend_query ||= SpendQuery.new(organization: organization, start_date: start_date, end_date: end_date)
    end

    def check_negative_cost
      negative = base.where("cost_usd < 0")
      total = negative.sum(:cost_usd).to_f

      if negative.exists?
        BillingAnomaly.record!(
          organization: organization, kind: "negative_cost", scope_type: "org",
          detail: { row_count: negative.count }, cost_usd: total.round(6), severity: "critical"
        )
      end
      BillingAnomaly.resolve_cleared!(organization: organization, kind: "negative_cost",
                                      live_scope_ids: negative.exists? ? [ nil ] : [])
    end

    def check_orphan_users
      member_ids = organization.organization_memberships.pluck(:user_id).map(&:to_s)
      user_costs = base.where(billing_model: "usage").where.not(user_id: nil)
        .group(:user_id).sum(:cost_usd)

      orphans = user_costs.reject { |user_id, _| member_ids.include?(user_id.to_s) }
      orphans.each do |user_id, cost|
        BillingAnomaly.record!(
          organization: organization, kind: "orphan_user", scope_type: "user", scope_id: user_id.to_s,
          detail: { user_id: user_id }, cost_usd: cost.to_f.round(6), severity: "warn"
        )
      end
      BillingAnomaly.resolve_cleared!(organization: organization, kind: "orphan_user",
                                      live_scope_ids: orphans.keys.map(&:to_s))
    end

    def check_daily_spikes
      spiking = []
      daily = base.where(billing_model: %w[usage cloud_cost]).where.not(user_id: nil)
        .group(:user_id, :period_start).sum(:cost_usd)

      by_user = daily.each_with_object(Hash.new { |h, k| h[k] = {} }) do |((user_id, day), cost), acc|
        acc[user_id][day] = cost.to_f
      end

      by_user.each do |user_id, cost_by_day|
        next if cost_by_day.length < 2

        latest_day = cost_by_day.keys.max
        latest = cost_by_day[latest_day]
        prior = cost_by_day.except(latest_day).values
        baseline = prior.sum / prior.length
        next if baseline < SPIKE_MINIMUM_COST_USD || latest < SPIKE_MINIMUM_COST_USD
        next if latest < baseline * SPIKE_MULTIPLIER

        spiking << user_id.to_s
        BillingAnomaly.record!(
          organization: organization, kind: "daily_spike", scope_type: "user", scope_id: user_id.to_s,
          detail: { latest_cost_usd: latest.round(6), baseline_cost_usd: baseline.round(6),
                    ratio: (latest / baseline).round(2) },
          cost_usd: latest.round(6), severity: "warn"
        )
      end
      BillingAnomaly.resolve_cleared!(organization: organization, kind: "daily_spike",
                                      live_scope_ids: spiking)
    end

    def check_unattributed_share
      summary = spend_query.summary
      total = summary[:total_cost_usd]
      unattributed = summary[:unattributed_cost_usd]
      share = total.positive? ? unattributed / total : 0.0

      breaching = share >= UNATTRIBUTED_SHARE_THRESHOLD
      if breaching
        BillingAnomaly.record!(
          organization: organization, kind: "unattributed_share", scope_type: "org",
          detail: { share: share.round(4), unattributed_cost_usd: unattributed, total_cost_usd: total },
          cost_usd: unattributed, severity: "warn"
        )
      end
      BillingAnomaly.resolve_cleared!(organization: organization, kind: "unattributed_share",
                                      live_scope_ids: breaching ? [ nil ] : [])
    end

    def check_billed_vs_derived
      failing = spend_query.reconciliation.select { |row| row[:status] == "fail" }
      failing.each do |row|
        BillingAnomaly.record!(
          organization: organization, kind: "billed_vs_derived_divergence", scope_type: "provider",
          scope_id: row[:provider],
          detail: { variance_usd: row[:variance_usd], variance_pct: row[:variance_pct] },
          cost_usd: row[:variance_usd], severity: "warn"
        )
      end
      BillingAnomaly.resolve_cleared!(organization: organization, kind: "billed_vs_derived_divergence",
                                      live_scope_ids: failing.map { |row| row[:provider] })
    end
  end
end
