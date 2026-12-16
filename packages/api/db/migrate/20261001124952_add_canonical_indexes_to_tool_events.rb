class AddCanonicalIndexesToToolEvents < ActiveRecord::Migration[8.1]
  def up
    execute <<-SQL
      CREATE INDEX idx_tool_events_org_channel_occurred
        ON timeseries.tool_events (organization_id, ingest_channel, occurred_at DESC);

      CREATE INDEX idx_tool_events_org_prompt_id
        ON timeseries.tool_events (organization_id, prompt_id)
        WHERE prompt_id IS NOT NULL;
    SQL
  end

  def down
    execute "DROP INDEX IF EXISTS timeseries.idx_tool_events_org_prompt_id"
    execute "DROP INDEX IF EXISTS timeseries.idx_tool_events_org_channel_occurred"
  end
end
