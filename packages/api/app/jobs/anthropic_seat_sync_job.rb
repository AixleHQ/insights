# frozen_string_literal: true

# Syncs claude.ai subscription seat metadata from the Anthropic Admin Analytics API
# into organization_connectors.config, so SeatAdapter can materialize the seat fee
# (seat_count x operator-entered price_per_seat_usd) as a billed line item.
#
# Deliberately does NOT touch last_sync_at: that watermark gates AiUsageSyncJob's
# initial-vs-recurring usage window, and this job runs alongside usage sync for the
# same connector. It only merges seat counts into config and re-runs the projection.
class AnthropicSeatSyncJob < ApplicationJob
  queue_as :connectors

  def self.enqueue_all
    OrganizationConnector.active.by_type("anthropic").find_each do |c|
      perform_later(c.id)
    end
  end

  def perform(connector_id)
    @connector = OrganizationConnector.find(connector_id)
    summary = Oauth::AnthropicProvider.new(@connector).fetch_seat_summary
    return if summary.blank?

    @connector.update!(
      config: (@connector.config || {}).merge(
        "seat_count" => summary[:assigned_seat_count],
        "active_users" => summary[:monthly_active_user_count],
        "pending_invites" => summary[:pending_invite_count],
        "billing_cycle_start" => Date.current.beginning_of_month.iso8601
      ).compact
    )
    BillingProjectionJob.enqueue_debounced(@connector.organization_id)

    Rails.logger.info("[AnthropicSeatSyncJob] Completed for connector #{connector_id}")
  rescue ActiveRecord::RecordNotFound
    Rails.logger.error("[AnthropicSeatSyncJob] Connector #{connector_id} not found")
  rescue StandardError => e
    Rails.logger.error("[AnthropicSeatSyncJob] Failed for connector #{connector_id}: #{e.message}")
    raise
  end
end
