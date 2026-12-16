# frozen_string_literal: true

class CursorSyncJob < ApplicationJob
  queue_as :connectors

  # 401/403 = dead API key: retrying can't fix it and only floods Rollbar. Mark
  # the connector in error (UI prompts reconnect), then discard (AIX-858).
  discard_on Oauth::ConnectorAuthError do |job, error|
    connector_id = job.arguments.first
    OrganizationConnector.find_by(id: connector_id)&.mark_error!(error.message)
    Rails.logger.warn("[CursorSyncJob] Discarding for connector #{connector_id}: #{error.message}")
  end

  def self.enqueue_all
    OrganizationConnector.active.by_type("cursor").find_each do |c|
      perform_later(c.id)
    end
  end

  def perform(connector_id)
    @sync_started_at = Time.current
    @connector = OrganizationConnector.find(connector_id)
    provider   = Oauth::CursorProvider.new(@connector)

    sync_billing(provider)
    @connector.mark_synced!(sync_started_at: @sync_started_at)
    BillingProjectionJob.enqueue_debounced(@connector.organization_id)

    Rails.logger.info("[CursorSyncJob] Completed for connector #{connector_id}")
  rescue ActiveRecord::RecordNotFound
    Rails.logger.error("[CursorSyncJob] Connector #{connector_id} not found")
  rescue StandardError => e
    Rails.logger.error("[CursorSyncJob] Failed for connector #{connector_id}: #{e.message}")
    @connector&.mark_error!(e.message, sync_started_at: @sync_started_at)
    raise
  end

  private

  def sync_billing(provider)
    seats = provider.fetch_seats
    spend = provider.fetch_spend

    # A 1-off mismatch here is expected if a member is added/removed between the two
    # API calls. /teams/members active count is the source of truth for seat_count;
    # totalMembers from /teams/spend is a cross-check only.
    if spend[:total_members] && seats[:seat_count] != spend[:total_members]
      Rails.logger.warn(
        "[CursorSyncJob] Seat count mismatch for connector #{@connector.id}: " \
        "/teams/members active=#{seats[:seat_count]}, " \
        "/teams/spend totalMembers=#{spend[:total_members]}. Using /teams/members count."
      )
    end

    @connector.update!(
      config: (@connector.config || {}).merge(
        "seat_count"            => seats[:seat_count],
        "overage_spend_cents"   => spend[:overage_spend_cents],
        "included_spend_cents"  => spend[:included_spend_cents],
        "overall_spend_cents"   => spend[:overall_spend_cents],
        "fast_premium_requests" => spend[:fast_premium_requests],
        "billing_cycle_start"   => spend[:billing_cycle_start]
      ).merge(daily_spend_patch(provider, spend[:billing_cycle_start]))
       .merge(closed_cycles_patch(provider, spend[:billing_cycle_start]))
    )
  end

  # Per-day vendor spend for the open cycle, used to date the /teams/spend lump (AIX-844).
  # A failure must not block the totals sync: the previous breakdown stays, and the projection
  # falls back to telemetry/even weights for days it doesn't cover.
  def daily_spend_patch(provider, billing_cycle_start)
    return {} if billing_cycle_start.blank?

    { "daily_spend_cents" => provider.fetch_daily_spend(from: Time.iso8601(billing_cycle_start)) }
  rescue StandardError => e
    Rails.logger.warn("[CursorSyncJob] Daily spend fetch failed for connector #{@connector.id}: #{e.message}")
    {}
  end

  # /teams/spend only returns the open cycle, so a fresh connector would never see the closed
  # ones (AIX-886). Fetched once — the key's presence marks the backfill done; after that each
  # rollover finalizes the cycle that just closed. A failure must not block the open-cycle sync,
  # so it leaves the key unset and the next sync retries.
  def closed_cycles_patch(provider, billing_cycle_start)
    return {} if billing_cycle_start.blank?
    return finalized_cycle_patch(provider, billing_cycle_start) if @connector.config&.key?("closed_cycles")

    { "closed_cycles" => provider.fetch_closed_cycles(current_cycle_start: billing_cycle_start) }
  rescue StandardError => e
    Rails.logger.warn("[CursorSyncJob] Closed-cycle backfill failed for connector #{@connector.id}: #{e.message}")
    {}
  end

  # The cycle rolled over since the last sync: its row froze at the last daily snapshot, which
  # misses the spend between that sync and the cycle end. Refetch it once from usage events so
  # the closed cycle carries its final total (closed entries win over the snapshot in projection).
  # A failed refetch is not retried — the frozen snapshot row stays.
  def finalized_cycle_patch(provider, billing_cycle_start)
    previous = @connector.config["billing_cycle_start"]
    return {} if previous.blank? || previous == billing_cycle_start

    cycle = provider.fetch_cycle(cycle_start: previous, cycle_end: billing_cycle_start)
    return {} if cycle.nil?

    others = Array(@connector.config["closed_cycles"]).reject { |c| c["billing_cycle_start"] == previous }
    { "closed_cycles" => [ cycle, *others ] }
  rescue StandardError => e
    Rails.logger.warn("[CursorSyncJob] Finalizing closed cycle failed for connector #{@connector.id}: #{e.message}")
    {}
  end
end
