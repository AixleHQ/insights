# frozen_string_literal: true

module ToolEvents
  # Bulk idempotent upsert for connector-sourced tool_events.
  #
  # Replaces the per-row ConnectorUpsert loop for bulk syncs (Linear issues,
  # GitLab MRs, Bitbucket pipelines, etc.). Reduces N×5 sequential DB round-trips
  # to 3 statements regardless of batch size:
  #
  #   1. SELECT existing dedup rows for the batch.
  #   2. INSERT tool_events for new records only (ignore already-seen keys).
  #   3. INSERT/UPDATE connector_event_dedup to record new key→event_id mappings.
  #      Existing rows are updated with the latest mutable attributes directly.
  #
  # Race-condition safety:
  #   Two concurrent bulk syncs for the same connector may overlap. The UNIQUE
  #   constraint on connector_event_dedup handles the conflict: whichever job wins
  #   the INSERT owns the row; the loser's subsequent SELECT picks up the winner's
  #   event_id and skips re-insertion.
  #
  # Usage:
  #   ToolEvents::BatchConnectorUpsert.call(
  #     unique_key:      "issue_snapshot_id",
  #     records: [
  #       { unique_value: "LIN-123", organization_id: ..., tool_name: "linear", ... },
  #       ...
  #     ]
  #   )
  #
  # Options:
  #   dedup_tool_name:           namespace used for every connector_event_dedup read
  #                              and write instead of the record's tool_name. Lets a
  #                              source whose rows can change tool_name (Aixle Flow)
  #                              keep one dedup identity. Default: the record's tool_name.
  #   refresh_canonical_columns: keep each record's own cost_source and refresh
  #                              cost_source / principal_resolution on re-sends.
  #                              Default false: existing callers are unchanged.
  class BatchConnectorUpsert
    IMMUTABLE_LOOKUP_FIELDS = %i[organization_id repository_id tool_name event_type].freeze
    REFRESHABLE_CANONICAL_KEYS = %i[cost_source principal_resolution].freeze

    def self.call(unique_key:, records:, ingest_channel:, user_resolution: "native",
                  dedup_tool_name: nil, refresh_canonical_columns: false)
      new(unique_key:, records:, ingest_channel:, user_resolution:,
          dedup_tool_name:, refresh_canonical_columns:).call
    end

    def initialize(unique_key:, records:, ingest_channel:, user_resolution: "native",
                   dedup_tool_name: nil, refresh_canonical_columns: false)
      @unique_key = unique_key.to_s
      @dedup_tool_name = dedup_tool_name&.to_s
      @refresh_canonical_columns = refresh_canonical_columns
      @records    = records.map do |r|
        record = r.deep_symbolize_keys
        stamped = CanonicalColumns.stamp(record, ingest_channel:, user_resolution:)
        stamped[:cost_source] = record[:cost_source] if refresh_canonical_columns && record[:cost_source].present?
        stamped
      end
    end

    def call # rubocop:disable Metrics/MethodLength
      return {} if @records.empty?

      # --- Step 1: find already-deduped keys in one query ---
      sample      = @records.first
      org_id      = sample[:organization_id]
      tool_name   = sample[:tool_name].to_s
      dedup_name  = @dedup_tool_name || tool_name
      event_types = @records.map { |r| r[:event_type].to_s }.uniq
      unique_vals = @records.map { |r| r[:unique_value].to_s }

      existing_map = ConnectorEventDedup
        .where(
          organization_id: org_id,
          tool_name:        dedup_name,
          event_type:       event_types,
          unique_key:       @unique_key,
          unique_value:     unique_vals
        )
        .pluck(:event_type, :unique_value, :tool_event_id)
        .each_with_object({}) { |(type, val, id), h| h[[ type, val ]] = id }

      new_records      = @records.reject { |r| existing_map.key?(dedup_key(r)) }
      existing_records = @records.select { |r| existing_map.key?(dedup_key(r)) }

      now = Time.current
      new_event_ids = {}

      # --- Step 2: bulk-insert new ToolEvents ---
      unless new_records.empty?
        event_rows = new_records.map do |r|
          r.except(:unique_value)
           .merge(id: SecureRandom.uuid, created_at: now)
        end

        bulk_insert_tool_events(event_rows)

        # The ids were generated above, so no re-query: reading them back by
        # metadata ->> unique_key scanned every row of the batch's tool and time
        # window (no index on the key), and on compressed chunks decompressed them.
        new_event_ids = new_records.zip(event_rows).to_h { |r, row| [ r[:unique_value].to_s, row[:id] ] }

        dedup_rows = new_records.zip(event_rows).map do |r, row|
          {
            organization_id: org_id,
            tool_name:        dedup_name,
            event_type:       r[:event_type].to_s,
            unique_key:       @unique_key,
            unique_value:     r[:unique_value].to_s,
            tool_event_id:    row[:id],
            updated_at:       now
          }
        end

        bulk_upsert_dedup_rows(dedup_rows)
      end

      # --- Step 3: update mutable fields on existing ToolEvents ---
      events_by_id = existing_events(existing_records.filter_map { |r| existing_map[dedup_key(r)] }.uniq, existing_records)
      existing_records.each do |r|
        event_id = existing_map[dedup_key(r)]
        next unless event_id

        events_by_id[event_id]&.update!(r.except(*IMMUTABLE_LOOKUP_FIELDS, *skipped_canonical_keys, :unique_value))
      end

      existing_map.transform_keys { |(_type, val)| val }.merge(new_event_ids)
    end

    private

    # tool_events' primary key is (id, occurred_at): a lookup by id alone probes every
    # hypertable chunk and decompresses the compressed ones. Look within the batch's
    # time window first; only ids not found there (a re-send whose occurred_at moved)
    # fall back to the unbounded lookup.
    def existing_events(ids, records)
      return {} if ids.empty?

      bounds = occurred_at_bounds(records)
      found = bounds.empty? ? [] : ToolEvent.where(id: ids).where(bounds).to_a
      missing = ids - found.map(&:id)
      found += ToolEvent.where(id: missing).to_a if missing.any?
      found.index_by(&:id)
    end

    # Canonical columns left untouched when an existing event is updated.
    def skipped_canonical_keys
      @refresh_canonical_columns ? CanonicalColumns::KEYS - REFRESHABLE_CANONICAL_KEYS : CanonicalColumns::KEYS
    end

    # Time window of the batch, so an id lookup only touches the hypertable
    # chunks the batch can live in. Empty (no restriction) when any record has no
    # usable occurred_at, which keeps existing callers' behaviour.
    def occurred_at_bounds(records)
      times = records.map { |r| r[:occurred_at] }
      return {} unless times.all? { |t| t.is_a?(Time) }

      { occurred_at: times.min..times.max }
    end

    def dedup_key(record)
      [ record[:event_type].to_s, record[:unique_value].to_s ]
    end

    # Rails upsert_all includes every column in the INSERT list, which causes
    # `id = NULL` for bigserial columns not present in the hash (Rails 8.1 bug).
    # Use raw SQL so that `id` is omitted entirely and the sequence fires naturally.
    def bulk_upsert_dedup_rows(rows)
      return if rows.empty?

      conn          = ConnectorEventDedup.connection
      table         = ConnectorEventDedup.quoted_table_name
      conflict_cols = %w[organization_id tool_name event_type unique_key unique_value]
                        .map { |c| conn.quote_column_name(c) }.join(", ")
      col_names     = rows.first.keys.map { |k| conn.quote_column_name(k) }.join(", ")

      values_sql = rows.map do |row|
        vals = row.values.map { |v| v.nil? ? "NULL" : conn.quote(v) }
        "(#{vals.join(', ')})"
      end.join(", ")

      sql_template = "INSERT INTO %s (%s) VALUES %s ON CONFLICT (%s) DO UPDATE SET tool_event_id = EXCLUDED.tool_event_id, updated_at = EXCLUDED.updated_at"
      sql = format(sql_template, table, col_names, values_sql, conflict_cols)

      conn.execute(sql)
    end

    # Rails insert_all/insert_all! cannot be used on TimescaleDB hypertables
    # because schema_cache.primary_keys returns [] for hypertables (no standard PK
    # constraint), causing find_unique_index_for to raise ArgumentError. Use raw
    # SQL instead — we pre-filtered duplicates in Step 1 so no ON CONFLICT needed.
    def bulk_insert_tool_events(rows)
      return if rows.empty?

      conn      = ToolEvent.connection
      col_names = rows.first.keys.map { |k| conn.quote_column_name(k) }.join(", ")
      col_types = ToolEvent.columns_hash

      values_sql = rows.map do |row|
        vals = row.values.map.with_index do |val, i|
          key  = row.keys[i].to_s
          type = col_types[key]
          if val.nil?
            "NULL"
          elsif type&.type == :jsonb || type&.type == :json || val.is_a?(Hash) || val.is_a?(Array)
            conn.quote(val.to_json)
          else
            conn.quote(val)
          end
        end
        "(#{vals.join(', ')})"
      end.join(", ")

      conn.execute(
        "INSERT INTO #{ToolEvent.quoted_table_name} (#{col_names}) VALUES #{values_sql}"
      )
    end
  end
end
