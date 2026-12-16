# frozen_string_literal: true

require "rails_helper"

RSpec.describe BedrockInvocationLogs::LogFetcher do
  let(:organization) { create(:organization) }
  let(:connector) { create(:organization_connector, :bedrock, organization: organization) }
  let(:stubbed_client) { Aws::CloudWatchLogs::Client.new(region: "us-east-1", stub_responses: true) }
  let(:start_time) { Time.zone.parse("2026-07-24 00:00:00 UTC") }
  let(:end_time) { Time.zone.parse("2026-07-24 01:00:00 UTC") }

  before do
    allow(Aws::CloudWatchLogs::Client).to receive(:new).and_return(stubbed_client)
  end

  def build_event(message:, event_id: SecureRandom.hex(8))
    {
      event_id: event_id,
      ingestion_time: Time.current.to_i * 1000,
      log_stream_name: "test-stream",
      message: message,
      timestamp: Time.current.to_i * 1000
    }
  end

  describe ".call" do
    it "returns every event from a single page" do
      stubbed_client.stub_responses(:filter_log_events, {
        events: [ build_event(message: '{"requestId":"a"}'), build_event(message: '{"requestId":"b"}') ],
        next_token: nil
      })

      events = described_class.call(connector: connector, start_time: start_time, end_time: end_time)

      expect(events.size).to eq(2)
      expect(events.map(&:message)).to eq([ '{"requestId":"a"}', '{"requestId":"b"}' ])
    end

    it "pages through next_token until CloudWatch stops returning one" do
      stubbed_client.stub_responses(:filter_log_events, [
        { events: [ build_event(message: '{"requestId":"page1"}') ], next_token: "token-1" },
        { events: [ build_event(message: '{"requestId":"page2"}') ], next_token: nil }
      ])

      events = described_class.call(connector: connector, start_time: start_time, end_time: end_time)

      expect(events.map(&:message)).to eq([ '{"requestId":"page1"}', '{"requestId":"page2"}' ])
    end

    it "returns an empty array when there are no events in the window" do
      stubbed_client.stub_responses(:filter_log_events, { events: [], next_token: nil })

      events = described_class.call(connector: connector, start_time: start_time, end_time: end_time)

      expect(events).to eq([])
    end

    it "passes the connector's log_group_name and an epoch-millisecond window" do
      stubbed_client.stub_responses(:filter_log_events, { events: [], next_token: nil })

      expect(stubbed_client).to receive(:filter_log_events).with(
        hash_including(
          log_group_name: "bedrock-invocation-logs",
          start_time: (start_time.to_f * 1000).to_i,
          end_time: (end_time.to_f * 1000).to_i
        )
      ).and_call_original

      described_class.call(connector: connector, start_time: start_time, end_time: end_time)
    end

    it "raises FetchError when log_group_name is missing from config" do
      connector.update!(config: connector.config.except("log_group_name"))

      expect do
        described_class.call(connector: connector, start_time: start_time, end_time: end_time)
      end.to raise_error(BedrockInvocationLogs::FetchError, /log_group_name is required/)
    end

    it "raises FetchError on throttling" do
      stubbed_client.stub_responses(:filter_log_events, "ThrottlingException")

      expect do
        described_class.call(connector: connector, start_time: start_time, end_time: end_time)
      end.to raise_error(BedrockInvocationLogs::FetchError, /throttled/)
    end

    it "raises FetchError when the log group does not exist" do
      stubbed_client.stub_responses(:filter_log_events, "ResourceNotFoundException")

      expect do
        described_class.call(connector: connector, start_time: start_time, end_time: end_time)
      end.to raise_error(BedrockInvocationLogs::FetchError, /not found/)
    end

    it "raises FetchError on other CloudWatch Logs service errors" do
      stubbed_client.stub_responses(:filter_log_events, "ServiceUnavailableException")

      expect do
        described_class.call(connector: connector, start_time: start_time, end_time: end_time)
      end.to raise_error(BedrockInvocationLogs::FetchError, /CloudWatch Logs API error/)
    end

    it "raises FetchError when the region is missing" do
      allow(Aws::CloudWatchLogs::Client).to receive(:new).and_raise(Aws::Errors::MissingRegionError)

      expect do
        described_class.call(connector: connector, start_time: start_time, end_time: end_time)
      end.to raise_error(BedrockInvocationLogs::FetchError, /Region is required/)
    end

    it "raises FetchError when no AWS credentials are available" do
      allow(Aws::CloudWatchLogs::Client).to receive(:new).and_raise(Aws::Errors::MissingCredentialsError)

      expect do
        described_class.call(connector: connector, start_time: start_time, end_time: end_time)
      end.to raise_error(BedrockInvocationLogs::FetchError, /ECS task role is not attached/)
    end

    it "raises FetchError on a networking error reaching AWS" do
      allow(Aws::CloudWatchLogs::Client).to receive(:new)
        .and_raise(Seahorse::Client::NetworkingError.new(StandardError.new("connection timed out")))

      expect do
        described_class.call(connector: connector, start_time: start_time, end_time: end_time)
      end.to raise_error(BedrockInvocationLogs::FetchError, /Network error reaching AWS/)
    end
  end
end
