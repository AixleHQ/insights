# frozen_string_literal: true

require "aws-sdk-cloudwatchlogs"

module BedrockInvocationLogs
  class FetchError < StandardError; end

  class LogFetcher
    def self.call(connector:, start_time:, end_time:)
      new(connector: connector, start_time: start_time, end_time: end_time).call
    end

    def initialize(connector:, start_time:, end_time:)
      @connector = connector
      @start_time = start_time
      @end_time = end_time
    end

    def call
      raise FetchError, "log_group_name is required in connector config" if log_group_name.blank?

      events = []
      next_token = nil

      loop do
        response = client.filter_log_events(
          log_group_name: log_group_name,
          start_time: to_epoch_millis(@start_time),
          end_time: to_epoch_millis(@end_time),
          next_token: next_token
        )

        events.concat(response.events)
        next_token = response.next_token
        break if next_token.blank?
      end

      events
    rescue Aws::Errors::MissingRegionError
      raise FetchError, "Region is required in connector config"
    rescue Aws::Errors::MissingCredentialsError
      raise FetchError,
            "No AWS credentials available — the ECS task role is not attached or not assumable in this environment"
    rescue Seahorse::Client::NetworkingError => e
      raise FetchError, "Network error reaching AWS: #{e.message}"
    rescue Aws::CloudWatchLogs::Errors::ThrottlingException => e
      raise FetchError, "CloudWatch Logs throttled the request: #{e.message}"
    rescue Aws::CloudWatchLogs::Errors::ResourceNotFoundException => e
      raise FetchError, "Log group '#{log_group_name}' not found — check the connector's log_group_name config: #{e.message}"
    rescue Aws::CloudWatchLogs::Errors::ServiceError => e
      raise FetchError, "CloudWatch Logs API error: #{e.message}"
    end

    private

    def client
      @client ||= Aws::CloudWatchLogs::Client.new(region: @connector.config&.fetch("region", nil))
    end

    def log_group_name
      @connector.config&.fetch("log_group_name", nil)
    end

    def to_epoch_millis(time)
      (time.to_f * 1000).to_i
    end
  end
end
