# frozen_string_literal: true

require "rails_helper"

RSpec.describe GithubRepositoryActivitySyncJob, type: :job do
  let(:organization) { create(:organization) }
  let(:user) { create(:user, email: "dev@example.com") }
  let!(:membership) { create(:organization_membership, user: user, organization: organization) }
  let(:connector) do
    create(:organization_connector,
      organization: organization,
      connector_type: "github",
      pending_activity_jobs: 1)
  end
  let(:project) { create(:project, organization: organization) }
  let!(:repository) do
    create(:repository,
      organization_connector: connector,
      project: project,
      external_id: "42",
      full_name: "org/repo",
      default_branch: "main")
  end

  let(:synced_at) { 2.days.ago.iso8601 }
  let(:provider) { instance_double(Oauth::GithubProvider) }

  before do
    allow(Oauth::BaseProvider).to receive(:for).with(connector).and_return(provider)
    allow(provider).to receive(:fetch_commits).and_return([
      {
        "id" => "abc123def",
        "timestamp" => synced_at,
        "message" => "Backfill commit",
        "author" => { "name" => "Dev User", "email" => "dev@example.com" },
        "url" => "https://github.com/org/repo/commit/abc123def"
      }
    ])
    allow(provider).to receive(:fetch_commit_stats).and_return(
      { additions: 10, deletions: 3, changed_files: 2 }
    )
    allow(provider).to receive(:fetch_pull_requests).and_return([])
  end

  describe "queue" do
    it "uses the repo_activity queue" do
      expect(described_class.queue_name).to eq("repo_activity")
    end
  end

  describe "#perform" do
    it "creates commit tool events" do
      expect {
        described_class.new.perform(connector.id, repository.id)
      }.to change(ToolEvent, :count).by(1)

      event = ToolEvent.last
      expect(event.tool_name).to eq("github")
      expect(event.event_type).to eq("commit")
      expect(event.metadata["sha"]).to eq("abc123def")
    end

    it "merges per-commit line stats into commit metadata" do
      described_class.new.perform(connector.id, repository.id)

      event = ToolEvent.where(event_type: "commit").last
      expect(event.metadata).to include("additions" => 10, "deletions" => 3, "changed_files" => 2)
      expect(event.metadata).not_to have_key("lines_partial")
    end

    context "with per-commit line stats" do
      let(:commits) do
        Array.new(3) do |i|
          {
            "id" => "sha#{i}0000",
            "timestamp" => synced_at,
            "message" => "c#{i}",
            "author" => { "name" => "Dev User", "email" => "dev@example.com" },
            "url" => "https://github.com/org/repo/commit/sha#{i}0000"
          }
        end
      end

      before { allow(provider).to receive(:fetch_commits).and_return(commits) }

      it "marks a commit partial (no line fields) when its stats call fails" do
        allow(provider).to receive(:fetch_commit_stats).with("org/repo", "sha00000")
          .and_raise(Oauth::GithubApiError, "500")
        allow(provider).to receive(:fetch_commit_stats).with("org/repo", "sha10000")
          .and_return(additions: 1, deletions: 1, changed_files: 1)
        allow(provider).to receive(:fetch_commit_stats).with("org/repo", "sha20000")
          .and_return(additions: 2, deletions: 2, changed_files: 1)

        described_class.new.perform(connector.id, repository.id)

        failed = ToolEvent.find_by!("metadata->>'sha' = ?", "sha00000")
        ok     = ToolEvent.find_by!("metadata->>'sha' = ?", "sha10000")
        expect(failed.metadata["lines_partial"]).to be(true)
        expect(failed.metadata).not_to have_key("additions")
        expect(ok.metadata).to include("additions" => 1, "deletions" => 1)
      end

      it "stops calling stats once the per-repo budget is exhausted and flags the rest partial" do
        stub_const("#{described_class}::MAX_STATS_CALLS_PER_REPO", 2)

        described_class.new.perform(connector.id, repository.id)

        expect(provider).to have_received(:fetch_commit_stats).twice
        partial = ToolEvent.find_by!("metadata->>'sha' = ?", "sha20000")
        expect(partial.metadata["lines_partial"]).to be(true)
        expect(partial.metadata).not_to have_key("additions")
      end

      it "keeps stats measured on an earlier run and spends the budget only on commits without stats" do
        stub_const("#{described_class}::MAX_STATS_CALLS_PER_REPO", 2)

        described_class.new.perform(connector.id, repository.id)
        connector.update_column(:pending_activity_jobs, 1)
        described_class.new.perform(connector.id, repository.id)

        # Run 1: sha0, sha1 (budget 2). Run 2: only sha2 — sha0/sha1 already have stats.
        expect(provider).to have_received(:fetch_commit_stats).exactly(3).times
        expect(provider).to have_received(:fetch_commit_stats).with("org/repo", "sha20000").once
        commits.each do |commit|
          event = ToolEvent.find_by!("metadata->>'sha' = ?", commit["id"])
          expect(event.metadata).to include("additions" => 10, "deletions" => 3, "changed_files" => 2)
          expect(event.metadata).not_to have_key("lines_partial")
        end
      end

      it "never rewrites measured stats to lines_partial when the budget is exhausted on a re-sync" do
        described_class.new.perform(connector.id, repository.id)
        connector.update_column(:pending_activity_jobs, 1)
        stub_const("#{described_class}::MAX_STATS_CALLS_PER_REPO", 0)

        described_class.new.perform(connector.id, repository.id)

        expect(provider).to have_received(:fetch_commit_stats).exactly(3).times
        expect(ToolEvent.where(event_type: "commit").where("metadata ? 'lines_partial'")).to be_empty
      end

      it "keeps PR correlation fields written onto a commit by PrCorrelator across a re-sync" do
        described_class.new.perform(connector.id, repository.id)
        event = ToolEvent.find_by!("metadata->>'sha' = ?", "sha00000")
        event.update!(metadata: event.metadata.merge("pr_number" => 7, "pr_url" => "https://github.com/org/repo/pull/7"))
        connector.update_column(:pending_activity_jobs, 1)

        described_class.new.perform(connector.id, repository.id)

        expect(event.reload.metadata).to include("pr_number" => 7, "pr_url" => "https://github.com/org/repo/pull/7")
      end
    end

    context "merge commits" do
      def commit_payload(sha, parent_count)
        {
          "id" => sha, "timestamp" => synced_at, "message" => sha,
          "author" => { "name" => "Dev User", "email" => "dev@example.com" },
          "url" => "https://github.com/org/repo/commit/#{sha}", "parent_count" => parent_count
        }.compact
      end

      def stats_for(sha, additions)
        allow(provider).to receive(:fetch_commit_stats).with("org/repo", sha)
          .and_return(additions: additions, deletions: 0, changed_files: 1)
      end

      def event_for(sha) = ToolEvent.find_by!("metadata->>'sha' = ?", sha)

      it "counts the PR's lines once: +2, +12 and a +12 merge commit give 14 lines over 3 commits" do
        allow(provider).to receive(:fetch_commits).and_return(
          [ commit_payload("base1", 1), commit_payload("pr1", 1), commit_payload("merge1", 2) ]
        )
        stats_for("base1", 2)
        stats_for("pr1", 12)
        stats_for("merge1", 12)

        described_class.new.perform(connector.id, repository.id)

        events = ToolEvent.where(event_type: "commit")
        expect(events.count).to eq(3)
        expect(events.sum { |e| e.metadata["additions"] }).to eq(14)
        expect(event_for("merge1").metadata).to include(
          "additions" => 0, "deletions" => 0, "changed_files" => 0, "parent_count" => 2
        )
        expect(provider).not_to have_received(:fetch_commit_stats).with("org/repo", "merge1")
      end

      it "treats an octopus merge (3 parents) like a 2-parent merge" do
        allow(provider).to receive(:fetch_commits).and_return([ commit_payload("octo1", 3) ])

        described_class.new.perform(connector.id, repository.id)

        expect(event_for("octo1").metadata).to include("additions" => 0, "parent_count" => 3)
        expect(provider).not_to have_received(:fetch_commit_stats)
      end

      it "rewrites a merge row stored with real stats before this fix to zero on the next sync" do
        allow(provider).to receive(:fetch_commits).and_return([ commit_payload("merge2", nil) ])
        stats_for("merge2", 12)
        described_class.new.perform(connector.id, repository.id)
        expect(event_for("merge2").metadata["additions"]).to eq(12)

        connector.update_column(:pending_activity_jobs, 1)
        allow(provider).to receive(:fetch_commits).and_return([ commit_payload("merge2", 2) ])
        described_class.new.perform(connector.id, repository.id)

        expect(event_for("merge2").metadata).to include("additions" => 0, "deletions" => 0)
      end

      it "spends none of the stats budget on a merge commit and never marks it lines_partial" do
        stub_const("#{described_class}::MAX_STATS_CALLS_PER_REPO", 2)
        allow(provider).to receive(:fetch_commits).and_return(
          [ commit_payload("merge3", 2), commit_payload("a1", 1), commit_payload("a2", 1) ]
        )
        stats_for("a1", 4)
        stats_for("a2", 5)

        described_class.new.perform(connector.id, repository.id)

        expect(event_for("a1").metadata["additions"]).to eq(4)
        expect(event_for("a2").metadata["additions"]).to eq(5)
        expect(event_for("merge3").metadata).not_to have_key("lines_partial")
      end

      it "keeps stats of squash/rebase (1 parent), root (0 parents) and unknown-parent commits" do
        allow(provider).to receive(:fetch_commits).and_return(
          [ commit_payload("squash1", 1), commit_payload("root1", 0), commit_payload("unknown1", nil) ]
        )

        described_class.new.perform(connector.id, repository.id)

        %w[squash1 root1 unknown1].each do |sha|
          expect(event_for(sha).metadata).to include("additions" => 10, "deletions" => 3)
        end
        expect(event_for("unknown1").metadata).not_to have_key("parent_count")
        expect(event_for("root1").metadata["parent_count"]).to eq(0)
      end
    end

    context "pull request sync" do
      let(:pull_requests) do
        [
          {
            number: 7,
            title: "Add feature",
            state: "closed",
            author_username: "octocat",
            updated_at: synced_at,
            web_url: "https://github.com/org/repo/pull/7",
            additions: 42,
            deletions: 5
          },
          {
            number: 8,
            title: "Unmatched author PR",
            state: "open",
            author_username: "ghost",
            updated_at: synced_at,
            web_url: "https://github.com/org/repo/pull/8",
            additions: 1,
            deletions: 0
          }
        ]
      end

      before do
        allow(provider).to receive(:fetch_pull_requests).and_return(pull_requests)
        # octocat is linked to the member through their GitHub identity (login -> membership).
        create(:user_tool_account, organization_membership: membership, tool_name: "github",
                                   external_username: "OctoCat")
      end

      it "persists PRs as review events and attributes a matching login to its member" do
        described_class.new.perform(connector.id, repository.id)

        reviews = ToolEvent.where(event_type: "review")
        expect(reviews.count).to eq(2)

        matched = reviews.find { |r| r.metadata["pr_number"] == 7 }
        expect(matched.tool_name).to eq("github")
        expect(matched.user_id).to eq(user.id)
        expect(matched.metadata).to include("pr_state" => "closed", "additions" => 42)
      end

      it "leaves user_id nil for PRs whose login matches no member" do
        described_class.new.perform(connector.id, repository.id)

        unmatched = ToolEvent.find_by!("metadata->>'pr_number' = ?", "8")
        expect(unmatched.user_id).to be_nil
      end

      it "attributes a login through the commit path (login -> commit email -> member)" do
        UserToolAccount.delete_all
        allow(provider).to receive(:fetch_commits).and_return([
          {
            "id" => "abc123def", "timestamp" => synced_at, "message" => "c",
            "author" => { "name" => "Dev", "email" => "dev@example.com", "login" => "octocat" },
            "url" => "https://github.com/org/repo/commit/abc123def"
          }
        ])

        described_class.new.perform(connector.id, repository.id)

        expect(ToolEvent.find_by!("metadata->>'pr_number' = ?", "7").user_id).to eq(user.id)
      end

      it "never compares a login to member emails" do
        UserToolAccount.delete_all
        allow(provider).to receive(:fetch_pull_requests).and_return([ pull_requests.first.merge(author_username: "dev@example.com") ])

        described_class.new.perform(connector.id, repository.id)

        # The bare string happens to equal the member's email, but it is not a resolvable login.
        expect(ToolEvent.find_by!("metadata->>'pr_number' = ?", "7").user_id).to be_nil
      end

      it "counts the same PR number in two repositories as two PRs" do
        other_repository = create(:repository, organization_connector: connector, project: project,
                                               external_id: "43", full_name: "org/other", default_branch: "main")

        described_class.new.perform(connector.id, repository.id)
        described_class.new.perform(connector.id, other_repository.id)

        seven = ToolEvent.where(event_type: "review").where("metadata->>'pr_number' = ?", "7")
        expect(seven.count).to eq(2)
        expect(seven.pluck(:repository_id)).to contain_exactly(repository.id, other_repository.id)
      end

      it "is idempotent: a re-sync updates the same events" do
        described_class.new.perform(connector.id, repository.id)

        expect { described_class.new.perform(connector.id, repository.id) }
          .not_to change { ToolEvent.where(event_type: "review").count }
      end

      it "re-keys a legacy bare-number dedup row instead of double-counting" do
        legacy = create(:tool_event, :review, organization: organization, tool_name: "github",
                                              repository: repository, project: project, user: nil,
                                              occurred_at: synced_at, metadata: { "pr_number" => 7 })
        ConnectorEventDedup.create!(
          organization_id: organization.id, tool_name: "github", event_type: "review",
          unique_key: "pr_number", unique_value: "7", tool_event_id: legacy.id
        )

        described_class.new.perform(connector.id, repository.id)

        expect(ToolEvent.where(event_type: "review").where("metadata->>'pr_number' = ?", "7").count).to eq(1)
        expect(legacy.reload.user_id).to eq(user.id)
      end

      it "persists created_at / merged_at / closed_at and buckets the PR by created_at" do
        allow(provider).to receive(:fetch_pull_requests).and_return([
          pull_requests.first.merge(created_at: 5.days.ago.iso8601, merged_at: synced_at, closed_at: synced_at,
                                    updated_at: 1.hour.ago.iso8601)
        ])

        described_class.new.perform(connector.id, repository.id)

        event = ToolEvent.find_by!("metadata->>'pr_number' = ?", "7")
        expect(event.occurred_at).to be_within(1.second).of(Time.zone.parse(5.days.ago.iso8601))
        expect(event.metadata).to include("created_at" => kind_of(String), "merged_at" => synced_at,
                                          "closed_at" => synced_at)
      end

      it "counts a PR created in the window but updated after it in the window" do
        created = 10.days.ago.beginning_of_day + 12.hours
        allow(provider).to receive(:fetch_pull_requests).and_return([
          pull_requests.first.merge(created_at: created.iso8601, updated_at: 1.hour.ago.iso8601)
        ])
        described_class.new.perform(connector.id, repository.id)

        window = Scm::ActivityQuery.new(organization: organization, start_date: (created - 1.day).to_date,
                                        end_date: (created + 1.day).to_date)
        expect(window.prs_by_user).to contain_exactly(include(user_id: user.id, pr_count: 1))
      end

      it "re-dates a PR first stored under its updated_at to its created_at, without a duplicate" do
        stored = create(:tool_event, :review, organization: organization, tool_name: "github",
                                              repository: repository, project: project, user: nil,
                                              occurred_at: synced_at, metadata: { "pr_number" => 7 })
        ConnectorEventDedup.create!(
          organization_id: organization.id, tool_name: "github", event_type: "review",
          unique_key: "pr_number", unique_value: "#{repository.id}:7", tool_event_id: stored.id
        )
        created = 6.days.ago.change(usec: 0)
        allow(provider).to receive(:fetch_pull_requests).and_return([
          pull_requests.first.merge(created_at: created.iso8601)
        ])

        described_class.new.perform(connector.id, repository.id)

        sevens = ToolEvent.where(event_type: "review").where("metadata->>'pr_number' = ?", "7")
        expect(sevens.count).to eq(1)
        expect(sevens.first.occurred_at).to be_within(1.second).of(created)
        expect(sevens.first.user_id).to eq(user.id)
      end

      it "does not persist PRs when sync_pull_requests? is false" do
        connector.update!(config: { "sync_pull_requests" => false })

        described_class.new.perform(connector.id, repository.id)

        expect(ToolEvent.where(event_type: "review").count).to eq(0)
      end

      it "writes no cost_usd on any commit or PR event (activity, not spend)" do
        described_class.new.perform(connector.id, repository.id)

        expect(ToolEvent.where(tool_name: "github")).to be_present
        expect(ToolEvent.where(tool_name: "github").where.not(cost_usd: [ nil, 0 ])).to be_empty
      end
    end

    it "attributes a noreply merge via the login learned from an email-matched commit" do
      allow(provider).to receive(:fetch_commits).and_return([
        {
          "id" => "local111", "timestamp" => synced_at, "message" => "Local commit",
          "author" => { "name" => "Dev User", "email" => "dev@example.com", "login" => "Octodev" },
          "url" => "https://github.com/org/repo/commit/local111"
        },
        {
          "id" => "merge222", "timestamp" => synced_at, "message" => "Merge pull request #721",
          "author" => { "name" => "Dev User", "email" => "58302710+octodev@users.noreply.github.com" },
          "url" => "https://github.com/org/repo/commit/merge222"
        }
      ])

      described_class.new.perform(connector.id, repository.id)

      merge = ToolEvent.find_by("metadata->>'sha' = ?", "merge222")
      expect(merge.user_id).to eq(user.id)
      expect(merge.metadata["github_author_login"]).to eq("octodev")
    end

    it "enqueues re-attribution when the run taught a new GitHub login" do
      allow(provider).to receive(:fetch_commits).and_return([
        {
          "id" => "local111", "timestamp" => synced_at, "message" => "Local commit",
          "author" => { "name" => "Dev User", "email" => "dev@example.com", "login" => "Octodev" },
          "url" => "https://github.com/org/repo/commit/local111"
        }
      ])
      allow(ScmIdentityReattributionJob).to receive(:perform_async)

      described_class.new.perform(connector.id, repository.id)

      expect(ScmIdentityReattributionJob).to have_received(:perform_async).with(organization.id, "github").once
    end

    it "does not enqueue re-attribution when nothing was learned" do
      allow(ScmIdentityReattributionJob).to receive(:perform_async)

      described_class.new.perform(connector.id, repository.id)

      expect(ScmIdentityReattributionJob).not_to have_received(:perform_async)
    end

    it "marks the repository as synced" do
      described_class.new.perform(connector.id, repository.id)
      expect(repository.reload.last_sync_at).to be_present
    end

    context "when full_name is blank" do
      before { repository.update_column(:full_name, "") }

      it "skips fetch and still decrements the pending counter" do
        connector.update_column(:pending_activity_jobs, 1)

        expect(provider).not_to receive(:fetch_commits)

        described_class.new.perform(connector.id, repository.id)

        expect(connector.reload.pending_activity_jobs).to eq(0)
      end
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

    context "when the provider raises" do
      let(:commits) do
        [
          {
            "id" => "abc123def",
            "timestamp" => synced_at,
            "message" => "Backfill commit",
            "author" => { "name" => "Dev User", "email" => "dev@example.com" },
            "url" => "https://github.com/org/repo/commit/abc123def"
          }
        ]
      end

      before do
        connector.update_columns(
          pending_activity_jobs: 2,
          activity_sync_started_at: Time.current,
          last_error: nil,
          last_sync_at: nil
        )
      end

      def run_token
        ConnectorActivityCounter.sync_run_token(connector.reload.activity_sync_started_at)
      end

      it "does not decrement on an intermediate failure" do
        allow(provider).to receive(:fetch_commits).and_raise(StandardError, "502")

        expect {
          described_class.perform_now(connector.id, repository.id, run_token)
        }.to have_enqueued_job(described_class)

        connector.reload
        expect(connector.pending_activity_jobs).to eq(2)
        expect(connector.last_sync_at).to be_nil
        expect(connector.last_error).to be_nil
      end

      it "does not decrement across two consecutive failures" do
        allow(provider).to receive(:fetch_commits).and_raise(StandardError, "502")

        described_class.perform_now(connector.id, repository.id, run_token)
        enqueued = ActiveJob::Base.queue_adapter.enqueued_jobs.last
        ActiveJob::Base.queue_adapter.enqueued_jobs.clear

        expect {
          ActiveJob::Base.execute(enqueued)
        }.to have_enqueued_job(described_class)

        connector.reload
        expect(connector.pending_activity_jobs).to eq(2)
        expect(connector.last_sync_at).to be_nil
      end

      it "decrements once when the retry succeeds" do
        calls = 0
        allow(provider).to receive(:fetch_commits) do
          calls += 1
          raise StandardError, "502" if calls == 1

          commits
        end

        described_class.perform_now(connector.id, repository.id, run_token)
        enqueued = ActiveJob::Base.queue_adapter.enqueued_jobs.last
        ActiveJob::Base.queue_adapter.enqueued_jobs.clear
        ActiveJob::Base.execute(enqueued)

        connector.reload
        expect(connector.pending_activity_jobs).to eq(1)
        expect(connector.last_sync_at).to be_nil
        expect(connector.status).to eq("connected")
      end

      it "decrements once when retries are exhausted and does not mark synced while siblings remain" do
        allow(provider).to receive(:fetch_commits).and_raise(StandardError, "502")
        job = described_class.new(connector.id, repository.id, run_token)
        job.exception_executions = { "[StandardError]" => described_class::ACTIVITY_ATTEMPTS - 1 }

        expect {
          job.perform_now
        }.not_to have_enqueued_job(described_class)

        connector.reload
        expect(connector.pending_activity_jobs).to eq(1)
        expect(connector.last_sync_at).to be_nil
        expect(connector.last_error).to include("502")
        expect(connector.status).not_to eq("error")
      end

      it "marks the connector in error when the failed child is the last one" do
        connector.update_column(:pending_activity_jobs, 1)
        allow(provider).to receive(:fetch_commits).and_raise(StandardError, "502")
        job = described_class.new(connector.id, repository.id, run_token)
        job.exception_executions = { "[StandardError]" => described_class::ACTIVITY_ATTEMPTS - 1 }

        expect {
          job.perform_now
        }.to change(ConnectorHealthSnapshot, :count).by(1)

        connector.reload
        expect(connector.pending_activity_jobs).to eq(0)
        expect(connector.status).to eq("error")
        expect(connector.last_error).to include("502")
        expect(connector.last_sync_at).to be_nil
        expect(ConnectorHealthSnapshot.last.status).to eq("failure")
      end

      it "marks the run in error when a later sibling finishes after a child failed" do
        allow(provider).to receive(:fetch_commits).and_raise(StandardError, "502")
        job = described_class.new(connector.id, repository.id, run_token)
        job.exception_executions = { "[StandardError]" => described_class::ACTIVITY_ATTEMPTS - 1 }
        job.perform_now

        allow(provider).to receive(:fetch_commits).and_return(commits)
        described_class.new.perform(connector.id, repository.id, run_token)

        connector.reload
        expect(connector.pending_activity_jobs).to eq(0)
        expect(connector.status).to eq("error")
        expect(connector.last_sync_at).to be_nil
      end

      it "ignores a child from a replaced sync run" do
        described_class.new.perform(connector.id, repository.id, "1999-01-01T00:00:00.000000Z")

        expect(connector.reload.pending_activity_jobs).to eq(2)
      end
    end

    context "when the counter update fails" do
      it "reports to Rollbar and re-raises so the job is retried" do
        connector.update_column(:pending_activity_jobs, 2)
        allow_any_instance_of(OrganizationConnector).to receive(:with_lock)
          .and_raise(ActiveRecord::LockWaitTimeout, "lock timeout")
        expect(Rollbar).to receive(:error).with(
          an_instance_of(ActiveRecord::LockWaitTimeout),
          hash_including(component: "connector_activity_counter", connector_id: connector.id)
        )

        expect {
          described_class.perform_now(connector.id, repository.id)
        }.to have_enqueued_job(described_class)

        expect(connector.reload.pending_activity_jobs).to eq(2)
      end
    end
  end
end
