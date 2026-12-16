# frozen_string_literal: true

require "rails_helper"

RSpec.describe OtelEvents::GrokEventBuilder do
  subject(:builder) { described_class.new(resource_attributes: { "service.name" => "grok-cli" }) }

  let(:organization) { create(:organization) }

  # Grok writes the event name in the LogRecord eventName field (protojson), not an attribute.
  def record(event, attrs = {})
    {
      "timeUnixNano" => (Time.current.to_r * 1_000_000_000).to_i.to_s,
      "eventName" => "grok_code.#{event}",
      "attributes" => attrs.map do |key, value|
        { "key" => key, "value" => value.is_a?(Integer) ? { "intValue" => value.to_s } : { "stringValue" => value.to_s } }
      end
    }
  end

  def build(rec)
    builder.call(rec, organization: organization, user: nil, project_id: nil)
  end

  it "is detected by Grok's service name and by its grok_code. prefix" do
    expect(OtelEvents::EventBuilder.detect_builder_class(resource_attributes: { "service.name" => "grok-cli" })).to eq(described_class)
    expect(described_class.matches_otel_event_name?("grok_code.api_request")).to be(true)
  end

  it "reads api_request usage, and xAI's cost when the server stamped one" do
    params = build(record("api_request", "model" => "grok-code-fast-1", "input_tokens" => 1200, "output_tokens" => 80,
                                         "cache_read_tokens" => 900, "cache_creation_tokens" => 10,
                                         "duration_ms" => 1530, "cost_usd_micros" => 4200, "session.id" => "s-1"))[:event_params]

    expect(params).to include(tool_name: "grok", event_type: "api_request", model: "grok-code-fast-1",
                              tokens_in: 1200, tokens_out: 80, cache_read_tokens: 900, cache_write_tokens: 10,
                              duration_ms: 1530, cost_usd: 0.0042)
    expect(params[:metadata]).to include("otel_event_name" => "grok_code.api_request", "session.id" => "s-1")
    expect(params[:metadata]).not_to have_key("cost_usd_micros")
  end

  it "leaves the cost unknown without cost_usd_micros (OAuth sessions)" do
    params = build(record("api_request", "model" => "grok-4", "input_tokens" => 10, "output_tokens" => 2))[:event_params]

    expect(params).not_to have_key(:cost_usd)
  end

  it "maps activity and hands prompt text to the scan, never to metadata" do
    result = build(record("user_prompt", "prompt" => "deploy with my token", "prompt_length" => 20))

    expect(result[:event_params][:event_type]).to eq("user_prompt")
    expect(result[:attrs]).to include("prompt_text" => "deploy with my token")
    expect(result[:event_params][:metadata].to_json).not_to include("deploy with my token")
    expect(build(record("tool_result", "tool_name" => "bash"))[:event_params][:event_type]).to eq("tool_use")
  end

  it "drops tool content" do
    params = build(record("tool_result", "tool_name" => "bash", "tool_input" => "rm -rf /", "full_command" => "rm -rf /"))[:event_params]

    expect(params[:metadata].to_json).not_to include("rm -rf")
  end

  it "falls back to an event.name attribute" do
    rec = record("user_prompt").except("eventName")
    rec["attributes"] << { "key" => "event.name", "value" => { "stringValue" => "grok_code.compaction" } }

    expect(build(rec)[:event_params][:event_type]).to eq("compaction")
  end
end
