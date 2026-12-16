# frozen_string_literal: true

# Handles commit backfill for a single GitHub repository.
# Enqueued in bulk by GithubSyncJob — one job per repo.
# When all per-repo jobs finish, the last one calls connector.mark_synced! via a
# decrementing counter on organization_connectors.pending_activity_jobs.
class GithubRepositoryActivitySyncJob < ApplicationJob
  include ConnectorActivityCounter

  queue_as :repo_activity

  # Hard cap on per-commit stats calls (GET /commits/{sha}) per repository per sync run.
  # GitHub's authenticated REST budget is 5000 req/hour shared across the whole org's sync fan-out;
  # 100 stats calls/repo keeps a repo's line-stat cost bounded and predictable. Commits past the
  # cap are written without line fields and marked lines_partial: true for the backfill job to fill.
  # Commits whose stats an earlier run already measured keep them and cost no call
  # (Scm::ExistingCommitMetadata), so the budget only goes to commits without stats.
  MAX_STATS_CALLS_PER_REPO = 100

  def perform(connector_id, repository_id, sync_run_id = nil)
    @activity_sync_run_id = sync_run_id
    connector  = OrganizationConnector.find(connector_id)
    repository = connector.repositories.find(repository_id)

    if repository.full_name.blank?
      Rails.logger.warn("[GithubRepositoryActivitySyncJob] Skipping repo #{repository_id}: blank full_name")
      finish_activity_job!(connector)
      return
    end

    provider = Oauth::BaseProvider.for(connector)
    member_by_email = connector.organization.members.index_by { |m| m.email.downcase }
    resolver = Scm::CommitAuthorResolver.new(organization: connector.organization)

    commits = provider.fetch_commits(
      repository.full_name,
      branch: repository.default_branch,
      since: GithubSyncJob::SYNC_WINDOW.ago
    )

    existing_by_sha = Scm::ExistingCommitMetadata.call(
      organization_id: connector.organization_id, tool_name: "github", shas: commits.map { |c| c["id"] }
    )

    stats_calls = 0
    commits.each do |commit|
      next if commit["timestamp"].blank?

      existing = existing_by_sha[commit["id"].to_s]
      # A merge commit's diff repeats its branch's lines: it gets an explicit zero, costs no stats call
      # and overrides stored stats (so rows written before this rule heal on the next sync).
      if Scm::MergeCommit.merge?(commit)
        line_stats = Scm::MergeCommit::ZERO_LINES
      else
        line_stats = Scm::ExistingCommitMetadata.measured_line_stats(existing)
        line_stats, stats_calls = resolve_line_stats(provider, repository, commit, stats_calls) if line_stats.nil?
      end
      upsert_commit_event(connector, repository, commit, resolver, line_stats, existing)
    end

    persist_pull_requests(connector, repository, provider, member_by_email, commits)
    ScmIdentityReattributionJob.perform_async(connector.organization_id, "github") if resolver.learned_count.positive?

    repository.mark_synced!
    finish_activity_job!(connector)
  rescue ActiveRecord::RecordNotFound => e
    Rails.logger.error("[GithubRepositoryActivitySyncJob] Record not found: #{e.message}")
    finish_activity_job!(connector) if defined?(connector) && connector
  end

  private

  # Returns [line_stats_hash_or_nil, updated_stats_calls]. Within budget, fetches real stats;
  # a per-commit error or an exhausted budget yields a partial marker (never a fake 0).
  def resolve_line_stats(provider, repository, commit, stats_calls)
    return [ { lines_partial: true }, stats_calls ] if stats_calls >= MAX_STATS_CALLS_PER_REPO

    stats = provider.fetch_commit_stats(repository.full_name, commit["id"])
    [ stats, stats_calls + 1 ]
  rescue Oauth::GithubApiError, ArgumentError => e
    Rails.logger.warn("[GithubRepositoryActivitySyncJob] commit stats failed for #{repository.full_name}@#{commit['id']}: #{e.message}")
    [ { lines_partial: true }, stats_calls + 1 ]
  end

  def upsert_commit_event(connector, repository, commit, resolver, line_stats, existing)
    author_email = commit.dig("author", "email")&.downcase
    author_login = commit.dig("author", "login")
    user = resolver.resolve(email: author_email, login: author_login)

    metadata = Scm::ExistingCommitMetadata.carried_fields(existing).merge(
      sha: commit["id"],
      message: commit["message"],
      author_name: commit.dig("author", "name"),
      git_author_email: author_email,
      github_author_login: Scm::GithubAuthorIdentity.login_from(email: author_email, login: author_login),
      url: commit["url"]
    )
    metadata[:parent_count] = commit["parent_count"] unless commit["parent_count"].nil?
    if line_stats[:lines_partial]
      metadata[:lines_partial] = true
    else
      metadata[:additions] = line_stats[:additions]
      metadata[:deletions] = line_stats[:deletions]
      metadata[:changed_files] = line_stats[:changed_files]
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
      tool_name: "github",
      event_type: "commit",
      occurred_at: Time.zone.parse(commit["timestamp"]),
      metadata: metadata
    )
  end

  def persist_pull_requests(connector, repository, provider, member_by_email, commits)
    return unless connector.sync_pull_requests?

    # A GitHub login is not an email: resolve login -> member, not login against email.
    authors = Scm::AuthorResolver.build(
      organization_id: connector.organization_id, tool_name: "github",
      member_by_email: member_by_email, commits: commits
    )

    pull_requests = provider.fetch_pull_requests(
      repository.full_name,
      updated_after: GithubSyncJob::SYNC_WINDOW.ago
    )

    pull_requests.each do |pr|
      next if pr[:updated_at].blank?

      user = authors.resolve(pr[:author_username], pr[:author_id])

      Scm::PullRequestUpsert.call(
        repository: repository,
        ingest_channel:   "webhook",
        user_resolution: "inferred",
        unique_key: "pr_number",
        number: pr[:number],
        organization_id: connector.organization_id,
        user_id: user&.id,
        project_id: repository.project_id,
        tool_name: "github",
        event_type: "review",
        occurred_at: Scm::PullRequestUpsert.occurred_at(created_at: pr[:created_at], updated_at: pr[:updated_at]),
        metadata: {
          pr_number: pr[:number],
          pr_title: pr[:title],
          pr_state: pr[:state],
          repository_id: repository.id,
          author: pr[:author_username],
          url: pr[:web_url],
          created_at: pr[:created_at],
          merged_at: pr[:merged_at],
          closed_at: pr[:closed_at],
          additions: pr[:additions],
          deletions: pr[:deletions]
        }
      )
    end
  end
end
