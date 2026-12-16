# frozen_string_literal: true

module Stats
  # Monthly token totals per provider from timeseries.tool_events (AIX-877).
  # Value is SUM(tokens_in + tokens_out), the same sum the dashboard token tiles use;
  # metadata tokens_estimated_* are never read. Month buckets follow the given timezone.
  class TokensByProviderQuery
    OTHER = "other"
    AI_TOOL_NAMES = (ToolEvent::TOOL_NAMES - Billing::Adapters::UsageAdapter::NON_AI_TOOL_NAMES).freeze
    PROVIDER_KEYS = (Billing::Adapters::UsageAdapter::TOKEN_PROVIDER_BY_TOOL_NAME.values.uniq + [ OTHER ]).freeze

    # events: relation already scoped to the org / project; start/finish: Time range edges.
    def initialize(events:, start:, finish:, timezone:, provider: nil)
      @events = events
      @start = start
      @finish = finish
      @timezone = timezone
      @provider = provider
    end

    # { data: [{ month: "2026-10", providers: { "cursor" => 800 } }], totals: {}, providers: [] }
    def call
      by_month = Hash.new { |h, k| h[k] = Hash.new(0) }
      rows.each do |row|
        month = row.bucket.to_date.strftime("%Y-%m")
        by_month[month][provider_for(row.tool_name)] += row.tokens.to_i
      end
      return { data: [], totals: {}, providers: [] } if by_month.empty?

      totals = Hash.new(0)
      by_month.each_value { |providers| providers.each { |k, v| totals[k] += v } }
      ordered = totals.sort_by { |key, tokens| [ -tokens, key ] }.map(&:first)

      data = months.map do |month|
        providers = by_month.fetch(month, {})
        { month: month, providers: ordered.select { |k| providers.key?(k) }.index_with { |k| providers[k] } }
      end
      { data: data, totals: totals.slice(*ordered), providers: ordered }
    end

    private

    attr_reader :events, :start, :finish, :timezone, :provider

    def rows
      bucket = TimezoneBucketing.period_trunc_sql_for("month", timezone)
      events
        .where(tool_name: tool_names)
        .where(occurred_at: start..finish)
        .group(bucket, :tool_name)
        .having("COUNT(tokens_in) + COUNT(tokens_out) > 0")
        .select(
          "#{bucket} AS bucket", "tool_name",
          "SUM(COALESCE(tokens_in, 0) + COALESCE(tokens_out, 0)) AS tokens"
        )
    end

    def provider_for(tool_name)
      Billing::Adapters::UsageAdapter::TOKEN_PROVIDER_BY_TOOL_NAME.fetch(tool_name, OTHER)
    end

    # AI tools present in the live enum, narrowed to the requested provider's tools.
    def tool_names
      names = AI_TOOL_NAMES & Billing::Adapters::UsageAdapter.enum_tool_names
      provider ? names.select { |name| provider_for(name) == provider } : names
    end

    def months
      zone = ActiveSupport::TimeZone[timezone]
      first = start.in_time_zone(zone).to_date.beginning_of_month
      last = finish.in_time_zone(zone).to_date.beginning_of_month
      (first..last).select { |d| d.day == 1 }.map { |d| d.strftime("%Y-%m") }
    end
  end
end
