# frozen_string_literal: true

module Billing
  # Resolves an OpenAI project identifier (the "project_id" carried on org-level
  # usage/cost rows) to one of our internal Projects. The mapping is operator-owned
  # and stored as a ProjectSetting(key: "openai_project_id", value: <openai id>),
  # scoped to the organization's projects — mirroring how Jira sync maps an external
  # project key to a Project via ProjectSetting. Returns the internal project_id, or
  # nil when no project in the org claims that OpenAI id.
  class OpenaiProjectResolver
    SETTING_KEY = "openai_project_id"

    def self.call(organization:, openai_project_id:)
      return nil if organization.nil? || openai_project_id.blank?

      ProjectSetting
        .joins(:project)
        .where(key: SETTING_KEY, value: openai_project_id.to_s, projects: { organization_id: organization.id })
        .pick(:project_id)
    end
  end
end
