# frozen_string_literal: true

class ToolEventSerializer < BaseSerializer
  include ToolEventAttributes

  attributes :id, :organization_id, :user_id, :project_id,
             :tool_name, :event_type, :model,
             :cost_usd, :duration_ms

  datetime_attribute :occurred_at
  datetime_attribute :created_at

  # Include user association
  attribute :user do |event|
    if event.user && !ToolEventAttributes.unattributed_in_project_view?(event, params)
      {
        id: event.user.id,
        email: event.user.email,
        name: event.user.name,
        avatarUrl: event.user.avatar_url
      }
    end
  end

  # Include project association, falling back to workspace_name from metadata
  # (Anthropic API events store the workspace name but have no DB project)
  attribute :project do |event|
    if event.project
      {
        id: event.project.id,
        name: event.project.name
      }
    elsif event.metadata&.dig("workspace_name").present?
      { name: event.metadata["workspace_name"] }
    end
  end

  # Source repository the event was attributed to (a project may have several).
  attribute :repository do |event|
    if event.repository
      {
        id: event.repository.id,
        name: event.repository.name,
        fullName: event.repository.full_name
      }
    end
  end
end
