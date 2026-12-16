# frozen_string_literal: true

class RefreshContinuousAggregatesPostCacheBackfill < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    existing = cagg_view_names
    return if existing.empty?

    if existing.include?("hourly_token_usage")
      execute "CALL refresh_continuous_aggregate('timeseries.hourly_token_usage', NULL, NULL);"
    end

    if existing.include?("daily_token_usage")
      execute "CALL refresh_continuous_aggregate('timeseries.daily_token_usage', NULL, NULL);"
    end
  end

  def down; end

  private

  def cagg_view_names
    ActiveRecord::Base.connection
      .execute("SELECT view_name FROM timescaledb_information.continuous_aggregates")
      .map { |r| r["view_name"] }
  rescue ActiveRecord::StatementInvalid
    []
  end
end
