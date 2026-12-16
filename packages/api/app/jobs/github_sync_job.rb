# frozen_string_literal: true

class GithubSyncJob < ApplicationJob
  include ConnectorActivityFanout

  queue_as :connectors

  # Recent commits pulled from the GitHub API during connector sync (matches GitLab sync window).
  SYNC_WINDOW = 30.days

  retry_on StandardError, wait: :polynomially_longer, attempts: 3 do |job, error|
    opts = ApplicationJob.symbolized_job_options(job)
    WebhookDelivery.find_by(id: opts[:delivery_id])&.mark_failed!(error.message)
  end

  def perform(connector_id, action = "sync", options = {})
    @options   = options.symbolize_keys
    delivery   = action == "webhook" ? WebhookDelivery.find_by(id: @options[:delivery_id]) : nil
    delivery&.mark_processing!

    @connector = OrganizationConnector.find(connector_id)

    Rails.logger.info("[GithubSyncJob] Starting #{action} for connector #{connector_id}")

    case action
    when "sync"
      @sync_started_at = Time.current
      @connector.update_column(:activity_sync_started_at, @sync_started_at)
      ScmIdentityLearningJob.perform_async(@connector.organization_id)
      fanned_out = sync_repositories
      # When child jobs were enqueued, mark_synced! is deferred to the last one.
      return if fanned_out
    when "refresh_token"
      refresh_token
    when "webhook"
      process_webhook
    else
      Rails.logger.warn("[GithubSyncJob] Unknown action: #{action}")
    end

    delivery&.mark_delivered!
    @connector.mark_synced!(sync_started_at: @sync_started_at)
    Rails.logger.info("[GithubSyncJob] Completed #{action} for connector #{connector_id}")
  rescue ActiveRecord::RecordNotFound
    Rails.logger.error("[GithubSyncJob] Connector #{connector_id} not found")
    delivery&.mark_failed!("Connector not found")
  rescue StandardError => e
    @connector&.mark_error!(e.message, sync_started_at: @sync_started_at)
    Rails.logger.error("[GithubSyncJob] Failed: #{e.message}")
    delivery&.update!(last_error: e.message)
    raise
  end

  private

  # Fans out one GithubRepositoryActivitySyncJob per project-linked repo onto the
  # capped :repo_activity queue; mark_synced! is deferred to the last child via a
  # counter on the connector. Returns true when child jobs were enqueued.
  # Passing fanout: false runs the inline backfill instead — used by the
  # installation webhook, which needs history visible synchronously.
  def sync_repositories(fanout: true)
    return false unless @connector.sync_repositories?

    provider = Oauth::BaseProvider.for(@connector)
    repos = provider.fetch_repositories

    repos.each do |repo_data|
      sync_repository(repo_data)
    end

    return enqueue_activity_jobs(@connector) if fanout

    sync_recent_activity(provider)
    false
  end

  def activity_job_class
    GithubRepositoryActivitySyncJob
  end

  # GitHub only backfills repositories linked to a project.
  def fanout_repository_scope(connector)
    connector.repositories.where.not(project_id: nil)
  end

  def sync_repository(repo_data)
    repository = @connector.repositories.find_or_initialize_by(
      external_id: repo_data[:external_id].to_s
    )

    repository.update!(
      name:           repo_data[:name],
      full_name:      repo_data[:full_name],
      url:            repo_data[:html_url],
      html_url:       repo_data[:html_url],
      clone_url:      repo_data[:clone_url],
      default_branch: repo_data[:default_branch],
      is_private:     repo_data[:is_private],
      description:    repo_data[:description]
    )
  end

  def refresh_token
    provider = Oauth::BaseProvider.for(@connector)
    token_data = provider.refresh_access_token

    @connector.update!(
      access_token:     token_data[:access_token],
      refresh_token:    token_data[:refresh_token],
      token_expires_at: token_data[:expires_at]
    )
  end

  def process_webhook
    event_type = @options[:event_type]
    payload    = @options[:payload]

    case event_type
    when "push"
      process_push_event(payload)
    when "pull_request"
      process_pull_request_event(payload)
    when "installation", "installation_repositories"
      sync_repositories(fanout: false)
    else
      Rails.logger.info("[GithubSyncJob] Ignoring webhook event: #{event_type}")
    end
  end

  def process_push_event(payload)
    repository = find_repository(payload.dig("repository", "id"))
    return unless repository

    commits = payload["commits"] || []
    return if commits.empty?

    resolver = commit_author_resolver
    commits.each { |commit| create_commit_event(repository, commit, resolver) }
    reattribute_if_learned(resolver)
  end

  def process_pull_request_event(payload)
    return unless @connector.sync_pull_requests?

    repository = find_repository(payload.dig("repository", "id"))
    return unless repository

    pr     = payload["pull_request"]
    action = payload["action"]

    # Same dedup key as GithubRepositoryActivitySyncJob: every delivery for a PR (and the periodic
    # sync of it) updates one event instead of inserting another. A login is not an email, so the
    # author resolves through the linked GitHub identity.
    authors = Scm::AuthorResolver.build(
      organization_id: @connector.organization_id, tool_name: "github", member_by_email: load_member_by_email
    )
    login = pr.dig("user", "login")
    # A webhook has no commits, so it cannot reach the commit path (login -> commit email -> member)
    # the repository sync uses. user_id is only written when it resolves here: a nil would wipe the
    # attribution the sync already stored (ConnectorUpsert treats user_id as mutable).
    author_id = authors.resolve(login, pr.dig("user", "id"))&.id

    Scm::PullRequestUpsert.call(
      repository:      repository,
      ingest_channel:  "webhook",
      user_resolution: "inferred",
      unique_key:      "pr_number",
      number:          pr["number"],
      organization_id: @connector.organization_id,
      **(author_id ? { user_id: author_id } : {}),
      project_id:      repository.project_id,
      tool_name:       "github",
      event_type:      "review",
      occurred_at:     Scm::PullRequestUpsert.occurred_at(created_at: pr["created_at"], updated_at: pr["updated_at"]),
      metadata: {
        action:        action,
        pr_number:     pr["number"],
        pr_title:      pr["title"],
        pr_state:      pr["state"],
        repository_id: repository.id,
        author:        login,
        url:           pr["html_url"],
        created_at:    pr["created_at"],
        merged_at:     pr["merged_at"],
        closed_at:     pr["closed_at"],
        additions:     pr["additions"],
        deletions:     pr["deletions"]
      }
    )
  end

  def find_repository(external_id)
    @connector.repositories.find_by(external_id: external_id.to_s)
  end

  # PR webhooks resolve a login through AuthorResolver, which still indexes members by email
  # for the commit-identity fallback. Commit ingest uses CommitAuthorResolver instead.
  def load_member_by_email
    @connector.organization.members.index_by { |m| m.email.downcase }
  end

  def commit_author_resolver
    Scm::CommitAuthorResolver.new(organization: @connector.organization)
  end

  def reattribute_if_learned(resolver)
    ScmIdentityReattributionJob.perform_async(@connector.organization_id, "github") if resolver.learned_count.positive?
  end

  # Backfills recent commits for repositories linked to a project. Push webhooks still drive
  # live updates; this makes history visible immediately after linking a repo (GitLab parity).
  def sync_recent_activity(provider)
    resolver = commit_author_resolver

    @connector.repositories.where.not(project_id: nil).find_each do |repository|
      next if repository.full_name.blank?

      commits = provider.fetch_commits(
        repository.full_name,
        branch: repository.default_branch,
        since: self.class::SYNC_WINDOW.ago
      )

      commits.each do |commit|
        next if commit["timestamp"].blank?

        upsert_commit_event(repository, commit, resolver)
      end

      repository.mark_synced!
    end
    reattribute_if_learned(resolver)
  end

  def upsert_commit_event(repository, commit, resolver)
    author_email = commit.dig("author", "email")&.downcase
    author_login = commit.dig("author", "login")
    user = resolver.resolve(email: author_email, login: author_login)

    ToolEvents::ConnectorUpsert.call(
      ingest_channel:   "webhook",
      user_resolution: "inferred",
      unique_key:       "sha",
      unique_value:     commit["id"],
      organization_id:  @connector.organization_id,
      user_id:          user&.id,
      repository_id:    repository.id,
      project_id:       repository.project_id,
      tool_name:        "github",
      event_type:       "commit",
      occurred_at:      Time.zone.parse(commit["timestamp"]),
      metadata:         {
        sha:                commit["id"],
        message:            commit["message"],
        author_name:        commit.dig("author", "name"),
        git_author_email:   author_email,
        github_author_login: Scm::GithubAuthorIdentity.login_from(email: author_email, login: author_login),
        github_author_id:   commit.dig("author", "github_id"),
        url:                commit["url"]
      }
    )
  end

  def create_commit_event(repository, commit, resolver)
    author_email = commit.dig("author", "email")&.downcase
    author_login = commit.dig("author", "username")
    user = resolver.resolve(email: author_email, login: author_login)

    ToolEvent.create!(
      organization_id: @connector.organization_id,
      user_id:         user&.id,
      repository_id:   repository.id,
      project_id:      repository.project_id,
      tool_name:       "github",
      event_type:      "commit",
      occurred_at:     Time.parse(commit["timestamp"]),
      **ToolEvents::CanonicalColumns.for(
        ingest_channel: "webhook", user_id: user&.id, user_resolution: "inferred"
      ),
      metadata: {
        sha:                commit["id"],
        message:            commit["message"],
        author_name:        commit.dig("author", "name"),
        git_author_email:   author_email,
        github_author_login: Scm::GithubAuthorIdentity.login_from(email: author_email, login: author_login),
        url:                commit["url"]
      }
    )
  end
end
