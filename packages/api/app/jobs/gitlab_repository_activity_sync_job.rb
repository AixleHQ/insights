# frozen_string_literal: true

# Handles activity sync (commits, MRs, pipelines) for a single GitLab repository.
# Enqueued in bulk by GitlabSyncJob — one job per repo.
# When all per-repo jobs finish, the last one calls connector.mark_synced! via a
# decrementing counter on organization_connectors.pending_activity_jobs.
class GitlabRepositoryActivitySyncJob < ApplicationJob
  include ConnectorActivityCounter

  queue_as :repo_activity

  def perform(connector_id, repository_id, sync_run_id = nil)
    @activity_sync_run_id = sync_run_id
    connector  = OrganizationConnector.find(connector_id)
    repository = connector.repositories.find(repository_id)

    member_by_email = connector.organization.members.index_by { |m| m.email.downcase }

    commits_future = Concurrent::Promises.future do
      Oauth::GitlabProvider.new(connector).fetch_commits(
        repository.external_id,
        ref_name: repository.default_branch,
        since: GitlabSyncJob::SYNC_WINDOW.ago
      )
    end

    mrs_future = Concurrent::Promises.future do
      Oauth::GitlabProvider.new(connector).fetch_merge_requests(
        repository.external_id,
        updated_after: GitlabSyncJob::SYNC_WINDOW.ago
      )
    end

    pipelines_future = Concurrent::Promises.future do
      Oauth::GitlabProvider.new(connector).fetch_pipelines(
        repository.external_id,
        updated_after: GitlabSyncJob::SYNC_WINDOW.ago
      )
    end

    commits   = commits_future.value!
    mrs       = mrs_future.value!
    pipelines = pipelines_future.value!

    commits.each { |commit| create_commit_event(connector, repository, commit, member_by_email) }
    persist_merge_requests(connector, repository, mrs, member_by_email)
    persist_pipelines(connector, repository, pipelines)

    repository.mark_synced!
    finish_activity_job!(connector)
  rescue ActiveRecord::RecordNotFound => e
    Rails.logger.error("[GitlabRepositoryActivitySyncJob] Record not found: #{e.message}")
    finish_activity_job!(connector) if defined?(connector) && connector
  end

  private

  def create_commit_event(connector, repository, commit, member_by_email)
    author_email = commit.dig("author", "email")&.downcase
    user = member_by_email[author_email] if author_email

    metadata = {
      sha: commit["id"],
      message: commit["message"],
      author_name: commit.dig("author", "name"),
      git_author_email: author_email,
      url: commit["url"]
    }
    metadata[:parent_count] = commit["parent_count"] unless commit["parent_count"].nil?
    merge_line_stats!(metadata, commit)

    ToolEvents::ConnectorUpsert.call(
      ingest_channel:   "webhook",
      user_resolution: "inferred",
      unique_key: "sha",
      unique_value: commit["id"],
      organization_id: connector.organization_id,
      user_id: user&.id,
      repository_id: repository.id,
      project_id: repository.project_id,
      tool_name: "gitlab",
      event_type: "commit",
      occurred_at: Time.parse(commit["timestamp"]),
      metadata: metadata
    )
  end

  # GitLab returns additions/deletions inline via with_stats. When present, record them;
  # otherwise mark the commit lines_partial (never a fake 0) for the backfill job to fill.
  # A merge commit (more than one parent) records an explicit zero instead (Scm::MergeCommit).
  def merge_line_stats!(metadata, commit)
    return metadata.merge!(Scm::MergeCommit::ZERO_LINES) if Scm::MergeCommit.merge?(commit)

    additions = commit["additions"]
    deletions = commit["deletions"]
    if additions.nil? && deletions.nil?
      metadata[:lines_partial] = true
    else
      metadata[:additions] = additions.to_i
      metadata[:deletions] = deletions.to_i
      metadata[:changed_files] = commit["changed_files"]
    end
  end

  # GitLab's commit API carries only the git email (no GitLab username), so MR authors resolve
  # through the member's linked GitLab identity (username or user id); unmatched authors stay
  # unattributed.
  def persist_merge_requests(connector, repository, merge_requests, member_by_email)
    return unless connector.sync_pull_requests?

    authors = Scm::AuthorResolver.build(
      organization_id: connector.organization_id, tool_name: "gitlab", member_by_email: member_by_email
    )

    merge_requests.each do |mr|
      Scm::PullRequestUpsert.call(
        repository: repository,
        ingest_channel:   "webhook",
        user_resolution: "inferred",
        unique_key: "mr_iid",
        number: mr[:iid],
        organization_id: connector.organization_id,
        user_id: authors.resolve(mr[:author_username], mr[:author_id])&.id,
        project_id: repository.project_id,
        tool_name: "gitlab",
        event_type: "review",
        occurred_at: Scm::PullRequestUpsert.occurred_at(created_at: mr[:created_at], updated_at: mr[:updated_at]),
        metadata: {
          mr_iid: mr[:iid],
          mr_title: mr[:title],
          mr_state: mr[:state],
          repository_id: repository.id,
          author: mr[:author_username],
          url: mr[:web_url],
          created_at: mr[:created_at],
          merged_at: mr[:merged_at],
          closed_at: mr[:closed_at]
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
        tool_name: "gitlab",
        event_type: "other",
        occurred_at: Time.parse(pipeline[:updated_at]),
        metadata: {
          pipeline_id: pipeline[:id],
          status: pipeline[:status],
          ref: pipeline[:ref],
          repository_id: repository.id,
          duration: pipeline[:duration],
          sha: pipeline[:sha],
          url: pipeline[:web_url]
        }
      )
    end
  end
end
