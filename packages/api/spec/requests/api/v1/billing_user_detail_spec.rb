# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::Billing user drill-down", type: :request do
  let(:admin) { create(:user) }
  let(:member) { create(:user) }
  let(:organization) { create(:organization) }
  let!(:admin_membership) { create(:organization_membership, user: admin, organization: organization, role: "owner") }
  let!(:member_membership) { create(:organization_membership, user: member, organization: organization, role: "member") }
  let(:today) { Date.current }
  let(:month_start) { Date.current.beginning_of_month }

  before do
    create(:billing_line_item, :usage, organization: organization, user: member, provider: "anthropic",
                                       model: "claude-sonnet-4", cost_source: "derived", cost_usd: 12.0,
                                       period_start: month_start, period_end: month_start)
    create(:billing_line_item, :seat, organization: organization, user: member, provider: "cursor",
                                      cost_source: "billed", cost_usd: 40.0,
                                      period_start: month_start, period_end: Date.current.end_of_month)
  end

  describe "GET /api/v1/organizations/:organization_id/billing/users/:user_id" do
    it "returns the per-user breakdown and forecast" do
      authenticated_get "/api/v1/organizations/#{organization.id}/billing/users/#{member.id}",
                        user: admin, organization: organization

      expect_success
      expect(json_response[:user]).to include(id: member.id, email: member.email)
      expect(json_response[:summary]).to include(total_cost_usd: 52.0, billed_cost_usd: 40.0, derived_cost_usd: 12.0)
      expect(json_response[:by_model].map { |r| r[:model] }).to eq([ "claude-sonnet-4" ])
      expect(json_response[:forecast]).to include(:month_to_date_usd, :forecast_month_end_usd, :days_elapsed)
      expect(json_response[:forecast][:budget_cents]).to be_nil
    end

    it "includes the member's own project attribution and connector sources" do
      project = create(:project, organization: organization)
      connector = create(:organization_connector, :anthropic, organization: organization, label: "Anthropic Prod")
      create(:billing_line_item, :usage, organization: organization, user: member, project: project,
                                         organization_connector: connector, cost_usd: 8.0,
                                         period_start: month_start, period_end: month_start)

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/users/#{member.id}",
                        user: admin, organization: organization

      expect_success
      expect(json_response[:by_project].map { |r| r[:project_id] }).to include(project.id)
      source = json_response[:coverage_by_connector].find { |r| r[:organization_connector_id] == connector.id }
      expect(source).to include(provider: "anthropic", coverage_ratio: 1.0)
    end

    it "reflects a configured budget in the forecast" do
      UserPersonalSettings.create!(user: member, monthly_budget_cents: 10_000)

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/users/#{member.id}",
                        user: admin, organization: organization

      expect_success
      expect(json_response[:forecast][:budget_cents]).to eq(10_000)
      expect(json_response[:forecast][:budget_usd]).to eq(100.0)
      expect(json_response[:forecast][:projected_vs_budget_pct]).to be > 0
    end

    it "scopes summary and by_provider to a single project when ?project_id is given" do
      project = create(:project, organization: organization)
      other_project = create(:project, organization: organization)
      create(:billing_line_item, :usage, organization: organization, user: member,
                                         project: project, provider: "anthropic",
                                         cost_source: "derived", cost_usd: 5.0,
                                         period_start: month_start, period_end: month_start)
      create(:billing_line_item, :usage, organization: organization, user: member,
                                         project: other_project, provider: "cursor",
                                         cost_source: "derived", cost_usd: 99.0,
                                         period_start: month_start, period_end: month_start)

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/users/#{member.id}?project_id=#{project.id}",
                        user: admin, organization: organization

      expect_success
      # Only the 5.0 row matches: base scopes to project_id = project.
      # The 12.0 (no project_id) and 40.0 seat row both fall outside the project scope.
      expect(json_response[:summary][:derived_cost_usd]).to eq(5.0)
      expect(json_response[:by_provider].map { |r| r[:provider] }).not_to include("cursor")
    end

    it "404s for a user who is not a member of the org" do
      outsider = create(:user)

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/users/#{outsider.id}",
                        user: admin, organization: organization

      expect(response).to have_http_status(:not_found)
    end

    it "denies a project owner over the member (no per-user money via the personal-dashboard rule)" do
      project = create(:project, organization: organization, owner: nil)
      po = create(:user)
      create(:organization_membership, user: po, organization: organization, role: "member")
      create(:project_membership, user: po, project: project, role: "owner")
      create(:project_membership, user: member, project: project, role: "member")

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/users/#{member.id}",
                        user: po, organization: organization

      expect(response).to have_http_status(:forbidden)
    end

    it "denies a non-member's access to the org" do
      other_org = create(:organization)

      authenticated_get "/api/v1/organizations/#{other_org.id}/billing/users/#{member.id}",
                        user: admin, organization: other_org

      expect(response).to have_http_status(:forbidden)
    end
  end
end
