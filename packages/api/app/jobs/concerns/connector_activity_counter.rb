# frozen_string_literal: true

# Shared completion counter for per-repo activity jobs (GitHub, GitLab, Bitbucket).
# Each child job decrements organization_connectors.pending_activity_jobs once,
# on success or when ActiveJob retries are exhausted. The last child calls
# mark_synced!, or mark_error! if any child in the run failed.
module ConnectorActivityCounter
  extend ActiveSupport::Concern

  # Matches Sidekiq's default retry count. Attempts includes the first run.
  ACTIVITY_ATTEMPTS = 25
  LAST_ERROR_LIMIT = 255

  def self.sync_run_token(time)
    time&.utc&.iso8601(6)
  end

  included do
    # Re-raise on intermediate failures so a flaky provider error is retried.
    # The block runs only when attempts are exhausted, and it does not re-raise,
    # so Sidekiq does not start a second retry cycle that would decrement again.
    retry_on StandardError, wait: :polynomially_longer, attempts: ACTIVITY_ATTEMPTS do |job, error|
      job.settle_exhausted_activity_job!(error)
    end
  end

  # Called from the retry_on block. Settles this child exactly once.
  def settle_exhausted_activity_job!(error)
    connector_id, repository_id, sync_run_id = arguments
    connector = OrganizationConnector.find_by(id: connector_id)
    Rails.logger.error("[#{self.class.name}] Exhausted retries for repo #{repository_id}: #{error.message}")
    return unless connector

    decrement_and_maybe_mark_synced!(connector, sync_run_id: sync_run_id, failure: error.message)
  end

  def finish_activity_job!(connector)
    decrement_and_maybe_mark_synced!(connector, sync_run_id: @activity_sync_run_id)
  end

  # Atomically decrements pending_activity_jobs. Uses a row lock so concurrent
  # workers don't race. Jobs whose sync_run_id no longer matches
  # activity_sync_started_at belong to a run that a newer sync replaced.
  def decrement_and_maybe_mark_synced!(connector, sync_run_id: nil, failure: nil)
    connector.with_lock do
      connector.reload
      next unless current_activity_run?(connector, sync_run_id)

      # Remember the failure until the run finishes. mark_synced! on a later
      # sibling would otherwise clear it and report a partial sync as healthy.
      if failure.present?
        connector.update_column(:last_error, failure.to_s.truncate(LAST_ERROR_LIMIT))
      end

      remaining = connector.pending_activity_jobs.to_i - 1
      remaining = 0 if remaining.negative?
      connector.update_column(:pending_activity_jobs, remaining)
      next unless remaining.zero?

      if connector.last_error.present?
        connector.mark_error!(connector.last_error, sync_started_at: connector.activity_sync_started_at)
      else
        connector.mark_synced!(sync_started_at: connector.activity_sync_started_at)
      end
    end
  rescue StandardError => e
    Rails.logger.error("[#{self.class.name}] Counter decrement failed: #{e.message}")
    Rollbar.error(e, component: "connector_activity_counter", connector_id: connector&.id)
    raise
  end

  private

  def current_activity_run?(connector, sync_run_id)
    return true if sync_run_id.blank?

    ConnectorActivityCounter.sync_run_token(connector.activity_sync_started_at) == sync_run_id
  end
end
