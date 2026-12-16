# frozen_string_literal: true

module AixleFlow
  class ClaimConnection
    Result = Struct.new(:error, :connector, :secret, :organization, :reconnected, keyword_init: true) do
      def success?
        error.nil?
      end
    end

    class Abort < StandardError
      attr_reader :error

      def initialize(error)
        @error = error
        super(error.to_s)
      end
    end

    def self.call(**kwargs)
      new(**kwargs).call
    end

    def initialize(deployment:, code:, company:, request: nil)
      @deployment = deployment
      @code = code
      @company_id = company.fetch(:id).to_s
      @company_name = company.fetch(:name).to_s
      @request = request
    end

    def call
      result = nil

      ActiveRecord::Base.transaction do
        pairing = FlowPairingCode.redeem_record!(@code, deployment: @deployment)
        organization = pairing.organization
        existing = existing_connector

        raise Abort, :company_already_connected if existing && existing.organization_id != organization.id

        connector, secret, reconnected = existing ? reclaim(existing) : connect(organization)

        audit(pairing, organization, connector, reconnected)
        @deployment.update!(last_claim_at: Time.current)

        result = Result.new(connector: connector, secret: secret, organization: organization, reconnected: reconnected)
      end

      result
    rescue FlowPairingCode::InvalidCode
      Result.new(error: :invalid_code)
    rescue Abort => e
      Result.new(error: e.error)
    rescue ActiveRecord::RecordNotUnique
      Result.new(error: :company_already_connected)
    end

    private

    def existing_connector
      OrganizationConnector.by_type("aixle_flow").active.lock
        .where("config ->> 'flow_deployment_id' = ? AND config ->> 'flow_company_id' = ?", @deployment.id, @company_id)
        .first
    end

    def reclaim(connector)
      [ connector, connector.reclaim_aixle_flow!(company_name: @company_name), true ]
    end

    def connect(organization)
      connector = organization.organization_connectors.create!(
        connector_type: "aixle_flow",
        status: "connected",
        config: {
          "flow_deployment_id" => @deployment.id,
          "flow_company_id" => @company_id,
          "flow_company_name" => @company_name,
          "connected_at" => Time.current.iso8601
        }
      )
      [ connector, connector.plaintext_token, false ]
    end

    def audit(pairing, organization, connector, reconnected)
      OrganizationAuditLog.log(
        organization: organization,
        actor: pairing.issued_by_user,
        action: reconnected ? "aixle_flow_reconnected" : "aixle_flow_connected",
        resource: connector,
        tracked_changes: {
          flow_deployment_id: @deployment.id,
          flow_company_id: @company_id,
          flow_company_name: @company_name
        },
        request: @request
      )
    end
  end
end
