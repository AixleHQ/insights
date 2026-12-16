# frozen_string_literal: true

namespace :dedup do
  desc "Remove exact-duplicate provider_sync events left by connector disconnect/reconnect (AIX-842)"
  task provider_sync_events: :environment do
    dry_run = ENV.fetch("DRY_RUN", "true") == "true"
    tools   = ToolEvent::TOOL_NAMES.grep(/_api\z/)

    # Duplicates = every attributed field matches (tool, model, tokens, cost, occurred_at,
    # attribution). Keep the oldest, drop the reconnect re-inserts. Rows sharing a usage grain
    # but differing in attribution or cost are not duplicates.
    fingerprint = %i[
      organization_id tool_name event_type model tokens_in tokens_out tokens_total
      cache_read_tokens cache_write_tokens cost_usd occurred_at user_id project_id
      repository_id principal_resolution aggregation_level
    ]

    scope = ToolEvent.where(ingest_channel: "provider_sync", tool_name: tools)

    duplicate_ids = []
    scope.group(fingerprint).having("COUNT(*) > 1").count.each_key do |key|
      group_filter = fingerprint.zip(key).to_h
      ids = scope.where(group_filter).order(created_at: :asc).pluck(:id)
      duplicate_ids.concat(ids.drop(1)) # keep the earliest
    end

    puts "[dedup:provider_sync_events] #{duplicate_ids.size} duplicate provider_sync events found across #{tools.join(', ')}"
    puts "[dedup:provider_sync_events] DRY_RUN=true — no rows will be deleted (set DRY_RUN=false to apply)" if dry_run

    if duplicate_ids.any? && !dry_run
      deleted = ToolEvent.where(id: duplicate_ids).delete_all
      puts "[dedup:provider_sync_events] Deleted #{deleted} duplicate events"
    end

    puts "[dedup:provider_sync_events] Done."
  end
end
