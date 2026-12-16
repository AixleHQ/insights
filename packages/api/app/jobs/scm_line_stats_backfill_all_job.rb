# frozen_string_literal: true

# Twice-daily fan-out that enqueues ScmLineStatsBackfillJob once per org with an active
# source-control connector (AIX-781). The backfill fills additions/deletions onto commit
# events that were persisted before line-stat collection existed, or that were marked
# lines_partial when a sync exceeded its per-repo stats budget. Idempotent and bounded per run
# via max_repos, so budget-capped repos are picked up on subsequent runs.
class ScmLineStatsBackfillAllJob < ApplicationJob
  queue_as :repo_activity

  SCM_CONNECTOR_TYPES = ScmActivitySyncJob::SCM_CONNECTOR_TYPES

  # Per-org repository cap per run — keeps each run bounded against the shared per-repo API
  # stats budget; remaining gaps are filled on the next run.
  MAX_REPOS_PER_RUN = 50

  # Load org ids inside a with_connection block so the pooled DB connection is returned before
  # we enqueue. This job runs on the tight repo_activity path (capsule concurrency 3, pool
  # defaults to 5), 30 min after the activity-sync wave whose children may still be holding
  # connections; releasing ours before the enqueue loop avoids piling on the contention that
  # surfaced as ConnectionTimeoutError (AIX-781). Enqueuing to Redis needs no DB connection.
  def perform
    org_ids = ActiveRecord::Base.connection_pool.with_connection do
      OrganizationConnector.active
        .where(connector_type: SCM_CONNECTOR_TYPES)
        .distinct
        .pluck(:organization_id)
    end

    org_ids.each do |organization_id|
      ScmLineStatsBackfillJob.perform_later(organization_id, max_repos: MAX_REPOS_PER_RUN)
    end
  end
end
