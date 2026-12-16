# frozen_string_literal: true

require "rails_helper"

RSpec.describe OtelEvents::GeminiCliEventBuilder do
  subject(:builder) { described_class.new(resource_attributes: resource_attributes) }

  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:membership) { create(:organization_membership, user: user, organization: organization) }
  let(:project_id) { SecureRandom.uuid }

  let(:fixture) do
    JSON.parse(Rails.root.join("spec/fixtures/otel/gemini-cli-otlp-logs.json").read)
  end
  let(:resource_log) { fixture.fetch("resourceLogs").first }
  let(:resource_attributes) { described_class.flat_record_attributes(resource_log.fetch("resource")) }
  let(:records) { resource_log.fetch("scopeLogs").first.fetch("logRecords") }

  def record_named(event_name)
    records.find do |record|
      described_class.flat_record_attributes(record)["event.name"] == event_name
    end
  end

  def records_named(event_name)
    records.select do |record|
      described_class.flat_record_attributes(record)["event.name"] == event_name
    end
  end

  def cache_inflated_api_response
    records_named("gemini_cli.api_response").find do |record|
      described_class.flat_record_attributes(record)["cached_content_token_count"].to_i.positive?
    end
  end

  def build(event_name)
    builder.call(record_named(event_name), organization: organization, user: user, project_id: project_id)
  end

  describe "the fixture" do
    it "builds every record without raising" do
      expect {
        records.each { |r| builder.call(r, organization: organization, user: user, project_id: project_id) }
      }.not_to raise_error
    end
  end

  describe "#call" do
    it "stamps tool_name gemini_cli and the otlp ingest channel on every record" do
      records.each do |record|
        params = builder.call(record, organization: organization, user: user, project_id: project_id)[:event_params]

        expect(params).to include(
          organization_id: organization.id,
          user_id: user.id,
          project_id: project_id,
          tool_name: "gemini_cli",
          ingest_channel: "otlp"
        )
      end
    end

    it "never emits claude_code, whatever the record" do
      tool_names = records.map do |record|
        builder.call(record, organization: organization, user: user, project_id: project_id)[:event_params][:tool_name]
      end

      expect(tool_names.uniq).to eq([ "gemini_cli" ])
    end
  end

  describe "event_type mapping" do
    {
      "gemini_cli.api_response" => "api_request",
      "gemini_cli.api_request" => "transport",
      "gemini_cli.api_error" => "api_error",
      "gen_ai.client.inference.operation.details" => "semantic_duplicate",
      "gemini_cli.user_prompt" => "user_prompt",
      "gemini_cli.tool_call" => "tool_use",
      "gemini_cli.chat_compression" => "compaction",
      "gemini_cli.config" => "other",
      "gemini_cli.file_operation" => "edit",
      "gemini_cli.model_routing" => "model_routing",
      "end_session" => "other"
    }.each do |event_name, event_type|
      it "maps #{event_name} to #{event_type}" do
        expect(build(event_name)[:event_params][:event_type]).to eq(event_type)
      end
    end

    it "falls an unknown gemini_cli.* name back to other rather than raising" do
      record = record_named("gemini_cli.chat_compression")
      record["attributes"] = record["attributes"].map do |attribute|
        next attribute unless attribute["key"] == "event.name"

        attribute.merge("value" => { "stringValue" => "gemini_cli.some_future_event" })
      end

      params = builder.call(record, organization: organization, user: user, project_id: project_id)[:event_params]
      expect(params[:event_type]).to eq("other")
    end
  end

  describe "token mapping — the double-counting guard (AIX-775 decision 3)" do
    let(:params) { build("gemini_cli.api_response")[:event_params] }

    it "reads the counts off gemini_cli.api_response" do
      expect(params).to include(
        tokens_in: 3_029,
        tokens_out: 34,
        cache_read_tokens: 0,
        model: "gemini-3.1-flash-lite"
      )
    end

    it "leaves cost_usd to ToolEvents::Upsert rather than guessing" do
      expect(params).not_to have_key(:cost_usd)
    end

    it "does not emit base_input_tokens when there are no cached tokens" do
      expect(params).not_to have_key(:base_input_tokens)
    end

    it "emits base_input_tokens so Upsert deflates tokens_in instead of double-pricing the cached prefix" do
      cache_params = builder.call(cache_inflated_api_response, organization: organization, user: user,
                                                                project_id: project_id)[:event_params]

      expect(cache_params).to include(tokens_in: 19_752, cache_read_tokens: 16_301)
      expect(cache_params[:base_input_tokens]).to eq(3_451)
    end

    it "keeps thoughts/tool/total token counts in metadata (AIX-754 owns the column decision)" do
      expect(params[:metadata]).to include(
        "thoughts_token_count" => "245",
        "tool_token_count" => "0",
        "total_token_count" => "3308"
      )
    end

    it "reads the reply out of response_text for the risk scan, without thought parts, and keeps it out of metadata (FLOW-358 task 11)" do
      streamed = builder.call(cache_inflated_api_response, organization: organization, user: user, project_id: project_id)
      expect(streamed[:attrs]["assistant_text"]).to eq("Hello! I am ready. How can I help you today?")
      expect(streamed[:event_params][:metadata].keys).not_to include("response_text", "assistant_text")

      single = build("gemini_cli.api_response")
      expect(single[:attrs]["assistant_text"]).to include("complexity_score")
      expect(single[:attrs]["assistant_text"]).not_to include("thinking")
    end

        it "does not read tokens off events that do not carry them" do
      %w[gemini_cli.user_prompt gemini_cli.tool_call gemini_cli.api_request].each do |event_name|
        expect(build(event_name)[:event_params]).not_to have_key(:tokens_in)
      end
    end

    it "never reads tokens off the gen_ai.client.inference.operation.details duplicate" do
      semantic_record = record_named("gen_ai.client.inference.operation.details")
      semantic_attrs = described_class.flat_record_attributes(semantic_record)

      expect(semantic_attrs["gen_ai.usage.input_tokens"]).to be_present
      expect(semantic_attrs["gen_ai.usage.output_tokens"]).to be_present

      semantic_params = build("gen_ai.client.inference.operation.details")[:event_params]

      expect(semantic_params).not_to have_key(:tokens_in)
      expect(semantic_params).not_to have_key(:tokens_out)
      expect(semantic_params).not_to have_key(:cache_read_tokens)
    end

    it "shares the same occurred_at as the classic event it duplicates, for the same turn" do
      classic_params = build("gemini_cli.api_response")[:event_params]
      semantic_params = build("gen_ai.client.inference.operation.details")[:event_params]

      expect(semantic_params[:occurred_at]).to eq(classic_params[:occurred_at])
    end
  end

  describe "occurred_at" do
    it "reads the event.timestamp attribute" do
      expect(build("gemini_cli.api_response")[:event_params][:occurred_at])
        .to eq(Time.iso8601("2026-09-17T14:25:41.537Z").iso8601)
    end

    it "falls back to observedTimeUnixNano when event.timestamp is absent" do
      record = record_named("gemini_cli.api_error")
      record["attributes"] = record["attributes"].reject { |a| a["key"] == "event.timestamp" }
      record["observedTimeUnixNano"] = "1789478038824445000"

      params = builder.call(record, organization: organization, user: user, project_id: project_id)[:event_params]
      expect(params[:occurred_at]).to eq(Time.at(1_789_478_038.824445).iso8601)
    end

    it "does not silently stamp Time.current when a timestamp is available" do
      travel_to(Time.zone.parse("2030-01-01T00:00:00Z")) do
        expect(build("gemini_cli.user_prompt")[:event_params][:occurred_at])
          .not_to eq(Time.current.iso8601)
      end
    end
  end

  describe "privacy" do
    it "strips user.email from every record" do
      records.each do |record|
        result = builder.call(record, organization: organization, user: user, project_id: project_id)

        expect(result[:attrs]).not_to have_key("user.email")
        expect(result[:event_params][:metadata]).not_to have_key("user.email")
      end
    end

    it "strips function_args a tool_call carries, even when the org opted into prompt capture upstream" do
      result = build("gemini_cli.tool_call")

      expect(result[:attrs]).not_to have_key("function_args")
      expect(result[:event_params][:metadata]).not_to have_key("function_args")
    end

    it "strips the mcp server identifier a tool_call carries" do
      result = build("gemini_cli.tool_call")

      expect(result[:attrs]).not_to have_key("mcp_server_name")
    end

    it "does not reject the decision a tool_call carries" do
      result = build("gemini_cli.tool_call")

      expect(result[:event_params][:metadata]["decision"]).to eq("accept")
    end

    it "strips reasoning even though gemini-cli never gates it behind logPrompts" do
      record = record_named("gemini_cli.config").dup
      record["attributes"] = record["attributes"] + [
        { "key" => "reasoning", "value" => { "stringValue" => "This is a non-actionable test prompt." } }
      ]

      result = builder.call(record, organization: organization, user: user, project_id: project_id)
      expect(result[:attrs]).not_to have_key("reasoning")
      expect(result[:event_params][:metadata]).not_to have_key("reasoning")
    end
  end

  describe "metadata" do
    it "keeps prompt_id as the turn join key" do
      expect(build("gemini_cli.api_response")[:event_params][:metadata]["prompt_id"])
        .to eq("fab90e52-c172-4775-ae5a-dfccb9a6531f########0")
    end

    it "keeps session.id as the session join key" do
      expect(build("gemini_cli.api_response")[:event_params][:metadata]["session.id"])
        .to eq("fab90e52-c172-4775-ae5a-dfccb9a6531f")
    end

    it "does not assume prompt_id is always session-and-turn shaped" do
      error_records = records_named("gemini_cli.api_error")
      literal_prompt_id_record = error_records.find do |record|
        described_class.flat_record_attributes(record)["prompt_id"] == "session-summary-generation"
      end

      expect(literal_prompt_id_record).to be_present
    end

    it "keeps role so utility calls can be told apart from the user-facing response" do
      utility_metadata = build("gemini_cli.api_response")[:event_params][:metadata]
      main_metadata = builder.call(cache_inflated_api_response, organization: organization, user: user,
                                                                 project_id: project_id)[:event_params][:metadata]

      expect(utility_metadata["role"]).to eq("utility_router")
      expect(main_metadata["role"]).to eq("main")
    end

    it "renames the Gemini file_operation tool attribute so it cannot be read as our tool enum" do
      record = record_named("gemini_cli.config").dup
      record["attributes"] = record["attributes"] + [
        { "key" => "tool_name", "value" => { "stringValue" => "write_file" } }
      ]

      metadata = builder.call(record, organization: organization, user: user, project_id: project_id)[:event_params][:metadata]

      expect(metadata).not_to have_key("tool_name")
      expect(metadata["gemini_tool_name"]).to eq("write_file")
    end

    it "records the originating otel event name" do
      expect(build("gemini_cli.chat_compression")[:event_params][:metadata]["otel_event_name"])
        .to eq("gemini_cli.chat_compression")
    end
  end

  describe "detection" do
    it "routes to this builder by service.name alone, even for the un-prefixed end_session event" do
      klass = OtelEvents::EventBuilder.detect_builder_class(
        record: record_named("end_session"),
        resource_attributes: resource_attributes
      )

      expect(klass).to eq(described_class)
    end

    it "routes to this builder by the gemini_cli. event-name prefix when service.name is absent" do
      klass = OtelEvents::EventBuilder.detect_builder_class(
        record: record_named("gemini_cli.user_prompt"),
        resource_attributes: {}
      )

      expect(klass).to eq(described_class)
    end
  end
end
