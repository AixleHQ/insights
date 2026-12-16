# frozen_string_literal: true

# Shared fan-out logic for connector sync jobs (GitHub, GitLab, Bitbucket).
# Enqueues one per-repo activity job onto the capped :repo_activity queue instead
# of syncing every repo inline, so a large connector can't starve the :connectors
# queue or trip provider rate limits.
#
# Including jobs must define #activity_job_class. They may override
# #fanout_repository_scope to narrow which repositories fan out.
module ConnectorActivityFanout
  extend ActiveSupport::Concern

  # Sets the pending counter and enqueues one child job per repository.
  # pending_activity_jobs and activity_sync_started_at are written together
  # under a row lock. Children receive that timestamp and ignore themselves
  # if a later sync (cron overlapping a manual run, or the next tick) has
  # replaced it. Returns true when child jobs were enqueued (mark_synced! is
  # deferred to the last child), false when there was nothing to fan out.
  def enqueue_activity_jobs(connector)
    repo_ids = fanout_repository_scope(connector).pluck(:id)
    return false if repo_ids.empty?

    token = nil
    connector.with_lock do
      connector.reload
      if connector.pending_activity_jobs.to_i > 0
        Rails.logger.warn(
          "[#{self.class.name}] Overwriting in-progress activity run for connector #{connector.id} " \
          "(#{connector.pending_activity_jobs} jobs still pending). Old children will be invalidated via token mismatch."
        )
      end
      connector.update_columns(
        pending_activity_jobs: repo_ids.size,
        activity_sync_started_at: Time.current,
        last_error: nil
      )
      connector.reload
      token = ConnectorActivityCounter.sync_run_token(connector.activity_sync_started_at)
    end

    Rails.logger.info("[#{self.class.name}] Fan-out: enqueuing #{repo_ids.size} activity jobs for connector #{connector.id}")

    repo_ids.each do |repo_id|
      activity_job_class.perform_later(connector.id, repo_id, token)
    end

    true
  end

  private

  # The per-repo activity job class to enqueue. Override in the including job.
  def activity_job_class
    raise NotImplementedError, "#{self.class} must implement #activity_job_class"
  end

  # Repositories to fan out. Defaults to all connector repositories; override to
  # narrow (e.g. GitHub only backfills repositories linked to a project).
  def fanout_repository_scope(connector)
    connector.repositories
  end
end
