# frozen_string_literal: true

module Api
  module V1
    class AixleFlowPairingCodesController < BaseController
      IssuedCode = Struct.new(:code, :expires_at)

      before_action :require_organization!

      def create
        authorize! FlowPairingCode, to: :create?, with: AixleFlowPairingCodePolicy

        record, code = FlowPairingCode.issue!(organization: current_organization, user: current_user)

        OrganizationAuditLog.log(
          organization: current_organization,
          actor: current_user,
          action: "aixle_flow_pairing_code_issued",
          resource: record,
          request: request
        )

        render_resource(IssuedCode.new(code, record.expires_at), FlowPairingCodeSerializer)
      end
    end
  end
end
