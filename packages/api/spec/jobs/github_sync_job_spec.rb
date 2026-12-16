# frozen_string_literal: true

require "rails_helper"

RSpec.describe GithubSyncJob, type: :job do
  let(:organization) { create(:organization) }
  let(:user) { create(:user, email: "dev@example.com") }
  let!(:membership) { create(:organization_membership, user: user, organization: organization) }
  let(:connector) { create(:organization_connector, organization: organization, connector_type: "github") }
  let(:project) { create(:project, organization: organization) }
  let!(:repository) { create(:repository, organization_connector: connector, project: project, external_id: "42") }

  describe "#perform — sync action" do
    it "calls fetch_repositories (not list_repositories)" do
      provider = instance_double(Oauth::GithubProvider)
      allow(Oauth::BaseProvider).to receive(:for).with(connector).and_return(provider)
      allow(provider).to receive(:fetch_repositories).and_return([])
      allow(provider).to receive(:fetch_commits).and_return([])

      described_class.new.perform(connector.id, "sync")

      expect(provider).to have_received(:fetch_repositories)
    end

    it "enqueues history-based GitHub identity learning for the organization" do
      provider = instance_double(Oauth::GithubProvider)
      allow(Oauth::BaseProvider).to receive(:for).with(connector).and_return(provider)
      allow(provider).to receive(:fetch_repositories).and_return([])
      allow(ScmIdentityLearningJob).to receive(:perform_async)

      described_class.new.perform(connector.id, "sync")

      expect(ScmIdentityLearningJob).to have_received(:perform_async).with(organization.id).once
    end

    it "sets activity_sync_started_at on the connector at sync start" do
      provider = instance_double(Oauth::GithubProvider)
      allow(Oauth::BaseProvider).to receive(:for).with(connector).and_return(provider)
      allow(provider).to receive(:fetch_repositories).and_return([])
      allow(provider).to receive(:fetch_commits).and_return([])

      described_class.new.perform(connector.id, "sync")
      expect(connector.reload.activity_sync_started_at).to be_present
    end

    it "does not create tool events directly (delegated to child jobs)" do
      provider = instance_double(Oauth::GithubProvider)
      allow(Oauth::BaseProvider).to receive(:for).with(connector).and_return(provider)
      allow(provider).to receive(:fetch_repositories).and_return([])

      expect {
        described_class.new.perform(connector.id, "sync")
      }.not_to change(ToolEvent, :count)
    end

    it "marks the connector in error when fetch_repositories raises GithubApiError" do
      provider = instance_double(Oauth::GithubProvider)
      allow(Oauth::BaseProvider).to receive(:for).with(connector).and_return(provider)
      allow(provider).to receive(:fetch_repositories)
        .and_raise(Oauth::GithubApiError, "GitHub repos lookup failed (401)")

      expect {
        described_class.new.perform(connector.id, "sync")
      }.to raise_error(Oauth::GithubApiError)

      connector.reload
      expect(connector.status).to eq("error")
      expect(connector.last_error).to include("401")
    end
  end

  describe "#perform — fan-out (sync action)" do
    before do
      provider = instance_double(Oauth::GithubProvider)
      allow(Oauth::BaseProvider).to receive(:for).with(connector).and_return(provider)
      allow(provider).to receive(:fetch_repositories).and_return([])
    end

    it "enqueues one GithubRepositoryActivitySyncJob per project-linked repository" do
      described_class.new.perform(connector.id, "sync")

      token = ConnectorActivityCounter.sync_run_token(connector.reload.activity_sync_started_at)
      expect(GithubRepositoryActivitySyncJob).to have_been_enqueued
        .with(connector.id, repository.id, token)
        .on_queue("repo_activity")
    end

    it "replaces an in-flight counter with this run's token" do
      connector.update!(
        pending_activity_jobs: 9,
        last_error: "previous failure",
        activity_sync_started_at: 2.hours.ago
      )
      stale = ConnectorActivityCounter.sync_run_token(connector.activity_sync_started_at)

      described_class.new.perform(connector.id, "sync")

      connector.reload
      token = ConnectorActivityCounter.sync_run_token(connector.activity_sync_started_at)
      expect(token).not_to eq(stale)
      expect(connector.pending_activity_jobs).to eq(1)
      expect(connector.last_error).to be_nil
      expect(GithubRepositoryActivitySyncJob).to have_been_enqueued.with(connector.id, repository.id, token)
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

    it "does not enqueue jobs for repositories not linked to a project" do
      repository.update!(project_id: nil)

      expect {
        described_class.new.perform(connector.id, "sync")
      }.not_to have_enqueued_job(GithubRepositoryActivitySyncJob)
    end
  end

  describe "#perform — installation webhook (inline backfill)" do
    it "backfills recent commits inline without enqueueing child jobs" do
      provider = instance_double(Oauth::GithubProvider)
      allow(Oauth::BaseProvider).to receive(:for).with(connector).and_return(provider)
      allow(provider).to receive(:fetch_repositories).and_return([])
      allow(provider).to receive(:fetch_commits).with(
        repository.full_name,
        branch: repository.default_branch,
        since: anything
      ).and_return([
        {
          "id" => "abc123def",
          "timestamp" => Time.current.iso8601,
          "message" => "Backfill commit",
          "author" => { "name" => "Dev User", "email" => "dev@example.com" },
          "url" => "https://github.com/org/repo/commit/abc123def"
        }
      ])

      expect {
        described_class.new.perform(connector.id, "webhook", { "event_type" => "installation" })
      }.to change(ToolEvent, :count).by(1)
        .and have_enqueued_job(GithubRepositoryActivitySyncJob).exactly(0).times

      event = ToolEvent.last
      expect(event).to have_attributes(ingest_channel: "webhook", schema_version: "v2")
      expect(event.metadata["sha"]).to eq("abc123def")
      expect(event.project_id).to eq(project.id)
    end
  end

  describe "#perform — installation webhook backfill attribution" do
    before { allow(ScmIdentityReattributionJob).to receive(:perform_async) }

    it "attributes a noreply backfilled commit via the login learned from an email-matched one" do
      provider = instance_double(Oauth::GithubProvider)
      allow(Oauth::BaseProvider).to receive(:for).with(connector).and_return(provider)
      allow(provider).to receive(:fetch_repositories).and_return([])
      allow(provider).to receive(:fetch_commits).and_return([
        {
          "id" => "local111", "timestamp" => 2.hours.ago.iso8601, "message" => "Local commit",
          "author" => { "name" => "Dev User", "email" => "dev@example.com", "login" => "Octodev", "github_id" => "58302710" },
          "url" => "https://github.com/org/repo/commit/local111"
        },
        {
          "id" => "merge222", "timestamp" => 1.hour.ago.iso8601, "message" => "Merge pull request #721",
          "author" => { "name" => "Dev User", "email" => "58302710+octodev@users.noreply.github.com", "login" => nil },
          "url" => "https://github.com/org/repo/commit/merge222"
        }
      ])

      described_class.new.perform(connector.id, "webhook", { "event_type" => "installation" })

      merge = ToolEvent.find_by("metadata->>'sha' = ?", "merge222")
      expect(merge.user_id).to eq(user.id)
      expect(merge.metadata["github_author_login"]).to eq("octodev")
      expect(ScmIdentityReattributionJob).to have_received(:perform_async).with(organization.id, "github").once
    end
  end

  describe "#perform — webhook push action" do
    let(:push_payload) do
      {
        "repository" => { "id" => 42 },
        "commits" => [
          {
            "id" => "abc123",
            "message" => "Fix bug",
            "timestamp" => Time.current.iso8601,
            "url" => "https://github.com/org/repo/commit/abc123",
            "author" => {
              "name" => "Dev User",
              "email" => "dev@example.com"
            }
          }
        ]
      }
    end

    it "sets user_id on commit event when author email matches an org member" do
      expect {
        described_class.new.perform(connector.id, "webhook", {
          "event_type" => "push",
          "payload" => push_payload
        })
      }.to change(ToolEvent, :count).by(1)

      event = ToolEvent.last
      expect(event.user_id).to eq(user.id)
    end

    it "sets repository_id directly on commit event" do
      described_class.new.perform(connector.id, "webhook", {
        "event_type" => "push",
        "payload" => push_payload
      })

      event = ToolEvent.last
      expect(event.repository_id).to eq(repository.id)
    end

    it "stores git_author_email (not author_email) in metadata" do
      described_class.new.perform(connector.id, "webhook", {
        "event_type" => "push",
        "payload" => push_payload
      })

      event = ToolEvent.last
      expect(event.metadata["git_author_email"]).to eq("dev@example.com")
      expect(event.metadata).not_to have_key("author_email")
    end

    it "captures GitHub's resolved author username from a push webhook payload (AIX-637 tier 1)" do
      push_payload["commits"].first["author"]["username"] = "devuser"

      described_class.new.perform(connector.id, "webhook", {
        "event_type" => "push",
        "payload" => push_payload
      })

      event = ToolEvent.last
      expect(event.metadata["github_author_login"]).to eq("devuser")
    end

    it "attributes a noreply web-UI merge via the login learned from an email-matched commit" do
      push_payload["commits"].first["author"]["username"] = "Octodev"
      push_payload["commits"] << {
        "id" => "merge456",
        "message" => "Merge pull request #721",
        "timestamp" => Time.current.iso8601,
        "url" => "https://github.com/org/repo/commit/merge456",
        "author" => { "name" => "Dev User", "email" => "58302710+octodev@users.noreply.github.com" }
      }

      described_class.new.perform(connector.id, "webhook", {
        "event_type" => "push",
        "payload" => push_payload
      })

      merge = ToolEvent.find_by("metadata->>'sha' = ?", "merge456")
      expect(merge.user_id).to eq(user.id)
      expect(merge.metadata["github_author_login"]).to eq("octodev")
    end

    it "enqueues re-attribution once when the push taught a new GitHub login" do
      push_payload["commits"].first["author"]["username"] = "devuser"
      allow(ScmIdentityReattributionJob).to receive(:perform_async)

      described_class.new.perform(connector.id, "webhook", { "event_type" => "push", "payload" => push_payload })

      expect(ScmIdentityReattributionJob).to have_received(:perform_async).with(organization.id, "github").once
    end

    it "does not enqueue re-attribution when nothing was learned" do
      allow(ScmIdentityReattributionJob).to receive(:perform_async)

      described_class.new.perform(connector.id, "webhook", { "event_type" => "push", "payload" => push_payload })

      expect(ScmIdentityReattributionJob).not_to have_received(:perform_async)
    end

    it "leaves user_id nil when email does not match any org member" do
      push_payload["commits"].first["author"]["email"] = "unknown@example.com"

      described_class.new.perform(connector.id, "webhook", {
        "event_type" => "push",
        "payload" => push_payload
      })

      event = ToolEvent.last
      expect(event.user_id).to be_nil
    end
  end

  describe "sync_repositories? gating" do
    it "skips repo fetch when sync_repositories is false" do
      connector.update!(config: { "sync_repositories" => false })

      expect(Oauth::BaseProvider).not_to receive(:for)

      described_class.new.perform(connector.id, "sync")
    end

    it "syncs when sync_repositories key is absent (default-enabled)" do
      connector.update!(config: {})

      provider = instance_double(Oauth::GithubProvider)
      allow(Oauth::BaseProvider).to receive(:for).with(connector).and_return(provider)
      allow(provider).to receive(:fetch_repositories).and_return([])
      allow(provider).to receive(:fetch_commits).and_return([])

      described_class.new.perform(connector.id, "sync")

      expect(provider).to have_received(:fetch_repositories)
    end
  end

  describe "sync_pull_requests? gating" do
    let(:pr_payload) do
      {
        "repository" => { "id" => 42 },
        "action" => "opened",
        "pull_request" => {
          "number" => 1,
          "title" => "Test PR",
          "state" => "open",
          "updated_at" => Time.current.iso8601,
          "user" => { "login" => "dev" }
        }
      }
    end

    it "skips PR event creation when sync_pull_requests is false" do
      connector.update!(config: { "sync_pull_requests" => false })

      expect {
        described_class.new.perform(connector.id, "webhook", {
          "event_type" => "pull_request",
          "payload" => pr_payload
        })
      }.not_to change(ToolEvent, :count)
    end

    it "creates PR event when sync_pull_requests key is absent (default-enabled)" do
      connector.update!(config: {})

      expect {
        described_class.new.perform(connector.id, "webhook", {
          "event_type" => "pull_request",
          "payload" => pr_payload
        })
      }.to change(ToolEvent, :count).by(1)
    end

  describe "pull_request webhook dedup and attribution" do
    let(:pr_payload) do
      {
        "repository" => { "id" => 42 },
        "action" => "opened",
        "pull_request" => {
          "number" => 5, "title" => "PR", "state" => "open",
          "updated_at" => Time.current.iso8601, "user" => { "login" => "octocat" }
        }
      }
    end

    def deliver(payload = pr_payload)
      described_class.new.perform(connector.id, "webhook", { "event_type" => "pull_request", "payload" => payload })
    end

    it "records two deliveries for the same PR as one event" do
      expect { 2.times { deliver } }.to change { ToolEvent.where(event_type: "review").count }.by(1)
    end

    it "shares the dedup key with the repository sync (webhook then sync = one event)" do
      deliver
      expect {
        Scm::PullRequestUpsert.call(
          repository: repository, ingest_channel: "webhook", unique_key: "pr_number", number: 5,
          organization_id: organization.id, tool_name: "github", event_type: "review",
          occurred_at: Time.current, metadata: { pr_number: 5 }
        )
      }.not_to change { ToolEvent.where(event_type: "review").count }
    end

    it "attributes the author to the member with the linked GitHub login and stamps repository and project" do
      create(:user_tool_account, organization_membership: membership, tool_name: "github", external_username: "octocat")
      deliver

      event = ToolEvent.find_by!(event_type: "review")
      expect(event.user_id).to eq(user.id)
      expect(event.repository_id).to eq(repository.id)
      expect(event.project_id).to eq(project.id)
    end

    it "leaves an unmatched author unattributed" do
      deliver
      expect(ToolEvent.find_by!(event_type: "review").user_id).to be_nil
    end

    it "keeps the member the repository sync resolved through the commit path" do
      created = 2.days.ago.change(usec: 0)
      # The repository sync attributes octocat via commit email (no linked GitHub identity) and
      # stores the PR with that member; the webhook alone cannot resolve octocat.
      Scm::PullRequestUpsert.call(
        repository: repository, ingest_channel: "webhook", unique_key: "pr_number", number: 5,
        organization_id: organization.id, user_id: user.id, project_id: project.id, tool_name: "github",
        event_type: "review", occurred_at: created, metadata: { pr_number: 5, author: "octocat" }
      )

      deliver(pr_payload.deep_merge("action" => "synchronize",
                                    "pull_request" => { "created_at" => created.iso8601, "title" => "PR v2" }))

      event = ToolEvent.find_by!(event_type: "review")
      expect(ToolEvent.where(event_type: "review").count).to eq(1)
      expect(event.user_id).to eq(user.id)
      expect(event.metadata).to include("pr_title" => "PR v2", "action" => "synchronize")
      query = Scm::ActivityQuery.new(organization: organization, start_date: 7.days.ago.to_date, end_date: Date.current)
      expect(query.unattributed_prs).to eq(0)
    end
  end
  end
end
