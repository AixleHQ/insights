# frozen_string_literal: true

# FLOW-136: a partner (Aixle Flow) record that omits cache token counts must be
# stored as NULL ("not reported"), not 0. The columns keep DEFAULT 0 so existing
# writers that omit them are unchanged.
#
# `down` backfills NULLs with 0 before restoring the constraint; on a large
# compressed hypertable that UPDATE can be heavy.
class AllowNullCacheTokensOnToolEvents < ActiveRecord::Migration[8.1]
  def up
    execute "ALTER TABLE timeseries.tool_events ALTER COLUMN cache_read_tokens DROP NOT NULL"
    execute "ALTER TABLE timeseries.tool_events ALTER COLUMN cache_write_tokens DROP NOT NULL"
  end

  def down
    execute "UPDATE timeseries.tool_events SET cache_read_tokens = 0 WHERE cache_read_tokens IS NULL"
    execute "UPDATE timeseries.tool_events SET cache_write_tokens = 0 WHERE cache_write_tokens IS NULL"
    execute "ALTER TABLE timeseries.tool_events ALTER COLUMN cache_read_tokens SET NOT NULL"
    execute "ALTER TABLE timeseries.tool_events ALTER COLUMN cache_write_tokens SET NOT NULL"
  end
end
