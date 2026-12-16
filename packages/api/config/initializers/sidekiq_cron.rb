# frozen_string_literal: true

Sidekiq.configure_server do |config|
  config.on(:startup) do
    Sidekiq::Cron::Job.load_from_hash({
      "ai_usage_sync" => {
        "class" => "AiUsageSyncJob",
        "cron" => "0 */4 * * *",
        "queue" => "ai",
        "description" => "Sync AI tool usage from provider APIs (OpenRouter, Anthropic, OpenAI) every 4 hours. Gemini: connector heartbeat only — usage captured per request via AI Gateway."
      },
      "post_sync_classification" => {
        "class" => "PostSyncClassificationJob",
        "cron" => "30 */4 * * *",
        "queue" => "ai",
        "description" => "Backfill audit_logs for events without risk classification (runs 30 min after provider sync)"
      },
      "attribution" => {
        "class" => "AttributionJob",
        "cron" => "15 * * * *",
        "queue" => "ai",
        "description" => "Resolve tool_events.user_id from metadata[\"email\"] (or Aixle Flow's user_email) and project_id from metadata[\"project_name\"] (AIX-789) via Ai::CorrelationService, across all tool sources, for events from the last 7 days. Previously never scheduled (AIX-621) — confirmed live to block user_id for every bedrock_api event, in turn blocking BedrockAttributionJob and BedrockDedupJob's fuzzy fallback."
      },
      "scm_identity_learning" => {
        "class" => "ScmIdentityLearningJob",
        "cron" => "15 4 * * *",
        "queue" => "ai",
        "description" => "Learn GitHub logins from commits already attributed by email and re-attribute noreply (web-UI merge) commits for every organization with a GitHub connector (AIX-830)."
      },
      "billing_attribution" => {
        "class" => "AttributionJob",
        "cron" => "45 3 * * *",
        "queue" => "ai",
        "args" => [ nil, { "lookback_days" => 90, "ingest_channel" => "provider_sync" } ],
        "description" => "Daily re-check of unattributed billing (provider_sync) events over 90 days — the hourly attribution run only looks back 7 days, but billing syncs backfill up to 90 and a key owner may join the org later (AIX-830)."
      },
      "github_copilot_daily" => {
        "class" => "GithubCopilotDailyJob",
        "cron" => "0 6 * * *",
        "queue" => "connectors",
        "description" => "Fan out daily GitHub Copilot usage sync for all active connectors"
      },
      "cursor_daily" => {
        "class" => "CursorDailyJob",
        "cron" => "0 6 * * *",
        "queue" => "connectors",
        "description" => "Fan out daily Cursor Teams billing sync (seat count + overage) for all active connectors"
      },
      "bedrock_cloudwatch_sync" => {
        "class" => "BedrockCloudwatchDailyJob",
        "cron" => "0 * * * *",
        "queue" => "connectors",
        "description" => "Fan out hourly Bedrock CloudWatch model-invocation-log sync for all active connectors"
      },
      "scm_activity_sync" => {
        "class" => "ScmActivitySyncJob",
        "cron" => "0 5,17 * * *",
        "queue" => "connectors",
        "description" => "Fan out a full connector sync twice daily for all active source-control connectors (github/gitlab/bitbucket), persisting pull requests (event_type='review') and commit line stats for the Engineering Output series (AIX-781)"
      },
      "scm_line_stats_backfill" => {
        "class" => "ScmLineStatsBackfillAllJob",
        "cron" => "30 5,17 * * *",
        "queue" => "repo_activity",
        "description" => "Fan out ScmLineStatsBackfillJob twice daily (30 min after the SCM activity sync) to fill additions/deletions onto commits missing line stats or marked lines_partial (AIX-781)"
      },
      "bedrock_attribution" => {
        "class" => "BedrockAttributionJob",
        "cron" => "30 * * * *",
        "queue" => "ai",
        "description" => "Resolve Bedrock subproduct + project_id (git-time correlation) for bedrock_api events with a resolved user_id"
      },
      "bedrock_dedup" => {
        "class" => "BedrockDedupJob",
        "cron" => "45 * * * *",
        "queue" => "ai",
        "description" => "Merge bedrock_api tool_events with their matching package-ingested claude_code counterpart (deterministic message-id join, fuzzy fallback) so a session is never double-counted"
      },
      "package_otlp_dedup" => {
        "class" => "PackageOtlpDedupJob",
        "cron" => "15 * * * *",
        "queue" => "ai",
        "description" => "Merge OTLP-ingested claude_code tool_events with their matching package-ingested counterpart (deterministic request-id join, fuzzy fallback) so a dual-channel user is never double-counted (AIX-742/AIX-724)"
      },
      "update_timescale_retention" => {
        "class" => "UpdateTimescaleRetentionJob",
        "cron" => "0 1 * * *",
        "queue" => "maintenance",
        "description" => "Daily sync of TimescaleDB retention policy ceiling from MAX_RETENTION_DAYS env var"
      },
      "data_retention_purge" => {
        "class" => "DataRetentionPurgeJob",
        "cron" => "0 2 * * *",
        "queue" => "maintenance",
        "description" => "Daily purge of expired tool_events per org/project retention policies"
      },
      "scheduled_export" => {
        "class" => "ScheduledExportJob",
        "cron" => "0 * * * *",
        "queue" => "default",
        "description" => "Deliver scheduled report exports to recipients"
      },
      "billing_projection" => {
        "class" => "BillingProjectionJob",
        "cron" => "45 6 * * *",
        "queue" => "default",
        "description" => "Project billing_line_items (usage/seat) for all orgs (runs after the 06:00 connector syncs)"
      },
      "billing_health_sweep" => {
        "class" => "BillingHealthSweepJob",
        "cron" => "0 7 * * *",
        "queue" => "default",
        "description" => "Sweep billing health checks into persisted billing_anomalies for all orgs (runs after the billing projection)"
      },
      "connector_stuck_sync_reaper" => {
        "class" => "ConnectorStuckSyncReaperJob",
        "cron" => "*/15 * * * *",
        "queue" => "maintenance",
        "description" => "Reclaim connectors wedged in `testing` past STUCK_TESTING_AFTER (manual sync/test whose job skipped or died) by flipping them to `error` so the UI stops showing a permanent Syncing state (AIX-793)"
      }
    })
  end
end
