# frozen_string_literal: true

# Handles activity sync (commits, PRs, pipelines) for a single Bitbucket repository.
# Enqueued in bulk by BitbucketSyncJob — one job per repo.
# When all per-repo jobs finish, the last one calls connector.mark_synced! via a
# decrementing counter on organization_connectors.pending_activity_jobs.
class BitbucketRepositoryActivitySyncJob < ApplicationJob
  include ConnectorActivityCounter

  queue_as :repo_activity

  # Hard cap on per-commit diffstat calls per repo per sync run (Bitbucket's /commits list has no
  # inline stats, so each commit's line count costs one GET /diffstat/{sha}). Matches the GitHub
  # budget: commits past the cap are written without line fields and marked lines_partial: true for
  # the backfill job to fill. Kept in sync with GithubRepositoryActivitySyncJob::MAX_STATS_CALLS_PER_REPO.
  # Each diffstat page is one call against the budget. Commits whose stats an earlier run already
  # measured keep them and cost no call (Scm::ExistingCommitMetadata).
  MAX_STATS_CALLS_PER_REPO = 100

  def perform(connector_id, repository_id, sync_run_id = nil)
    @activity_sync_run_id = sync_run_id
    connector  = OrganizationConnector.find(connector_id)
    repository = connector.repositories.find(repository_id)

    workspace, repo_slug = repository.full_name.to_s.split("/", 2)
    if workspace.blank? || repo_slug.blank?
      Rails.logger.warn("[BitbucketRepositoryActivitySyncJob] Skipping repo #{repository_id}: invalid full_name '#{repository.full_name}'")
      finish_activity_job!(connector)
      return
    end

    member_by_email = connector.organization.members.index_by { |m| m.email.downcase }

    # Warm the token in the main thread before spawning futures to avoid a
    # concurrent refresh race inside the parallel provider instances.
    prewarm = Oauth::BitbucketProvider.new(connector)
    prewarm.send(:ensure_fresh_token!)
    connector.reload

    commits_future = Concurrent::Promises.future do
      Oauth::BitbucketProvider.new(connector).fetch_commits(
        workspace,
        repo_slug,
        branch: repository.default_branch.presence || "main",
        since: BitbucketSyncJob::SYNC_WINDOW.ago
      )
    end

    prs_future = Concurrent::Promises.future do
      Oauth::BitbucketProvider.new(connector).fetch_pull_requests(
        workspace,
        repo_slug,
        updated_after: BitbucketSyncJob::SYNC_WINDOW.ago
      )
    end

    pipelines_future = Concurrent::Promises.future do
      Oauth::BitbucketProvider.new(connector).fetch_pipelines(
        workspace,
        repo_slug,
        updated_after: BitbucketSyncJob::SYNC_WINDOW.ago
      )
    end

    commits   = commits_future.value!
    prs       = prs_future.value!
    pipelines = pipelines_future.value!

    @stats_calls = 0
    @existing_by_sha = Scm::ExistingCommitMetadata.call(
      organization_id: connector.organization_id, tool_name: "bitbucket", shas: commits.map { |c| c["id"] }
    )
    commits.each { |commit| create_commit_event(connector, repository, commit, member_by_email, workspace, repo_slug, prewarm) }
    persist_pull_requests(connector, repository, prs, member_by_email, commits)
    persist_pipelines(connector, repository, pipelines)

    repository.mark_synced!
    finish_activity_job!(connector)
  rescue ActiveRecord::RecordNotFound => e
    Rails.logger.error("[BitbucketRepositoryActivitySyncJob] Record not found: #{e.message}")
    finish_activity_job!(connector) if defined?(connector) && connector
  end

  private

  def create_commit_event(connector, repository, commit, member_by_email, workspace, repo_slug, provider)
    author_email = commit.dig("author", "email")&.downcase
    user = member_by_email[author_email] if author_email

    existing = @existing_by_sha[commit["id"].to_s]
    metadata = Scm::ExistingCommitMetadata.carried_fields(existing).merge(
      sha: commit["id"],
      message: commit["message"],
      author_name: commit.dig("author", "name"),
      git_author_email: author_email,
      bitbucket_author_account_id: commit.dig("author", "account_id"),
      bitbucket_author_uuid: commit.dig("author", "uuid")
    )
    metadata[:parent_count] = commit["parent_count"] unless commit["parent_count"].nil?
    measured = Scm::ExistingCommitMetadata.measured_line_stats(existing)
    if Scm::MergeCommit.merge?(commit)
      # Merge commit: explicit zero, no diffstat call, overrides stored stats (self-heals on re-sync).
      metadata.merge!(Scm::MergeCommit::ZERO_LINES)
    elsif measured
      metadata.merge!(measured)
    else
      merge_line_stats!(metadata, provider, workspace, repo_slug, commit["id"])
    end

    ToolEvents::ConnectorUpsert.call(
      ingest_channel:   "webhook",
      user_resolution: "inferred",
      unique_key: "sha",
      unique_value: commit["id"],
      organization_id: connector.organization_id,
      user_id: user&.id,
      repository_id: repository.id,
      project_id: repository.project_id,
      tool_name: "bitbucket",
      event_type: "commit",
      occurred_at: Time.parse(commit["timestamp"]),
      metadata: metadata
    )
  end

  # Fetches diffstat within the per-repo budget; an exhausted budget or a diffstat error marks the
  # commit lines_partial (never a fake 0) for the backfill job to fill later. Reuses the prewarmed
  # provider so the sync still uses one provider instance per concurrent fetch (no extra instances).
  def merge_line_stats!(metadata, provider, workspace, repo_slug, sha)
    if @stats_calls >= MAX_STATS_CALLS_PER_REPO
      metadata[:lines_partial] = true
      return
    end

    @stats_calls += 1
    stats = provider.fetch_diffstat(workspace, repo_slug, sha)
    @stats_calls += stats.fetch(:calls, 1) - 1
    if stats[:lines_partial]
      # More diffstat pages than the page bound: keep no lower-bound figure as if it were exact.
      metadata[:lines_partial] = true
      return
    end

    metadata[:additions] = stats[:additions]
    metadata[:deletions] = stats[:deletions]
    metadata[:changed_files] = stats[:changed_files]
  rescue Oauth::BitbucketApiError, ArgumentError => e
    Rails.logger.warn("[BitbucketRepositoryActivitySyncJob] diffstat failed for #{workspace}/#{repo_slug}@#{sha}: #{e.message}")
    metadata[:lines_partial] = true
  end

  # PR authors resolve by Bitbucket account_id / uuid: through the member's linked Bitbucket
  # identity, or through a commit in this sync carrying the same account and a member's git email.
  def persist_pull_requests(connector, repository, pull_requests, member_by_email, commits)
    return unless connector.sync_pull_requests?

    authors = Scm::AuthorResolver.build(
      organization_id: connector.organization_id, tool_name: "bitbucket",
      member_by_email: member_by_email, commits: commits
    )

    pull_requests.each do |pr|
      Scm::PullRequestUpsert.call(
        repository: repository,
        ingest_channel:   "webhook",
        user_resolution: "inferred",
        unique_key: "pullrequest_id",
        number: pr[:id],
        organization_id: connector.organization_id,
        user_id: authors.resolve(pr[:author_account_id], pr[:author_uuid], pr[:author_username])&.id,
        project_id: repository.project_id,
        tool_name: "bitbucket",
        event_type: "review",
        occurred_at: Scm::PullRequestUpsert.occurred_at(created_at: pr[:created_at], updated_at: pr[:updated_at]),
        metadata: {
          pullrequest_id: pr[:id],
          pr_title: pr[:title],
          pr_state: pr[:state],
          repository_id: repository.id,
          author: pr[:author_username],
          url: pr[:web_url],
          created_at: pr[:created_at],
          merged_at: pr[:merged_at],
          closed_at: pr[:closed_at]
        }
      )
    end
  end

  def persist_pipelines(connector, repository, pipelines)
    pipelines.each do |pipeline|
      ToolEvents::ConnectorUpsert.call(
        ingest_channel:   "webhook",
        user_resolution: "inferred",
        unique_key: "pipeline_id",
        unique_value: pipeline[:id],
        organization_id: connector.organization_id,
        repository_id: repository.id,
        project_id: repository.project_id,
        tool_name: "bitbucket",
        event_type: "other",
        occurred_at: Time.parse(pipeline[:updated_at]),
        metadata: {
          pipeline_id: pipeline[:id],
          status: pipeline[:status],
          ref: pipeline[:ref],
          repository_id: repository.id,
          sha: pipeline[:sha],
          url: pipeline[:web_url]
        }
      )
    end
  end
end
