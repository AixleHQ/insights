# frozen_string_literal: true

# Backfills additions/deletions/changed_files onto historical commit tool_events that were persisted
# before line-stat collection existed (AIX-781), or that were marked lines_partial when a sync
# exceeded its per-repo stats budget.
#
# Processes one repository per run-unit so the GitHub/Bitbucket per-commit stats budget
# (MAX_STATS_CALLS_PER_REPO) applies per repo per run. GitLab/Bitbucket need one API call per commit;
# GitHub likewise. Rows still over budget keep lines_partial: true and are picked up on the next run.
#
# Idempotent: the gap query only selects commits missing the `additions` metadata key, so a re-run
# fills only the remaining gaps and never double-counts. Bounded via the max_repos / since arguments.
class ScmLineStatsBackfillJob < ApplicationJob
  queue_as :repo_activity

  # Shared per-repo budget — identical ceiling to the live sync jobs.
  MAX_STATS_CALLS_PER_REPO = GithubRepositoryActivitySyncJob::MAX_STATS_CALLS_PER_REPO

  SCM_TOOL_NAMES = %w[github gitlab bitbucket].freeze

  # organization_id: required. repository_id: optional single-repo scope. since: optional lower bound
  # on occurred_at. max_repos: optional cap on repositories processed this run.
  def perform(organization_id, repository_id: nil, since: nil, max_repos: nil)
    organization = Organization.find(organization_id)

    repositories = gap_repositories(organization, repository_id:, since:)
    repositories = repositories.limit(max_repos) if max_repos

    filled = partial = errored = 0
    repositories.each do |repository|
      result = backfill_repository(repository, since:)
      filled  += result[:filled]
      partial += result[:partial]
      errored += result[:errored]
    end

    Rails.logger.info(
      "[ScmLineStatsBackfillJob] org=#{organization_id} filled=#{filled} partial=#{partial} errored=#{errored}"
    )
    { filled:, partial:, errored: }
  end

  private

  # Repositories that still have at least one commit event missing line stats.
  def gap_repositories(organization, repository_id:, since:)
    repo_ids = gap_commit_scope(organization, since:).distinct.pluck(:repository_id).compact
    repo_ids &= [ repository_id ] if repository_id
    Repository.where(id: repo_ids).includes(:organization_connector)
  end

  def gap_commit_scope(organization, since:)
    scope = organization.tool_events
      .where(event_type: "commit", tool_name: SCM_TOOL_NAMES)
      .where("NOT (metadata ? 'additions')")
      .where("COALESCE((metadata->>'parent_count')::int, 0) <= 1") # merge commits carry no lines
    scope = scope.where("occurred_at >= ?", since) if since
    scope
  end

  def backfill_repository(repository, since:)
    connector = repository.organization_connector
    provider  = Oauth::BaseProvider.for(connector)
    events = gap_commit_scope(connector.organization, since:).where(repository_id: repository.id)

    stats_calls = 0
    filled = partial = errored = 0

    events.find_each do |event|
      sha = event.metadata["sha"]
      next if sha.blank?

      if stats_calls >= MAX_STATS_CALLS_PER_REPO
        mark_partial!(event)
        partial += 1
        next
      end

      stats_calls += 1
      stats = fetch_stats(provider, repository, sha)
      stats_calls += stats.fetch(:calls, 1) - 1
      if stats[:lines_partial]
        mark_partial!(event)
        partial += 1
        next
      end

      event.update!(metadata: event.metadata.merge(
        "additions" => stats[:additions],
        "deletions" => stats[:deletions],
        "changed_files" => stats[:changed_files]
      ).except("lines_partial"))
      filled += 1
    rescue Oauth::GithubApiError, Oauth::GitlabApiError, Oauth::BitbucketApiError, ArgumentError => e
      Rails.logger.warn("[ScmLineStatsBackfillJob] stats failed for #{repository.full_name}@#{sha}: #{e.message}")
      mark_partial!(event)
      errored += 1
    end

    { filled:, partial:, errored: }
  end

  # Dispatches to the provider's per-commit stats method using the repo identifier that provider
  # expects (GitHub/Bitbucket use full_name; GitLab uses the numeric external_id).
  def fetch_stats(provider, repository, sha)
    case repository.organization_connector.connector_type
    when "github"
      provider.fetch_commit_stats(repository.full_name, sha)
    when "gitlab"
      provider.fetch_commit_stats(repository.external_id, sha)
    when "bitbucket"
      workspace, repo_slug = repository.full_name.to_s.split("/", 2)
      provider.fetch_diffstat(workspace, repo_slug, sha)
    else
      raise ArgumentError, "unsupported connector type for line backfill: #{repository.organization_connector.connector_type}"
    end
  end

  def mark_partial!(event)
    event.update!(metadata: event.metadata.merge("lines_partial" => true))
  end
end
