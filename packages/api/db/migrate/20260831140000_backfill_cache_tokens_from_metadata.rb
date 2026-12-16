# frozen_string_literal: true

class BackfillCacheTokensFromMetadata < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  WHERE_CLAUSE = <<~SQL.freeze
    (cache_read_tokens = 0 AND metadata->>'cache_read_tokens' ~ '^\\d+$')
    OR (cache_write_tokens = 0 AND metadata->>'cache_write_tokens' ~ '^\\d+$')
  SQL

  DOWN_WHERE_CLAUSE = <<~SQL.freeze
    (cache_read_tokens != 0 AND metadata->>'cache_read_tokens' ~ '^\\d+$')
    OR (cache_write_tokens != 0 AND metadata->>'cache_write_tokens' ~ '^\\d+$')
  SQL

  def up
    with_compression_paused do
      each_chunk do |chunk|
        process_chunk(chunk, set_clause: up_set_clause, where_clause: WHERE_CLAUSE)
      end
    end
  end

  def down
    with_compression_paused do
      each_chunk do |chunk|
        process_chunk(chunk, set_clause: down_set_clause, where_clause: DOWN_WHERE_CLAUSE)
      end
    end
  end

  private

  def up_set_clause
    <<~SQL
      cache_read_tokens = CASE
        WHEN cache_read_tokens = 0 AND metadata->>'cache_read_tokens' ~ '^\\d+$'
          THEN (metadata->>'cache_read_tokens')::integer
        ELSE cache_read_tokens
      END,
      cache_write_tokens = CASE
        WHEN cache_write_tokens = 0 AND metadata->>'cache_write_tokens' ~ '^\\d+$'
          THEN (metadata->>'cache_write_tokens')::integer
        ELSE cache_write_tokens
      END
    SQL
  end

  def down_set_clause
    <<~SQL
      cache_read_tokens = CASE
        WHEN metadata->>'cache_read_tokens' ~ '^\\d+$' THEN 0
        ELSE cache_read_tokens
      END,
      cache_write_tokens = CASE
        WHEN metadata->>'cache_write_tokens' ~ '^\\d+$' THEN 0
        ELSE cache_write_tokens
      END
    SQL
  end

  def process_chunk(chunk, set_clause:, where_clause:)
    qualified_name = "#{chunk['chunk_schema']}.#{chunk['chunk_name']}"
    was_compressed = ActiveModel::Type::Boolean.new.cast(chunk["is_compressed"])

    execute("SELECT decompress_chunk('#{qualified_name}', if_compressed => true)") if was_compressed

    execute(<<~SQL)
      UPDATE #{qualified_name}
      SET #{set_clause}
      WHERE #{where_clause}
    SQL

    execute("SELECT compress_chunk('#{qualified_name}')") if was_compressed
  end

  def each_chunk
    chunks = select_all(<<~SQL)
      SELECT chunk_schema, chunk_name, is_compressed
      FROM timescaledb_information.chunks
      WHERE hypertable_schema = 'timeseries' AND hypertable_name = 'tool_events'
      ORDER BY range_start
    SQL
    chunks.each { |chunk| yield chunk }
  end

  def with_compression_paused
    job_id = compression_job_id
    execute("SELECT alter_job(#{job_id}, scheduled => false)") if job_id

    yield
  ensure
    execute("SELECT alter_job(#{job_id}, scheduled => true)") if job_id
  end

  def compression_job_id
    select_value(<<~SQL)
      SELECT job_id FROM timescaledb_information.jobs
      WHERE hypertable_schema = 'timeseries' AND hypertable_name = 'tool_events'
        AND proc_name = 'policy_compression'
      LIMIT 1
    SQL
  rescue ActiveRecord::StatementInvalid
    nil
  end

  def execute(sql)
    ActiveRecord::Base.connection.execute(sql)
  end

  def select_all(sql)
    ActiveRecord::Base.connection.select_all(sql)
  end

  def select_value(sql)
    ActiveRecord::Base.connection.select_value(sql)
  end
end
