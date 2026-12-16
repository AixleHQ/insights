# frozen_string_literal: true

# Capsule-owned queue — not listed in config/sidekiq.yml default :queues.
# Concurrency capped at 3 so per-repo fan-out cannot starve :connectors or
# self-inflicted provider rate limits (AIX-423).
#
# These 3 threads sit on top of production's Sidekiq concurrency of 10.
#
# tool_event_exports is a second capsule: an events CSV export holds up to ~25k rows in
# memory (+~75 MB, ~12 s), so exports are limited to TOOL_EVENT_EXPORT_CONCURRENCY
# (default 2) at a time per Sidekiq process (AIX-847). Lower it to 1 on small hosts.
#
# 10 + 3 + 2 = 15 threads by default: the Sidekiq task needs
# RAILS_MAX_THREADS >= 13 + TOOL_EVENT_EXPORT_CONCURRENCY so the DB pool can cover all of them.
Sidekiq.configure_server do |config|
  config.capsule("repo_activity") do |cap|
    cap.concurrency = 3
    cap.queues = %w[repo_activity]
  end

  config.capsule("tool_event_exports") do |cap|
    cap.concurrency = [ (ENV["TOOL_EVENT_EXPORT_CONCURRENCY"].presence || 2).to_i, 1 ].max
    cap.queues = %w[tool_event_exports]
  end
end
