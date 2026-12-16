# frozen_string_literal: true

require "rails_helper"

RSpec.describe BedrockCloudwatchSyncJob, type: :job do
  let(:organization) { create(:organization) }
  let(:connector) { create(:organization_connector, :bedrock, organization: organization) }

  let(:raw_event_1) { double("raw_event_1") }
  let(:raw_event_2) { double("raw_event_2") }

  def parsed_record(request_id:, occurred_at: Time.current, identity_arn: "arn:aws:sts::123456789012:assumed-role/<AWS_PROFILE>/dev@example.com",
                     message_id: "msg_bdrk_016uFrt7spcAzUQjRUGMeyjS", request_text: nil, response_text: nil)
    BedrockInvocationLogs::RecordParser::ParsedRecord.new(
      request_id: request_id,
      model_id: "claude-sonnet-4-6",
      message_id: message_id,
      occurred_at: occurred_at,
      identity_arn: identity_arn,
      inference_profile_arn: "arn:aws:bedrock:us-east-1:123456789012:application-inference-profile/abc123",
      tokens_in: 100,
      tokens_out: 50,
      cache_read_tokens: 10,
      cache_write_tokens: 5,
      request_text: request_text,
      response_text: response_text
    )
  end

  describe "#perform — records found" do
    before do
      allow(BedrockInvocationLogs::LogFetcher).to receive(:call).and_return([ raw_event_1, raw_event_2 ])
      allow(BedrockInvocationLogs::RecordParser).to receive(:call).with(raw_event_1, any_args).and_return(parsed_record(request_id: "req-1"))
      allow(BedrockInvocationLogs::RecordParser).to receive(:call).with(raw_event_2, any_args).and_return(parsed_record(request_id: "req-2"))
    end

    it "creates a ToolEvent for each parsed record" do
      expect {
        described_class.new.perform(connector.id)
      }.to change(ToolEvent, :count).by(2)
    end

    it "sets tool_name and event_type to completion when no prompt text was recovered" do
      described_class.new.perform(connector.id)

      ToolEvent.where(organization: organization).each do |event|
        expect(event.tool_name).to eq("bedrock_api")
        expect(event.event_type).to eq("completion")
      end
    end

    it "sets event_type to chat when the record carries a recovered human prompt" do
      allow(BedrockInvocationLogs::RecordParser).to receive(:call).with(raw_event_1, any_args)
        .and_return(parsed_record(request_id: "req-1", request_text: "please fix the bug"))

      described_class.new.perform(connector.id)

      event = ToolEvent.where(organization: organization).find_by("metadata->>'request_id' = ?", "req-1")
      expect(event).to have_attributes(ingest_channel: "cloudwatch", schema_version: "v2")
      expect(event.event_type).to eq("chat")
    end

    it "stores risk_level=none in metadata when the recovered text has no sensitive content" do
      allow(BedrockInvocationLogs::RecordParser).to receive(:call).with(raw_event_1, any_args)
        .and_return(parsed_record(request_id: "req-1", request_text: "please fix the bug", response_text: "done"))

      described_class.new.perform(connector.id)

      event = ToolEvent.where(organization: organization).find_by("metadata->>'request_id' = ?", "req-1")
      expect(event.metadata["risk_level"]).to eq("none")
      expect(event.metadata["risk_score"]).to eq(0)
    end

    it "stores a real risk_level in metadata when the recovered text contains a secret" do
      secret = "sk-ant-#{'a' * 24}"
      allow(BedrockInvocationLogs::RecordParser).to receive(:call).with(raw_event_1, any_args)
        .and_return(parsed_record(request_id: "req-1", request_text: "here is my key #{secret}"))

      described_class.new.perform(connector.id)

      event = ToolEvent.where(organization: organization).find_by("metadata->>'request_id' = ?", "req-1")
      expect(event.metadata["risk_level"]).to eq("high")
      expect(event.metadata["risk_score"]).to eq(3)
    end

    it "computes risk_level regardless of AIXLE_INSIGHTS_PROMPT_CAPTURE (risk metadata never stores raw text)" do
      ENV.delete("AIXLE_INSIGHTS_PROMPT_CAPTURE")
      secret = "sk-ant-#{'a' * 24}"
      allow(BedrockInvocationLogs::RecordParser).to receive(:call).with(raw_event_1, any_args)
        .and_return(parsed_record(request_id: "req-1", request_text: "here is my key #{secret}"))

      described_class.new.perform(connector.id)

      event = ToolEvent.where(organization: organization).find_by("metadata->>'request_id' = ?", "req-1")
      expect(event.metadata["risk_level"]).to eq("high")
    end

    it "stores model, tokens, and cost" do
      described_class.new.perform(connector.id)

      event = ToolEvent.where(organization: organization).find_by("metadata->>'request_id' = ?", "req-1")
      expect(event.model).to eq("claude-sonnet-4-6")
      expect(event.tokens_in).to eq(100)
      expect(event.tokens_out).to eq(50)
      expect(event.cost_usd).to be_a(Numeric)
      expect(event.cost_usd).to be > 0
    end

    it "stores identity_arn, inference_profile_arn, and cache tokens in metadata" do
      described_class.new.perform(connector.id)

      event = ToolEvent.where(organization: organization).find_by("metadata->>'request_id' = ?", "req-1")
      expect(event.metadata["identity_arn"]).to eq("arn:aws:sts::123456789012:assumed-role/<AWS_PROFILE>/dev@example.com")
      expect(event.metadata["inference_profile_arn"]).to eq("arn:aws:bedrock:us-east-1:123456789012:application-inference-profile/abc123")
      expect(event.metadata["cache_read_tokens"]).to eq(10)
      expect(event.metadata["cache_write_tokens"]).to eq(5)
      expect(event.metadata["connector_id"]).to eq(connector.id)
    end

    it "stores message_id in metadata as the dedup join key" do
      described_class.new.perform(connector.id)

      event = ToolEvent.where(organization: organization).find_by("metadata->>'request_id' = ?", "req-1")
      expect(event.metadata["message_id"]).to eq("msg_bdrk_016uFrt7spcAzUQjRUGMeyjS")
    end

    it "omits metadata.message_id (rather than storing nil) when the parser found no message_start chunk" do
      allow(BedrockInvocationLogs::RecordParser).to receive(:call).with(raw_event_1, any_args)
        .and_return(parsed_record(request_id: "req-1", message_id: nil))

      described_class.new.perform(connector.id)

      event = ToolEvent.where(organization: organization).find_by("metadata->>'request_id' = ?", "req-1")
      expect(event.metadata).not_to have_key("message_id")
    end

    it "derives metadata.email from an SSO-shaped identity_arn" do
      described_class.new.perform(connector.id)

      event = ToolEvent.where(organization: organization).find_by("metadata->>'request_id' = ?", "req-1")
      expect(event.metadata["email"]).to eq("dev@example.com")
    end

    it "omits metadata.email (rather than storing nil) when identity_arn isn't SSO-shaped" do
      allow(BedrockInvocationLogs::RecordParser).to receive(:call).with(raw_event_1, any_args)
        .and_return(parsed_record(request_id: "req-1", identity_arn: "arn:aws:iam::123456789012:user/some-service-account"))

      described_class.new.perform(connector.id)

      event = ToolEvent.where(organization: organization).find_by("metadata->>'request_id' = ?", "req-1")
      expect(event.metadata).not_to have_key("email")
    end

    it "is idempotent — running twice does not double-create events" do
      described_class.new.perform(connector.id)

      expect {
        described_class.new.perform(connector.id)
      }.not_to change(ToolEvent, :count)
    end

    it "updates connector last_sync_at (i.e. calls mark_synced!)" do
      described_class.new.perform(connector.id)
      connector.reload
      expect(connector.last_sync_at).to be_present
    end

    it "uses the connector's last_sync_at as the next fetch window start" do
      described_class.new.perform(connector.id)
      connector.reload
      last_sync_at = connector.last_sync_at

      expect(BedrockInvocationLogs::LogFetcher).to receive(:call)
        .with(hash_including(start_time: last_sync_at))
        .and_return([])

      described_class.new.perform(connector.id)
    end
  end

  describe "#perform — a record fails to parse" do
    before do
      allow(BedrockInvocationLogs::LogFetcher).to receive(:call).and_return([ raw_event_1, raw_event_2 ])
      allow(BedrockInvocationLogs::RecordParser).to receive(:call).with(raw_event_1, any_args).and_return(parsed_record(request_id: "req-1"))
      allow(BedrockInvocationLogs::RecordParser).to receive(:call).with(raw_event_2, any_args).and_return(nil)
    end

    it "skips the unparseable record without raising" do
      expect {
        described_class.new.perform(connector.id)
      }.to change(ToolEvent, :count).by(1)
    end
  end

  describe "#perform — batches large event sets" do
    let(:event_count) { BedrockCloudwatchSyncJob::BATCH_SIZE + 50 }
    let(:raw_events) { Array.new(event_count) { double("raw_event") } }

    before do
      allow(BedrockInvocationLogs::LogFetcher).to receive(:call).and_return(raw_events)
      raw_events.each_with_index do |raw_event, i|
        allow(BedrockInvocationLogs::RecordParser).to receive(:call).with(raw_event, any_args).and_return(parsed_record(request_id: "req-#{i}"))
      end
    end

    it "creates a ToolEvent for every record across multiple upsert batches" do
      expect(ToolEvents::BatchConnectorUpsert).to receive(:call).exactly(2).times.and_call_original

      expect {
        described_class.new.perform(connector.id)
      }.to change(ToolEvent, :count).by(event_count)
    end
  end

  describe "#perform — no events in the window" do
    before do
      allow(BedrockInvocationLogs::LogFetcher).to receive(:call).and_return([])
    end

    it "does not create any ToolEvent rows" do
      expect {
        described_class.new.perform(connector.id)
      }.not_to change(ToolEvent, :count)
    end

    it "still updates last_sync_at on the connector" do
      described_class.new.perform(connector.id)
      connector.reload
      expect(connector.last_sync_at).to be_present
    end
  end

  describe "#perform — error handling" do
    before do
      allow(BedrockInvocationLogs::LogFetcher).to receive(:call)
        .and_raise(BedrockInvocationLogs::FetchError, "No AWS credentials available")
    end

    it "calls mark_error! on the connector and re-raises" do
      connector # ensure record exists before error

      expect {
        described_class.new.perform(connector.id)
      }.to raise_error(BedrockInvocationLogs::FetchError, "No AWS credentials available")

      connector.reload
      expect(connector.status).to eq("error")
      expect(connector.last_error).to eq("No AWS credentials available")
    end
  end

  describe "#perform — connector not found" do
    it "logs an error and does not raise" do
      expect {
        described_class.new.perform("nonexistent-id")
      }.not_to raise_error
    end
  end

  describe "#perform — S3-fallback body resolution" do
    before do
      allow(BedrockInvocationLogs::LogFetcher).to receive(:call).and_return([ raw_event_1 ])
      allow(BedrockInvocationLogs::RecordParser).to receive(:call).and_return(parsed_record(request_id: "req-1"))
    end

    context "when AIXLE_INSIGHTS_PROMPT_CAPTURE is enabled" do
      before { ENV["AIXLE_INSIGHTS_PROMPT_CAPTURE"] = "true" }
      after  { ENV.delete("AIXLE_INSIGHTS_PROMPT_CAPTURE") }

      it "passes resolve_s3_bodies: true and the connector's region" do
        described_class.new.perform(connector.id)

        expect(BedrockInvocationLogs::RecordParser).to have_received(:call)
          .with(raw_event_1, region: connector.config["region"], resolve_s3_bodies: true)
      end
    end

    context "when AIXLE_INSIGHTS_PROMPT_CAPTURE is disabled (default)" do
      before { ENV.delete("AIXLE_INSIGHTS_PROMPT_CAPTURE") }

      it "passes resolve_s3_bodies: false — no S3 round-trip when nothing will use the recovered text" do
        described_class.new.perform(connector.id)

        expect(BedrockInvocationLogs::RecordParser).to have_received(:call)
          .with(raw_event_1, region: connector.config["region"], resolve_s3_bodies: false)
      end
    end
  end

  describe "#perform — prompt/assistant text capture (task 07)" do
    before do
      allow(BedrockInvocationLogs::LogFetcher).to receive(:call).and_return([ raw_event_1 ])
    end

    context "when AIXLE_INSIGHTS_PROMPT_CAPTURE is enabled" do
      before { ENV["AIXLE_INSIGHTS_PROMPT_CAPTURE"] = "true" }
      after  { ENV.delete("AIXLE_INSIGHTS_PROMPT_CAPTURE") }

      it "creates an event_texts row linked to the created tool_event" do
        allow(BedrockInvocationLogs::RecordParser).to receive(:call).with(raw_event_1, any_args)
          .and_return(parsed_record(request_id: "req-1", request_text: "please fix the bug", response_text: "done"))

        described_class.new.perform(connector.id)

        event = ToolEvent.where(organization: organization).find_by("metadata->>'request_id' = ?", "req-1")
        text = EventText.find_by(tool_event_id: event.id, occurred_at: event.occurred_at)
        expect(text).to be_present
        expect(text.user_text).to eq("please fix the bug")
        expect(text.assistant_text).to eq("done")
      end

      it "sanitizes a secret-shaped string in the captured text" do
        secret = "sk-ant-#{'a' * 24}"
        allow(BedrockInvocationLogs::RecordParser).to receive(:call).with(raw_event_1, any_args)
          .and_return(parsed_record(request_id: "req-1", request_text: "here is my key #{secret}", response_text: nil))

        described_class.new.perform(connector.id)

        event = ToolEvent.where(organization: organization).find_by("metadata->>'request_id' = ?", "req-1")
        text = EventText.find_by(tool_event_id: event.id, occurred_at: event.occurred_at)
        expect(text.user_text).to include("[REDACTED]")
        expect(text.user_text).not_to include(secret)
      end

      it "creates no event_texts row when both request_text and response_text are absent" do
        allow(BedrockInvocationLogs::RecordParser).to receive(:call).with(raw_event_1, any_args)
          .and_return(parsed_record(request_id: "req-1", request_text: nil, response_text: nil))

        described_class.new.perform(connector.id)

        expect(EventText.count).to eq(0)
      end

      it "still creates the tool_event even when persisting the text raises" do
        allow(BedrockInvocationLogs::RecordParser).to receive(:call).with(raw_event_1, any_args)
          .and_return(parsed_record(request_id: "req-1", request_text: "hello", response_text: nil))
        allow(EventTexts::Persist).to receive(:call).and_raise(StandardError, "boom")

        expect {
          described_class.new.perform(connector.id)
        }.to change(ToolEvent, :count).by(1)

        expect(EventText.count).to eq(0)
      end
    end

    context "when AIXLE_INSIGHTS_PROMPT_CAPTURE is disabled (default)" do
      before { ENV.delete("AIXLE_INSIGHTS_PROMPT_CAPTURE") }

      it "creates no event_texts row even when text is present" do
        allow(BedrockInvocationLogs::RecordParser).to receive(:call).with(raw_event_1, any_args)
          .and_return(parsed_record(request_id: "req-1", request_text: "please fix the bug", response_text: "done"))

        described_class.new.perform(connector.id)

        expect(EventText.count).to eq(0)
      end

      it "never calls the sanitizer" do
        allow(BedrockInvocationLogs::RecordParser).to receive(:call).with(raw_event_1, any_args)
          .and_return(parsed_record(request_id: "req-1", request_text: "please fix the bug", response_text: "done"))
        expect(BedrockInvocationLogs::TextSanitizer).not_to receive(:call)

        described_class.new.perform(connector.id)
      end
    end
  end

  describe ".enqueue_all" do
    include ActiveJob::TestHelper

    around do |example|
      queue_adapter = ActiveJob::Base.queue_adapter
      ActiveJob::Base.queue_adapter = :test
      example.run
      ActiveJob::Base.queue_adapter = queue_adapter
    end

    it "enqueues a job for each active bedrock connector" do
      connector # create the connector
      expect {
        described_class.enqueue_all
      }.to have_enqueued_job(described_class).with(connector.id)
    end
  end
end
