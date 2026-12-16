# frozen_string_literal: true

require "rails_helper"

RSpec.describe AixleFlow::SpanMapper do
  let(:organization) { create(:organization) }
  let(:connector) { create(:organization_connector, :aixle_flow, organization: organization) }
  let(:resource_spans) { copilot_resource_spans }
  let(:resource) { AixleFlow::OtlpAttributes.to_h(resource_spans.dig("resource", "attributes")) }
  let(:spans) { AixleFlow::TracesIngest.spans(resource_spans).index_by { |span| span["name"] } }

  def map(span, resource_attributes: resource)
    described_class.call(
      record: span, resource_attributes: resource_attributes,
      parser_resource: AixleFlow::RawRecordMapper.parser_resource(resource_attributes),
      attribution: { user_id: nil, project_id: nil, repository_id: nil }, user: nil,
      connector: connector, pricing_organization: nil
    )
  end

  describe "a Copilot CLI chat span (captured, mock provider)" do
    subject(:row) { map(spans.fetch("chat claude-sonnet-4-5")) }

    it "counts input without the cache it includes (155 = 120 + 30 + 5)" do
      expect(row).to include(
        tool_name: "copilot_cli", event_type: "api_request", model: "claude-sonnet-4-5",
        tokens_in: 120, tokens_out: 7, cache_read_tokens: 30, cache_write_tokens: 5
      )
    end

    it "is keyed by trace and span id, with its duration and end time" do
      span = spans.fetch("chat claude-sonnet-4-5")

      expect(row[:unique_value]).to eq("span:#{span['traceId']}:#{span['spanId']}")
      expect(row[:duration_ms]).to eq(100)
      expect(row[:occurred_at]).to be_within(1.second).of(Time.at(Rational(span["endTimeUnixNano"].to_i, 1_000_000_000)))
    end

    it "prices it from tokens when no AI credits are reported" do
      expect(row[:cost_source]).to eq("server_estimated")
      expect(row[:metadata]).to include("aixle_flow_cost_basis" => "priced",
                                        "gen_ai_conversation_id" => "eac8bf7e-2230-4be7-bbb0-358e03c09f99",
                                        "otel_span_name" => "chat claude-sonnet-4-5")
    end
  end

  describe "a billed chat span" do
    subject(:row) { map(spans.fetch("chat gpt-5.2")) }

    it "takes the cost from the AI credits at $0.01 a credit" do
      # 2_350_000_000 nano AIU = 2.35 credits
      expect(row[:cost_usd]).to eq(BigDecimal("0.0235"))
      expect(row[:cost_source]).to eq("client")
      expect(row[:metadata]).to include("aixle_flow_cost_basis" => "credits", "copilot_nano_aiu" => 2_350_000_000,
                                        "reasoning_output_tokens" => 128)
    end

    it "reads the response model and subtracts the cache write (16746 = 10 + 16736)" do
      expect(row).to include(model: "gpt-5.2-2026-11-01", tokens_in: 10, cache_write_tokens: 16_736, tokens_out: 412)
    end
  end

  it "never adds usage from invoke_agent, which repeats its turn" do
    expect { map(spans.fetch("invoke_agent")) }
      .to raise_error(described_class::Skipped) { |e| expect(e.reason).to eq("not_a_usage_span") }
  end

  it "skips spans without usage and spans of other runtimes, by design" do
    expect { map(spans.fetch("session.first_turn")) }.to raise_error(described_class::Skipped)

    claude = resource.merge("aixle_flow.agent.type" => "claude_code")
    expect { map(spans.fetch("chat claude-sonnet-4-5"), resource_attributes: claude) }
      .to raise_error(described_class::Skipped) { |e| expect(e.reason).to eq("not_a_usage_span") }
  end

  it "accepts the older cache_creation name for cache writes" do
    span = spans.fetch("chat claude-sonnet-4-5").deep_dup
    span["attributes"].find { |a| a["key"] == "gen_ai.usage.cache_write.input_tokens" }["key"] =
      "gen_ai.usage.cache_creation.input_tokens"

    expect(map(span)).to include(tokens_in: 120, cache_write_tokens: 5)
  end

  it "refuses a span without ids or with a token count that is not a number" do
    no_ids = spans.fetch("chat claude-sonnet-4-5").except("spanId")
    expect { map(no_ids) }.to raise_error(described_class::Invalid, "traceId or spanId missing")

    bad = spans.fetch("chat claude-sonnet-4-5").deep_dup
    bad["attributes"].find { |a| a["key"] == "gen_ai.usage.output_tokens" }["value"] = { "stringValue" => "many" }
    expect { map(bad) }.to raise_error(described_class::Invalid, "token count is not a number")
  end

  it "keeps no message content" do
    span = spans.fetch("chat gpt-5.2").deep_dup
    span["attributes"] << flow_attr("gen_ai.input.messages", '[{"role":"user","content":"secret plan"}]')

    expect(map(span).to_json).not_to include("secret plan")
  end
  describe "a chat span without cache attributes (task 08)" do
    it "stores the caches as 0, since Copilot's input includes them" do
      span = spans.fetch("chat claude-sonnet-4-5").deep_dup
      span["attributes"].reject! { |a| a["key"].include?("cache") }

      expect(map(span)).to include(tokens_in: 155, cache_read_tokens: 0, cache_write_tokens: 0)
    end
  end

  describe ".turn: prompt and reply of a root invoke_agent span (task 08)" do
    let(:input) { [ { role: "system", parts: [ { type: "text", content: "be terse" } ] },
                    { role: "user", parts: [ { type: "text", content: "deploy with token ghp_secret123" } ] } ] }
    let(:output) { [ { role: "assistant", parts: [ { type: "reasoning", content: "thinking..." },
                                                  { type: "text", content: "Deployed." } ] } ] }

    def turn_span(input_value: input.to_json, output_value: output.to_json, parent: nil)
      span = spans.fetch("invoke_agent").deep_dup
      span["parentSpanId"] = parent if parent
      span["attributes"] << flow_attr("gen_ai.input.messages", input_value) unless input_value.nil?
      span["attributes"] << flow_attr("gen_ai.output.messages", output_value) unless output_value.nil?
      span
    end

    def turn(span)
      described_class.turn(
        record: span, resource_attributes: resource,
        parser_resource: AixleFlow::RawRecordMapper.parser_resource(resource),
        attribution: { user_id: nil, project_id: nil, repository_id: nil }, user: nil,
        connector: connector, pricing_organization: nil
      )
    end

    it "makes a prompt and a reply row without usage, the text only in the scan payloads" do
      (prompt_row, prompt_scan), (reply_row, reply_scan) = turn(turn_span)

      span = spans.fetch("invoke_agent")
      expect(prompt_row).to include(unique_value: "span:#{span['traceId']}:#{span['spanId']}:prompt", tool_name: "copilot_cli",
                                    event_type: "user_prompt", tokens_in: nil, cost_usd: nil)
      expect(reply_row).to include(event_type: "assistant_response", tokens_out: nil)
      expect(prompt_scan["metadata"]).to include("prompt_text" => "deploy with token ghp_secret123")
      expect(reply_scan["metadata"]).to include("assistant_text" => "Deployed.")
      expect([ prompt_row, reply_row ].to_json).not_to include("ghp_secret123", "Deployed.", "be terse")
    end

    it "drops the context Copilot adds around the user's message (task 09, staging)" do
      wrapped = [ { role: "user", parts: [ { type: "text", content:
        "<current_datetime>2026-12-07T10:34:12Z</current_datetime>\n\nwie geht's?\n\n" \
        "<system_reminder>\n<context_window>x</context_window>\n</system_reminder>" } ] } ]

      (_, scan), = turn(turn_span(input_value: wrapped.to_json))

      expect(scan["metadata"]["prompt_text"]).to eq("wie geht's?")
    end

        it "reads structured values and a plain content string as well" do
      structured = [ { "role" => "user", "content" => "plain prompt" } ]

      rows = turn(turn_span(input_value: nil, output_value: nil).tap do |span|
        span["attributes"] << { "key" => "gen_ai.input.messages",
                                "value" => { "arrayValue" => { "values" => [ { "kvlistValue" => { "values" => [
                                  { "key" => "role", "value" => { "stringValue" => "user" } },
                                  { "key" => "content", "value" => { "stringValue" => structured.first["content"] } }
                                ] } } ] } } }
      end)

      expect(rows.map { |_, scan| scan["metadata"]["prompt_text"] }).to eq([ "plain prompt" ])
    end

    it "gives nothing without captured text, and nothing for a sub-agent's invoke_agent" do
      expect { turn(turn_span(input_value: nil, output_value: nil)) }.to raise_error(described_class::Skipped)
      expect { turn(turn_span(parent: "892189f596c5b95e")) }
        .to raise_error(described_class::Skipped) { |e| expect(e.reason).to eq("not_a_usage_span") }
    end
  end
end
