class DropMetadataPromptIdIndexOnToolEvents < ActiveRecord::Migration[8.1]
  def up
    execute "DROP INDEX IF EXISTS timeseries.idx_tool_events_prompt_id"
  end

  def down
    execute <<-SQL
      CREATE INDEX idx_tool_events_prompt_id
        ON timeseries.tool_events ((metadata->>'prompt_id'))
        WHERE metadata->>'prompt_id' IS NOT NULL;
    SQL
  end
end
