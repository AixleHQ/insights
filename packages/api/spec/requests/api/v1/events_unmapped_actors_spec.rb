# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::Events unmapped_actors/map_actor", type: :request do
  let(:owner) { create(:user) }
  let(:member) { create(:user) }
  let(:organization) { create(:organization) }
  let!(:owner_membership) { create(:organization_membership, user: owner, organization: organization, role: "owner") }
  let!(:member_membership) { create(:organization_membership, user: member, organization: organization, role: "member") }

  describe "GET /api/v1/organizations/:organization_id/events/unmapped_actors" do
    it "returns unattributed connector events grouped by raw identifier for an owner" do
      create(:tool_event, organization: organization, user: nil, tool_name: "github",
             metadata: { "github_author_login" => "octocat" })

      authenticated_get "/api/v1/organizations/#{organization.id}/events/unmapped_actors",
                        user: owner,
                        organization: organization

      expect_success
      expect(json_data.map { |r| r[:identifier] }).to include("octocat")
    end

    it "returns 403 for a plain member" do
      authenticated_get "/api/v1/organizations/#{organization.id}/events/unmapped_actors",
                        user: member,
                        organization: organization

      expect_forbidden
    end
  end

  describe "POST /api/v1/organizations/:organization_id/events/map_actor" do
    let!(:unattributed_event) do
      create(:tool_event, organization: organization, user: nil, tool_name: "github",
             metadata: { "github_author_login" => "octocat" })
    end

    it "creates a UserToolAccount and re-attributes matching events for an owner" do
      expect {
        authenticated_post "/api/v1/organizations/#{organization.id}/events/map_actor",
                           user: owner,
                           organization: organization,
                           params: { tool_name: "github", identifier: "octocat", user_id: member.id }
      }.to change(UserToolAccount, :count).by(1)

      expect(response).to have_http_status(:created)
      account = UserToolAccount.last
      expect(account.tool_name).to eq("github")
      expect(account.external_user_id).to eq("octocat")
      expect(account.organization_membership_id).to eq(member_membership.id)
    end

    it "resolves the historical event once AttributionJob runs" do
      authenticated_post "/api/v1/organizations/#{organization.id}/events/map_actor",
                         user: owner,
                         organization: organization,
                         params: { tool_name: "github", identifier: "octocat", user_id: member.id }

      Ai::CorrelationService.correlate_unattributed(organization: organization, min_confidence: 0.7)

      expect(unattributed_event.reload.user_id).to eq(member.id)
    end

    it "returns 403 for a plain member" do
      authenticated_post "/api/v1/organizations/#{organization.id}/events/map_actor",
                         user: member,
                         organization: organization,
                         params: { tool_name: "github", identifier: "octocat", user_id: member.id }

      expect_forbidden
    end

    it "returns 422 for an unsupported tool_name" do
      authenticated_post "/api/v1/organizations/#{organization.id}/events/map_actor",
                         user: owner,
                         organization: organization,
                         params: { tool_name: "claude_code", identifier: "octocat", user_id: member.id }

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "returns 422 when identifier is blank" do
      authenticated_post "/api/v1/organizations/#{organization.id}/events/map_actor",
                         user: owner,
                         organization: organization,
                         params: { tool_name: "github", identifier: "", user_id: member.id }

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "returns 422 when the identity is already linked to another member" do
      create(:user_tool_account, organization_membership: owner_membership, tool_name: "github", external_user_id: "octocat")

      expect {
        authenticated_post "/api/v1/organizations/#{organization.id}/events/map_actor",
                           user: owner,
                           organization: organization,
                           params: { tool_name: "github", identifier: "octocat", user_id: member.id }
      }.not_to change(UserToolAccount, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to eq("github identity 'octocat' is already linked to another member")
    end

    it "returns 422 when user_id is not a member of the organization" do
      outsider = create(:user)

      authenticated_post "/api/v1/organizations/#{organization.id}/events/map_actor",
                         user: owner,
                         organization: organization,
                         params: { tool_name: "github", identifier: "octocat", user_id: outsider.id }

      expect(response).to have_http_status(:unprocessable_content)
    end
  end
end
