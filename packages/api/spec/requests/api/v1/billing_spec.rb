# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::Billing", type: :request do
  let(:user) { create(:user) }
  let(:organization) { create(:organization) }
  let!(:membership) { create(:organization_membership, user: user, organization: organization, role: "owner") }
  let(:today) { Date.current }

  before do
    create(:billing_line_item, :usage, organization: organization, user: user, provider: "anthropic",
                                       model: "claude-sonnet-4", cost_usd: 10.0, cost_source: "derived",
                                       period_start: today, period_end: today)
    create(:billing_line_item, :seat, organization: organization, provider: "cursor",
                                      cost_usd: 40.0, cost_source: "billed", period_start: today, period_end: today)
  end

  # Org-wide Team spend is Owner-only (insights-dashboard spec §4). A plain Member must
  # not see org-aggregate billing.
  describe "role-based access to Team billing" do
    let(:plain_member) { create(:user) }

    before do
      create(:organization_membership, user: plain_member, organization: organization, role: "member")
    end

    it "forbids a Member from GET billing/summary" do
      authenticated_get "/api/v1/organizations/#{organization.id}/billing/summary",
                        user: plain_member, organization: organization

      expect(response).to have_http_status(:forbidden)
    end

    it "allows an Owner on GET billing/summary" do
      authenticated_get "/api/v1/organizations/#{organization.id}/billing/summary",
                        user: user, organization: organization

      expect_success
    end
  end

  describe "GET /api/v1/organizations/:organization_id/billing/summary" do
    it "returns the billed/derived split" do
      authenticated_get "/api/v1/organizations/#{organization.id}/billing/summary",
                        user: user, organization: organization

      expect_success
      expect(json_response[:total_cost_usd]).to eq(50.0)
      expect(json_response[:billed_cost_usd]).to eq(40.0)
      expect(json_response[:derived_cost_usd]).to eq(10.0)
      expect(json_response[:by_billing_model]).to eq(usage: 10.0, seat: 40.0)
    end

    # AIX-831: omitting dates is a true All Time aggregate, never a 30-day window, so it
    # can never be smaller than a bounded sub-range.
    it "returns an unbounded All Time total that includes rows older than 30 days" do
      old = today - 90
      create(:billing_line_item, :usage, organization: organization, user: user, cost_usd: 5.0,
                                         cost_source: "derived", period_start: old, period_end: old)

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/summary",
                        user: user, organization: organization
      all_time = json_response[:usage_cost_usd]

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/summary" \
                        "?start_date=#{old.beginning_of_month}&end_date=#{old.end_of_month}",
                        user: user, organization: organization

      expect(all_time).to eq(15.0)
      expect(all_time).to be >= json_response[:usage_cost_usd]
    end

    it "scopes Period totals to a single project when ?project_id is given" do
      project = create(:project, organization: organization)
      other = create(:project, organization: organization)
      create(:billing_line_item, :usage, organization: organization, user: user, project: project,
                                         cost_usd: 7.0, cost_source: "derived", period_start: today, period_end: today)
      create(:billing_line_item, :usage, organization: organization, user: user, project: other,
                                         cost_usd: 99.0, cost_source: "derived", period_start: today, period_end: today)

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/summary?project_id=#{project.id}",
                        user: user, organization: organization

      expect_success
      # Only the selected project's usage rows; seat (org-level, no project) drops out.
      expect(json_response[:total_cost_usd]).to eq(7.0)
      expect(json_response[:usage_cost_usd]).to eq(7.0)
      # Every row is attributed to the project, so project coverage is complete.
      expect(json_response[:coverage_by_project]).to eq(1.0)
      expect(json_response[:no_project_cost_usd]).to eq(0.0)
    end

    it "scopes Period totals to a single vendor when ?provider is given" do
      authenticated_get "/api/v1/organizations/#{organization.id}/billing/summary?provider=anthropic",
                        user: user, organization: organization

      expect_success
      # Only the anthropic usage row ($10); the cursor seat ($40) drops out.
      expect(json_response[:total_cost_usd]).to eq(10.0)
      expect(json_response[:by_billing_model]).to eq(usage: 10.0)
    end

    it "honours start_date/end_date bounds" do
      create(:billing_line_item, :usage, organization: organization, cost_usd: 999.0,
                                         period_start: today - 60, period_end: today - 60)

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/summary",
                        user: user, organization: organization,
                        params: { start_date: (today - 7).iso8601, end_date: today.iso8601 }

      expect_success
      expect(json_response[:total_cost_usd]).to eq(50.0)
    end

    it "denies access to an organization the user does not belong to" do
      other_org = create(:organization)

      authenticated_get "/api/v1/organizations/#{other_org.id}/billing/summary",
                        user: user, organization: other_org

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "GET /api/v1/organizations/:organization_id/billing/by_provider" do
    it "returns per-provider spend sorted by cost" do
      authenticated_get "/api/v1/organizations/#{organization.id}/billing/by_provider",
                        user: user, organization: organization

      expect_success
      expect(json_data.map { |r| r[:provider] }).to eq(%w[cursor anthropic])
    end
  end

  describe "GET /api/v1/organizations/:organization_id/billing/by_model" do
    it "returns per-model spend for rows with a model" do
      authenticated_get "/api/v1/organizations/#{organization.id}/billing/by_model",
                        user: user, organization: organization

      expect_success
      expect(json_data.map { |r| r[:model] }).to eq([ "claude-sonnet-4" ])
    end
  end

  describe "GET /api/v1/organizations/:organization_id/billing/by_user" do
    it "returns per-user spend for usage rows" do
      authenticated_get "/api/v1/organizations/#{organization.id}/billing/by_user",
                        user: user, organization: organization

      expect_success
      expect(json_data.first).to include(user_id: user.id, cost_usd: 10.0)
    end

    it "scopes per-user spend to a single vendor when ?provider is given" do
      other_user = create(:user)
      create(:organization_membership, user: other_user, organization: organization, role: "member")
      create(:billing_line_item, :usage, organization: organization, user: other_user, provider: "openai",
                                         cost_usd: 5.0, cost_source: "derived", period_start: today, period_end: today)

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/by_user?provider=anthropic",
                        user: user, organization: organization

      expect_success
      expect(json_data.map { |r| r[:user_id] }).to contain_exactly(user.id)
      expect(json_data.first).to include(user_id: user.id, cost_usd: 10.0)
    end
  end

  describe "GET /api/v1/organizations/:organization_id/billing/by_project" do
    it "returns per-project usage spend sorted by cost" do
      project = create(:project, organization: organization)
      create(:billing_line_item, :usage, organization: organization, project: project,
                                         cost_usd: 25.0, tokens_in: 300, tokens_out: 120,
                                         period_start: today, period_end: today)

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/by_project",
                        user: user, organization: organization

      expect_success
      expect(json_data.first).to include(project_id: project.id, name: project.name, cost_usd: 25.0,
                                         usage_cost_usd: 25.0, billed_cost_usd: 0.0,
                                         tokens_in: 300, tokens_out: 120)
      expect(json_data.first).to have_key(:project_source)
    end
  end

  describe "GET /api/v1/organizations/:organization_id/billing/summary with a single date bound" do
    it "returns the half-open window, not an empty result (AIX-831)" do
      authenticated_get "/api/v1/organizations/#{organization.id}/billing/summary",
                        params: { start_date: (today - 5).iso8601 },
                        user: user, organization: organization

      expect_success
      expect(json_response[:total_cost_usd]).to be_positive

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/summary",
                        params: { end_date: today.iso8601 },
                        user: user, organization: organization

      expect_success
      expect(json_response[:total_cost_usd]).to be_positive
    end
  end

  describe "GET /api/v1/organizations/:organization_id/billing/trend" do
    it "returns a daily series split billed vs derived, with an as_of watermark" do
      authenticated_get "/api/v1/organizations/#{organization.id}/billing/trend",
                        user: user, organization: organization

      expect_success
      entry = json_data.find { |r| r[:date] == today.iso8601 }
      expect(entry).to include(billed_cost_usd: 40.0, derived_cost_usd: 10.0, cost_usd: 50.0)
      # The seat (billed) is dated today, so the Billed watermark is today.
      expect(json_response[:as_of]).to eq(today.iso8601)
    end
  end

  describe "GET /api/v1/organizations/:organization_id/billing/reconciliation" do
    it "returns status ok when the invoice agrees with the estimate within tolerance" do
      create(:billing_line_item, :usage, organization: organization, provider: "openrouter", model: "gpt-4o",
                                         cost_source: "billed", cost_usd: 100.0, estimated_cost_usd: 100.0,
                                         period_start: today, period_end: today)

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/reconciliation",
                        user: user, organization: organization

      expect_success
      row = json_data.find { |r| r[:provider] == "openrouter" }
      expect(row).to include(billed_cost_usd: 100.0,
                             variance_usd: 0.0, variance_pct: 0.0, status: "ok")
    end

    it "returns status fail when the invoice diverges from the estimate beyond the fail threshold" do
      create(:billing_line_item, :usage, organization: organization, provider: "openrouter", model: "gpt-4o",
                                         cost_source: "billed", cost_usd: 100.0, estimated_cost_usd: 50.0,
                                         period_start: today, period_end: today)

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/reconciliation",
                        user: user, organization: organization

      expect_success
      row = json_data.find { |r| r[:provider] == "openrouter" }
      expect(row).to include(variance_usd: 50.0, variance_pct: 50.0, status: "fail")
    end

    it "denies access to an organization the user does not belong to" do
      other_org = create(:organization)

      authenticated_get "/api/v1/organizations/#{other_org.id}/billing/reconciliation",
                        user: user, organization: other_org

      expect(response).to have_http_status(:forbidden)
    end
  end

  # US 24 / A1: the invoice replaces the connector's seat figure, it never adds to it.
  describe "invoice precedence over connector seat rows" do
    let(:org) { create(:organization) }
    let(:month) { Date.current.beginning_of_month }
    let(:prior_month) { month - 1.month }

    before do
      create(:organization_membership, user: user, organization: org, role: "owner")
      [ month, prior_month ].each do |start|
        create(:billing_line_item, :seat, organization: org, provider: "anthropic", cost_usd: 300.0,
               period_start: start, period_end: start.end_of_month, metadata: { "source" => "connector_config" })
      end
      create(:billing_line_item, :seat, organization: org, provider: "anthropic", cost_usd: 375.0,
             period_grain: "day", period_start: month + 1, period_end: month + 1,
             metadata: { "source" => "email_invoice" })
    end

    def summary_for(start)
      authenticated_get "/api/v1/organizations/#{org.id}/billing/summary",
                        user: user, organization: org,
                        params: { start_date: start.iso8601, end_date: start.end_of_month.iso8601 }
      expect_success
      json_response
    end

    it "shows the invoice figure once for the invoiced month" do
      body = summary_for(month)

      expect(body[:total_cost_usd]).to eq(375.0)
      expect(body[:by_billing_model]).to eq(seat: 375.0)
    end

    it "leaves the earlier month on the connector figure when only a later period has an invoice" do
      expect(summary_for(prior_month)[:total_cost_usd]).to eq(300.0)
    end

    it "reports the fixed cost source per provider on by_provider" do
      authenticated_get "/api/v1/organizations/#{org.id}/billing/by_provider",
                        user: user, organization: org,
                        params: { start_date: month.iso8601, end_date: month.end_of_month.iso8601 }

      expect_success
      expect(json_data.first).to include(provider: "anthropic", cost_usd: 375.0, fixed_cost_source: "invoice")
    end

    it "keeps the Owner-only gate: a Member is still forbidden" do
      member = create(:user)
      create(:organization_membership, user: member, organization: org, role: "member")
      authenticated_get "/api/v1/organizations/#{org.id}/billing/summary", user: member, organization: org

      expect(response).to have_http_status(:forbidden)
    end
  end
end
