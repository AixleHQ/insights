# frozen_string_literal: true

module Billing
  # Derives one health row per active connector for the Sources panel (US 14 / A12).
  # Pure derivation over existing columns plus the +config["error_kind"]+ marker; no new DB enum.
  # The Integrations page keeps using the four raw statuses.
  #
  # State precedence (first match wins):
  #   key_revoked       - errored with the auth-revoked marker (dead vendor key)
  #   error             - any other error
  #   data_pending      - testing, or connected but never synced
  #   no_usage_detected - synced OK but zero events in the requested range
  #   healthy           - everything else ("synced N min ago" / "last event N min ago" are
  #                       rendered client-side from +last_sync_at+ / +last_event_at+)
  class SourceHealth
    STATES = %w[key_revoked error data_pending no_usage_detected healthy].freeze

    def initialize(organization:, start_date:, end_date:)
      @organization = organization
      @window = start_date.to_date.beginning_of_day..end_date.to_date.end_of_day
    end

    def call
      organization.organization_connectors.active.order(:created_at, :id).map { |connector| row_for(connector) }
    end

    private

    attr_reader :organization, :window

    def row_for(connector)
      last_event_at = connector.events_observable? ? connector.synced_event_last_occurred_at : nil
      {
        connector_id: connector.id,
        provider: connector.connector_type,
        label: connector.label.presence,
        state: state_for(connector, last_event_at),
        stale: connector.stale?,
        last_sync_at: connector.last_sync_at&.iso8601,
        last_event_at: last_event_at&.iso8601,
        last_error: connector.last_error
      }
    end

    def state_for(connector, last_event_at)
      return "key_revoked" if connector.auth_revoked?
      return "error" if connector.status == "error"
      return "data_pending" if connector.status == "testing"
      # Usage cannot be observed for types without an event mapping (slack, cursor,
      # email_invoice): a synced connector is healthy, never "no usage detected".
      return unobservable_state(connector) unless connector.events_observable?
      return "data_pending" if connector.sync_scheduled? && connector.last_sync_at.nil?
      # Webhook/event-driven connectors never get a sync stamp: no sync and no event yet = pending.
      return "data_pending" if connector.last_sync_at.nil? && last_event_at.nil?
      return "no_usage_detected" unless connector.synced_event_scope.where(occurred_at: window).exists?

      "healthy"
    end

    def unobservable_state(connector)
      connector.sync_scheduled? && connector.last_sync_at.nil? ? "data_pending" : "healthy"
    end
  end
end
