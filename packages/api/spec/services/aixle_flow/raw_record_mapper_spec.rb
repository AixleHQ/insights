# frozen_string_literal: true

require "rails_helper"

RSpec.describe AixleFlow::RawRecordMapper do
  let(:organization) { create(:organization) }
  let(:connector) do
    create(:organization_connector, :aixle_flow, organization: organization).tap do |c|
      c.update!(config: (c.config || {}).merge("flow_deployment_id" => "dep-1"))
    end
  end
  let(:user) { create(:user) }
  let(:project_id) { SecureRandom.uuid }
  let(:attribution) { { user_id: user.id, project_id: project_id, repository_id: nil } }
  let(:resource) do
    flow_resource("aixle_flow.agent.service.name" => "claude-code", "aixle_flow.step_run.id" => "sr-1")
  end

  def map(record, resource_attributes: resource, user_record: user)
    described_class.call(
      record: record, resource_attributes: resource_attributes,
      parser_resource: described_class.parser_resource(resource_attributes),
      attribution: attribution, user: user_record, connector: connector
    )
  end

  def api_request(attrs = {}, at: Time.current, record_id: SecureRandom.hex(16), **extra)
    raw_record("api_request", {
      "model" => "claude-sonnet-4-6", "input_tokens" => 1200, "output_tokens" => 340,
      "cache_read_tokens" => 9000, "cache_creation_tokens" => 150, "cost_usd" => 0.0213,
      "duration_ms" => 4200, "prompt.id" => "p-1"
    }.merge(attrs).merge(extra), at:, record_id:)
  end

  describe ".parser_resource" do
    it "restores the agent's own service.name" do
      expect(described_class.parser_resource(resource)["service.name"]).to eq("claude-code")
    end

    it "derives the service.name from the agent type when Flow did not pass one" do
      {
        "claude_code" => "claude-code", "codex" => "codex", "gemini_cli" => "gemini-cli",
        "kiro_cli" => "kiro", "cursor_cli" => "cursor"
      }.each do |agent_type, service|
        attrs = flow_resource("aixle_flow.agent.type" => agent_type)
        expect(described_class.parser_resource(attrs)["service.name"]).to eq(service)
      end
    end

    it "matches each builder the agent types map to" do
      described_class::AGENT_SERVICE_NAMES.each_value do |service|
        expect(OtelEvents::EventBuilder.detect_builder_class(resource_attributes: { "service.name" => service }))
          .not_to eq(OtelEvents::GenericEventBuilder)
      end
    end
  end

  describe "a Claude Code api_request" do
    it "maps usage, attribution and Flow's tool name" do
      row = map(api_request(record_id: "rec-1"))

      expect(row).to include(
        unique_value: "rec-1", organization_id: organization.id, user_id: user.id, project_id: project_id,
        tool_name: "claude_code", event_type: "api_request", model: "claude-sonnet-4-6",
        tokens_in: 1200, tokens_out: 340, tokens_total: 1540, cache_read_tokens: 9000,
        cache_write_tokens: 150, cost_source: "client", duration_ms: 4200, prompt_id: "p-1"
      )
      expect(row[:cost_usd]).to eq(BigDecimal("0.0213"))
      expect(row[:occurred_at]).to be_a(Time)
    end

    it "has exactly the fixed row keys" do
      expect(map(api_request).keys).to match_array(described_class::ROW_KEYS)
      expect(map(raw_record("user_prompt", "prompt_length" => 4)).keys).to match_array(described_class::ROW_KEYS)
    end

    it "stamps Flow metadata, the record id and the server-owned keys last" do
      record = api_request({ "source_partner" => "evil", "aixle_flow_ingest_format" => "x",
                             "aixle_flow_deployment_id" => "forged" }, record_id: "rec-9")

      metadata = map(record)[:metadata]

      expect(metadata).to include(
        "aixle_flow.record.id" => "rec-9", "source_partner" => "aixle_flow",
        "aixle_flow_ingest_format" => "raw_otlp", "aixle_flow_deployment_id" => "dep-1",
        "aixle_flow_session_id" => "sess-1", "aixle_flow_workflow_run_id" => "wr-1",
        "aixle_flow_step_run_id" => "sr-1", "aixle_flow_project_id" => "flow-proj-1",
        "aixle_flow_agent_service_name" => "claude-code", "aixle_flow_cost_basis" => "reported",
        "otel_event_name" => "api_request"
      )
    end

    it "keeps no content, record-level identity or column mirrors in metadata" do
      record = api_request(
        "user.email" => "shared@acme.example", "body" => "{}", "request_body" => "{}",
        "tool_input" => "cat .env", "prompt" => "secret plans", "response_text" => "x" * 600,
        "gen_ai.prompt.0.content" => "hi", "cwd" => "/home/me"
      )

      metadata = map(record)[:metadata]

      expect(metadata.keys).not_to include(
        "user.email", "body", "request_body", "tool_input", "prompt", "prompt_text", "response_text",
        "gen_ai.prompt.0.content", "cwd", "prompt.id", "cache_read_tokens"
      )
      expect(metadata.to_json).not_to include("secret plans", "shared@acme.example", "cat .env")
    end

    it "prices a usage row whose cost was not reported" do
      allow(ModelPricingService).to receive(:calculate_cost).and_return(total_cost: 0.5)

      row = map(api_request("cost_usd" => nil))

      expect(row).to include(cost_usd: BigDecimal("0.5"), cost_source: "server_estimated")
      expect(row[:metadata]["aixle_flow_cost_basis"]).to eq("priced")
    end

    it "keeps missing token counts null, not zero (PRD US 16)" do
      row = map(api_request("input_tokens" => nil, "output_tokens" => nil, "cache_read_tokens" => nil,
                            "cache_creation_tokens" => nil, "cost_usd" => nil))

      expect(row).to include(tokens_in: nil, tokens_out: nil, tokens_total: nil, cache_read_tokens: nil,
                             cache_write_tokens: nil, cost_usd: nil, cost_source: "client")
      expect(row[:metadata]["aixle_flow_cost_basis"]).to eq("unknown")
    end

    it "attributes by the resource, never the record's own user.email" do
      row = map(api_request("user.email" => "someone-else@acme.example"))

      expect(row[:user_id]).to eq(user.id)
    end

    it "keeps short free text of any runtime out of metadata" do
      record = api_request("response_text" => "ok, done", "request_text" => "fix it", "error.message" => "no",
                           "process.command_args" => "claude -p hi", "project_name" => "Other", "risk_level" => "high",
                           "machine_id" => "m-1")

      expect(map(record)[:metadata].keys).not_to include(
        "response_text", "request_text", "error.message", "process.command_args", "project_name", "risk_level", "machine_id"
      )
    end

    it "drops strings Postgres cannot store instead of failing the chunk" do
      row = map(api_request("terminal.type" => "a\u0000b", "prompt.id" => "p\u0000q"))

      expect(row[:metadata]).not_to have_key("terminal.type")
      expect(row[:prompt_id]).to be_nil
    end
  end

  describe "an untyped record without usage" do
    it "is skipped" do
      expect { map(raw_record("api_request_body", "body" => "{}")) }.to raise_error(described_class::Skipped)
    end

    it "is kept when it carries usage" do
      row = map(raw_record("some_new_event", "input_tokens" => 5, "model" => "claude-sonnet-4-6"))

      expect(row).to include(event_type: "other", tokens_in: 5)
    end
  end

  describe "a non-usage record" do
    it "is mapped with its own event type and no usage" do
      row = map(raw_record("user_prompt", "prompt" => "hello", "prompt_length" => 5))

      expect(row).to include(event_type: "user_prompt", tokens_in: nil, tokens_out: nil, cost_usd: nil)
      expect(row[:metadata]).not_to include("prompt", "prompt_text")
    end
  end

  describe ".map scan payload (FLOW-fix)" do
    def map_with_scan(record)
      described_class.map(
        record: record, resource_attributes: resource,
        parser_resource: described_class.parser_resource(resource),
        attribution: attribution, user: user, connector: connector
      )
    end

    it "hands a prompt to the scan, in the /otel raw shape, and keeps it out of the row" do
      record = raw_record("user_prompt", "prompt" => "deploy with my key", "prompt_length" => 18,
                                         "user.email" => "shared@acme.example", "project_name" => "Other")

      (row, payload), = map_with_scan(record)

      expect(payload["metadata"]).to include("prompt_text" => "deploy with my key", "prompt_length" => "18")
      expect(payload["metadata"].keys).not_to include("user.email", "project_name", "prompt")
      expect(payload).to have_key("attributes")
      expect(row[:metadata].to_json).not_to include("deploy with my key")
    end

    it "hands the scan only what the user typed, without the agent's wrapper (task 09)" do
      record = raw_record("user_prompt", "prompt" => "<user_query>\nbonjour ca va?\n</user_query>")

      (_row, payload), = map_with_scan(record)

      expect(payload["metadata"]["prompt_text"]).to eq("bonjour ca va?")
    end

    it "has no scan for a record without text" do
      (_row, payload), = map_with_scan(api_request)

      expect(payload).to be_nil
    end
  end

  describe "rejections" do
    it "refuses a record without aixle_flow.record.id" do
      record = api_request
      record["attributes"].reject! { |a| a["key"] == "aixle_flow.record.id" }

      expect { map(record) }.to raise_error(described_class::Invalid, "aixle_flow.record.id missing")
    end

    it "refuses a record that is not an object" do
      expect { map("nope") }.to raise_error(described_class::Invalid, "record is not an object")
    end

    it "refuses a record time more than 5 minutes ahead" do
      expect { map(api_request(at: 10.minutes.from_now)) }
        .to raise_error(described_class::Invalid, /in the future/)
    end

    it "refuses a record time older than 90 days" do
      expect { map(api_request(at: 91.days.ago)) }.to raise_error(described_class::Invalid, /older than 90 days/)
    end

    it "refuses a token total outside integer range" do
      expect { map(api_request("input_tokens" => 2_000_000_000, "output_tokens" => 500_000_000)) }
        .to raise_error(described_class::Invalid, "tokens_total is out of range")
    end

    it "refuses a token count outside integer range" do
      expect { map(api_request("input_tokens" => 3_000_000_000)) }
        .to raise_error(described_class::Invalid, "tokens_in is out of range")
    end
  end

  describe "an unparsed format" do
    it "skips a runtime Insights does not parse, even when another builder would match its record" do
      copilot = flow_resource("aixle_flow.agent.type" => "copilot_cli")
      record = raw_record("gen_ai.client.inference.operation.details", "gen_ai.usage.input_tokens" => 5)

      expect { map(record, resource_attributes: copilot) }.to raise_error(described_class::Skipped)
    end

    it "skips an unknown agent type" do
      unknown = resource.merge("aixle_flow.agent.type" => "new_runtime")

      expect { map(api_request, resource_attributes: unknown) }.to raise_error(described_class::Skipped)
    end

    it "names why it skipped (FLOW-358)" do
      copilot = flow_resource("aixle_flow.agent.type" => "copilot_cli")

      expect { map(api_request, resource_attributes: copilot) }
        .to raise_error(described_class::Skipped) { |e| expect(e.reason).to eq("unsupported_runtime") }
      expect { map(raw_record("api_request_body", "body" => "{}")) }
        .to raise_error(described_class::Skipped) { |e| expect(e.reason).to eq("no_usage") }
    end

    it "is skipped, not refused" do
      unknown = flow_resource("aixle_flow.agent.type" => "copilot_cli", "aixle_flow.agent.service.name" => "github-copilot")

      expect { map(raw_record("copilot.turn", "input_tokens" => 5), resource_attributes: unknown) }
        .to raise_error(described_class::Skipped)
    end
  end
  describe "a parser failure" do
    def break_parser_with(error)
      allow_any_instance_of(OtelEvents::ClaudeCodeEventBuilder).to receive(:call).and_raise(error) # rubocop:disable RSpec/AnyInstance
    end

    it "refuses the record when the parser fails on its data" do
      break_parser_with(NoMethodError.new("undefined method for nil"))

      expect { map(api_request) }.to raise_error(described_class::Invalid, "record could not be parsed")
    end

    it "lets an unavailable database through, so the chunk is answered 5xx and re-sent" do
      break_parser_with(ActiveRecord::ConnectionNotEstablished.new("no connection"))

      expect { map(api_request) }.to raise_error(ActiveRecord::ConnectionNotEstablished)
    end

    it "lets a statement wrapping a dropped connection through" do
      error = begin
        begin
          raise PG::ConnectionBad, "SSL error: unexpected eof"
        rescue PG::ConnectionBad
          raise ActiveRecord::StatementInvalid, "PG::ConnectionBad"
        end
      rescue ActiveRecord::StatementInvalid => e
        e
      end
      break_parser_with(error)

      expect { map(api_request) }.to raise_error(ActiveRecord::StatementInvalid)
    end
  end
end
