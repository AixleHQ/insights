# frozen_string_literal: true

class AddCacheTokensToToolEvents < ActiveRecord::Migration[8.1]
  def up
    execute <<-SQL
      ALTER TABLE timeseries.tool_events
        ADD COLUMN cache_read_tokens INTEGER DEFAULT 0 NOT NULL,
        ADD COLUMN cache_write_tokens INTEGER DEFAULT 0 NOT NULL;
    SQL
  end

  def down
    execute <<-SQL
      ALTER TABLE timeseries.tool_events
        DROP COLUMN cache_read_tokens,
        DROP COLUMN cache_write_tokens;
    SQL
  end
end
