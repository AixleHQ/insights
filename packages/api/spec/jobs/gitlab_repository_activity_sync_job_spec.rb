# frozen_string_literal: true

require "rails_helper"

RSpec.describe GitlabRepositoryActivitySyncJob, type: :job do
  let(:organization) { create(:organization) }
  let(:user) { create(:user, email: "dev@example.com") }
  let!(:membership) { create(:organization_membership, user: user, organization: organization) }
  let(:connector) do
    create(:organization_connector,
      organization: organization,
      connector_type: "gitlab",
      pending_activity_jobs: 1)
  end
  let(:project) { create(:project, organization: organization) }
  let!(:repository) do
    create(:repository,
      organization_connector: connector,
      project: project,
      external_id: "42",
      default_branch: "main")
  end

  let(:synced_at) { 2.days.ago.iso8601 }

  before do
    allow_any_instance_of(Oauth::GitlabProvider).to receive(:fetch_commits).and_return([
      {
        "id" => "abc123",
        "message" => "Fix bug",
        "timestamp" => synced_at,
        "url" => "https://gitlab.com/group/repo/-/commit/abc123",
        "author" => { "name" => "Dev User", "email" => "dev@example.com" },
        "additions" => 10,
        "deletions" => 3,
        "changed_files" => nil
      }
    ])
    allow_any_instance_of(Oauth::GitlabProvider).to receive(:fetch_merge_requests).and_return([
      {
        iid: 7,
        title: "Improve analytics",
        state: "merged",
        updated_at: synced_at,
        web_url: "https://gitlab.com/group/repo/-/merge_requests/7",
        author_username: "devuser"
      }
    ])
    allow_any_instance_of(Oauth::GitlabProvider).to receive(:fetch_pipelines).and_return([
      {
        id: 99,
        status: "success",
        ref: "main",
        updated_at: synced_at,
        web_url: "https://gitlab.com/group/repo/-/pipelines/99",
        sha: "abc123"
      }
    ])
  end

  describe "queue" do
    it "uses the repo_activity queue" do
      expect(described_class.queue_name).to eq("repo_activity")
    end
  end

  describe "#perform" do
    it "creates commit, MR, and pipeline tool events" do
      expect {
        described_class.new.perform(connector.id, repository.id)
      }.to change(ToolEvent, :count).by(3)

      expect(ToolEvent.where(tool_name: "gitlab", event_type: "commit").count).to eq(1)
      expect(ToolEvent.where(tool_name: "gitlab", event_type: "review").count).to eq(1)
      expect(ToolEvent.where(tool_name: "gitlab", event_type: "other").count).to eq(1)
    end

    it "counts the same PR number in two repositories as two PRs" do
      other_repository = create(:repository, organization_connector: connector, project: project,
                                             external_id: "99", full_name: "group/other", default_branch: "main")

      described_class.new.perform(connector.id, repository.id)
      described_class.new.perform(connector.id, other_repository.id)

      reviews = ToolEvent.where(tool_name: "gitlab", event_type: "review")
      expect(reviews.count).to eq(2)
      expect(reviews.pluck(:repository_id)).to contain_exactly(repository.id, other_repository.id)
    end

    it "does not duplicate a PR on re-sync" do
      described_class.new.perform(connector.id, repository.id)

      expect { described_class.new.perform(connector.id, repository.id) }
        .not_to change { ToolEvent.where(tool_name: "gitlab", event_type: "review").count }
    end

    it "records inline line stats on the commit event" do
      described_class.new.perform(connector.id, repository.id)

      commit = ToolEvent.find_by!(tool_name: "gitlab", event_type: "commit")
      expect(commit.metadata).to include("additions" => 10, "deletions" => 3)
      expect(commit.metadata).not_to have_key("lines_partial")
    end

    it "records an explicit zero for a merge commit and keeps it as a commit" do
      allow_any_instance_of(Oauth::GitlabProvider).to receive(:fetch_commits).and_return([
        {
          "id" => "merge1", "message" => "Merge branch", "timestamp" => synced_at,
          "url" => "https://gitlab.com/group/repo/-/commit/merge1",
          "author" => { "name" => "Dev User", "email" => "dev@example.com" },
          "additions" => 12, "deletions" => 0, "changed_files" => nil, "parent_count" => 2
        }
      ])

      described_class.new.perform(connector.id, repository.id)

      commit = ToolEvent.find_by!("metadata->>'sha' = ?", "merge1")
      expect(commit.event_type).to eq("commit")
      expect(commit.metadata).to include("additions" => 0, "deletions" => 0, "changed_files" => 0, "parent_count" => 2)
      expect(commit.metadata).not_to have_key("lines_partial")
    end

    it "marks the commit partial when GitLab omitted stats" do
      allow_any_instance_of(Oauth::GitlabProvider).to receive(:fetch_commits).and_return([
        {
          "id" => "nostats1",
          "message" => "no stats",
          "timestamp" => synced_at,
          "url" => "https://gitlab.com/group/repo/-/commit/nostats1",
          "author" => { "name" => "Dev User", "email" => "dev@example.com" },
          "additions" => nil,
          "deletions" => nil,
          "changed_files" => nil
        }
      ])

      described_class.new.perform(connector.id, repository.id)

      commit = ToolEvent.find_by!("metadata->>'sha' = ?", "nostats1")
      expect(commit.metadata["lines_partial"]).to be(true)
      expect(commit.metadata).not_to have_key("additions")
    end

    context "MR author attribution" do
      def mr_with(**attrs)
        { iid: 7, title: "Improve analytics", state: "merged", updated_at: synced_at,
          web_url: "https://gitlab.com/group/repo/-/merge_requests/7", author_username: "devuser" }.merge(attrs)
      end

      it "attributes an MR whose author username matches the member's linked GitLab identity" do
        create(:user_tool_account, organization_membership: membership, tool_name: "gitlab",
                                   external_username: "DevUser")

        described_class.new.perform(connector.id, repository.id)

        expect(ToolEvent.find_by!(tool_name: "gitlab", event_type: "review").user_id).to eq(user.id)
      end

      it "attributes an MR whose author id matches the member's linked GitLab user id" do
        create(:user_tool_account, organization_membership: membership, tool_name: "gitlab",
                                   external_user_id: "4242")
        allow_any_instance_of(Oauth::GitlabProvider).to receive(:fetch_merge_requests)
          .and_return([ mr_with(author_username: "renamed", author_id: "4242") ])

        described_class.new.perform(connector.id, repository.id)

        expect(ToolEvent.find_by!(tool_name: "gitlab", event_type: "review").user_id).to eq(user.id)
      end

      it "leaves an unmatched author unattributed and counts it in unattributed_prs" do
        create(:user_tool_account, organization_membership: membership, tool_name: "github",
                                   external_username: "devuser") # another tool's identity does not count

        described_class.new.perform(connector.id, repository.id)

        expect(ToolEvent.find_by!(tool_name: "gitlab", event_type: "review").user_id).to be_nil
        query = Scm::ActivityQuery.new(organization: organization, start_date: 7.days.ago.to_date, end_date: Date.current)
        expect(query.unattributed_prs).to eq(1)
      end
    end

    it "persists MR timestamps and buckets the MR by created_at" do
      created = 9.days.ago.change(usec: 0)
      allow_any_instance_of(Oauth::GitlabProvider).to receive(:fetch_merge_requests).and_return([
        { iid: 7, title: "t", state: "merged", created_at: created.iso8601, updated_at: synced_at,
          merged_at: synced_at, closed_at: nil, web_url: "u", author_username: "devuser" }
      ])

      described_class.new.perform(connector.id, repository.id)

      event = ToolEvent.find_by!(tool_name: "gitlab", event_type: "review")
      expect(event.occurred_at).to be_within(1.second).of(created)
      expect(event.metadata).to include("created_at" => created.iso8601, "merged_at" => synced_at, "closed_at" => nil)
    end

    it "marks the repository as synced" do
      described_class.new.perform(connector.id, repository.id)
      expect(repository.reload.last_sync_at).to be_present
    end

    it "uses three separate GitlabProvider instances (parallel fetch)" do
      instance_count = 0
      allow(Oauth::GitlabProvider).to receive(:new).and_wrap_original do |original, *args|
        instance_count += 1
        original.call(*args)
      end

      described_class.new.perform(connector.id, repository.id)

      expect(instance_count).to eq(3)
    end

    context "when it is the last pending job (counter = 1)" do
      it "calls mark_synced! on the connector" do
        connector.update_column(:pending_activity_jobs, 1)
        described_class.new.perform(connector.id, repository.id)
        expect(connector.reload.pending_activity_jobs).to eq(0)
        # mark_synced! sets status to "connected" and updates last_sync_at
        expect(connector.reload.status).to eq("connected")
      end

      it "records a success health snapshot using activity_sync_started_at" do
        connector.update_column(:activity_sync_started_at, 5.minutes.ago)
        connector.update_column(:pending_activity_jobs, 1)

        expect {
          described_class.new.perform(connector.id, repository.id)
        }.to change(ConnectorHealthSnapshot, :count).by(1)

        snapshot = ConnectorHealthSnapshot.last
        expect(snapshot.status).to eq("success")
        expect(snapshot.sync_duration_ms).to be > 0
      end
    end

    context "when sync_pull_requests is disabled" do
      before { connector.update_column(:config, { "sync_pull_requests" => false }) }

      it "skips MR ingestion but still creates commit and pipeline events" do
        expect {
          described_class.new.perform(connector.id, repository.id)
        }.to change(ToolEvent, :count).by(2)

        expect(ToolEvent.where(tool_name: "gitlab", event_type: "review").count).to eq(0)
        expect(ToolEvent.where(tool_name: "gitlab", event_type: "commit").count).to eq(1)
        expect(ToolEvent.where(tool_name: "gitlab", event_type: "other").count).to eq(1)
      end
    end

    context "when there are still other pending jobs (counter > 1)" do
      it "decrements the counter without calling mark_synced!" do
        connector.update_column(:pending_activity_jobs, 3)
        described_class.new.perform(connector.id, repository.id)
        expect(connector.reload.pending_activity_jobs).to eq(2)
        expect(connector.reload.last_sync_at).to be_nil
      end

      it "does not record a health snapshot" do
        connector.update_column(:pending_activity_jobs, 3)

        expect {
          described_class.new.perform(connector.id, repository.id)
        }.not_to change(ConnectorHealthSnapshot, :count)
      end
    end

    context "when the provider raises" do
      it "does not decrement on an intermediate failure" do
        connector.update_columns(pending_activity_jobs: 2, activity_sync_started_at: Time.current, last_error: nil)
        token = ConnectorActivityCounter.sync_run_token(connector.reload.activity_sync_started_at)
        allow_any_instance_of(Oauth::GitlabProvider).to receive(:fetch_commits).and_raise(StandardError, "502")

        expect {
          described_class.perform_now(connector.id, repository.id, token)
        }.to have_enqueued_job(described_class)

        expect(connector.reload.pending_activity_jobs).to eq(2)
        expect(connector.reload.last_sync_at).to be_nil
      end
    end
  end
end
