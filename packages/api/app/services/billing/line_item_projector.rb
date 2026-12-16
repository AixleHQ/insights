# frozen_string_literal: true

module Billing
  # Orchestrates projection of the billing sources into billing_line_items for a
  # given organization + date range. Idempotent: re-running over the same window updates
  # the matching row (by the idempotency key mirrored below) instead of duplicating, so
  # row counts and sums stay stable across re-runs.
  class LineItemProjector
    ADAPTERS = [
      Adapters::UsageAdapter,
      Adapters::PartnerUsageAdapter,
      Adapters::SeatAdapter,
      Adapters::InvoiceAdapter
    ].freeze

    def initialize(organization:, start_date:, end_date:)
      @organization = organization
      @start_date = start_date.to_date
      @end_date = end_date.to_date
    end

    def self.call(...)
      new(...).call
    end

    # Returns the number of rows written (created or updated).
    def call
      attributes = ADAPTERS.flat_map do |adapter|
        adapter.new(organization: organization, start_date: start_date, end_date: end_date).call
      end

      BillingLineItem.transaction do
        touched_ids = attributes.map { |attrs| upsert(attrs)&.id }.compact
        prune_superseded(touched_ids, attributes)
      end

      attributes.size
    end

    private

    attr_reader :organization, :start_date, :end_date

    # Only usage rows are derived from re-attributable events, and only days the adapter still
    # produced output for can have been superseded. Seat/pool/overage/cloud_cost are point-in-time
    # snapshots the adapters cannot rebuild, and days whose events were purged (retention) have no
    # source left — keep both rather than delete history that can't be recreated.
    def prune_superseded(touched_ids, attributes)
      usage_days = attributes
        .select { |attrs| attrs[:billing_model] == "usage" }
        .map { |attrs| attrs[:period_start] }
        .uniq
      return if usage_days.empty?

      BillingLineItem
        .for_organization(organization)
        .where(billing_model: "usage", period_start: usage_days)
        .where.not(id: touched_ids)
        .delete_all
    end

    def upsert(attrs)
      record = existing_for(attrs) || BillingLineItem.new
      record.assign_attributes(attrs)
      record.save!
      record
    rescue ActiveRecord::RecordNotUnique
      # Concurrent projector already inserted this key — reload and update in place.
      existing = existing_for(attrs)
      existing&.update!(attrs)
      existing
    end

    # Mirrors the partial unique index exactly (COALESCE(model, subproduct, '') and the
    # COALESCE(...::text, '') NULL handling). Literal AR matching (find_or_initialize_by)
    # diverges from the index on NULL columns, so the update would be silently dropped.
    def existing_for(attrs)
      BillingLineItem
        .where(
          organization_id: attrs[:organization_id],
          provider: attrs[:provider],
          billing_model: attrs[:billing_model],
          period_start: attrs[:period_start]
        )
        .where("COALESCE(organization_connector_id::text, '') = ?", attrs[:organization_connector_id].to_s)
        .where("COALESCE(model, subproduct, '') = ?", attrs[:model] || attrs[:subproduct] || "")
        .where("COALESCE(user_id::text, '') = ?", attrs[:user_id].to_s)
        .where("COALESCE(project_id::text, '') = ?", attrs[:project_id].to_s)
        .first
    end
  end
end
