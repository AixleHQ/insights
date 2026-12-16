# frozen_string_literal: true

class BitbucketSyncJob < ApplicationJob
  include ConnectorActivityFanout

  queue_as :connectors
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

    Rails.logger.info("[BitbucketSyncJob] Starting #{action} for connector #{connector_id}")

    case action
    when "sync"
      @sync_started_at = Time.current
      @connector.update_column(:activity_sync_started_at, @sync_started_at)
      fanned_out = sync_repositories
      # When child jobs were enqueued, mark_synced! is deferred to the last one.
      return if fanned_out
    when "webhook"
      process_webhook
    else
      Rails.logger.warn("[BitbucketSyncJob] Unknown action: #{action}")
    end

    delivery&.mark_delivered!
    @connector.mark_synced!(sync_started_at: @sync_started_at)
    Rails.logger.info("[BitbucketSyncJob] Completed #{action} for connector #{connector_id}")
  rescue ActiveRecord::RecordNotFound
    Rails.logger.error("[BitbucketSyncJob] Connector #{connector_id} not found")
    delivery&.mark_failed!("Connector not found")
  rescue Oauth::TokenRefreshError => e
    Rails.logger.error("[BitbucketSyncJob] Token refresh failed for connector #{connector_id}: #{e.message}")
    @connector&.mark_error!(e.message, sync_started_at: @sync_started_at)
    delivery&.mark_failed!(e.message)
  rescue StandardError => e
    Rails.logger.error("[BitbucketSyncJob] Failed: #{e.message}")
    @connector&.mark_error!(e.message, sync_started_at: @sync_started_at)
    delivery&.update!(last_error: e.message)
    raise
  end

  private

  # Fans out one BitbucketRepositoryActivitySyncJob per repo onto the capped
  # :repo_activity queue; mark_synced! is deferred to the last child via a
  # counter on the connector. Returns true when child jobs were enqueued.
  def sync_repositories
    return false unless @connector.sync_repositories?

    provider = Oauth::BaseProvider.for(@connector)
    repos = provider.fetch_repositories(all_pages: true)

    repos.each do |repo_data|
      sync_repository(repo_data)
    end

    enqueue_activity_jobs(@connector)
  end

  def activity_job_class
    BitbucketRepositoryActivitySyncJob
  end

  def sync_repository(repo_data)
    repository = Repository.find_or_initialize_by(
      organization_connector: @connector,
      external_id:            repo_data[:external_id].to_s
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

  def process_webhook
    event_type = @options[:event_type]
    payload    = @options[:payload]

    case event_type
    when "repo:push"
      process_push_event(payload)
    when "pullrequest:created", "pullrequest:updated", "pullrequest:fulfilled", "pullrequest:rejected"
      process_pull_request_event(payload, event_type)
    when "pipeline:created", "pipeline:started", "pipeline:completed"
      process_pipeline_event(payload)
    else
      Rails.logger.info("[BitbucketSyncJob] Ignoring webhook event: #{event_type}")
    end
  end

  def process_push_event(payload)
    repository = find_repository(payload.dig("repository", "uuid"))
    return unless repository

    changes = payload.dig("push", "changes") || []
    all_commits = changes.flat_map { |change| change["commits"] || [] }
    return if all_commits.empty?

    member_by_email = load_member_by_email
    all_commits.each { |commit| create_commit_event(repository, commit, member_by_email) }
  end

  def process_pull_request_event(payload, event_type)
    return unless @connector.sync_pull_requests?

    repository = find_repository(payload.dig("repository", "uuid"))
    return unless repository

    pr     = payload["pullrequest"]
    action = event_type.split(":").last
    normalized = Oauth::BitbucketProvider.normalize_pull_request(pr)
    authors = Scm::AuthorResolver.build(
      organization_id: @connector.organization_id, tool_name: "bitbucket", member_by_email: load_member_by_email
    )
    # A webhook has no commits, so it cannot reach the commit path the repository sync uses.
    # user_id is only written when it resolves here: a nil would wipe the attribution the sync
    # already stored (ConnectorUpsert treats user_id as mutable).
    author_id = authors.resolve(normalized[:author_account_id], normalized[:author_uuid], normalized[:author_username])&.id

    Scm::PullRequestUpsert.call(
      repository:      repository,
      ingest_channel:   "webhook",
      user_resolution: "inferred",
      unique_key:      "pullrequest_id",
      number:          pr["id"],
      organization_id: @connector.organization_id,
      **(author_id ? { user_id: author_id } : {}),
      project_id:      repository.project_id,
      tool_name:       "bitbucket",
      event_type:      "review",
      occurred_at:     Scm::PullRequestUpsert.occurred_at(created_at: normalized[:created_at], updated_at: normalized[:updated_at]),
      metadata: {
        action:          action,
        pullrequest_id:  pr["id"],
        pr_title:        pr["title"],
        pr_state:        pr["state"],
        repository_id:   repository.id,
        author:          normalized[:author_username],
        url:             pr.dig("links", "html", "href"),
        created_at:      normalized[:created_at],
        merged_at:       normalized[:merged_at],
        closed_at:       normalized[:closed_at]
      }
    )
  end

  def process_pipeline_event(payload)
    repository = find_repository(payload.dig("repository", "uuid"))
    return unless repository

    pipeline = payload["pipeline"]
    return if pipeline.blank?

    pipeline_id = pipeline["uuid"] || pipeline["build_number"]

    ToolEvents::ConnectorUpsert.call(
      ingest_channel:   "webhook",
      user_resolution: "inferred",
      unique_key:      "pipeline_id",
      unique_value:    pipeline_id,
      organization_id: @connector.organization_id,
      repository_id:   repository.id,
      project_id:      repository.project_id,
      tool_name:       "bitbucket",
      event_type:      "other",
      occurred_at:     Time.parse(pipeline["completed_on"] || pipeline["created_on"] || Time.current.iso8601),
      metadata: {
        pipeline_id:   pipeline_id,
        status:        pipeline.dig("state", "name"),
        ref:           pipeline.dig("target", "ref_name"),
        repository_id: repository.id,
        sha:           pipeline.dig("target", "commit", "hash"),
        url:           pipeline.dig("links", "html", "href")
      }
    )
  end

  def find_repository(external_id)
    @connector.repositories.find_by(external_id: external_id)
  end

  def load_member_by_email
    @connector.organization.members.index_by { |member| member.email.downcase }
  end

  def create_commit_event(repository, commit, member_by_email = {})
    author_email = commit.dig("author", "email") || Oauth::BitbucketProvider.extract_email(commit.dig("author", "raw"))
    user = member_by_email[author_email] if author_email

    ToolEvents::ConnectorUpsert.call(
      ingest_channel:   "webhook",
      user_resolution: "inferred",
      unique_key:      "sha",
      unique_value:    commit["hash"] || commit["id"],
      organization_id: @connector.organization_id,
      user_id:         user&.id,
      repository_id:   repository.id,
      project_id:      repository.project_id,
      tool_name:       "bitbucket",
      event_type:      "commit",
      occurred_at:     Time.parse(commit["date"] || commit["timestamp"] || Time.current.iso8601),
      metadata: {
        sha:                          commit["hash"] || commit["id"],
        message:                      commit["message"],
        author_name:                  commit.dig("author", "user", "display_name") || commit.dig("author", "name"),
        git_author_email:             author_email,
        bitbucket_author_account_id: commit.dig("author", "user", "account_id") || commit.dig("author", "account_id"),
        bitbucket_author_uuid:        commit.dig("author", "user", "uuid") || commit.dig("author", "uuid")
      }
    )
  end
end
