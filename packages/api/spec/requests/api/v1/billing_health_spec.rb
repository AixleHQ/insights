# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::Billing health", type: :request do
  let(:member) { create(:user) }
  let(:organization) { create(:organization) }
  let!(:membership) { create(:organization_membership, user: member, organization: organization, role: "owner") }
  let(:today) { Date.current }

  before do
    create(:billing_line_item, :usage, organization: organization, provider: "anthropic", model: "billed-m",
                                       cost_source: "billed", cost_usd: 100.0, period_start: today, period_end: today)
    create(:billing_anomaly, organization: organization, kind: "orphan_user", scope_type: "user",
                             scope_id: SecureRandom.uuid, severity: "warn")
  end

  describe "GET /api/v1/organizations/:organization_id/billing/health" do
    it "returns reconciliation, the active anomaly feed, and PASS/WARN/FAIL checks" do
      authenticated_get "/api/v1/organizations/#{organization.id}/billing/health",
                        user: member, organization: organization

      expect_success
      expect(json_response[:reconciliation]).to be_an(Array)
      expect(json_response[:anomalies].map { |a| a[:kind] }).to include("orphan_user")
      orphan_check = json_response[:checks].find { |c| c[:kind] == "orphan_user" }
      expect(orphan_check[:status]).to eq("WARN")
    end

    describe "sources (derived connector health)" do
      def sources
        authenticated_get "/api/v1/organizations/#{organization.id}/billing/health",
                          user: member, organization: organization
        expect_success
        json_response[:sources]
      end

      it "returns an empty list when the organization has no connectors" do
        expect(sources).to eq([])
      end

      it "derives one state per fixture connector with timestamps" do
        revoked = create(:organization_connector, :anthropic, organization: organization)
        revoked.mark_error!("HTTP 401 revoked", error_kind: "auth_revoked")
        generic = create(:organization_connector, organization: organization,
                                                           connector_type: "openai", access_token: "sk-test-openai")
        generic.mark_error!("HTTP 500 upstream")
        pending_connector = create(:organization_connector, :openrouter, organization: organization, last_sync_at: nil)
        quiet = create(:organization_connector, organization: organization, connector_type: "gemini",
                                              access_token: "gem-test-key")
        quiet.mark_synced!
        live = create(:organization_connector, :github_copilot, organization: organization)
        live.mark_synced!
        create(:tool_event, organization: organization, tool_name: "github_copilot", occurred_at: 1.hour.ago)
        gone = create(:organization_connector, :cursor, organization: organization)
        gone.mark_disconnected!

        by_id = sources.index_by { |s| s[:connector_id] }

        expect(by_id.keys).to match_array([ revoked, generic, pending_connector, quiet, live ].map(&:id))
        expect(by_id[revoked.id][:state]).to eq("key_revoked")
        expect(by_id[generic.id][:state]).to eq("error")
        expect(by_id[pending_connector.id][:state]).to eq("data_pending")
        expect(by_id[quiet.id][:state]).to eq("no_usage_detected")
        expect(by_id[quiet.id][:last_sync_at]).to be_present
        expect(by_id[live.id][:state]).to eq("healthy")
        expect(by_id[live.id][:last_event_at]).to be_present
      end

      it "does not list another organization's connectors" do
        create(:organization_connector, :anthropic)
        expect(sources).to eq([])
      end
    end

    it "denies a non-owner member" do
      plain = create(:user)
      create(:organization_membership, user: plain, organization: organization, role: "member")

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/health",
                        user: plain, organization: organization

      expect(response).to have_http_status(:forbidden)
    end

    it "denies a non-member" do
      other_org = create(:organization)

      authenticated_get "/api/v1/organizations/#{other_org.id}/billing/health",
                        user: member, organization: other_org

      expect(response).to have_http_status(:forbidden)
    end
  end
end
