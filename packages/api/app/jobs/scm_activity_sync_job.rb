# frozen_string_literal: true

# Twice-daily fan-out that triggers a full connector sync for every active source-control
# connector (AIX-781). A full sync fans out to the per-repo activity jobs that persist pull
# requests (event_type='review') and commit line stats (additions/deletions) — the data the
# Engineering Output dashboard counts. Source-control connectors were originally webhook-only,
# but the app never auto-registers provider webhooks, so without this schedule a connector that
# was synced once (on create) never refreshes and its PR/line series stay empty.
class ScmActivitySyncJob < ApplicationJob
  queue_as :connectors

  SCM_CONNECTOR_TYPES = %w[github gitlab bitbucket].freeze

  # Load connector ids inside a with_connection block so the pooled DB connection is returned
  # before we enqueue. Holding a connection open across the fan-out (as find_each does) worsens
  # checkout contention on the tight repo_activity path (capsule concurrency 3, pool defaults to
  # 5); enqueuing to Redis needs no DB connection (AIX-781).
  def perform
    connectors = ActiveRecord::Base.connection_pool.with_connection do
      OrganizationConnector.active.where(connector_type: SCM_CONNECTOR_TYPES).to_a
    end

    connectors.each { |connector| ConnectorSyncService.enqueue(connector) }
  end
end
