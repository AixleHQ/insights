require "rails_helper"

RSpec.describe AixleFlow::ClaimConnection do
  let(:organization) { create(:organization) }
  let(:owner) { create(:user) }
  let(:deployment) { create(:flow_deployment) }
  let(:company) { { id: "company-1", name: "Acme Flow" } }

  def issue_code(org = organization)
    FlowPairingCode.issue!(organization: org, user: owner).last
  end

  def claim(code, dep = deployment, comp = company)
    described_class.call(deployment: dep, code: code, company: comp)
  end

  describe "a first claim" do
    it "creates the connector and returns its secret once" do
      result = claim(issue_code)

      expect(result).to be_success
      expect(result.reconnected).to be(false)
      expect(result.organization).to eq(organization)
      expect(result.secret).to start_with("aixle_flow_")

      connector = result.connector
      expect(connector.connector_type).to eq("aixle_flow")
      expect(connector.organization).to eq(organization)
      expect(connector.config).to include(
        "flow_deployment_id" => deployment.id,
        "flow_company_id" => "company-1",
        "flow_company_name" => "Acme Flow"
      )
      expect(connector.token_hash).to eq(Digest::SHA256.hexdigest(result.secret))
      expect(connector.access_token).to be_nil
      expect(connector.attributes.values.map(&:to_s)).not_to include(result.secret)
    end

    it "marks the code redeemed, stamps last_claim_at and audits aixle_flow_connected with the issuer" do
      code = issue_code

      expect { claim(code) }.to change { OrganizationAuditLog.where(action: "aixle_flow_connected").count }.by(1)

      log = OrganizationAuditLog.where(action: "aixle_flow_connected").last
      expect(log.actor).to eq(owner)
      expect(log.organization).to eq(organization)
      expect(log.tracked_changes).to include("flow_company_id" => "company-1", "flow_deployment_id" => deployment.id)
      expect(log.to_json).not_to include(code)
      expect(deployment.reload.last_claim_at).to be_within(1.minute).of(Time.current)
      expect(FlowPairingCode.last.redeemed_by_flow_deployment).to eq(deployment)
    end
  end

  describe "a repeat claim for the same organization, deployment and company" do
    it "replaces the secret in place and keeps the connector id" do
      first = claim(issue_code)
      second = claim(issue_code)

      expect(second).to be_success
      expect(second.reconnected).to be(true)
      expect(second.connector.id).to eq(first.connector.id)
      expect(second.secret).not_to eq(first.secret)
      expect(OrganizationConnector.where(connector_type: "aixle_flow").count).to eq(1)
      expect(OrganizationConnector.find(first.connector.id).token_hash).to eq(Digest::SHA256.hexdigest(second.secret))
      expect(OrganizationAuditLog.where(action: "aixle_flow_reconnected").count).to eq(1)
    end

    it "updates the company name" do
      claim(issue_code)
      result = claim(issue_code, deployment, { id: "company-1", name: "Acme Renamed" })

      expect(result.connector.config["flow_company_name"]).to eq("Acme Renamed")
    end

    it "does not keep the old secret as a grace secret" do
      first = claim(issue_code)
      second = claim(issue_code)

      config = second.connector.reload.config
      expect(config).not_to include("grace_token_hash")
      expect(second.connector.token_hash).not_to eq(Digest::SHA256.hexdigest(first.secret))
    end

    it "creates a new connector when the previous one was disconnected" do
      first = claim(issue_code)
      first.connector.update_columns(status: "disconnected")

      second = claim(issue_code)

      expect(second).to be_success
      expect(second.reconnected).to be(false)
      expect(second.connector.id).not_to eq(first.connector.id)
    end
  end

  describe "a company connected to another organization" do
    let(:other_organization) { create(:organization) }

    it "answers company_already_connected and leaves the code unredeemed" do
      claim(issue_code)
      code = issue_code(other_organization)

      result = claim(code)

      expect(result.error).to eq(:company_already_connected)
      expect(FlowPairingCode.redeemable.where(organization: other_organization).count).to eq(1)
      expect(OrganizationConnector.where(connector_type: "aixle_flow").count).to eq(1)
    end

    it "treats the same company id under another deployment as a different company" do
      claim(issue_code)
      other_deployment = create(:flow_deployment)

      expect(claim(issue_code(other_organization), other_deployment)).to be_success
    end

    it "rolls back when the unique index rejects a concurrent claim" do
      claim(issue_code)
      code = issue_code(other_organization)
      service = described_class.new(deployment: deployment, code: code, company: company)
      allow(service).to receive(:existing_connector).and_return(nil)

      result = service.call

      expect(result.error).to eq(:company_already_connected)
      expect(FlowPairingCode.redeemable.where(organization: other_organization).count).to eq(1)
      expect(OrganizationConnector.where(connector_type: "aixle_flow").count).to eq(1)
    end

    it "lets exactly one of two claims for the same company win" do
      code_a = issue_code(organization)
      code_b = issue_code(other_organization)
      results = Queue.new

      [ code_a, code_b ].map do |code|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection { results << claim(code) }
        end
      end.each(&:join)

      outcomes = Array.new(2) { results.pop }
      expect(outcomes.count(&:success?)).to eq(1)
      expect(outcomes.reject(&:success?).map(&:error)).to eq([ :company_already_connected ])
      expect(OrganizationConnector.where(connector_type: "aixle_flow").count).to eq(1)
    end
  end

  describe "invalid codes" do
    it "answers invalid_code for unknown, used, expired and malformed codes" do
      used = issue_code
      claim(used)
      expired = issue_code

      aggregate_failures do
        expect(claim("ZZZZ-ZZZZ").error).to eq(:invalid_code)
        expect(claim(used, deployment, { id: "company-2", name: "Other" }).error).to eq(:invalid_code)
        travel_to(16.minutes.from_now) { expect(claim(expired).error).to eq(:invalid_code) }
        expect(claim(nil).error).to eq(:invalid_code)
        expect(claim("short").error).to eq(:invalid_code)
      end
    end

    it "answers invalid_code for a deactivated organization and creates nothing" do
      code = issue_code
      organization.update!(is_active: false)

      expect(claim(code).error).to eq(:invalid_code)
      expect(OrganizationConnector.where(connector_type: "aixle_flow")).to be_empty
    end

    it "still claims when the issuer is no longer a member and keeps the issuer in the audit entry" do
      create(:organization_membership, user: owner, organization: organization, role: "owner")
      code = issue_code
      owner.organization_memberships.delete_all

      expect(claim(code)).to be_success
      expect(OrganizationAuditLog.where(action: "aixle_flow_connected").last.actor).to eq(owner)
    end
  end
end
