# frozen_string_literal: true

class GitlabSyncJob < ApplicationJob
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

    Rails.logger.info("[GitlabSyncJob] Starting #{action} for connector #{connector_id}")

    case action
    when "sync"
      @sync_started_at = Time.current
      @connector.update_column(:activity_sync_started_at, @sync_started_at)
      fanned_out = sync_projects
      # When child jobs were enqueued, mark_synced! is deferred to the last one.
      return if fanned_out
    when "webhook"
      process_webhook
    else
      Rails.logger.warn("[GitlabSyncJob] Unknown action: #{action}")
    end

    delivery&.mark_delivered!
    @connector.mark_synced!(sync_started_at: @sync_started_at)
    Rails.logger.info("[GitlabSyncJob] Completed #{action} for connector #{connector_id}")
  rescue ActiveRecord::RecordNotFound
    Rails.logger.error("[GitlabSyncJob] Connector #{connector_id} not found")
    delivery&.mark_failed!("Connector not found")
  rescue Oauth::TokenRefreshError => e
    Rails.logger.error("[GitlabSyncJob] Token refresh failed for connector #{connector_id}: #{e.message}")
    @connector&.mark_error!(e.message, sync_started_at: @sync_started_at)
    delivery&.mark_failed!(e.message)
  rescue StandardError => e
    Rails.logger.error("[GitlabSyncJob] Failed: #{e.message}")
    @connector&.mark_error!(e.message, sync_started_at: @sync_started_at)
    delivery&.update!(last_error: e.message)
    raise
  end

  private

  # Fans out one GitlabRepositoryActivitySyncJob per repo onto the capped
  # :repo_activity queue; mark_synced! is deferred to the last child via a
  # counter on the connector. Returns true when child jobs were enqueued.
  def sync_projects
    return false unless @connector.sync_repositories?

    provider = Oauth::BaseProvider.for(@connector)
    projects = provider.fetch_repositories(all_pages: true)

    projects.each do |project_data|
      sync_project(project_data)
    end

    enqueue_activity_jobs(@connector)
  end

  def activity_job_class
    GitlabRepositoryActivitySyncJob
  end

  def sync_project(project_data)
    repository = Repository.find_or_initialize_by(
      organization_connector: @connector,
      external_id:            project_data[:external_id].to_s
    )

    repository.update!(
      name:           project_data[:name],
      full_name:      project_data[:full_name],
      url:            project_data[:html_url],
      html_url:       project_data[:html_url],
      clone_url:      project_data[:clone_url],
      default_branch: project_data[:default_branch],
      is_private:     project_data[:is_private],
      description:    project_data[:description]
    )
  end

  def process_webhook
    event_type = @options[:event_type]
    payload    = @options[:payload]

    case event_type
    when "Push Hook"
      process_push_event(payload)
    when "Merge Request Hook"
      process_merge_request_event(payload)
    when "Pipeline Hook"
      process_pipeline_event(payload)
    else
      Rails.logger.info("[GitlabSyncJob] Ignoring webhook event: #{event_type}")
    end
  end

  def process_push_event(payload)
    repository = find_repository(payload["project_id"])
    return unless repository

    commits = payload["commits"] || []
    return if commits.empty?

    member_by_email = load_member_by_email
    commits.each { |commit| create_commit_event(repository, commit, member_by_email) }
  end

  def process_merge_request_event(payload)
    return unless @connector.sync_pull_requests?

    repository = find_repository(payload.dig("project", "id"))
    return unless repository

    mr = payload["object_attributes"]
    # payload["user"] is whoever triggered the hook; object_attributes.author_id is the MR author.
    actor = payload["user"] || {}
    author_username = actor["username"] if actor["id"].present? && actor["id"].to_s == mr["author_id"].to_s
    authors = Scm::AuthorResolver.build(
      organization_id: @connector.organization_id, tool_name: "gitlab", member_by_email: load_member_by_email
    )

    Scm::PullRequestUpsert.call(
      repository:      repository,
      ingest_channel:   "webhook",
      user_resolution: "inferred",
      unique_key:      "mr_iid",
      number:          mr["iid"],
      organization_id: @connector.organization_id,
      user_id:         authors.resolve(mr["author_id"], author_username)&.id,
      project_id:      repository.project_id,
      tool_name:       "gitlab",
      event_type:      "review",
      occurred_at:     Scm::PullRequestUpsert.occurred_at(created_at: mr["created_at"], updated_at: mr["updated_at"]),
      metadata: {
        action:        mr["action"],
        mr_iid:        mr["iid"],
        mr_title:      mr["title"],
        mr_state:      mr["state"],
        repository_id: repository.id,
        author:        author_username,
        url:           mr["url"] || mr["last_commit"]&.dig("url"),
        created_at:    mr["created_at"],
        merged_at:     mr["merged_at"],
        closed_at:     mr["closed_at"]
      }
    )
  end

  def process_pipeline_event(payload)
    repository = find_repository(payload.dig("project", "id"))
    return unless repository

    pipeline = payload["object_attributes"]

    ToolEvents::ConnectorUpsert.call(
      ingest_channel:   "webhook",
      user_resolution: "inferred",
      unique_key:      "pipeline_id",
      unique_value:    pipeline["id"],
      organization_id: @connector.organization_id,
      repository_id:   repository.id,
      project_id:      repository.project_id,
      tool_name:       "gitlab",
      event_type:      "other",
      occurred_at:     Time.parse(pipeline["created_at"] || pipeline["updated_at"]),
      metadata: {
        pipeline_id: pipeline["id"],
        status:      pipeline["status"],
        ref:         pipeline["ref"],
        repository_id: repository.id,
        duration:    pipeline["duration"],
        sha:         pipeline["sha"]
      }
    )
  end

  def find_repository(external_id)
    @connector.repositories.find_by(external_id: external_id.to_s)
  end

  def load_member_by_email
    @connector.organization.members.index_by { |m| m.email.downcase }
  end

  def create_commit_event(repository, commit, member_by_email = {})
    author_email = commit.dig("author", "email")&.downcase
    user = member_by_email[author_email] if author_email

    ToolEvents::ConnectorUpsert.call(
      ingest_channel:   "webhook",
      user_resolution: "inferred",
      unique_key:      "sha",
      unique_value:    commit["id"],
      organization_id: @connector.organization_id,
      user_id:         user&.id,
      repository_id:   repository.id,
      project_id:      repository.project_id,
      tool_name:       "gitlab",
      event_type:      "commit",
      occurred_at:     Time.parse(commit["timestamp"]),
      metadata: {
        sha:              commit["id"],
        message:          commit["message"],
        author_name:      commit.dig("author", "name"),
        git_author_email: author_email,
        url:              commit["url"]
      }
    )
  end
end
