# frozen_string_literal: true

namespace :db90 do
  desc <<~DESC
    Backfill the canonical event-contract columns on legacy (schema_version = 'v1') tool_events.

    Idempotent and resumable; v2 rows are never touched. See ToolEvents::CanonicalBackfill.

    Usage:
      rails db90:backfill_canonical_columns                  # live run
      rails db90:backfill_canonical_columns[dry_run]         # per-column counts, no writes
      THROTTLE=2 rails db90:backfill_canonical_columns       # sleep 2s between chunks
  DESC
  task :backfill_canonical_columns, [ :dry_run ] => :environment do |_t, args|
    dry_run = args[:dry_run].to_s.strip.downcase == "dry_run"
    result = ToolEvents::CanonicalBackfill.call(dry_run: dry_run, throttle: ENV.fetch("THROTTLE", 0).to_f)

    if dry_run
      puts "[db90:backfill_canonical_columns] DRY RUN, rows that would change (target value => rows):"
      result.dry_run_counts.each { |column, counts| puts "  #{column}: #{counts.inspect}" }
    else
      puts "[db90:backfill_canonical_columns] updated=#{result.updated} chunks=#{result.chunks.inspect}"
    end
  end
end
