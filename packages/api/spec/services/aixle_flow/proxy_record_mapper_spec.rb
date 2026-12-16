# frozen_string_literal: true

require "rails_helper"

# Entry shapes follow Flow's GrokAdapter tests (test/services/agents/grok_adapter_test.rb):
# Chat Completions and Responses API bodies, the OAuth path's SSE stream from
# cli-chat-proxy.grok.com, and xAI's usage.cost_in_usd_ticks (10^10 ticks = $1).
RSpec.describe AixleFlow::ProxyRecordMapper do
  let(:organization) { create(:organization) }
  let(:connector) { create(:organization_connector, :aixle_flow, organization: organization) }
  let(:resource) { flow_resource("aixle_flow.agent.type" => "grok", "aixle_flow.agent.service.name" => "aixle-flow-proxy") }

  def map(record, resource_attributes: resource)
    described_class.call(
      record: record, resource_attributes: resource_attributes,
      parser_resource: AixleFlow::RawRecordMapper.parser_resource(resource_attributes),
      attribution: { user_id: nil, project_id: nil, repository_id: nil }, user: nil,
      connector: connector, pricing_organization: nil
    )
  end

  def chat_completion(model: "grok-4.5", prompt: 1_000, completion: 200, cached: 400, reasoning: 50, ticks: 12_340_000)
    { id: "chatcmpl-1", model: model, choices: [ { message: { content: "the reply text" } } ],
      usage: { prompt_tokens: prompt, completion_tokens: completion, total_tokens: prompt + completion,
               prompt_tokens_details: { cached_tokens: cached }, completion_tokens_details: { reasoning_tokens: reasoning },
               cost_in_usd_ticks: ticks }.compact }.to_json
  end

  def streamed_completion(model: "grok-4.5")
    chunks = [
      { id: "c-1", object: "chat.completion.chunk", model: model, choices: [ { index: 0, delta: { content: "Hello" } } ] },
      { id: "c-1", object: "chat.completion.chunk", model: model, choices: [ { index: 0, delta: {}, finish_reason: "stop" } ],
        usage: { prompt_tokens: 2_048, completion_tokens: 512, total_tokens: 2_560,
                 prompt_tokens_details: { cached_tokens: 1_024 }, completion_tokens_details: { reasoning_tokens: 128 },
                 cost_in_usd_ticks: 98_765_000 } }
    ]
    "#{chunks.map { |chunk| "data: #{chunk.to_json}" }.join("\n\n")}\n\ndata: [DONE]\n\n"
  end

  it "reads a Chat Completions reply: input without its cache, xAI's cost" do
    row = map(proxy_entry_record(chat_completion))

    expect(row).to include(tool_name: "grok", event_type: "api_request", model: "grok-4.5",
                           tokens_in: 600, cache_read_tokens: 400, tokens_out: 200,
                           cost_usd: BigDecimal("0.001234"), cost_source: "client")
    expect(row[:metadata]).to include("proxy_host" => "api.x.ai", "proxy_endpoint" => "/v1/chat/completions",
                                      "reasoning_output_tokens" => 50, "cost_reported" => true,
                                      "aixle_flow_cost_basis" => "reported")
  end

  it "reads the OAuth path's SSE stream from cli-chat-proxy.grok.com" do
    row = map(proxy_entry_record(streamed_completion, host: "cli-chat-proxy.grok.com"))

    expect(row).to include(tokens_in: 1_024, cache_read_tokens: 1_024, tokens_out: 512, cost_usd: BigDecimal("0.0098765"))
  end

  it "understands the Responses API names and a base64 body" do
    body = { model: "grok-4.6", usage: { input_tokens: 12, output_tokens: 7, total_tokens: 19,
                                         input_tokens_details: { cached_tokens: 2 }, cost_in_usd_ticks: 5_000_000 } }.to_json
    row = map(proxy_entry_record(body, path: "/v1/responses", encoding: "base64"))

    expect(row).to include(model: "grok-4.6", tokens_in: 10, cache_read_tokens: 2, tokens_out: 7, cost_usd: BigDecimal("0.0005"))
  end

  it "prices a reply without xAI's cost from its tokens" do
    row = map(proxy_entry_record(chat_completion(ticks: nil)))

    expect(row[:cost_source]).to eq("server_estimated")
    expect(row[:metadata]).to include("cost_reported" => false)
  end

  it "keeps no reply text, header or URL" do
    row = map(proxy_entry_record(chat_completion))

    expect(row.to_json).not_to include("the reply text", "redacted", "https://")
  end

  it "skips by design what is not a Grok model reply" do
    skipped = [
      proxy_entry_record(chat_completion, direction: "request"),
      proxy_entry_record(chat_completion, host: "phishx.ai"),
      proxy_entry_record(chat_completion, host: "api.openai.com"),
      proxy_entry_record(chat_completion, status_code: 429)
    ]
    skipped.each do |record|
      expect { map(record) }.to raise_error(described_class::Skipped) { |e| expect(e.reason).to eq("ignored_proxy_record") }
    end

    kiro = resource.merge("aixle_flow.agent.type" => "kiro_cli")
    expect { map(proxy_entry_record(chat_completion, host: "runtime.us-east-1.kiro.dev"), resource_attributes: kiro) }
      .to raise_error(described_class::Skipped) { |e| expect(e.reason).to eq("ignored_proxy_record") }
  end

  it "skips a reply without usage" do
    expect { map(proxy_entry_record({ model: "grok-4.5", choices: [] }.to_json)) }
      .to raise_error(described_class::Skipped) { |e| expect(e.reason).to eq("no_usage") }
  end

  it "refuses an entry that is not JSON or has no record id" do
    broken = proxy_entry_record(chat_completion).merge("body" => { "stringValue" => "{not json" })
    expect { map(broken) }.to raise_error(described_class::Invalid, "proxy entry is not a JSON object")

    no_id = proxy_entry_record(chat_completion)
    no_id["attributes"].reject! { |a| a["key"] == "aixle_flow.record.id" }
    expect { map(no_id) }.to raise_error(described_class::Invalid, "aixle_flow.record.id missing")
  end
end
