# frozen_string_literal: true

class RecreateContinuousAggregatesWithCacheTokens < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    ensure_tool_events_hypertable!
    drop_aggregates!
    drop_stale_internal_artifacts!
    create_aggregates!
    add_policies!
  end

  def down
    drop_aggregates!
    drop_stale_internal_artifacts!
    recreate_pre_cache_aggregates!
    add_policies!
  end

  private

  def drop_aggregates!
    drop_relation!("timeseries.daily_token_usage")
    drop_relation!("timeseries.hourly_token_usage")
  end

  def drop_relation!(qualified_name)
    execute("DROP MATERIALIZED VIEW IF EXISTS #{qualified_name} CASCADE")
  rescue ActiveRecord::StatementInvalid => e
    raise unless e.message.include?("is not a materialized view")

    execute("DROP VIEW IF EXISTS #{qualified_name} CASCADE")
  end

  def ensure_tool_events_hypertable!
    return if select_value(<<~SQL).present?
      SELECT 1 FROM timescaledb_information.hypertables
      WHERE hypertable_schema = 'timeseries' AND hypertable_name = 'tool_events' LIMIT 1
    SQL

    execute(<<~SQL)
      SELECT create_hypertable('timeseries.tool_events',
        by_range('occurred_at', INTERVAL '1 day'), if_not_exists => TRUE, migrate_data => TRUE)
    SQL
  end

  def drop_stale_internal_artifacts!
    names = select_values(<<~SQL)
      SELECT c.relname FROM pg_catalog.pg_class c
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = '_timescaledb_internal'
      AND c.relname ~ '^_(direct_view|partial_view|materialized_hypertable)_[0-9]+$'
    SQL

    names.each do |name|
      [
        "DROP VIEW IF EXISTS _timescaledb_internal.#{name} CASCADE",
        "DROP MATERIALIZED VIEW IF EXISTS _timescaledb_internal.#{name} CASCADE",
        "DROP TABLE IF EXISTS _timescaledb_internal.#{name} CASCADE"
      ].each do |sql|
        execute(sql)
      rescue ActiveRecord::StatementInvalid
        nil
      end
    end
  end

  def create_aggregates!
    execute <<-SQL
      CREATE MATERIALIZED VIEW timeseries.hourly_token_usage
      WITH (timescaledb.continuous) AS
      SELECT
        time_bucket('1 hour', occurred_at) AS bucket,
        organization_id,
        user_id,
        project_id,
        tool_name,
        event_type,
        COUNT(*) AS event_count,
        SUM(tokens_in) AS total_tokens_in,
        SUM(tokens_out) AS total_tokens_out,
        SUM(tokens_total) AS total_tokens,
        SUM(cost_usd) AS total_cost,
        SUM(cache_read_tokens) AS total_cache_read_tokens,
        SUM(cache_write_tokens) AS total_cache_write_tokens
      FROM timeseries.tool_events
      GROUP BY bucket, organization_id, user_id, project_id, tool_name, event_type
      WITH NO DATA;
    SQL

    execute <<-SQL
      CREATE MATERIALIZED VIEW timeseries.daily_token_usage
      WITH (timescaledb.continuous) AS
      SELECT
        time_bucket('1 day', occurred_at) AS bucket,
        organization_id,
        user_id,
        project_id,
        tool_name,
        event_type,
        COUNT(*) AS event_count,
        SUM(tokens_in) AS total_tokens_in,
        SUM(tokens_out) AS total_tokens_out,
        SUM(tokens_total) AS total_tokens,
        SUM(cost_usd) AS total_cost,
        SUM(cache_read_tokens) AS total_cache_read_tokens,
        SUM(cache_write_tokens) AS total_cache_write_tokens
      FROM timeseries.tool_events
      GROUP BY bucket, organization_id, user_id, project_id, tool_name, event_type
      WITH NO DATA;
    SQL
  end

  def recreate_pre_cache_aggregates!
    execute <<-SQL
      CREATE MATERIALIZED VIEW timeseries.hourly_token_usage
      WITH (timescaledb.continuous) AS
      SELECT
        time_bucket('1 hour', occurred_at) AS bucket,
        organization_id,
        user_id,
        project_id,
        tool_name,
        event_type,
        COUNT(*) AS event_count,
        SUM(tokens_in) AS total_tokens_in,
        SUM(tokens_out) AS total_tokens_out,
        SUM(tokens_total) AS total_tokens,
        SUM(cost_usd) AS total_cost
      FROM timeseries.tool_events
      GROUP BY bucket, organization_id, user_id, project_id, tool_name, event_type
      WITH NO DATA;
    SQL

    execute <<-SQL
      CREATE MATERIALIZED VIEW timeseries.daily_token_usage
      WITH (timescaledb.continuous) AS
      SELECT
        time_bucket('1 day', occurred_at) AS bucket,
        organization_id,
        user_id,
        project_id,
        tool_name,
        event_type,
        COUNT(*) AS event_count,
        SUM(tokens_in) AS total_tokens_in,
        SUM(tokens_out) AS total_tokens_out,
        SUM(tokens_total) AS total_tokens,
        SUM(cost_usd) AS total_cost
      FROM timeseries.tool_events
      GROUP BY bucket, organization_id, user_id, project_id, tool_name, event_type
      WITH NO DATA;
    SQL
  end

  def add_policies!
    execute <<-SQL
      SELECT add_continuous_aggregate_policy('timeseries.hourly_token_usage',
        start_offset => INTERVAL '3 hours',
        end_offset => INTERVAL '1 hour',
        schedule_interval => INTERVAL '1 hour'
      );
    SQL

    execute <<-SQL
      SELECT add_continuous_aggregate_policy('timeseries.daily_token_usage',
        start_offset => INTERVAL '3 days',
        end_offset => INTERVAL '1 day',
        schedule_interval => INTERVAL '1 day'
      );
    SQL

    execute <<-SQL
      SELECT add_retention_policy('timeseries.hourly_token_usage', INTERVAL '730 days');
      SELECT add_retention_policy('timeseries.daily_token_usage', INTERVAL '1095 days');
    SQL
  end

  def select_value(sql)
    ActiveRecord::Base.connection.select_value(sql)
  end

  def select_values(sql)
    ActiveRecord::Base.connection.select_values(sql)
  end
end
