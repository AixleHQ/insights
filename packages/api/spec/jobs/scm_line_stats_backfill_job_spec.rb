# frozen_string_literal: true

require "rails_helper"

RSpec.describe ScmLineStatsBackfillJob, type: :job do
  let(:organization) { create(:organization) }
  let(:connector) do
    create(:organization_connector, organization: organization, connector_type: "github")
  end
  let(:project) { create(:project, organization: organization) }
  let(:repository) do
    create(:repository, organization_connector: connector, project: project,
                        full_name: "org/repo", external_id: "7", default_branch: "main")
  end
  let(:provider) { instance_double(Oauth::GithubProvider) }

  before do
    allow(Oauth::BaseProvider).to receive(:for).with(connector).and_return(provider)
  end

  def gap_commit(sha:, partial: false)
    metadata = { "sha" => sha }
    metadata["lines_partial"] = true if partial
    create(:tool_event, :commit, organization: organization, project: project,
                                 repository: repository, tool_name: "github",
                                 occurred_at: 1.day.ago, metadata: metadata)
  end

  describe "#perform" do
    it "fills additions/deletions/changed_files on gap commits" do
      event = gap_commit(sha: "aaa111")
      allow(provider).to receive(:fetch_commit_stats).with("org/repo", "aaa111")
        .and_return(additions: 12, deletions: 4, changed_files: 2)

      result = described_class.new.perform(organization.id)

      expect(event.reload.metadata).to include("additions" => 12, "deletions" => 4, "changed_files" => 2)
      expect(event.metadata).not_to have_key("lines_partial")
      expect(result).to include(filled: 1)
    end

    it "never fills a merge commit gap row (parent_count > 1) with the merge diff" do
      merge = create(:tool_event, :commit, organization: organization, project: project,
                                           repository: repository, tool_name: "github",
                                           occurred_at: 1.day.ago,
                                           metadata: { "sha" => "mmm999", "parent_count" => 2, "lines_partial" => true })
      allow(provider).to receive(:fetch_commit_stats)

      described_class.new.perform(organization.id)

      expect(provider).not_to have_received(:fetch_commit_stats)
      expect(merge.reload.metadata).not_to have_key("additions")
    end

    it "clears the lines_partial flag when it backfills a previously-partial commit" do
      event = gap_commit(sha: "bbb222", partial: true)
      allow(provider).to receive(:fetch_commit_stats).and_return(additions: 1, deletions: 1, changed_files: 1)

      described_class.new.perform(organization.id)

      expect(event.reload.metadata).not_to have_key("lines_partial")
      expect(event.metadata).to include("additions" => 1)
    end

    it "skips commits that already have line stats (idempotent re-run)" do
      done = create(:tool_event, :commit, organization: organization, repository: repository,
                                          tool_name: "github", occurred_at: 1.day.ago,
                                          metadata: { "sha" => "ccc333", "additions" => 5, "deletions" => 2 })
      allow(provider).to receive(:fetch_commit_stats)

      described_class.new.perform(organization.id)

      expect(provider).not_to have_received(:fetch_commit_stats)
      expect(done.reload.metadata).to include("additions" => 5)
    end

    it "respects the per-repo budget and leaves the rest partial" do
      shas = %w[d1 d2 d3]
      shas.each { |s| gap_commit(sha: s) }
      allow(provider).to receive(:fetch_commit_stats).and_return(additions: 1, deletions: 0, changed_files: 1)
      stub_const("#{described_class}::MAX_STATS_CALLS_PER_REPO", 2)

      result = described_class.new.perform(organization.id)

      expect(provider).to have_received(:fetch_commit_stats).twice
      expect(result[:filled]).to eq(2)
      expect(result[:partial]).to eq(1)
      expect(ToolEvent.where("metadata->>'lines_partial' = 'true'").count).to eq(1)
    end

    it "marks a commit partial when its stats call fails" do
      event = gap_commit(sha: "err111")
      allow(provider).to receive(:fetch_commit_stats).and_raise(Oauth::GithubApiError, "500")

      result = described_class.new.perform(organization.id)

      expect(event.reload.metadata["lines_partial"]).to be(true)
      expect(event.metadata).not_to have_key("additions")
      expect(result[:errored]).to eq(1)
    end

    it "scopes to a single repository when repository_id is given" do
      other_repo = create(:repository, organization_connector: connector, project: project,
                                       full_name: "org/other", external_id: "8")
      gap_commit(sha: "mine1")
      create(:tool_event, :commit, organization: organization, repository: other_repo,
                                   tool_name: "github", occurred_at: 1.day.ago,
                                   metadata: { "sha" => "other1" })
      allow(provider).to receive(:fetch_commit_stats).and_return(additions: 1, deletions: 1, changed_files: 1)

      described_class.new.perform(organization.id, repository_id: repository.id)

      expect(provider).to have_received(:fetch_commit_stats).once.with("org/repo", "mine1")
    end
  end

  describe "provider dispatch" do
    it "uses external_id for GitLab and splits full_name for Bitbucket" do
      gitlab_connector = create(:organization_connector, organization: organization, connector_type: "gitlab")
      gitlab_repo = create(:repository, organization_connector: gitlab_connector, project: project,
                                        full_name: "grp/proj", external_id: "99")
      gitlab_provider = instance_double(Oauth::GitlabProvider)
      allow(Oauth::BaseProvider).to receive(:for).with(gitlab_connector).and_return(gitlab_provider)
      allow(gitlab_provider).to receive(:fetch_commit_stats).with("99", "gl1")
        .and_return(additions: 3, deletions: 1, changed_files: nil)

      create(:tool_event, :commit, organization: organization, repository: gitlab_repo,
                                   tool_name: "gitlab", occurred_at: 1.day.ago,
                                   metadata: { "sha" => "gl1" })

      described_class.new.perform(organization.id, repository_id: gitlab_repo.id)

      expect(gitlab_provider).to have_received(:fetch_commit_stats).with("99", "gl1")
    end

    it "keeps a Bitbucket commit lines_partial when its diffstat has more pages than the bound" do
      bb_connector = create(:organization_connector, organization: organization, connector_type: "bitbucket")
      bb_repo = create(:repository, organization_connector: bb_connector, project: project,
                                    full_name: "ws/repo", external_id: "{bb}")
      bb_provider = instance_double(Oauth::BitbucketProvider)
      allow(Oauth::BaseProvider).to receive(:for).with(bb_connector).and_return(bb_provider)
      allow(bb_provider).to receive(:fetch_diffstat).with("ws", "repo", "bb1")
        .and_return(additions: 900, deletions: 0, changed_files: 500, calls: 5, lines_partial: true)
      event = create(:tool_event, :commit, organization: organization, repository: bb_repo,
                                           tool_name: "bitbucket", occurred_at: 1.day.ago,
                                           metadata: { "sha" => "bb1" })

      result = described_class.new.perform(organization.id, repository_id: bb_repo.id)

      expect(event.reload.metadata["lines_partial"]).to be(true)
      expect(event.metadata).not_to have_key("additions")
      expect(result).to include(filled: 0, partial: 1)
    end
  end
end
