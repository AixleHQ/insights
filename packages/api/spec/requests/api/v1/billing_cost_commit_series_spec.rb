# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::Billing cost_commit_series", type: :request do
  let(:user) { create(:user) }
  let(:organization) { create(:organization) }
  let!(:membership) { create(:organization_membership, user: user, organization: organization, role: "owner") }
  let(:project) { create(:project, organization: organization) }
  let(:today) { Date.current }

  describe "GET /billing/cost_commit_series" do
    it "returns aligned cost + commit day series with indices and cost_source" do
      create(:billing_line_item, :usage, organization: organization, cost_usd: 12.0,
                                         period_start: today, period_end: today)
      create(:tool_event, :commit, organization: organization, user: user, project: project,
                                   occurred_at: today.to_time(:utc) + 12.hours)

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/cost_commit_series",
                        user: user, organization: organization,
                        params: { start_date: (today - 2).iso8601, end_date: today.iso8601 }

      expect_success
      expect(json_response[:cost_source]).to eq("billing_line_items")
      entry = json_data.find { |r| r[:date] == today.iso8601 }
      expect(entry).to include(cost_usd: 12.0, commit_count: 1, cost_index: 100.0, commit_index: 100.0)
      expect(json_data.map { |r| r[:date] }).to eq([ (today - 2), (today - 1), today ].map(&:iso8601))
    end

    it "excludes a connector seat row superseded by an invoice seat row" do
      create(:billing_line_item, :seat, organization: organization, provider: "anthropic", cost_usd: 300.0,
                                        period_start: today.beginning_of_month, period_end: today.end_of_month,
                                        metadata: { "source" => "connector_config" })
      create(:billing_line_item, :seat, organization: organization, provider: "anthropic", cost_usd: 375.0,
                                        period_grain: "day", period_start: today, period_end: today,
                                        metadata: { "source" => "email_invoice" })

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/cost_commit_series",
                        user: user, organization: organization,
                        params: { start_date: today.iso8601, end_date: today.iso8601 }

      expect_success
      expect(json_data.find { |r| r[:date] == today.iso8601 }[:cost_usd]).to eq(375.0)
    end

    it "switches cost source to tool_events for a project with no billing rows" do
      create(:tool_event, organization: organization, user: user, project: project,
                          tool_name: "anthropic_api", event_type: "completion", model: "claude-3-5-sonnet",
                          cost_usd: 4.0, occurred_at: today.to_time(:utc) + 12.hours)
      create(:tool_event, :commit, organization: organization, user: user, project: project,
                                   occurred_at: today.to_time(:utc) + 12.hours)

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/cost_commit_series",
                        user: user, organization: organization,
                        params: { project_id: project.id, start_date: (today - 2).iso8601, end_date: today.iso8601 }

      expect_success
      expect(json_response[:cost_source]).to eq("tool_events")
      expect(json_data.find { |r| r[:date] == today.iso8601 }).to include(cost_usd: 4.0, commit_count: 1)
    end

    it "denies access to an organization the user does not belong to" do
      other_org = create(:organization)
      authenticated_get "/api/v1/organizations/#{other_org.id}/billing/cost_commit_series",
                        user: user, organization: other_org

      expect(response).to have_http_status(:forbidden)
    end
  end
end
