# frozen_string_literal: true

class CreateDualbootPartnersBedrockConnector < ActiveRecord::Migration[8.1]
  ORGANIZATION_SLUG = "dualboot-partners"
  REGION = "us-east-1"
  LOG_GROUP_NAME = "/aws/bedrock/<AWS_PROFILE>/modelinvocations"
  COST_ALLOCATION_TAG_KEY = "subproduct"

  def up
    organization = find_organization
    return if organization.nil?

    connector = OrganizationConnector.find_or_initialize_by(organization: organization, connector_type: "bedrock")
    connector.config = (connector.config || {}).merge(
      "region" => REGION,
      "log_group_name" => LOG_GROUP_NAME,
      "cost_allocation_tag_key" => COST_ALLOCATION_TAG_KEY
    )
    connector.save!
  end

  def down
    organization = find_organization
    return if organization.nil?

    OrganizationConnector.where(organization: organization, connector_type: "bedrock").destroy_all
  end

  private

  def find_organization
    organization = Organization.find_by(slug: ORGANIZATION_SLUG)
    if organization.nil?
      Rails.logger.warn(
        "[CreateDualbootPartnersBedrockConnector] No organization with slug=#{ORGANIZATION_SLUG.inspect} " \
        "found in this environment — skipping"
      )
    end
    organization
  end
end
