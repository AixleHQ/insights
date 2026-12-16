# frozen_string_literal: true

# Aggregates tool events flagged with a non-trivial risk level, grouped by tool_name and
# source ("native" hooks/OTLP vs "aixle_flow" partner rows). Every tool/source with events
# in scope returns a row, including zero-alert ones, so the coverage denominator
# (Σ totalEvents) counts all events. Aixle Flow events are scanned like native ones since
# FLOW-fix (AixleFlow::ContentScan writes their audit logs and captured text).
#
# Uses a NOT MATERIALIZED scoping CTE so PG can inline each branch independently
# and push predicates into the appropriate indexes (AIX-790).
#
# Branch 1 — events with at least one audit_log whose risk_level != 'none'.
#   PG can start from index_audit_logs_on_tool_event_id_risky and join to tool_events.
# Branch 2 — metadata fallback: events with no audit_log at all but a risky metadata field.
#   PG can start from index_tool_events_on_metadata_risk_level and apply NOT EXISTS.
class RiskAlertsQuery
  # @param organization [Organization]
  # @param time_range   [Hash, nil]  { start:, end: } or nil for all-time
  # @param project_id   [String, nil] UUID, "none" (unassigned), or nil (all)
  # @param user_id      [String, nil] UUID or nil (all members)
  def initialize(organization:, time_range: nil, project_id: nil, user_id: nil)
    @organization = organization
    @time_range   = time_range
    @project_id   = project_id
    @user_id      = user_id
  end

  # @return [Array<Hash>] sorted by alert count DESC, total events DESC, tool name
  def call
    raw_sql = ActiveRecord::Base.sanitize_sql_array([ sql_template, bind_params ])
    rows    = ApplicationRecord.connection.select_all(raw_sql, "RiskAlertsQuery")
    rows.map do |r|
      {
        toolName:    r["tool_name"],
        source:      r["source"],
        alertCount:  r["event_count"].to_i,
        eventCount:  r["event_count"].to_i,
        totalEvents: r["total_events"].to_i,
        scanned:     r["scanned"].to_i,
        tokensIn:    r["tokens_in"].to_i,
        tokensOut:   r["tokens_out"].to_i,
        costUsd:     r["cost_usd"].to_f
      }
    end
  end

  private

  def sql_template
    <<~SQL.squish
      WITH scoped_events AS NOT MATERIALIZED (
        SELECT id, tool_name, tokens_in, tokens_out, cost_usd,
               CASE WHEN ingest_channel = 'partner' THEN 'aixle_flow' ELSE 'native' END AS source,
               metadata->>'risk_level' AS metadata_risk_level
        FROM timeseries.tool_events
        WHERE organization_id = :org_id
          #{user_clause}
          #{project_clause}
          #{time_clause}
      ),
      risky_events AS (
        SELECT DISTINCT se.id, se.tool_name, se.source, se.tokens_in, se.tokens_out, se.cost_usd
        FROM scoped_events se
        INNER JOIN public.audit_logs al ON al.tool_event_id = se.id
        WHERE al.risk_level != 'none'

        UNION ALL

        SELECT se.id, se.tool_name, se.source, se.tokens_in, se.tokens_out, se.cost_usd
        FROM scoped_events se
        WHERE se.metadata_risk_level IS NOT NULL
          AND se.metadata_risk_level NOT IN ('none', '')
          AND NOT EXISTS (
            SELECT 1 FROM public.audit_logs al WHERE al.tool_event_id = se.id
          )
      ),
      total_by_tool AS (
        SELECT tool_name, source, COUNT(*) AS total_count
        FROM scoped_events
        GROUP BY tool_name, source
      ),
      risky_by_tool AS (
        SELECT
          re.tool_name,
          re.source,
          COUNT(*)                          AS event_count,
          SUM(re.tokens_in)                 AS tokens_in,
          SUM(re.tokens_out)                AS tokens_out,
          SUM(re.cost_usd)                  AS cost_usd,
          COUNT(DISTINCT et.tool_event_id)  AS scanned
        FROM risky_events re
        LEFT JOIN timeseries.event_texts et ON et.tool_event_id = re.id
        GROUP BY re.tool_name, re.source
      )
      SELECT
        tbt.tool_name,
        tbt.source,
        COALESCE(rbt.event_count, 0) AS event_count,
        rbt.tokens_in,
        rbt.tokens_out,
        rbt.cost_usd,
        tbt.total_count              AS total_events,
        COALESCE(rbt.scanned, 0)     AS scanned
      FROM total_by_tool tbt
      LEFT JOIN risky_by_tool rbt ON rbt.tool_name = tbt.tool_name AND rbt.source = tbt.source
      ORDER BY COALESCE(rbt.event_count, 0) DESC, tbt.total_count DESC, tbt.tool_name, tbt.source
    SQL
  end

  def user_clause
    return "" unless @user_id
    "AND user_id = :user_id"
  end

  def project_clause
    return "" if @project_id.nil?
    return "AND project_id IS NULL" if @project_id == "none"
    "AND project_id = :project_id"
  end

  def time_clause
    return "" unless @time_range
    "AND occurred_at BETWEEN :time_start AND :time_end"
  end

  def bind_params
    params = { org_id: @organization.id }
    params[:user_id]    = @user_id    if @user_id.present?
    params[:project_id] = @project_id if @project_id.present? && @project_id != "none"
    if @time_range
      params[:time_start] = @time_range[:start]
      params[:time_end]   = @time_range[:end]
    end
    params
  end
end
