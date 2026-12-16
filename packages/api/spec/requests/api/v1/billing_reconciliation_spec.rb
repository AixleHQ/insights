# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::Billing reconciliation", type: :request do
  let(:member) { create(:user) }
  let(:organization) { create(:organization) }
  let!(:membership) { create(:organization_membership, user: member, organization: organization, role: "owner") }
  let(:today) { Date.current }

  before do
    create(:billing_line_item, :usage, organization: organization, provider: "anthropic", model: "claude-opus-4",
                                       cost_source: "billed", cost_usd: 100.0, estimated_cost_usd: 80.0,
                                       period_start: today, period_end: today)
  end

  describe "GET /api/v1/organizations/:organization_id/billing/reconciliation" do
    it "returns per-provider invoice-vs-estimate variance with a status" do
      authenticated_get "/api/v1/organizations/#{organization.id}/billing/reconciliation",
                        user: member, organization: organization

      expect_success
      row = json_data.find { |r| r[:provider] == "anthropic" }
      expect(row).to include(billed_cost_usd: 100.0, variance_usd: 20.0,
                             variance_pct: 20.0, status: "fail")
    end

    it "denies access to a non-member" do
      other_org = create(:organization)

      authenticated_get "/api/v1/organizations/#{other_org.id}/billing/reconciliation",
                        user: member, organization: other_org

      expect(response).to have_http_status(:forbidden)
    end
  end
end
