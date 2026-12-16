# frozen_string_literal: true

module ConnectorTokenAuthentication
  extend ActiveSupport::Concern
  include ConnectorTokenIdentity

  included do
    before_action :authenticate_by_connector_token!
  end

  private

  def authenticate_by_connector_token!
    @connector = OrganizationConnector.find_by_ingest_token(bearer_token)
    @organization = @connector&.organization

    return reject_unknown_connector_token! if @connector.nil?
    return render json: { error: "Unauthorized" }, status: :unauthorized unless @organization&.is_active?

    @ingest_user = resolve_ingest_user
  end

  # Without a matching active connector the request is a dead end for the
  # client, which gets no signal beyond the 401. Attribute it to the connector
  # it used to belong to so the org owner can see it, and alert on tokens we
  # never issued (deduped, never logging the raw value).
  def reject_unknown_connector_token!
    connector, reason = OrganizationConnector.find_by_rejected_token(bearer_token)

    if connector
      connector.record_rejection!(reason)
    elsif bearer_token.present?
      report_unknown_ingest_token
    end

    render json: { error: "Unauthorized" }, status: :unauthorized
  end

  def report_unknown_ingest_token
    digest = Digest::SHA256.hexdigest(bearer_token)
    key = "otel:unknown_token_reported:#{digest}"
    return if Rails.cache.exist?(key)

    Rails.cache.write(key, true, expires_in: 1.hour)
    Rails.logger.warn("[ConnectorIngest] event=unknown_token token_digest=#{digest[0, 12]}")
    Rollbar.warning("Ingest request with unknown token", component: "otel", token_digest: digest[0, 12])
  end
end
