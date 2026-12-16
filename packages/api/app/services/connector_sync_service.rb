# frozen_string_literal: true

class ConnectorSyncService
  def self.enqueue(connector)
    case connector.connector_type
    when "github"    then GithubSyncJob.perform_later(connector.id)
    when "gitlab"    then GitlabSyncJob.perform_later(connector.id)
    when "bitbucket" then BitbucketSyncJob.perform_later(connector.id)
    when "jira"           then JiraSyncJob.perform_later(connector.id, "sync")
    when "linear"         then LinearSyncJob.perform_later(connector.id, "sync")
    when "github_copilot" then GithubCopilotSyncJob.perform_later(connector.id)
    when "cursor"         then CursorSyncJob.perform_later(connector.id)
    when "openrouter", "anthropic", "openai", "gemini"
      AiUsageSyncJob.perform_async(connector.organization_id, connector.connector_type)
      AnthropicSeatSyncJob.perform_later(connector.id) if connector.connector_type == "anthropic"
    end
  end
end
