# frozen_string_literal: true

module Billing
  # Combined per-day cost + commit-density series for the Activity-tab overlay chart.
  #
  # Both series share ONE dense zero-filled date spine so X points line up, and each carries a
  # server-computed 0–100 index (value / series_max * 100) so cost and commits plot on a SINGLE
  # Y-axis (CFO rule: no dual axes). Raw values stay in the payload for the tooltip.
  #
  # Cost source is HYBRID (locked decision): org/project/user reads billing_line_items, falling
  # back to tool_events.cost_usd when a filtered subject has no billing rows in the window. The
  # winning source is reported as `cost_source`. Commits come from Scm::ActivityQuery and are
  # NEVER summed into the cost series.
  class CostCommitSeries
    def initialize(organization:, start_date:, end_date:, project_id: nil, user_id: nil, provider: nil)
      @organization = organization
      @start_date = start_date.to_date
      @end_date = end_date.to_date
      @project_id = project_id.presence
      @user_id = user_id.presence
      @provider = provider.presence
    end

    def call
      cost = cost_by_day
      commits = commit_count_by_day
      prs = pr_count_by_day
      lines = line_count_by_day
      cost_max = cost.values.max || 0.0
      commit_max = commits.values.max || 0
      pr_max = prs.values.max || 0
      line_max = lines.values.map { |v| v[:line_count] }.max || 0

      data = date_spine.map do |date|
        key = date.iso8601
        c = cost[key] || 0.0
        n = commits[key] || 0
        p = prs[key] || 0
        l = lines[key] || { line_count: 0, partial: false }
        {
          date: key,
          cost_usd: c.round(6),
          commit_count: n,
          pr_count: p,
          line_count: l[:line_count],
          line_partial: l[:partial],
          cost_index: index_of(c, cost_max),
          commit_index: index_of(n, commit_max),
          pr_index: index_of(p, pr_max),
          line_index: index_of(l[:line_count], line_max)
        }
      end

      { data: data, cost_source: cost_source }
    end

    private

    attr_reader :organization, :start_date, :end_date, :project_id, :user_id, :provider

    def date_spine
      (start_date..end_date).to_a
    end

    # 0–100 index of a value against its series max. Empty/zero series → 0 (never divide by 0).
    def index_of(value, max)
      return 0.0 if max.to_f <= 0.0

      (value.to_f / max.to_f * 100).round(2)
    end

    # ISO-date → cost hash via the hybrid precedence. Memoized alongside the cost_source verdict.
    def cost_by_day
      resolve_cost
      @cost_by_day
    end

    def cost_source
      resolve_cost
      @cost_source
    end

    def resolve_cost
      return if defined?(@cost_by_day)

      if subject_filters.empty?
        @cost_by_day = billing_cost_by_day
        @cost_source = "billing_line_items"
        return
      end

      billing = billing_cost_by_day(subject_filters)
      if billing.empty?
        @cost_by_day = tool_events_cost_by_day(subject_filters)
        @cost_source = "tool_events"
      else
        @cost_by_day = billing
        @cost_source = "billing_line_items"
      end
    end

    # Project and user filters combine (AND): ?project_id + ?user_id narrows to that user's
    # spend inside the project, never widening beyond the project.
    def subject_filters
      @subject_filters ||= { project_id: project_id, user_id: user_id }.compact
    end

    # Daily summed cost from billing_line_items, optionally scoped by subject filters and/or
    # provider (billing_line_items carry provider; a provider filter narrows to one vendor).
    def billing_cost_by_day(filters = {})
      scope = BillingLineItem.for_organization(organization).in_period(start_date..end_date)
        .without_superseded_connector_rows
      scope = scope.where(filters) if filters.any?
      scope = scope.where(provider: provider) if provider
      scope
        .group(:period_start)
        .sum(:cost_usd)
        .transform_keys { |date| date.to_date.iso8601 }
        .transform_values(&:to_f)
    end

    # Daily AI-usage cost from tool_events (fallback source), scoped to AI-usage providers.
    def tool_events_cost_by_day(filters)
      organization.tool_events
        .where(filters)
        .where(tool_name: usage_tool_names)
        .where(occurred_at: start_date.beginning_of_day..end_date.end_of_day)
        .group(Arel.sql("DATE(occurred_at)"))
        .sum(:cost_usd)
        .transform_keys { |date| date.to_date.iso8601 }
        .transform_values(&:to_f)
    end

    # AI-usage tool names intersected with the live pg_enum for drift safety. Reuses
    # UsageAdapter's provider map so the fallback cost matches what the projector would bill.
    def usage_tool_names
      Billing::Adapters::UsageAdapter::PROVIDER_BY_TOOL_NAME.keys & enum_tool_names
    end

    def enum_tool_names
      @enum_tool_names ||= ToolEvent.connection.select_values(<<~SQL)
        SELECT e.enumlabel
        FROM pg_enum e
        JOIN pg_type t ON t.oid = e.enumtypid
        WHERE t.typname = 'tool_name'
      SQL
    end

    def commit_count_by_day
      activity_query
        .commits_by_day
        .to_h { |row| [ row[:date], row[:commit_count] ] }
    end

    def pr_count_by_day
      activity_query
        .prs_by_day
        .to_h { |row| [ row[:date], row[:pr_count] ] }
    end

    # ISO-date → { line_count:, partial: }. Partial flags a day with any budget-exhausted
    # commit, so the chart can mark the figure as a floor rather than an exact total.
    def line_count_by_day
      activity_query
        .lines_by_day
        .to_h { |row| [ row[:date], { line_count: row[:line_count], partial: row[:partial] } ] }
    end

    def activity_query
      @activity_query ||= Scm::ActivityQuery
        .new(organization: organization, start_date: start_date, end_date: end_date,
             project_id: project_id, user_id: user_id)
    end
  end
end
