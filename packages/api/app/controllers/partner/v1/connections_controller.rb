# frozen_string_literal: true

module Partner
  module V1
    class ConnectionsController < BaseController
      CLAIM_LIMIT_PER_MINUTE = 10

      include PartnerDeploymentAuthentication

      before_action :check_claim_rate_limit!

      def claim
        authorize! @flow_deployment, to: :claim?, with: Partner::FlowDeploymentPolicy

        company = company_params
        return render json: { error: "invalid_request" }, status: :unprocessable_content if company.nil?

        result = AixleFlow::ClaimConnection.call(
          deployment: @flow_deployment,
          code: params[:code],
          company: company,
          request: request
        )

        return render_claim_error(result.error) unless result.success?

        render json: Partner::ConnectionClaimSerializer.new(result).serialize, status: :created
      end

      private

      def company_params
        company = params[:company]
        return nil unless company.respond_to?(:key?)

        id = company[:id]
        name = company[:name]
        return nil unless id.is_a?(String) && name.is_a?(String) && id.strip.present? && name.strip.present?

        { id: id.strip, name: name.strip }
      end

      def render_claim_error(error)
        case error
        when :company_already_connected
          render json: { error: "company_already_connected" }, status: :conflict
        else
          render json: { error: "invalid_code" }, status: :unprocessable_content
        end
      end

      def check_claim_rate_limit!
        window = Time.current.to_i / 60
        count = Rails.cache.increment("partner:claim_rate:#{@flow_deployment.id}:#{window}", 1, expires_in: 70.seconds)

        if count.nil?
          Rails.logger.warn("[PartnerClaim] Redis unavailable for rate limit check — failing open")
          return
        end

        return if count <= CLAIM_LIMIT_PER_MINUTE

        response.set_header("Retry-After", (60 - (Time.current.to_i % 60)).to_s)
        render json: { error: "rate_limited" }, status: :too_many_requests
      end
    end
  end
end
