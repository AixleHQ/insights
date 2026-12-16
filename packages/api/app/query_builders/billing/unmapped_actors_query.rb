# frozen_string_literal: true

module Billing
  # The "orphans" surface: every unresolved actor identifier on unattributed spend, with its
  # dollars and event count, biggest-$ first, so an admin can bind one to a member (AIX-719).
  #
  # Source is tool_events, not billing_line_items: the per-event actor identifier
  # (metadata.identity_arn / external_user_id) lives on the raw event, while the line item only
  # keeps the coarse attribution bucket. Summed cost_usd matches what UsageAdapter projects.
  #
  # Defensive per AIX-535: identity_arn is stamped only where BedrockCloudwatchSyncJob ran;
  # rows without it just don't appear.
  class UnmappedActorsQuery
    # tool_name -> canonical provider label, mirroring UsageAdapter.
    PROVIDER_BY_TOOL_NAME = Billing::Adapters::UsageAdapter::PROVIDER_BY_TOOL_NAME

    EVENT_WINDOW_MAX_DAYS = 90

    def initialize(organization:, start_date:, end_date:)
      @organization = organization
      # Optional bounds (AIX-831): nil start/end means unbounded on that side, so the
      # orphans surface matches an "All Time" summary instead of crashing on a nil date.
      @end_date = end_date&.to_date
      @start_date = start_date&.to_date || (@end_date || Date.current) - EVENT_WINDOW_MAX_DAYS
    end

    # Array of { identifier:, provider:, tool_name:, event_count:, cost_usd:,
    # candidate_user_id: }, sorted by cost_usd desc. identifier is the raw actor key
    # (the IAM ARN or external_user_id) an admin binds via UserToolAccount.
    def call
      rows.map do |tool_name, identifier, event_count, cost_usd, candidate_user_id|
        {
          identifier: identifier,
          tool_name: tool_name,
          provider: PROVIDER_BY_TOOL_NAME[tool_name],
          event_count: event_count.to_i,
          cost_usd: cost_usd.to_f.round(6),
          candidate_user_id: candidate_user_id
        }
      end.sort_by { |row| -row[:cost_usd] }
    end

    private

    attr_reader :organization, :start_date, :end_date

    # The actor identifier for an unattributed event: an explicit external_user_id if present,
    # else the Bedrock identity_arn. COALESCE(NULLIF(...)) treats empty strings as absent.
    IDENTIFIER_SQL = <<~SQL.squish.freeze
      COALESCE(
        NULLIF(metadata->>'external_user_id', ''),
        NULLIF(metadata->>'identity_arn', '')
      )
    SQL

    def rows
      scope = organization.tool_events
        .where(user_id: nil)
        .where("#{IDENTIFIER_SQL} IS NOT NULL")
      scope
        .where(occurred_at: occurred_at_range)
        .group("tool_name", Arel.sql(IDENTIFIER_SQL))
        .pluck(
          "tool_name",
          Arel.sql("#{IDENTIFIER_SQL} AS identifier"),
          Arel.sql("COUNT(*) AS event_count"),
          Arel.sql("SUM(cost_usd) AS cost_usd"),
          Arel.sql("MAX(metadata->>'candidate_user_id') AS candidate_user_id")
        )
    end

    # Half-open when only one bound is set, so "All Time" (no start) still caps at the end
    # if an end was supplied, and vice versa.
    def occurred_at_range
      start_date&.beginning_of_day..end_date&.end_of_day
    end
  end
end
