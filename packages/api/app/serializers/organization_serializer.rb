# frozen_string_literal: true

class OrganizationSerializer < BaseSerializer
  attributes :id, :name, :slug, :description, :is_active
  timestamps

  attribute :timezone do |org|
    org.organization_settings.to_a.find { |s| s.key == "timezone" }&.value.presence || "UTC"
  end
end
