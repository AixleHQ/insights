# frozen_string_literal: true

require "rails_helper"

RSpec.describe BitbucketRepositoryActivitySyncJob, type: :job do
  let(:organization) { create(:organization) }
  let(:user) { create(:user, email: "dev@example.com") }
  let!(:membership) { create(:organization_membership, user: user, organization: organization) }
  let(:connector) do
    create(:organization_connector,
      organization: organization,
      connector_type: "bitbucket",
      pending_activity_jobs: 1)
  end
  let(:project) { create(:project, organization: organization) }
  let!(:repository) do
    create(:repository,
      organization_connector: connector,
      project: project,
      external_id: "{repo-uuid}",
      full_name: "workspace/repo",
      default_branch: "main")
  end

  let(:synced_at) { 2.days.ago.iso8601 }

  before do
    allow_any_instance_of(Oauth::BitbucketProvider).to receive(:ensure_fresh_token!)

    allow_any_instance_of(Oauth::BitbucketProvider).to receive(:fetch_commits).and_return([
      {
        "id" => "abc123",
        "message" => "Fix bug",
        "timestamp" => synced_at,
        "url" => "https://bitbucket.org/workspace/repo/commits/abc123",
        "author" => { "name" => "Dev User", "email" => "dev@example.com", "account_id" => "557058:abc-123", "uuid" => "{abc-123}" }
      }
    ])
    allow_any_instance_of(Oauth::BitbucketProvider).to receive(:fetch_diffstat)
      .and_return(additions: 10, deletions: 3, changed_files: 2)
    allow_any_instance_of(Oauth::BitbucketProvider).to receive(:fetch_pull_requests).and_return([
      {
        id: 7,
        title: "Improve analytics",
        state: "MERGED",
        updated_at: synced_at,
        web_url: "https://bitbucket.org/workspace/repo/pull-requests/7",
        author_username: "devuser"
      }
    ])
    allow_any_instance_of(Oauth::BitbucketProvider).to receive(:fetch_pipelines).and_return([
      {
        id: "{pipeline-uuid}",
        status: "COMPLETED",
        ref: "main",
        updated_at: synced_at,
        web_url: "https://bitbucket.org/workspace/repo/pipelines/results/12",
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
    it "creates commit, PR, and pipeline tool events" do
      expect {
        described_class.new.perform(connector.id, repository.id)
      }.to change(ToolEvent, :count).by(3)

      expect(ToolEvent.where(tool_name: "bitbucket", event_type: "commit").count).to eq(1)
      expect(ToolEvent.where(tool_name: "bitbucket", event_type: "review").count).to eq(1)
      expect(ToolEvent.where(tool_name: "bitbucket", event_type: "other").count).to eq(1)
    end

    it "counts the same PR number in two repositories as two PRs" do
      other_repository = create(:repository, organization_connector: connector, project: project,
                                             external_id: "{other-uuid}", full_name: "group/other", default_branch: "main")

      described_class.new.perform(connector.id, repository.id)
      described_class.new.perform(connector.id, other_repository.id)

      reviews = ToolEvent.where(tool_name: "bitbucket", event_type: "review")
      expect(reviews.count).to eq(2)
      expect(reviews.pluck(:repository_id)).to contain_exactly(repository.id, other_repository.id)
    end

    it "does not duplicate a PR on re-sync" do
      described_class.new.perform(connector.id, repository.id)

      expect { described_class.new.perform(connector.id, repository.id) }
        .not_to change { ToolEvent.where(tool_name: "bitbucket", event_type: "review").count }
    end

    it "merges diffstat line stats into the commit event" do
      described_class.new.perform(connector.id, repository.id)

      commit = ToolEvent.find_by!(tool_name: "bitbucket", event_type: "commit")
      expect(commit.metadata).to include("additions" => 10, "deletions" => 3, "changed_files" => 2)
      expect(commit.metadata).not_to have_key("lines_partial")
    end

    it "records an explicit zero for a merge commit without a diffstat call" do
      allow_any_instance_of(Oauth::BitbucketProvider).to receive(:fetch_commits).and_return([
        {
          "id" => "merge1", "message" => "Merged in feature", "timestamp" => synced_at,
          "url" => "https://bitbucket.org/workspace/repo/commits/merge1",
          "author" => { "name" => "Dev User", "email" => "dev@example.com" }, "parent_count" => 2
        }
      ])
      expect_any_instance_of(Oauth::BitbucketProvider).not_to receive(:fetch_diffstat)

      described_class.new.perform(connector.id, repository.id)

      commit = ToolEvent.find_by!("metadata->>'sha' = ?", "merge1")
      expect(commit.metadata).to include("additions" => 0, "deletions" => 0, "changed_files" => 0, "parent_count" => 2)
      expect(commit.metadata).not_to have_key("lines_partial")
    end

    it "marks a commit partial when its diffstat call fails" do
      allow_any_instance_of(Oauth::BitbucketProvider).to receive(:fetch_diffstat)
        .and_raise(Oauth::BitbucketApiError, "500")

      described_class.new.perform(connector.id, repository.id)

      commit = ToolEvent.find_by!(tool_name: "bitbucket", event_type: "commit")
      expect(commit.metadata["lines_partial"]).to be(true)
      expect(commit.metadata).not_to have_key("additions")
    end

    it "stops calling diffstat once the per-repo budget is exhausted" do
      commits = Array.new(3) do |i|
        {
          "id" => "sha#{i}",
          "message" => "c#{i}",
          "timestamp" => synced_at,
          "url" => "https://bitbucket.org/workspace/repo/commits/sha#{i}",
          "author" => { "name" => "Dev User", "email" => "dev@example.com" }
        }
      end
      allow_any_instance_of(Oauth::BitbucketProvider).to receive(:fetch_commits).and_return(commits)
      stub_const("#{described_class}::MAX_STATS_CALLS_PER_REPO", 2)

      described_class.new.perform(connector.id, repository.id)

      partial = ToolEvent.find_by!("metadata->>'sha' = ?", "sha2")
      expect(partial.metadata["lines_partial"]).to be(true)
      expect(partial.metadata).not_to have_key("additions")
    end

    it "keeps diffstat stats measured on an earlier run and spends the budget only on commits without them" do
      commits = Array.new(3) do |i|
        { "id" => "sha#{i}", "message" => "c#{i}", "timestamp" => synced_at,
          "author" => { "name" => "Dev User", "email" => "dev@example.com" } }
      end
      allow_any_instance_of(Oauth::BitbucketProvider).to receive(:fetch_commits).and_return(commits)
      called = []
      allow_any_instance_of(Oauth::BitbucketProvider).to receive(:fetch_diffstat) do |_provider, _ws, _slug, sha|
        called << sha
        { additions: 10, deletions: 3, changed_files: 2, calls: 1 }
      end
      stub_const("#{described_class}::MAX_STATS_CALLS_PER_REPO", 2)

      described_class.new.perform(connector.id, repository.id)
      connector.update_column(:pending_activity_jobs, 1)
      described_class.new.perform(connector.id, repository.id)

      expect(called).to eq(%w[sha0 sha1 sha2])
      %w[sha0 sha1 sha2].each do |sha|
        metadata = ToolEvent.find_by!("metadata->>'sha' = ?", sha).metadata
        expect(metadata).to include("additions" => 10, "deletions" => 3)
        expect(metadata).not_to have_key("lines_partial")
      end
    end

    it "stores a commit whose diffstat has more pages than the bound as lines_partial, never a truncated exact count" do
      allow_any_instance_of(Oauth::BitbucketProvider).to receive(:fetch_diffstat)
        .and_return(additions: 500, deletions: 20, changed_files: 500, calls: 5, lines_partial: true)

      described_class.new.perform(connector.id, repository.id)

      commit = ToolEvent.find_by!(tool_name: "bitbucket", event_type: "commit")
      expect(commit.metadata["lines_partial"]).to be(true)
      expect(commit.metadata).not_to have_key("additions")
    end

    it "charges every diffstat page against the per-repo budget" do
      commits = Array.new(2) do |i|
        { "id" => "sha#{i}", "message" => "c#{i}", "timestamp" => synced_at,
          "author" => { "name" => "Dev User", "email" => "dev@example.com" } }
      end
      allow_any_instance_of(Oauth::BitbucketProvider).to receive(:fetch_commits).and_return(commits)
      allow_any_instance_of(Oauth::BitbucketProvider).to receive(:fetch_diffstat)
        .and_return(additions: 120, deletions: 0, changed_files: 120, calls: 2)
      stub_const("#{described_class}::MAX_STATS_CALLS_PER_REPO", 2)

      described_class.new.perform(connector.id, repository.id)

      expect(ToolEvent.find_by!("metadata->>'sha' = ?", "sha0").metadata).to include("additions" => 120)
      expect(ToolEvent.find_by!("metadata->>'sha' = ?", "sha1").metadata["lines_partial"]).to be(true)
    end

    context "PR author attribution" do
      def pr_with(**attrs)
        { id: 7, title: "Improve analytics", state: "MERGED", updated_at: synced_at,
          web_url: "https://bitbucket.org/workspace/repo/pull-requests/7", author_username: "devuser" }.merge(attrs)
      end

      it "attributes a PR whose author account_id matches a commit by a member (commit path)" do
        allow_any_instance_of(Oauth::BitbucketProvider).to receive(:fetch_pull_requests)
          .and_return([ pr_with(author_account_id: "557058:abc-123") ])

        described_class.new.perform(connector.id, repository.id)

        expect(ToolEvent.find_by!(tool_name: "bitbucket", event_type: "review").user_id).to eq(user.id)
      end

      it "attributes a PR whose author uuid matches the member's linked Bitbucket identity" do
        create(:user_tool_account, organization_membership: membership, tool_name: "bitbucket",
                                   external_user_id: "{LINKED-UUID}")
        allow_any_instance_of(Oauth::BitbucketProvider).to receive(:fetch_pull_requests)
          .and_return([ pr_with(author_account_id: "557058:other", author_uuid: "{linked-uuid}") ])

        described_class.new.perform(connector.id, repository.id)

        expect(ToolEvent.find_by!(tool_name: "bitbucket", event_type: "review").user_id).to eq(user.id)
      end

      it "leaves an unmatched author unattributed and counts it in unattributed_prs" do
        allow_any_instance_of(Oauth::BitbucketProvider).to receive(:fetch_pull_requests)
          .and_return([ pr_with(author_account_id: "557058:stranger", author_uuid: "{stranger}") ])

        described_class.new.perform(connector.id, repository.id)

        expect(ToolEvent.find_by!(tool_name: "bitbucket", event_type: "review").user_id).to be_nil
        query = Scm::ActivityQuery.new(organization: organization, start_date: 7.days.ago.to_date, end_date: Date.current)
        expect(query.unattributed_prs).to eq(1)
      end
    end

    it "persists PR timestamps and buckets the PR by created_at" do
      created = 9.days.ago.change(usec: 0)
      allow_any_instance_of(Oauth::BitbucketProvider).to receive(:fetch_pull_requests).and_return([
        { id: 7, title: "t", state: "MERGED", created_at: created.iso8601, updated_at: synced_at,
          merged_at: synced_at, closed_at: synced_at, web_url: "u", author_username: "devuser" }
      ])

      described_class.new.perform(connector.id, repository.id)

      event = ToolEvent.find_by!(tool_name: "bitbucket", event_type: "review")
      expect(event.occurred_at).to be_within(1.second).of(created)
      expect(event.metadata).to include("created_at" => created.iso8601, "merged_at" => synced_at, "closed_at" => synced_at)
    end

    it "captures Bitbucket's resolved author account_id/uuid (AIX-637 tier 1)" do
      described_class.new.perform(connector.id, repository.id)

      event = ToolEvent.where(tool_name: "bitbucket", event_type: "commit").first
      expect(event.metadata["bitbucket_author_account_id"]).to eq("557058:abc-123")
      expect(event.metadata["bitbucket_author_uuid"]).to eq("{abc-123}")
    end

    it "marks the repository as synced" do
      described_class.new.perform(connector.id, repository.id)
      expect(repository.reload.last_sync_at).to be_present
    end

    it "uses three separate BitbucketProvider instances (parallel fetch)" do
      instance_count = 0
      allow(Oauth::BitbucketProvider).to receive(:new).and_wrap_original do |original, *args|
        instance_count += 1
        original.call(*args)
      end

      described_class.new.perform(connector.id, repository.id)

      # prewarm + 3 parallel instances = 4 total
      expect(instance_count).to eq(4)
    end

    context "when it is the last pending job (counter = 1)" do
      it "calls mark_synced! on the connector" do
        connector.update_column(:pending_activity_jobs, 1)
        described_class.new.perform(connector.id, repository.id)
        expect(connector.reload.pending_activity_jobs).to eq(0)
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

    context "when sync_pull_requests is disabled" do
      before { connector.update_column(:config, { "sync_pull_requests" => false }) }

      it "skips PR ingestion but still creates commit and pipeline events" do
        expect {
          described_class.new.perform(connector.id, repository.id)
        }.to change(ToolEvent, :count).by(2)

        expect(ToolEvent.where(tool_name: "bitbucket", event_type: "review").count).to eq(0)
        expect(ToolEvent.where(tool_name: "bitbucket", event_type: "commit").count).to eq(1)
        expect(ToolEvent.where(tool_name: "bitbucket", event_type: "other").count).to eq(1)
      end
    end

    context "when repository full_name is invalid" do
      before { repository.update_column(:full_name, "invalid-no-slash") }

      it "skips the repository and still decrements the counter" do
        connector.update_column(:pending_activity_jobs, 1)

        expect {
          described_class.new.perform(connector.id, repository.id)
        }.not_to change(ToolEvent, :count)

        expect(connector.reload.pending_activity_jobs).to eq(0)
      end
    end

    context "when the provider raises" do
      it "does not decrement on an intermediate failure" do
        connector.update_columns(pending_activity_jobs: 2, activity_sync_started_at: Time.current, last_error: nil)
        token = ConnectorActivityCounter.sync_run_token(connector.reload.activity_sync_started_at)
        allow_any_instance_of(Oauth::BitbucketProvider).to receive(:fetch_commits).and_raise(StandardError, "502")

        expect {
          described_class.perform_now(connector.id, repository.id, token)
        }.to have_enqueued_job(described_class)

        expect(connector.reload.pending_activity_jobs).to eq(2)
        expect(connector.reload.last_sync_at).to be_nil
      end
    end
  end
end
