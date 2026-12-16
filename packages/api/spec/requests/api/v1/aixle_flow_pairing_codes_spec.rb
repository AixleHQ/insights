require "rails_helper"

RSpec.describe "Api::V1::AixleFlowPairingCodes", type: :request do
  let(:organization) { create(:organization) }
  let(:owner) { create(:user) }
  let(:super_admin) { create(:user, :global_admin) }
  let(:product_owner) { create(:user) }
  let(:member) { create(:user) }
  let(:viewer) { create(:user) }

  let(:path) { "/api/v1/aixle_flow/pairing_codes" }

  before do
    create(:organization_membership, user: owner, organization: organization, role: "owner")
    create(:organization_membership, user: super_admin, organization: organization, role: "member")
    create(:organization_membership, user: member, organization: organization, role: "member")
    create(:organization_membership, user: viewer, organization: organization, role: "viewer")
  end

  describe "POST /api/v1/aixle_flow/pairing_codes" do
    it "issues a code to the organization owner" do
      authenticated_post path, user: owner, organization: organization

      expect_success
      expect(json_data[:code]).to match(/\A[0-9A-HJKMNP-TV-Z]{4}-[0-9A-HJKMNP-TV-Z]{4}\z/)
      expect(Time.zone.parse(json_data[:expiresAt])).to be_within(1.minute).of(15.minutes.from_now)
    end

    it "issues a code to a Super Admin" do
      authenticated_post path, user: super_admin, organization: organization

      expect_success
      expect(json_data[:code]).to be_present
    end

    it "stores only the hash of the issued code" do
      authenticated_post path, user: owner, organization: organization

      code = json_data[:code]
      record = FlowPairingCode.last
      expect(record.organization).to eq(organization)
      expect(record.issued_by_user).to eq(owner)
      expect(record.code_hash).to eq(Digest::SHA256.hexdigest(code.delete("-")))
    end

    it "writes an audit entry that does not contain the code" do
      expect {
        authenticated_post path, user: owner, organization: organization
      }.to change { OrganizationAuditLog.where(action: "aixle_flow_pairing_code_issued").count }.by(1)

      log = OrganizationAuditLog.where(action: "aixle_flow_pairing_code_issued").last
      expect(log.organization).to eq(organization)
      expect(log.actor).to eq(owner)
      expect(log.resource_type).to eq("FlowPairingCode")
      expect(log.to_json).not_to include(json_data[:code])
      expect(log.to_json).not_to include(json_data[:code].delete("-"))
    end

    it "keeps earlier codes valid when another is issued" do
      authenticated_post path, user: owner, organization: organization
      authenticated_post path, user: owner, organization: organization

      expect(FlowPairingCode.redeemable.where(organization: organization).count).to eq(2)
    end

    it "forbids members" do
      authenticated_post path, user: member, organization: organization

      expect_forbidden
      expect(FlowPairingCode.count).to eq(0)
    end

    it "forbids viewers" do
      authenticated_post path, user: viewer, organization: organization

      expect_forbidden
    end

    it "forbids users who are not part of the organization" do
      authenticated_post path, user: product_owner, organization: organization

      expect_forbidden
    end

    it "requires authentication" do
      post path, headers: { "X-Organization-ID" => organization.id }

      expect_unauthorized
    end

    it "requires an organization context" do
      authenticated_post path, user: owner

      expect(response).to have_http_status(:bad_request)
    end
  end
end
