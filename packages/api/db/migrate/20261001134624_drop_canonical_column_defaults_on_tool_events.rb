class DropCanonicalColumnDefaultsOnToolEvents < ActiveRecord::Migration[8.1]
  COLUMNS = {
    ingest_channel: "'other'::public.ingest_channel",
    schema_version: "'v1'::text",
    cost_source: "'server_estimated'::public.cost_source",
    principal_resolution: "'native'::public.principal_resolution",
    aggregation_level: "'raw'::public.aggregation_level"
  }.freeze

  def up
    ensure_backfill_complete!

    execute "ALTER TABLE timeseries.tool_events #{COLUMNS.keys.map { |c| "ALTER COLUMN #{c} DROP DEFAULT" }.join(', ')}"
  end

  def down
    execute "ALTER TABLE timeseries.tool_events #{COLUMNS.map { |c, d| "ALTER COLUMN #{c} SET DEFAULT #{d}" }.join(', ')}"
  end

  private

  def ensure_backfill_complete!
    return if ActiveModel::Type::Boolean.new.cast(ENV["SKIP_CANONICAL_BACKFILL_CHECK"])
    return unless ToolEvents::CanonicalBackfill.pending?

    raise "Legacy tool_events rows still need the canonical backfill. Run " \
          "`rails db90:backfill_canonical_columns` (dry run: `[dry_run]`) before this migration, " \
          "or set SKIP_CANONICAL_BACKFILL_CHECK=1 to bypass the check."
  end
end
