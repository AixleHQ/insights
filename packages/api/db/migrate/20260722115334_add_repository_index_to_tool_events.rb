# frozen_string_literal: true

class AddRepositoryIndexToToolEvents < ActiveRecord::Migration[8.1]
  def up
    execute <<~SQL
      CREATE INDEX IF NOT EXISTS idx_tool_events_repository_occurred
        ON timeseries.tool_events (repository_id, occurred_at DESC)
        WHERE repository_id IS NOT NULL;
    SQL
  end

  def down
    execute "DROP INDEX IF EXISTS timeseries.idx_tool_events_repository_occurred"
  end
end
