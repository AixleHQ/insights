# frozen_string_literal: true

# Reclaims connectors wedged in `testing` (AIX-793): the sync job can skip or die before a
# terminal state, leaving the UI stuck on "Syncing". Flips anything past STUCK_TESTING_AFTER
# to `error`. retry: 0 — idempotent 15-min cron; a stuck connector is transient/self-healing,
# so a failed sweep must not re-report to Rollbar N times (per-row errors already swallowed).
class ConnectorStuckSyncReaperJob
  include Sidekiq::Job

  sidekiq_options queue: "maintenance", retry: 0

  def perform
    result = OrganizationConnector.reap_stuck_testing!
    Rails.logger.info(
      "[ConnectorStuckSyncReaperJob] Reclaimed #{result[:reaped]} connector(s) stuck in testing " \
      "(#{result[:failed]} skipped)"
    )
    result
  end
end
