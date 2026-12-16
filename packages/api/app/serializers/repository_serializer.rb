# frozen_string_literal: true

class RepositorySerializer < BaseSerializer
  attributes :id, :external_id, :name, :full_name, :url, :default_branch, :is_private
  timestamps

  datetime_attribute :last_sync_at

  attribute :project_id do |repo|
    repo.project_id
  end

  attribute :organization_connector_id do |repo|
    repo.organization_connector_id
  end

  attribute :git_remote_url do |repo|
    repo.git_remote_url
  end

  attribute :provider do |repo|
    repo.provider
  end

  # True when this repository is primary-owned by the project in context (the
  # project whose route this serialization belongs to). Falls back to the repo's
  # own project_id when no project context is supplied.
  attribute :is_primary do |repo|
    context_project_id = params[:current_project_id]
    context_project_id.present? ? repo.project_id == context_project_id : true
  end

  attribute :is_active do |repo|
    repo.organization_connector&.is_active.nil? ? true : repo.organization_connector.is_active
  end

  attribute :needs_sync do |repo|
    repo.needs_sync?
  end
end
