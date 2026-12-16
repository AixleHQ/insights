# frozen_string_literal: true

module PartnerDeploymentAuthentication
  extend ActiveSupport::Concern

  included do
    before_action :authenticate_flow_deployment!
  end

  private

  def authenticate_flow_deployment!
    deployment_id, secret = basic_credentials
    @flow_deployment = FlowDeployment.authenticate(deployment_id, secret) if deployment_id

    return if @flow_deployment

    report_failed_deployment_authentication(deployment_id) if deployment_id
    render json: { error: "Unauthorized" }, status: :unauthorized
  end

  def basic_credentials
    scheme, encoded = request.authorization.to_s.split(" ", 2)
    return unless scheme&.casecmp?("Basic") && encoded.present?

    decoded = Base64.strict_decode64(encoded.strip).force_encoding(Encoding::UTF_8)
    return unless decoded.valid_encoding?

    id, secret = decoded.split(":", 2)
    [ id, secret ] if id.present? && secret.present?
  rescue ArgumentError
    nil
  end

  def report_failed_deployment_authentication(deployment_id)
    digest = Digest::SHA256.hexdigest(deployment_id.to_s)[0, 12]
    key = "partner:deployment_auth_failed:#{digest}"
    return if Rails.cache.exist?(key)

    Rails.cache.write(key, true, expires_in: 1.hour)
    Rails.logger.warn("[PartnerAuth] event=deployment_auth_failed deployment_digest=#{digest}")
  end
end
