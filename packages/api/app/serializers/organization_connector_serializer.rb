# frozen_string_literal: true

class OrganizationConnectorSerializer < BaseSerializer
  # Never expose tokens - only metadata
  attributes :id, :connector_type, :is_active, :status, :label
  timestamps

  attribute :external_account_id do |connector|
    connector.external_org_id
  end

  attribute :external_account_name do |connector|
    connector.external_org_name
  end

  datetime_attribute :last_sync_at
  datetime_attribute :token_expires_at

  attribute :organization_id do |connector|
    connector.organization_id
  end

  attribute :last_error do |connector|
    connector.last_error
  end

  attribute :token_expired do |connector|
    connector.token_expired?
  end

  attribute :source_control do |connector|
    connector.source_control?
  end

  attribute :project_management do |connector|
    connector.project_management?
  end

  attribute :ai_provider do |connector|
    connector.ai_provider?
  end

  attribute :seat_count do |connector|
    connector.config&.dig("seat_count") if connector.copilot? || connector.cursor? || connector.connector_type == "anthropic"
  end

  attribute :active_users_count do |connector|
    connector.config&.dig("active_users") if connector.copilot? || connector.connector_type == "anthropic"
  end

  # claude.ai subscription seat rate (operator-entered; Anthropic exposes no price API).
  attribute :price_per_seat_usd do |connector|
    connector.config&.dig("price_per_seat_usd") if connector.connector_type == "anthropic"
  end

  attribute :metered_units_used do |connector|
    connector.config&.dig("metered_units_used") if connector.copilot?
  end

  attribute :included_units do |connector|
    connector.config&.dig("included_units") if connector.copilot?
  end

  attribute :overage_units do |connector|
    connector.config&.dig("overage_units") if connector.copilot?
  end

  attribute :overage_cost_usd do |connector|
    connector.config&.dig("overage_cost_usd") if connector.copilot?
  end

  attribute :billing_model do |connector|
    connector.config&.dig("billing_model") if connector.copilot?
  end

  attribute :billing_period_start do |connector|
    connector.config&.dig("billing_period_start") if connector.copilot?
  end

  attribute :billing_period_end do |connector|
    connector.config&.dig("billing_period_end") if connector.copilot?
  end

  attribute :copilot_connector do |connector|
    connector.copilot?
  end

  attribute :overage_spend_cents do |connector|
    connector.config&.dig("overage_spend_cents") if connector.cursor?
  end

  attribute :included_spend_cents do |connector|
    connector.config&.dig("included_spend_cents") if connector.cursor?
  end

  attribute :overall_spend_cents do |connector|
    connector.config&.dig("overall_spend_cents") if connector.cursor?
  end

  attribute :fast_premium_requests do |connector|
    connector.config&.dig("fast_premium_requests") if connector.cursor?
  end

  attribute :billing_cycle_start do |connector|
    connector.config&.dig("billing_cycle_start") if connector.cursor?
  end

  attribute :repository_count do |connector, params|
    connector.repositories.count unless params&.[](:collection)
  end

  attribute :synced_event_count do |connector, params|
    connector.synced_event_count unless params&.[](:collection)
  end

  attribute :last_event_at do |connector, params|
    connector.synced_event_last_occurred_at&.iso8601 unless params&.[](:collection)
  end

  attribute :webhook_active do |connector|
    connector.webhook_active?
  end

  attribute :sync_repositories do |connector|
    connector.sync_repositories? if connector.source_control?
  end

  attribute :sync_pull_requests do |connector|
    connector.sync_pull_requests? if connector.source_control?
  end

  attribute :webhook_token do |connector|
    connector.webhook_token if connector.openrouter?
  end

  attribute :webhook_secret_set do |connector|
    connector.webhook_secret.present? if connector.openrouter?
  end

  attribute :scope do |connector|
    connector.connector_scope
  end

  # Email-invoice inbox: the forwarding address the operator sets up, plus the
  # human-readable prefix they optionally chose. webhook_token is never exposed.
  #
  # SECURITY: inbox_address embeds the secret routing token, which is the only
  # authorization on ingest — anyone holding it can forward a message that ingests
  # as this org's invoice. It is therefore owner-only (params[:can_manage]), like
  # token reveal/regeneration. Members still see the connector exists and its
  # counters; they just can't read the address. The prefix carries no secret.
  attribute :inbox_address do |connector|
    connector.inbox_address if connector.email_invoice? && params[:can_manage]
  end

  attribute :inbox_local_part do |connector|
    connector.config&.dig("inbox_local_part") if connector.email_invoice?
  end

  # Email-invoice ingest counters for the connector card (single view only, to
  # avoid N+1 across a list). Mirror repository_count/synced_event_count which are
  # likewise skipped for collections.
  attribute :invoice_count do |connector, params|
    connector.invoice_count if connector.email_invoice? && !params&.[](:collection)
  end

  attribute :invoice_count_this_month do |connector, params|
    connector.invoice_count_this_month if connector.email_invoice? && !params&.[](:collection)
  end

  attribute :last_invoice_received_at do |connector, params|
    connector.last_invoice_received_at&.iso8601 if connector.email_invoice? && !params&.[](:collection)
  end

  # Owner-only: default-deny unless the controller opts in via params.
  # Camel-cased inside the hash because transform_keys does not recurse.
  attribute :rejection do |connector|
    connector.rejection_summary if params[:show_rejection]
  end

  # Flow records Insights could not read (unsupported runtime or format), same owner-only
  # gate as the rejection (FLOW-358). Aixle Flow connections only.
  attribute :skipped do |connector|
    connector.skipped_summary if params[:show_rejection] && connector.aixle_flow?
  end

  # `flow_deployments` (id => FlowDeployment) is preloaded by the list action; single-resource
  # responses fall back to one lookup.
  attribute :aixle_flow, if: proc { |connector| connector.aixle_flow? } do |connector|
    preloaded = params&.[](:flow_deployments)
    if preloaded
      connector.aixle_flow_summary(deployment: preloaded[connector.config&.dig("flow_deployment_id")])
    else
      connector.aixle_flow_summary
    end
  end

  attribute :token_set do |connector|
    connector.token_hash.present? if connector.token_bearing?
  end
end
