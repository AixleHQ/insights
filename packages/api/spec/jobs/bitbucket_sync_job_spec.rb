require "rails_helper"

RSpec.describe BitbucketSyncJob, type: :job do
  let(:organization) { create(:organization) }
  let(:user) { create(:user, email: "dev@example.com") }
  let!(:membership) { create(:organization_membership, user: user, organization: organization) }
  let(:connector) { create(:organization_connector, organization: organization, connector_type: "bitbucket") }
  let(:project) { create(:project, organization: organization) }
  let!(:repository) do
    create(
      :repository,
      organization_connector: connector,
      project: project,
      external_id: "{repo-uuid}",
      full_name: "workspace/repo"
    )
  end

  describe "#perform — sync action" do
    let(:provider) { instance_double(Oauth::BitbucketProvider) }
    let(:synced_at) { 2.days.ago.iso8601 }

    before do
      allow(Oauth::BaseProvider).to receive(:for).with(connector).and_return(provider)
      allow(provider).to receive(:fetch_repositories).with(all_pages: true).and_return([
        {
          external_id: "{repo-uuid}",
          name: "repo",
          full_name: "workspace/repo",
          html_url: "https://bitbucket.org/workspace/repo",
          clone_url: "https://bbuser@bitbucket.org/workspace/repo.git",
          default_branch: "main",
          is_private: true,
          description: "Bitbucket repo"
        }
      ])
      allow(provider).to receive(:ensure_fresh_token!)
      allow_any_instance_of(Oauth::BitbucketProvider).to receive(:fetch_commits).and_return([
        {
          "id" => "abc123",
          "message" => "Fix bug",
          "timestamp" => synced_at,
          "url" => "https://bitbucket.org/workspace/repo/commits/abc123",
          "author" => {
            "name" => "Dev User",
            "email" => "dev@example.com",
            "account_id" => "557058:abc-123",
            "uuid" => "{abc-123}"
          }
        }
      ])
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

    it "upserts repository metadata for each fetched repo" do
      described_class.new.perform(connector.id, "sync")
      expect(repository.reload.full_name).to eq("workspace/repo")
    end

    it "enqueues one BitbucketRepositoryActivitySyncJob per repository on the repo_activity queue" do
      described_class.new.perform(connector.id, "sync")

      token = ConnectorActivityCounter.sync_run_token(connector.reload.activity_sync_started_at)
      expect(BitbucketRepositoryActivitySyncJob).to have_been_enqueued
        .with(connector.id, repository.id, token)
        .on_queue("repo_activity")
    end

    it "sets pending_activity_jobs counter on the connector" do
      described_class.new.perform(connector.id, "sync")
      expect(connector.reload.pending_activity_jobs).to eq(1)
    end

    it "does not call mark_synced! directly (deferred to child job)" do
      expect_any_instance_of(OrganizationConnector).not_to receive(:mark_synced!)
      described_class.new.perform(connector.id, "sync")
    end

    it "does not create tool events directly (delegated to child jobs)" do
      expect {
        described_class.new.perform(connector.id, "sync")
      }.not_to change(ToolEvent, :count)
    end

    it "sets activity_sync_started_at on the connector at sync start" do
      described_class.new.perform(connector.id, "sync")
      expect(connector.reload.activity_sync_started_at).to be_present
    end
  end

  describe "#perform — webhook push action" do
    let(:push_payload) do
      {
        "repository" => { "uuid" => "{repo-uuid}" },
        "push" => {
          "changes" => [
            {
              "commits" => [
                {
                  "hash" => "abc123",
                  "message" => "Fix bug",
                  "date" => Time.current.iso8601,
                  "author" => {
                    "raw" => "Dev User <dev@example.com>",
                    "user" => { "display_name" => "Dev User", "account_id" => "557058:abc-123", "uuid" => "{abc-123}" }
                  }
                }
              ]
            }
          ]
        }
      }
    end

    it "sets user_id on commit event when author email matches an org member" do
      expect {
        described_class.new.perform(connector.id, "webhook", {
          "event_type" => "repo:push",
          "payload" => push_payload
        })
      }.to change(ToolEvent, :count).by(1)

      event = ToolEvent.where(tool_name: "bitbucket", event_type: "commit")
        .where("metadata ->> 'sha' = ?", "abc123")
        .first
      expect(event).to have_attributes(ingest_channel: "webhook", schema_version: "v2", principal_resolution: "inferred")
      expect(event.user_id).to eq(user.id)
      expect(event.tool_name).to eq("bitbucket")
      expect(event.metadata["bitbucket_author_account_id"]).to eq("557058:abc-123")
      expect(event.metadata["bitbucket_author_uuid"]).to eq("{abc-123}")
    end

    it "does not record a health snapshot (webhook action bypasses health tracking)" do
      expect {
        described_class.new.perform(connector.id, "webhook", {
          "event_type" => "repo:push",
          "payload" => push_payload
        })
      }.not_to change(ConnectorHealthSnapshot, :count)
    end
  end

  describe "#perform — webhook pull request gating" do
    let(:pr_payload) do
      {
        "repository" => { "uuid" => "{repo-uuid}" },
        "pullrequest" => {
          "id" => 13,
          "title" => "PR title",
          "state" => "OPEN",
          "updated_on" => Time.current.iso8601,
          "author" => { "display_name" => "Dev User" },
          "links" => { "html" => { "href" => "https://bitbucket.org/workspace/repo/pull-requests/13" } }
        }
      }
    end

    it "skips pull request events when sync_pull_requests is false" do
      connector.update!(config: { "sync_pull_requests" => false })

      expect {
        described_class.new.perform(connector.id, "webhook", {
          "event_type" => "pullrequest:updated",
          "payload" => pr_payload
        })
      }.not_to change(ToolEvent, :count)
    end

    it "attributes the PR to the member whose linked Bitbucket identity matches the author uuid" do
      create(:user_tool_account, organization_membership: membership, tool_name: "bitbucket",
                                 external_user_id: "{author-uuid}")
      payload = pr_payload.deep_merge("pullrequest" => {
        "author" => { "display_name" => "Dev User", "uuid" => "{author-uuid}", "account_id" => "557058:x" },
        "created_on" => 3.days.ago.change(usec: 0).iso8601
      })

      described_class.new.perform(connector.id, "webhook", { "event_type" => "pullrequest:created", "payload" => payload })

      event = ToolEvent.find_by!(tool_name: "bitbucket", event_type: "review")
      expect(event.user_id).to eq(user.id)
      expect(event.occurred_at).to be_within(1.second).of(3.days.ago.change(usec: 0))
      expect(event.metadata).to include("created_at" => payload.dig("pullrequest", "created_on"))
    end

    it "leaves an unmatched PR author unattributed" do
      described_class.new.perform(connector.id, "webhook", { "event_type" => "pullrequest:created", "payload" => pr_payload })

      expect(ToolEvent.find_by!(tool_name: "bitbucket", event_type: "review").user_id).to be_nil
    end

    it "keeps the member the repository sync resolved through the commit path" do
      created = 2.days.ago.change(usec: 0)
      # The repository sync attributes the author via commit email (no linked Bitbucket identity)
      # and stores the PR with that member; the webhook alone cannot resolve the author.
      Scm::PullRequestUpsert.call(
        repository: repository, ingest_channel: "webhook", unique_key: "pullrequest_id", number: 13,
        organization_id: organization.id, user_id: user.id, project_id: project.id, tool_name: "bitbucket",
        event_type: "review", occurred_at: created, metadata: { pullrequest_id: 13 }
      )
      payload = pr_payload.deep_merge("pullrequest" => {
        "author" => { "display_name" => "Dev User", "uuid" => "{unlinked}", "account_id" => "557058:unlinked" },
        "created_on" => created.iso8601, "title" => "PR title v2"
      })

      described_class.new.perform(connector.id, "webhook", { "event_type" => "pullrequest:updated", "payload" => payload })

      events = ToolEvent.where(tool_name: "bitbucket", event_type: "review")
      expect(events.count).to eq(1)
      expect(events.first.user_id).to eq(user.id)
      expect(events.first.metadata).to include("pr_title" => "PR title v2", "action" => "updated")
      query = Scm::ActivityQuery.new(organization: organization, start_date: 7.days.ago.to_date, end_date: Date.current)
      expect(query.unattributed_prs).to eq(0)
    end
  end

  describe "#perform — health snapshot error handling" do
    before do
      allow(Oauth::BaseProvider).to receive(:for).with(connector).and_raise(RuntimeError, "API down")
    end

    it "records a failure snapshot when sync raises StandardError" do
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
