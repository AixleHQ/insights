# frozen_string_literal: true

class AddInsightsSubproductProjectMapping < ActiveRecord::Migration[8.1]
  ORGANIZATION_SLUG = "dualboot-partners"
  SUBPRODUCT = "insights"
  PROJECT_ID = "00000000-0000-0000-0000-000000000000"

  def up
    connector = find_connector
    return if connector.nil?

    unless Project.exists?(id: PROJECT_ID, organization_id: connector.organization_id)
      Rails.logger.warn("[AddInsightsSubproductProjectMapping] No project #{PROJECT_ID} in organization #{connector.organization_id} - skipping")
      return
    end

    mapping = (connector.config&.dig("subproduct_project_ids") || {}).merge(SUBPRODUCT => PROJECT_ID)
    connector.update!(config: (connector.config || {}).merge("subproduct_project_ids" => mapping))
  end

  def down
    connector = find_connector
    return if connector.nil? || connector.config.blank?

    mapping = connector.config["subproduct_project_ids"]
    return if mapping.blank?

    connector.update!(config: connector.config.merge("subproduct_project_ids" => mapping.except(SUBPRODUCT)))
  end

  private

  def find_connector
    organization = Organization.find_by(slug: ORGANIZATION_SLUG)
    if organization.nil?
      Rails.logger.warn("[AddInsightsSubproductProjectMapping] No organization with slug=#{ORGANIZATION_SLUG.inspect} found - skipping")
      return nil
    end

    connector = OrganizationConnector.find_by(organization: organization, connector_type: "bedrock")
    Rails.logger.warn("[AddInsightsSubproductProjectMapping] No bedrock connector for #{ORGANIZATION_SLUG.inspect} - skipping") if connector.nil?
    connector
  end
end
