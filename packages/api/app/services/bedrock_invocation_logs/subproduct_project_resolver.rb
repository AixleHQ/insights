# frozen_string_literal: true

module BedrockInvocationLogs
  class SubproductProjectResolver
    def self.call(subproduct:, connector:)
      return nil if subproduct.blank? || connector.nil?

      connector.bedrock_subproduct_mappings.find_by(subproduct: subproduct)&.project_id
    end
  end
end
