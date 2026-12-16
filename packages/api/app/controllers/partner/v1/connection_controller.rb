# frozen_string_literal: true

module Partner
  module V1
    class ConnectionController < BaseController
      include PartnerConnectionAuthentication

      before_action :authorize_connection!

      def rotate
        @connector.rotate_aixle_flow_secret!(@presented_secret)

        OrganizationAuditLog.log(
          organization: @organization,
          actor: nil,
          action: "aixle_flow_secret_rotated",
          resource: @connector,
          tracked_changes: { flow_company_id: @connector.config["flow_company_id"] },
          request: request
        )

        render json: Partner::SecretSerializer.new(@connector).serialize
      rescue OrganizationConnector::RotationLimitExceeded => e
        response.set_header("Retry-After", e.retry_after.to_s)
        render json: { error: "rate_limited" }, status: :too_many_requests
      end

      def destroy
        @connector.disconnect_aixle_flow!

        OrganizationAuditLog.log(
          organization: @organization,
          actor: nil,
          action: "aixle_flow_disconnected_by_partner",
          resource: @connector,
          tracked_changes: { flow_company_id: @connector.config["flow_company_id"] },
          request: request
        )

        head :no_content
      end

      def projects
        projects = @organization.projects.active.order(:name)

        render json: { projects: Partner::ProjectSerializer.new(projects).serialize }
      end

      private

      def authorize_connection!
        authorize! @connector, to: :"#{action_name}?", with: Partner::AixleFlowConnectionPolicy
      end
    end
  end
end
