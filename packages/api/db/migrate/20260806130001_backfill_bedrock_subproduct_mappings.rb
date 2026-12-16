# frozen_string_literal: true

class BackfillBedrockSubproductMappings < ActiveRecord::Migration[8.1]
  def up
    bedrock_connectors.each do |connector|
      mapping = connector.config&.dig("subproduct_project_ids")
      next if mapping.blank?

      mapping.each do |subproduct, project_id|
        unless Project.exists?(id: project_id, organization_id: connector.organization_id)
          Rails.logger.warn(
            "[BackfillBedrockSubproductMappings] No project #{project_id} in organization " \
            "#{connector.organization_id} for subproduct #{subproduct.inspect} - skipping"
          )
          next
        end

        BedrockSubproductMapping.find_or_create_by!(organization_connector: connector, subproduct: subproduct) do |m|
          m.project_id = project_id
        end
      end

      connector.update!(config: connector.config.except("subproduct_project_ids"))
    end
  end

  def down
    bedrock_connectors.each do |connector|
      mappings = connector.bedrock_subproduct_mappings
      next if mappings.none?

      hash = mappings.each_with_object({}) { |m, acc| acc[m.subproduct] = m.project_id }
      connector.update!(config: (connector.config || {}).merge("subproduct_project_ids" => hash))
      mappings.destroy_all
    end
  end

  private

  def bedrock_connectors
    OrganizationConnector.where(connector_type: "bedrock")
  end
end
