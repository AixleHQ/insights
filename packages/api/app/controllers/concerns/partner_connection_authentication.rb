# frozen_string_literal: true

module PartnerConnectionAuthentication
  extend ActiveSupport::Concern

  included do
    before_action :authenticate_flow_connection!
  end

  private

  def authenticate_flow_connection!
    token = connection_bearer_token
    @connector = OrganizationConnector.find_by_aixle_flow_secret(token)
    @organization = @connector&.organization

    return reject_unknown_connection_secret!(token) if @connector.nil?
    return render json: { error: "Unauthorized" }, status: :unauthorized unless @organization&.is_active?

    @presented_secret = token
    @connector.touch_aixle_flow_seen!
  end

  def connection_bearer_token
    header = request.authorization.to_s
    return nil unless header.start_with?("Bearer ")

    header.delete_prefix("Bearer ").strip.presence
  end

  def reject_unknown_connection_secret!(token)
    connector, reason = OrganizationConnector.find_by_rejected_aixle_flow_secret(token)

    if connector
      connector.record_rejection!(reason)
    elsif token.present?
      report_unknown_connection_secret(token)
    end

    render json: { error: "Unauthorized" }, status: :unauthorized
  end

  def report_unknown_connection_secret(token)
    digest = Digest::SHA256.hexdigest(token)
    key = "aixle_flow:unknown_secret_reported:#{digest}"
    return if Rails.cache.exist?(key)

    Rails.cache.write(key, true, expires_in: 1.hour)
    Rails.logger.warn("[PartnerAuth] event=unknown_connection_secret token_digest=#{digest[0, 12]}")
    Rollbar.warning("Partner request with unknown connection secret", component: "aixle_flow", token_digest: digest[0, 12])
  end
end
