# frozen_string_literal: true

require "rails_helper"

RSpec.describe OtelEvents::CodexEventBuilder do
  subject(:builder) { described_class.new(resource_attributes: resource_attributes) }

  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:membership) { create(:organization_membership, user: user, organization: organization) }
  let(:project_id) { SecureRandom.uuid }

  let(:fixture) do
    JSON.parse(Rails.root.join("spec/fixtures/otel/codex-otlp-logs.json").read)
  end
  let(:resource_log) { fixture.fetch("resourceLogs").first }
  let(:resource_attributes) { described_class.flat_record_attributes(resource_log.fetch("resource")) }
  let(:records) { resource_log.fetch("scopeLogs").first.fetch("logRecords") }

  def record_named(event_name)
    records.find do |record|
      described_class.flat_record_attributes(record)["event.name"] == event_name
    end
  end

  def build(event_name)
    builder.call(record_named(event_name), organization: organization, user: user, project_id: project_id)
  end

  describe "the captured fixture" do
    it "covers every event.name the builder maps" do
      captured = records.map { |r| described_class.flat_record_attributes(r)["event.name"] }
      expect(captured).to match_array(described_class::EVENT_TYPE_MAP.keys)
    end

    it "builds every record without raising" do
      expect {
        records.each { |r| builder.call(r, organization: organization, user: user, project_id: project_id) }
      }.not_to raise_error
    end
  end

  describe "#call" do
    it "stamps tool_name codex and the otlp ingest channel on every record" do
      records.each do |record|
        params = builder.call(record, organization: organization, user: user, project_id: project_id)[:event_params]

        expect(params).to include(
          organization_id: organization.id,
          user_id: user.id,
          project_id: project_id,
          tool_name: "codex",
          ingest_channel: "otlp"
        )
      end
    end

    it "never emits claude_code, whatever the record" do
      tool_names = records.map do |record|
        builder.call(record, organization: organization, user: user, project_id: project_id)[:event_params][:tool_name]
      end

      expect(tool_names.uniq).to eq([ "codex" ])
    end
  end

  describe "event_type mapping" do
    {
      "codex.sse_event" => "api_request",
      "codex.user_prompt" => "user_prompt",
      "codex.tool_result" => "tool_use",
      "codex.tool_decision" => "tool_decision",
      "codex.conversation_starts" => "other",
      "codex.startup_phase" => "startup_phase",
      "codex.turn_ttft" => "turn_ttft"
    }.each do |event_name, event_type|
      it "maps #{event_name} to #{event_type}" do
        expect(build(event_name)[:event_params][:event_type]).to eq(event_type)
      end
    end

    %w[codex.websocket_connect codex.websocket_request codex.api_request].each do |event_name|
      it "maps a successful #{event_name} to transport" do
        expect(build(event_name)[:event_params][:event_type]).to eq("transport")
      end

      it "maps a failed #{event_name} to api_error, not transport" do
        record = record_named(event_name)
        record["attributes"] = record["attributes"].map do |attribute|
          attribute["key"] == "success" ? attribute.merge("value" => { "boolValue" => false }) : attribute
        end

        params = builder.call(record, organization: organization, user: user, project_id: project_id)[:event_params]
        expect(params[:event_type]).to eq("api_error")
      end
    end

    it "falls an unknown codex.* name back to other rather than raising" do
      record = record_named("codex.turn_ttft")
      record["attributes"] = record["attributes"].map do |attribute|
        next attribute unless attribute["key"] == "event.name"

        attribute.merge("value" => { "stringValue" => "codex.some_future_event" })
      end

      params = builder.call(record, organization: organization, user: user, project_id: project_id)[:event_params]
      expect(params[:event_type]).to eq("other")
    end
  end

  describe "token mapping" do
    let(:params) { build("codex.sse_event")[:event_params] }

    it "reads the counts off codex.sse_event" do
      expect(params).to include(
        tokens_in: 11_324,
        tokens_out: 0,
        cache_read_tokens: 0,
        cache_write_tokens: 0,
        model: "gpt-5.6-sol"
      )
    end

    it "leaves cost_usd to ToolEvents::Upsert rather than guessing" do
      expect(params).not_to have_key(:cost_usd)
    end

    it "keeps reasoning and tool token counts in metadata (AIX-754 owns the column decision)" do
      expect(params[:metadata]).to include(
        "reasoning_token_count" => "0",
        "tool_token_count" => "11324"
      )
    end

    it "does not read tokens off events that do not carry them" do
      %w[codex.user_prompt codex.tool_result codex.api_request].each do |event_name|
        expect(build(event_name)[:event_params]).not_to have_key(:tokens_in)
      end
    end

    it "ignores an sse_event that is not response.completed" do
      record = record_named("codex.sse_event")
      record["attributes"] = record["attributes"].map do |attribute|
        next attribute unless attribute["key"] == "event.kind"

        attribute.merge("value" => { "stringValue" => "response.output_text.delta" })
      end

      params = builder.call(record, organization: organization, user: user, project_id: project_id)[:event_params]
      expect(params).not_to have_key(:tokens_in)
    end

    context "when Codex reports cached tokens inside input_token_count" do
      it "emits base_input_tokens so Upsert deflates tokens_in instead of double-pricing" do
        record = record_named("codex.sse_event")
        record["attributes"] = record["attributes"].map do |attribute|
          case attribute["key"]
          when "input_token_count" then attribute.merge("value" => { "stringValue" => "14259" })
          when "cached_token_count" then attribute.merge("value" => { "intValue" => "11136" })
          else attribute
          end
        end

        params = builder.call(record, organization: organization, user: user, project_id: project_id)[:event_params]

        expect(params[:tokens_in]).to eq(14_259)
        expect(params[:cache_read_tokens]).to eq(11_136)
        expect(params[:base_input_tokens]).to eq(3_123)
      end
    end
  end

  describe "occurred_at" do
    it "reads the event.timestamp attribute, not the zeroed timeUnixNano" do
      expect(record_named("codex.sse_event")["timeUnixNano"]).to eq("0")
      expect(build("codex.sse_event")[:event_params][:occurred_at])
        .to eq(Time.iso8601("2026-09-15T13:13:58.824Z").iso8601)
    end

    it "falls back to observedTimeUnixNano when event.timestamp is absent" do
      record = record_named("codex.api_request")
      record["attributes"] = record["attributes"].reject { |a| a["key"] == "event.timestamp" }
      record["observedTimeUnixNano"] = "1789478038824445000"

      params = builder.call(record, organization: organization, user: user, project_id: project_id)[:event_params]
      expect(params[:occurred_at]).to eq(Time.at(1_789_478_038.824445).iso8601)
    end

    it "does not silently stamp Time.current when a timestamp is available" do
      travel_to(Time.zone.parse("2030-01-01T00:00:00Z")) do
        expect(build("codex.user_prompt")[:event_params][:occurred_at])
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

    it "strips the command and output a tool_result carries" do
      result = build("codex.tool_result")

      %w[arguments output].each do |key|
        expect(result[:attrs]).not_to have_key(key)
        expect(result[:event_params][:metadata]).not_to have_key(key)
      end
    end

    it "strips the mcp and agent identifiers a tool_result carries" do
      result = build("codex.tool_result")

      %w[agent_name mcp_server mcp_server_origin].each do |key|
        expect(result[:attrs]).not_to have_key(key)
      end
    end

    it "does not take the prompt Codex writes to title a thread for the user's (FLOW-358 task 10)" do
      record = record_named("codex.user_prompt").deep_dup
      record["attributes"].find { |a| a["key"] == "prompt" }["value"] =
        { "stringValue" => "Generate a concise, single-line task title of at most 36 characters and under five words " \
                           "where possible.\n\nUser prompt:\nhey how do you do" }

      result = builder.call(record, organization: organization, user: user, project_id: project_id)

      expect(result[:event_params][:event_type]).to eq("other")
      expect(result[:event_params][:metadata]).to include("codex_internal_prompt" => "thread_title")
      expect(result[:attrs]).not_to have_key("prompt_text")
      expect(build("codex.user_prompt")[:event_params][:event_type]).to eq("user_prompt")
    end

    it "renames a captured prompt to prompt_text for the downstream capture gate" do
      result = build("codex.user_prompt")

      expect(result[:attrs]).not_to have_key("prompt")
      expect(result[:attrs]["prompt_text"]).to eq("Run the shell command 'ls -1' in this directory, " \
                                                  "then tell me how many files there are.")
    end
  end

  describe "metadata" do
    it "keeps conversation.id as the session join key" do
      expect(build("codex.sse_event")[:event_params][:metadata]["conversation.id"])
        .to eq("01a0a530-0000-7a01-a643-000000000000")
    end

    it "keeps call_id so a decision can be joined to its result" do
      expect(build("codex.tool_decision")[:event_params][:metadata]).to have_key("call_id")
      expect(build("codex.tool_result")[:event_params][:metadata]).to have_key("call_id")
    end

    it "renames the Codex tool attribute so it cannot be read as our tool enum" do
      metadata = build("codex.tool_decision")[:event_params][:metadata]

      expect(metadata).not_to have_key("tool_name")
      expect(metadata["codex_tool_name"]).to eq("exec_command")
    end

    it "records the originating otel event name" do
      expect(build("codex.turn_ttft")[:event_params][:metadata]["otel_event_name"])
        .to eq("codex.turn_ttft")
    end
  end
end
