# frozen_string_literal: true

module BedrockInvocationLogs
  class SubproductResolver
    Result = Struct.new(:subproduct, :model, keyword_init: true)

    CACHE_TTL = 7.days
    PROFILE_NAME_PATTERN = /\A<AWS_PROFILE>-(insights|plan|flow|ops)-(.+)\z/

    SYSTEM_PROFILE_ARN_PATTERN = %r{\Aarn:aws:bedrock:[^:]+:\d+:inference-profile/[a-z]{2}\.[a-z0-9]+\.(?<model_id>.+)\z}
    DATED_SNAPSHOT_SUFFIX = /-\d{8}-v\d+:\d+\z/

    def self.call(inference_profile_arn:, connector:)
      new(inference_profile_arn:, connector:).call
    end

    def initialize(inference_profile_arn:, connector:)
      @inference_profile_arn = inference_profile_arn
      @connector = connector
    end

    def call
      return nil if @inference_profile_arn.blank?

      system_profile_result || Rails.cache.fetch(cache_key, expires_in: CACHE_TTL, skip_nil: true) { fetch_result }
    end

    private

    def system_profile_result
      match = SYSTEM_PROFILE_ARN_PATTERN.match(@inference_profile_arn)
      return nil unless match

      model_id = match[:model_id].sub(DATED_SNAPSHOT_SUFFIX, "")
      Result.new(subproduct: nil, model: model_id)
    end

    def cache_key
      "bedrock_inference_profile_subproduct_v2/#{@inference_profile_arn}"
    end

    def fetch_result
      response = bedrock_client.get_inference_profile(inference_profile_identifier: @inference_profile_arn)
      match = PROFILE_NAME_PATTERN.match(response.inference_profile_name.to_s)

      unless match
        Rails.logger.warn(
          "[BedrockInvocationLogs::SubproductResolver] Unrecognized inference profile name " \
          "#{response.inference_profile_name.inspect} for #{@inference_profile_arn}"
        )
        return nil
      end

      Result.new(subproduct: match[1], model: "claude-#{match[2]}")
    rescue Aws::Bedrock::Errors::AccessDeniedException => e
      Rails.logger.warn("[BedrockInvocationLogs::SubproductResolver] Access denied for #{@inference_profile_arn}: #{e.message}")
      nil
    rescue Aws::Bedrock::Errors::ServiceError => e
      Rails.logger.warn("[BedrockInvocationLogs::SubproductResolver] Bedrock API error for #{@inference_profile_arn}: #{e.message}")
      nil
    rescue Aws::Errors::MissingRegionError, Aws::Errors::MissingCredentialsError => e
      Rails.logger.warn("[BedrockInvocationLogs::SubproductResolver] AWS credentials/region error: #{e.message}")
      nil
    rescue Seahorse::Client::NetworkingError => e
      Rails.logger.warn("[BedrockInvocationLogs::SubproductResolver] Network error reaching AWS: #{e.message}")
      nil
    end

    def bedrock_client
      Aws::Bedrock::Client.new(region: @connector.config&.fetch("region", nil))
    end
  end
end
