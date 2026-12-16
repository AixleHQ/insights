# frozen_string_literal: true

require "rails_helper"

RSpec.describe GitlabSyncJob, type: :job do
  let(:organization) { create(:organization) }
  let(:user) { create(:user, email: "dev@example.com") }
  let!(:membership) { create(:organization_membership, user: user, organization: organization) }
  let(:connector) { create(:organization_connector, organization: organization, connector_type: "gitlab") }
  let(:project) { create(:project, organization: organization) }
  let!(:repository) { create(:repository, organization_connector: connector, project: project, external_id: "42") }

  let(:synced_at) { 2.days.ago.iso8601 }

  let(:stub_commits) do
    [
      {
        "id" => "abc123",
        "message" => "Fix bug",
        "timestamp" => synced_at,
        "url" => "https://gitlab.com/group/repo/-/commit/abc123",
        "author" => { "name" => "Dev User", "email" => "dev@example.com" }
      }
    ]
  end

  let(:stub_mrs) do
    [
      {
        iid: 7,
        title: "Improve analytics",
        state: "merged",
        updated_at: synced_at,
        web_url: "https://gitlab.com/group/repo/-/merge_requests/7",
        author_username: "devuser"
      }
    ]
  end

  let(:stub_pipelines) do
    [
      {
        id: 99,
        status: "success",
        ref: "main",
        updated_at: synced_at,
        web_url: "https://gitlab.com/group/repo/-/pipelines/99",
        sha: "abc123"
      }
    ]
  end

  # Stubs the fetch_repositories call on the provider returned by BaseProvider.for
  # and stubs the three per-repo fetch calls on any GitlabProvider instance
  # (each parallel future creates its own instance).
  def stub_gitlab_provider
    base_provider = instance_double(Oauth::GitlabProvider)
    allow(Oauth::BaseProvider).to receive(:for).with(connector).and_return(base_provider)
    allow(base_provider).to receive(:fetch_repositories).with(all_pages: true).and_return([
      {
        external_id: "42",
        name: "repo",
        full_name: "group/repo",
        html_url: "https://gitlab.com/group/repo",
        default_branch: "main",
        is_private: true,
        description: "GitLab repo"
      }
    ])

    allow_any_instance_of(Oauth::GitlabProvider).to receive(:fetch_commits).and_return(stub_commits)
    allow_any_instance_of(Oauth::GitlabProvider).to receive(:fetch_merge_requests).and_return(stub_mrs)
    allow_any_instance_of(Oauth::GitlabProvider).to receive(:fetch_pipelines).and_return(stub_pipelines)
  end

  describe "#perform — sync action" do
    before { stub_gitlab_provider }

    it "upserts repository metadata for each fetched project" do
      described_class.new.perform(connector.id, "sync")
      expect(repository.reload.full_name).to eq("group/repo")
    end

    it "does not create tool events directly (delegated to child jobs)" do
      expect {
        described_class.new.perform(connector.id, "sync")
      }.not_to change(ToolEvent, :count)
    end

    it "enqueues one GitlabRepositoryActivitySyncJob per repository on the repo_activity queue" do
      described_class.new.perform(connector.id, "sync")

      token = ConnectorActivityCounter.sync_run_token(connector.reload.activity_sync_started_at)
      expect(GitlabRepositoryActivitySyncJob).to have_been_enqueued
        .with(connector.id, repository.id, token)
        .on_queue("repo_activity")
    end

    it "sets pending_activity_jobs counter on the connector" do
      described_class.new.perform(connector.id, "sync")
      expect(connector.reload.pending_activity_jobs).to eq(1)
    end

    it "does not call mark_synced! immediately (deferred to child jobs)" do
      allow(connector).to receive(:mark_synced!).and_call_original
      described_class.new.perform(connector.id, "sync")
      expect(connector).not_to have_received(:mark_synced!)
    end

    it "sets activity_sync_started_at on the connector at sync start" do
      described_class.new.perform(connector.id, "sync")
      expect(connector.reload.activity_sync_started_at).to be_present
    end

    context "when there are no repositories to fan out" do
      before do
        base_provider = instance_double(Oauth::GitlabProvider)
        allow(Oauth::BaseProvider).to receive(:for).with(connector).and_return(base_provider)
        allow(base_provider).to receive(:fetch_repositories).with(all_pages: true).and_return([])
        Repository.where(organization_connector: connector).delete_all
      end

      it "marks the connector synced inline without enqueueing child jobs" do
        expect {
          described_class.new.perform(connector.id, "sync")
        }.to have_enqueued_job(GitlabRepositoryActivitySyncJob).exactly(0).times

        expect(connector.reload.last_sync_at).to be_present
      end
    end
  end

  describe "#perform — webhook push action" do
    let(:push_payload) do
      {
        "project_id" => 42,
        "commits" => [
          {
            "id" => "abc123",
            "message" => "Fix bug",
            "timestamp" => Time.current.iso8601,
            "url" => "https://gitlab.com/group/repo/-/commit/abc123",
            "author" => { "name" => "Dev User", "email" => "dev@example.com" }
          }
        ]
      }
    end

    it "sets user_id on commit event when author email matches an org member" do
      expect {
        described_class.new.perform(connector.id, "webhook", {
          "event_type" => "Push Hook",
          "payload" => push_payload
        })
      }.to change(ToolEvent, :count).by(1)

      event = ToolEvent.where(tool_name: "gitlab", event_type: "commit")
        .where("metadata ->> 'sha' = ?", "abc123")
        .first
      expect(event).to have_attributes(ingest_channel: "webhook", schema_version: "v2", principal_resolution: "inferred")
      expect(event.user_id).to eq(user.id)
      expect(event.tool_name).to eq("gitlab")
    end

    it "does not record a health snapshot (webhook action bypasses health tracking)" do
      expect {
        described_class.new.perform(connector.id, "webhook", {
          "event_type" => "Push Hook",
          "payload" => push_payload
        })
      }.not_to change(ConnectorHealthSnapshot, :count)
    end
  end

  describe "#perform — webhook merge request gating" do
    let(:mr_payload) do
      {
        "project" => { "id" => 42 },
        "object_attributes" => {
          "iid" => 11,
          "title" => "MR title",
          "state" => "opened",
          "updated_at" => Time.current.iso8601,
          "url" => "https://gitlab.com/group/repo/-/merge_requests/11"
        },
        "user" => { "username" => "devuser" }
      }
    end

    it "skips merge request events when sync_pull_requests is false" do
      connector.update!(config: { "sync_pull_requests" => false })

      expect {
        described_class.new.perform(connector.id, "webhook", {
          "event_type" => "Merge Request Hook",
          "payload" => mr_payload
        })
      }.not_to change(ToolEvent, :count)
    end

    it "attributes the MR to its author (object_attributes.author_id) through the linked GitLab identity" do
      create(:user_tool_account, organization_membership: membership, tool_name: "gitlab", external_user_id: "77")
      created = 4.days.ago.change(usec: 0)
      payload = mr_payload.deep_merge(
        "object_attributes" => { "author_id" => 77, "created_at" => created.iso8601 },
        "user" => { "id" => 99, "username" => "reviewer" } # the actor is a reviewer, not the author
      )

      described_class.new.perform(connector.id, "webhook", { "event_type" => "Merge Request Hook", "payload" => payload })

      event = ToolEvent.find_by!(tool_name: "gitlab", event_type: "review")
      expect(event.user_id).to eq(user.id)
      expect(event.occurred_at).to be_within(1.second).of(created)
      expect(event.metadata["author"]).to be_nil # never record the actor as the author
    end

    it "leaves an unmatched MR author unattributed" do
      described_class.new.perform(connector.id, "webhook", { "event_type" => "Merge Request Hook", "payload" => mr_payload })

      expect(ToolEvent.find_by!(tool_name: "gitlab", event_type: "review").user_id).to be_nil
    end
  end

  describe "#perform — health snapshot error handling" do
    it "records a failure snapshot when sync raises StandardError" do
      allow(Oauth::BaseProvider).to receive(:for).with(connector).and_raise(RuntimeError, "API down")

      expect {
        described_class.new.perform(connector.id, "sync")
      }.to raise_error(RuntimeError, "API down")

      snapshot = ConnectorHealthSnapshot.last
      expect(snapshot).to be_present
      expect(snapshot.status).to eq("failure")
      expect(snapshot.error_message).to eq("API down")
    end
  end
end
