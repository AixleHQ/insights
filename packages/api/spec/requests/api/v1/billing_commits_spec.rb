# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::Billing commits", type: :request do
  let(:user) { create(:user) }
  let(:organization) { create(:organization) }
  let!(:membership) { create(:organization_membership, user: user, organization: organization, role: "owner") }
  let(:project) { create(:project, organization: organization) }
  let(:today) { Date.current }

  def commit(user: nil, project: nil, day: today, tool_name: "github")
    create(:tool_event, :commit,
           organization: organization, user: user, project: project, tool_name: tool_name,
           occurred_at: day.to_time(:utc) + 12.hours)
  end

  describe "GET /billing/commits" do
    it "returns commit counts per day plus unattributed/no_project buckets" do
      commit(user: user, project: project, day: today)
      commit(user: user, project: project, day: today - 1)
      commit(user: nil, project: project, day: today)   # unattributed
      commit(user: user, project: nil, day: today)      # no project

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/commits",
                        user: user, organization: organization

      expect_success
      entry = json_data.find { |r| r[:date] == today.iso8601 }
      expect(entry[:commit_count]).to eq(3)
      expect(json_response[:unattributed_commits]).to eq(1)
      expect(json_response[:no_project_commits]).to eq(1)
    end

    it "narrows the series with ?project_id" do
      other_project = create(:project, organization: organization)
      commit(user: user, project: project, day: today)
      commit(user: user, project: other_project, day: today)

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/commits",
                        user: user, organization: organization,
                        params: { project_id: project.id }

      expect_success
      expect(json_data.sum { |r| r[:commit_count] }).to eq(1)
    end

    it "denies access to an organization the user does not belong to" do
      other_org = create(:organization)
      authenticated_get "/api/v1/organizations/#{other_org.id}/billing/commits",
                        user: user, organization: other_org

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "GET /billing/commits_by_project" do
    it "returns per-project commit counts sorted by count" do
      commit(user: user, project: project, day: today)
      commit(user: user, project: project, day: today - 1)
      commit(user: user, project: nil, day: today)

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/commits_by_project",
                        user: user, organization: organization

      expect_success
      expect(json_data.first).to include(project_id: project.id, name: project.name, commit_count: 2)
      expect(json_response[:no_project_commits]).to eq(1)
    end
  end

  describe "GET /billing/commits_by_user" do
    it "returns per-user commit counts and the unattributed bucket" do
      commit(user: user, project: project, day: today)
      commit(user: nil, project: project, day: today)

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/commits_by_user",
                        user: user, organization: organization

      expect_success
      expect(json_data.first).to include(user_id: user.id, name: user.name, commit_count: 1)
      expect(json_response[:unattributed_commits]).to eq(1)
    end
  end
end
