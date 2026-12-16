# frozen_string_literal: true

# FLOW-136: values the Aixle Flow partner ingest path writes.
class AddFlowValuesToToolNameAndIngestChannelEnums < ActiveRecord::Migration[8.1]
  def up
    execute "ALTER TYPE public.tool_name ADD VALUE IF NOT EXISTS 'grok'"
    execute "ALTER TYPE public.tool_name ADD VALUE IF NOT EXISTS 'antigravity'"
    execute "ALTER TYPE public.tool_name ADD VALUE IF NOT EXISTS 'copilot_cli'"
    execute "ALTER TYPE public.ingest_channel ADD VALUE IF NOT EXISTS 'partner'"
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
