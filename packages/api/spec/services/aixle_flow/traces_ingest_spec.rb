# frozen_string_literal: true

require "rails_helper"

RSpec.describe AixleFlow::TracesIngest do
  let(:organization) { create(:organization) }
  let(:member) { create(:user) }
  let(:connector) { create(:organization_connector, :aixle_flow, organization: organization) }
  let(:events) { ToolEvent.where(organization_id: organization.id, ingest_channel: "partner") }

  before { create(:organization_membership, organization: organization, user: member) }

  def ingest(resource_spans)
    described_class.call(connector: connector, resource_spans: resource_spans)
  end

  it "writes one usage row per chat span and nothing for the others" do
    result = ingest(copilot_resource_spans(email: member.email))

    expect(result).to eq(accepted: 2, rejected: 0, skipped: 2, errors: [])
    expect(events.pluck(:tool_name).uniq).to eq([ "copilot_cli" ])
    expect(events.sum(:tokens_out)).to eq(7 + 412)
    expect(events.where(model: "gpt-5.2-2026-11-01").pick(:cost_usd)).to eq(BigDecimal("0.0235"))
    expect(events.pluck(:user_id).uniq).to eq([ member.id ])
  end

  it "is idempotent when Flow re-sends the request" do
    2.times { ingest(copilot_resource_spans(email: member.email)) }

    expect(events.count).to eq(2)
  end

  it "rejects a bad span and keeps the others" do
    resource_spans = copilot_resource_spans
    resource_spans["scopeSpans"].first["spans"].find { |s| s["name"] == "chat gpt-5.2" }.delete("traceId")

    result = ingest(resource_spans)

    expect(result).to include(accepted: 1, rejected: 1)
    expect(result[:errors]).to eq([ { index: 3, reason: "traceId or spanId missing" } ])
  end

  it "stores nothing for another runtime's spans and does not count them as skipped on the connection" do
    result = ingest(copilot_resource_spans(resource: { "aixle_flow.agent.type" => "claude_code",
                                                       "aixle_flow.agent.service.name" => "claude-code" }))

    expect(result).to include(accepted: 0, skipped: 4)
    expect(events.count).to eq(0)
    expect(connector.reload.skipped_summary).to be_nil
  end

  it "turns a turn's captured prompt and reply into events and scans them, without usage (task 08)" do
    captured = nil
    allow(AixleFlow::ContentScan).to receive(:call) { |**kwargs| captured = kwargs }
    resource_spans = copilot_resource_spans(email: member.email)
    agent = resource_spans["scopeSpans"].first["spans"].find { |s| s["name"] == "invoke_agent" }
    agent["attributes"] << flow_attr("gen_ai.input.messages", [ { role: "user", parts: [ { type: "text", content: "fix the bug" } ] } ].to_json)
    agent["attributes"] << flow_attr("gen_ai.output.messages", [ { role: "assistant", parts: [ { type: "text", content: "Fixed." } ] } ].to_json)

    result = ingest(resource_spans)

    expect(result).to include(accepted: 4, rejected: 0)
    expect(events.where(event_type: %w[user_prompt assistant_response]).pluck(:tokens_in, :cost_usd).flatten.compact).to be_empty
    expect(events.where(event_type: "api_request").count).to eq(2)
    expect(captured[:scans].values.map { |scan| scan[:payload]["metadata"].slice("prompt_text", "assistant_text") })
      .to contain_exactly({ "prompt_text" => "fix the bug" }, { "assistant_text" => "Fixed." })
    expect(captured[:tool_event_ids].keys).to include(*captured[:scans].keys)
    expect(events.map(&:metadata).to_json).not_to include("fix the bug", "Fixed.")
  end

  it "refuses a resource that is not Flow's" do
    expect { ingest(copilot_resource_spans(resource: { "service.name" => "github-copilot" })) }
      .to raise_error(AixleFlow::LogsIngest::ChunkRejected)
  end
end
