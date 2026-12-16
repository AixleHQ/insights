# frozen_string_literal: true

require "aws-sdk-bedrock"

module Oauth
  class BedrockProvider < BaseProvider
    def test_connection
      client = bedrock_client
      client.get_model_invocation_logging_configuration
      { success: true }
    rescue Aws::Bedrock::Errors::AccessDeniedException => e
      { success: false, error: "Access denied — the ECS task role is missing Bedrock observability permissions: #{e.message}" }
    rescue Aws::Bedrock::Errors::ServiceError => e
      { success: false, error: "Bedrock API error: #{e.message}" }
    rescue Aws::Errors::MissingRegionError
      { success: false, error: "Region is required in connector config" }
    rescue Aws::Errors::MissingCredentialsError
      { success: false, error: "No AWS credentials available — the ECS task role is not attached or not assumable in this environment" }
    rescue Seahorse::Client::NetworkingError => e
      { success: false, error: "Network error reaching AWS: #{e.message}" }
    end

    private

    def bedrock_client
      Aws::Bedrock::Client.new(region: connector.config&.fetch("region", nil))
    end
  end
end
