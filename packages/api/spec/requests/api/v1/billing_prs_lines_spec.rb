# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::Billing PRs and lines", type: :request do
  let(:user) { create(:user) }
  let(:organization) { create(:organization) }
  let!(:membership) { create(:organization_membership, user: user, organization: organization, role: "owner") }
  let(:project) { create(:project, organization: organization) }
  let(:today) { Date.current }

  def review(user: nil, project: nil, day: today, tool_name: "github")
    create(:tool_event, :review,
           organization: organization, user: user, project: project, tool_name: tool_name,
           occurred_at: day.to_time(:utc) + 12.hours)
  end

  def commit_with_lines(user: nil, project: nil, day: today, additions: nil, deletions: nil, partial: false)
    metadata = { "sha" => SecureRandom.hex(20) }
    metadata["additions"] = additions unless additions.nil?
    metadata["deletions"] = deletions unless deletions.nil?
    metadata["lines_partial"] = true if partial
    create(:tool_event, :commit,
           organization: organization, user: user, project: project,
           occurred_at: day.to_time(:utc) + 12.hours, metadata: metadata)
  end

  describe "GET /billing/prs_by_user" do
    it "returns per-user PR counts and the unattributed bucket" do
      review(user: user, project: project)
      review(user: user, project: project, tool_name: "gitlab")
      review(user: nil, project: project) # unattributed

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/prs_by_user",
                        user: user, organization: organization

      expect_success
      expect(json_data.first).to include(user_id: user.id, name: user.name, pr_count: 2)
      expect(json_response[:unattributed_prs]).to eq(1)
    end

    it "denies access to an organization the user does not belong to" do
      other_org = create(:organization)
      authenticated_get "/api/v1/organizations/#{other_org.id}/billing/prs_by_user",
                        user: user, organization: other_org

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "GET /billing/prs_by_project" do
    it "returns per-project PR counts and the no_project bucket" do
      review(user: user, project: project)
      review(user: user, project: project, tool_name: "bitbucket")
      review(user: user, project: nil) # no project

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/prs_by_project",
                        user: user, organization: organization

      expect_success
      expect(json_data.first).to include(project_id: project.id, name: project.name, pr_count: 2)
      expect(json_response[:no_project_prs]).to eq(1)
    end
  end

  describe "GET /billing/lines_by_user" do
    it "returns summed additions/deletions per member and the unattributed bucket" do
      commit_with_lines(user: user, project: project, additions: 10, deletions: 3)
      commit_with_lines(user: user, project: project, additions: 5, deletions: 2)
      commit_with_lines(user: nil, project: project, additions: 8, deletions: 2) # unattributed

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/lines_by_user",
                        user: user, organization: organization

      expect_success
      expect(json_data.first).to include(user_id: user.id, additions: 15, deletions: 5,
                                         changed_lines: 20, commit_count: 2, partial: false)
      expect(json_response[:unattributed_lines]).to include(additions: 8, deletions: 2, changed_lines: 10)
    end

    it "flags partial rows from budget-exhausted commits" do
      commit_with_lines(user: user, project: project, additions: 4, deletions: 1)
      commit_with_lines(user: user, project: project, partial: true)

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/lines_by_user",
                        user: user, organization: organization

      expect_success
      expect(json_data.first).to include(changed_lines: 5, partial: true)
    end

    it "flags the unattributed bucket partial when one of its commits has no stats" do
      commit_with_lines(user: nil, project: project, additions: 3, deletions: 0)
      commit_with_lines(user: nil, project: project, partial: true)

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/lines_by_user",
                        user: user, organization: organization

      expect_success
      expect(json_response[:unattributed_lines]).to include(changed_lines: 3, partial: true)
    end
  end

  describe "GET /billing/lines_by_project" do
    it "returns summed additions/deletions per project and the no_project bucket" do
      commit_with_lines(user: user, project: project, additions: 10, deletions: 3)
      commit_with_lines(user: user, project: nil, additions: 6, deletions: 1) # no project

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/lines_by_project",
                        user: user, organization: organization

      expect_success
      expect(json_data.first).to include(project_id: project.id, name: project.name,
                                         additions: 10, deletions: 3, changed_lines: 13)
      expect(json_response[:no_project_lines]).to include(additions: 6, deletions: 1, changed_lines: 7, partial: false)
    end
  end

  describe "merge commits synced from GitHub (+2, +12 PR commit, +12 merge commit)" do
    let(:connector) do
      create(:organization_connector, organization: organization, connector_type: "github", pending_activity_jobs: 1)
    end
    let(:repository) do
      create(:repository, organization_connector: connector, project: project,
                          external_id: "42", full_name: "org/repo", default_branch: "main")
    end
    let(:provider) { instance_double(Oauth::GithubProvider) }

    before do
      commits = [ [ "base1", 2, 1 ], [ "pr1", 12, 1 ], [ "merge1", 12, 2 ] ].map do |sha, _additions, parents|
        { "id" => sha, "timestamp" => Time.current.iso8601, "message" => sha,
          "author" => { "name" => user.name, "email" => user.email },
          "url" => "https://github.com/org/repo/commit/#{sha}", "parent_count" => parents }
      end
      allow(Oauth::BaseProvider).to receive(:for).with(connector).and_return(provider)
      allow(provider).to receive(:fetch_commits).and_return(commits)
      allow(provider).to receive(:fetch_pull_requests).and_return([])
      allow(provider).to receive(:fetch_commit_stats) do |_repo, sha|
        { additions: { "base1" => 2, "pr1" => 12, "merge1" => 12 }.fetch(sha), deletions: 0, changed_files: 1 }
      end
      GithubRepositoryActivitySyncJob.new.perform(connector.id, repository.id)
    end

    it "shows 14 changed lines per project and 14 lines over 3 commits per user" do
      authenticated_get "/api/v1/organizations/#{organization.id}/billing/lines_by_user",
                        user: user, organization: organization
      expect_success
      expect(json_data.first).to include(user_id: user.id, changed_lines: 14, commit_count: 3)

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/lines_by_project",
                        user: user, organization: organization
      expect_success
      expect(json_data.first).to include(project_id: project.id, changed_lines: 14)
    end
  end

  describe "GET /billing/features_by_project" do
    def feature_commit(message:, user: nil, project: nil, additions: nil, deletions: nil)
      meta = { "sha" => SecureRandom.hex(20), "message" => message }
      meta["additions"] = additions unless additions.nil?
      meta["deletions"] = deletions unless deletions.nil?
      create(:tool_event, :commit, organization: organization, user: user, project: project,
                                   occurred_at: today.to_time(:utc) + 12.hours, metadata: meta)
    end

    it "returns per-ref activity with exact participants and no spend" do
      feature_commit(message: "feat: [AIX-781] a", user: user, project: project, additions: 90, deletions: 10)
      create(:tool_event, :review, organization: organization, user: user, project: project,
                                   occurred_at: today.to_time(:utc) + 12.hours,
                                   metadata: { "pr_number" => 7, "pr_title" => "[AIX-781] PR" })

      authenticated_get "/api/v1/organizations/#{organization.id}/billing/features_by_project?project_id=#{project.id}",
                        user: user, organization: organization

      expect_success
      row = json_data.first
      expect(row).to include(ref: "AIX-781", commits: 1, prs: 1, changed_lines: 100,
                             lines_partial: false)
      expect(row.keys).not_to include(:spend_usd, :spend_is_estimate)
      expect(row[:participants].first).to include(user_id: user.id, commits: 1, prs: 1)
    end

    it "requires project_id" do
      authenticated_get "/api/v1/organizations/#{organization.id}/billing/features_by_project",
                        user: user, organization: organization

      expect(response).to have_http_status(:bad_request)
    end

    it "denies access to an organization the user does not belong to" do
      other_org = create(:organization)
      authenticated_get "/api/v1/organizations/#{other_org.id}/billing/features_by_project?project_id=#{project.id}",
                        user: user, organization: other_org

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "role-based denial on every new endpoint" do
    let(:plain_member) { create(:user) }

    before { create(:organization_membership, user: plain_member, organization: organization, role: "member") }

    %w[prs_by_user prs_by_project lines_by_user lines_by_project features_by_project].each do |endpoint|
      it "returns 403 for a plain member on /billing/#{endpoint}" do
        authenticated_get "/api/v1/organizations/#{organization.id}/billing/#{endpoint}?project_id=#{project.id}",
                          user: plain_member, organization: organization

        expect(response).to have_http_status(:forbidden)
      end

      it "returns 200 for an owner on /billing/#{endpoint}" do
        authenticated_get "/api/v1/organizations/#{organization.id}/billing/#{endpoint}?project_id=#{project.id}",
                          user: user, organization: organization

        expect(response).to have_http_status(:ok)
      end
    end
  end
end
