# frozen_string_literal: true

module ToolEvents
  class CanonicalBackfill
    VALID_METADATA_CHANNELS = %w[package mcp otlp provider_sync webhook cloudwatch].freeze
    WEBHOOK_TOOLS = %w[github gitlab bitbucket jira linear].freeze
    PROVIDER_API_TOOLS = %w[anthropic_api openai_api gemini_api openrouter_api].freeze
    PACKAGE_TOOLS = %w[claude_code cursor].freeze
    PACKAGE_TRANSCRIPT_SOURCES = %w[claude_jsonl agent_transcript].freeze
    PACKAGE_COST_MODELS = %w[token_count derivative estimated_line_count estimated_transcript_text cursor_hook].freeze

    CHANNEL_SQL = <<~SQL.squish.freeze
      (CASE
        WHEN metadata->>'ingest_channel' IN (#{VALID_METADATA_CHANNELS.map { |c| "'#{c}'" }.join(', ')})
          THEN metadata->>'ingest_channel'
        WHEN tool_name::text IN (#{WEBHOOK_TOOLS.map { |t| "'#{t}'" }.join(', ')}) THEN 'webhook'
        WHEN tool_name::text = 'bedrock_api' AND metadata ? 'request_id' THEN 'cloudwatch'
        WHEN tool_name::text IN (#{PROVIDER_API_TOOLS.map { |t| "'#{t}'" }.join(', ')})
          AND metadata->>'reconciled' = 'true' THEN 'provider_sync'
        WHEN tool_name::text IN (#{PACKAGE_TOOLS.map { |t| "'#{t}'" }.join(', ')})
          AND (metadata->>'transcript_source' IN (#{PACKAGE_TRANSCRIPT_SOURCES.map { |t| "'#{t}'" }.join(', ')})
            OR metadata->>'cost_model' IN (#{PACKAGE_COST_MODELS.map { |t| "'#{t}'" }.join(', ')})) THEN 'package'
        ELSE 'other'
      END)::public.ingest_channel
    SQL

    PROMPT_ID_SQL = <<~SQL.squish.freeze
      COALESCE(
        NULLIF(BTRIM(metadata->>'prompt_id'), ''),
        NULLIF(BTRIM(metadata->>'aixle.prompt.id'), ''),
        NULLIF(BTRIM(metadata->>'prompt.id'), '')
      )
    SQL

    # cost_source / principal_resolution are best-effort for v1: never infers 'inferred' or unstamped client costs (AIX-719).
    COST_SOURCE_SQL = <<~SQL.squish.freeze
      (CASE WHEN metadata->>'cost_source' = 'client' THEN 'client' ELSE 'server_estimated' END)::public.cost_source
    SQL

    PRINCIPAL_SQL = <<~SQL.squish.freeze
      (CASE WHEN user_id IS NULL THEN 'unresolved' ELSE 'native' END)::public.principal_resolution
    SQL

    # aggregation_level is not backfilled: legacy rows stay 'raw' by design; readers must gate on schema_version = 'v2'.
    TARGETS = {
      ingest_channel: CHANNEL_SQL,
      prompt_id: PROMPT_ID_SQL,
      cost_source: COST_SOURCE_SQL,
      principal_resolution: PRINCIPAL_SQL
    }.freeze

    LEGACY_DEFAULTS = {
      ingest_channel: "'other'::public.ingest_channel",
      prompt_id: "NULL",
      cost_source: "'server_estimated'::public.cost_source",
      principal_resolution: "'native'::public.principal_resolution"
    }.freeze

    TABLE = "timeseries.tool_events"

    LEGACY_DEFAULT_GUARDS = {
      ingest_channel: "ingest_channel = 'other'",
      prompt_id: "prompt_id IS NULL",
      cost_source: "cost_source = 'server_estimated'",
      principal_resolution: "principal_resolution = 'native'"
    }.freeze

    def self.guarded_differs_sql
      TARGETS.map { |column, sql| "(#{LEGACY_DEFAULT_GUARDS.fetch(column)} AND #{column} IS DISTINCT FROM #{sql})" }.join(" OR ")
    end

    def self.forward_template
      sets = TARGETS.map { |column, sql| "#{column} = CASE WHEN #{LEGACY_DEFAULT_GUARDS.fetch(column)} THEN #{sql} ELSE #{column} END" }.join(", ")
      "UPDATE %<relation>s SET #{sets} WHERE schema_version = 'v1' AND (#{guarded_differs_sql})".freeze
    end

    def self.backward_template
      sets = LEGACY_DEFAULTS.map { |column, sql| "#{column} = #{sql}" }.join(", ")
      differs = LEGACY_DEFAULTS.map { |column, sql| "#{column} IS DISTINCT FROM #{sql}" }.join(" OR ")
      "UPDATE %<relation>s SET #{sets} WHERE schema_version = 'v1' AND (#{differs})".freeze
    end

    PENDING_SQL = "SELECT 1 FROM #{TABLE} WHERE schema_version = 'v1' AND (#{guarded_differs_sql}) LIMIT 1".freeze
    FORWARD_UPDATE = forward_template
    BACKWARD_UPDATE = backward_template

    DRY_RUN_SQL = TARGETS.to_h do |column, sql|
      grouped = column == :prompt_id ? "((#{sql}) IS NOT NULL)" : sql
      [ column, <<~SQL.squish.freeze ]
        SELECT #{grouped}::text AS target, COUNT(*) FROM #{TABLE}
        WHERE schema_version = 'v1' AND #{LEGACY_DEFAULT_GUARDS.fetch(column)} AND #{column} IS DISTINCT FROM #{sql}
        GROUP BY 1 ORDER BY 2 DESC
      SQL
    end.freeze

    Result = Struct.new(:updated, :chunks, :dry_run_counts, keyword_init: true)

    def self.call(dry_run: false, throttle: 0, logger: Rails.logger)
      new(throttle:, logger:).forward(dry_run:)
    end

    def self.revert(throttle: 0, logger: Rails.logger)
      new(throttle:, logger:).backward
    end

    def self.pending?
      new.pending?
    end

    def initialize(throttle: 0, logger: Rails.logger)
      @throttle = throttle
      @logger = logger
    end

    def forward(dry_run: false)
      return dry_run_report if dry_run

      run { |relation| update(relation, FORWARD_UPDATE) }
    end

    def backward
      run { |relation| update(relation, BACKWARD_UPDATE) }
    end

    def pending?
      connection.select_value(PENDING_SQL).present?
    end

    private

    attr_reader :logger, :throttle

    def connection
      ToolEvent.connection
    end

    def update(relation, template)
      connection.exec_update(format(template, relation: connection.quote_table_name(relation)))
    end

    def run
      updated = 0
      list = chunks
      with_compression_paused do
        if list.nil?
          updated = yield(TABLE)
        else
          list.each do |chunk|
            updated += process_chunk(chunk) { |relation| yield(relation) }
            sleep(throttle) if throttle.positive?
          end
        end
      end
      logger.info("[ToolEvents::CanonicalBackfill] updated=#{updated} chunks=#{list&.size || 'n/a'}")
      Result.new(updated: updated, chunks: list&.size)
    end

    def process_chunk(chunk)
      relation = "#{chunk['chunk_schema']}.#{chunk['chunk_name']}"
      compressed = ActiveModel::Type::Boolean.new.cast(chunk["is_compressed"])

      execute_with_relation("SELECT decompress_chunk(?::regclass, if_compressed => true)", relation) if compressed
      count = yield(relation)
      execute_with_relation("SELECT compress_chunk(?::regclass)", relation) if compressed
      count
    end

    def execute_with_relation(sql, relation)
      connection.execute(ToolEvent.sanitize_sql_array([ sql, relation ]))
    end

    def chunks
      return nil unless hypertable?

      connection.select_all(<<~SQL).to_a
        SELECT chunk_schema, chunk_name, is_compressed
        FROM timescaledb_information.chunks
        WHERE hypertable_schema = 'timeseries' AND hypertable_name = 'tool_events'
        ORDER BY range_start
      SQL
    end

    def hypertable?
      connection.select_value(<<~SQL).present?
        SELECT 1 FROM timescaledb_information.hypertables
        WHERE hypertable_schema = 'timeseries' AND hypertable_name = 'tool_events' LIMIT 1
      SQL
    end

    def with_compression_paused
      job_id = hypertable? ? compression_job_id : nil
      connection.execute("SELECT alter_job(#{job_id.to_i}, scheduled => false)") if job_id
      yield
    ensure
      connection.execute("SELECT alter_job(#{job_id.to_i}, scheduled => true)") if job_id
    end

    def compression_job_id
      connection.select_value(<<~SQL)
        SELECT job_id FROM timescaledb_information.jobs
        WHERE hypertable_schema = 'timeseries' AND hypertable_name = 'tool_events'
          AND proc_name = 'policy_compression' LIMIT 1
      SQL
    end

    def dry_run_report
      counts = DRY_RUN_SQL.transform_values do |sql|
        connection.select_rows(sql).to_h { |target, count| [ target, count.to_i ] }
      end
      Result.new(updated: 0, dry_run_counts: counts)
    end
  end
end
