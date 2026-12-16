class AddCanonicalColumnsToToolEvents < ActiveRecord::Migration[8.1]
  def up
    execute <<-SQL
      CREATE TYPE public.ingest_channel AS ENUM (
        'package', 'mcp', 'otlp', 'provider_sync', 'webhook', 'cloudwatch', 'other'
      );
      CREATE TYPE public.cost_source AS ENUM ('client', 'server_estimated');
      CREATE TYPE public.principal_resolution AS ENUM ('native', 'inferred', 'unresolved');
      CREATE TYPE public.aggregation_level AS ENUM ('raw', 'conversation');

      ALTER TABLE timeseries.tool_events
        ADD COLUMN ingest_channel public.ingest_channel NOT NULL DEFAULT 'other',
        ADD COLUMN schema_version text NOT NULL DEFAULT 'v1',
        ADD COLUMN cost_source public.cost_source NOT NULL DEFAULT 'server_estimated',
        ADD COLUMN principal_resolution public.principal_resolution NOT NULL DEFAULT 'native',
        ADD COLUMN aggregation_level public.aggregation_level NOT NULL DEFAULT 'raw',
        ADD COLUMN prompt_id text;
    SQL
  end

  def down
    execute <<-SQL
      ALTER TABLE timeseries.tool_events
        DROP COLUMN prompt_id,
        DROP COLUMN aggregation_level,
        DROP COLUMN principal_resolution,
        DROP COLUMN cost_source,
        DROP COLUMN schema_version,
        DROP COLUMN ingest_channel;

      DROP TYPE public.aggregation_level;
      DROP TYPE public.principal_resolution;
      DROP TYPE public.cost_source;
      DROP TYPE public.ingest_channel;
    SQL
  end
end
