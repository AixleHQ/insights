# frozen_string_literal: true

require "rails_helper"

RSpec.describe Billing::Adapters::PartnerUsageAdapter do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:today) { Date.current }

  before { create(:organization_membership, user: user, organization: organization) }

  def flow_event(tool_name: "claude_code", model: "claude-sonnet-4-6", tokens_in: 1000, tokens_out: 500, cost: 1.5,
                 cache_read_tokens: 0, cache_write_tokens: 0, basis: "reported", owner: user, day: today,
                 ingest_channel: "partner")
    create(:tool_event,
           organization: organization, user: owner, tool_name: tool_name, event_type: "api_request",
           model: model, tokens_in: tokens_in, tokens_out: tokens_out, cost_usd: cost,
           cache_read_tokens: cache_read_tokens, cache_write_tokens: cache_write_tokens,
           ingest_channel: ingest_channel, metadata: { "aixle_flow_cost_basis" => basis },
           occurred_at: day.to_time(:utc) + 12.hours)
  end

  subject(:rows) { described_class.new(organization: organization, start_date: today - 7, end_date: today).call }

  it "projects partner rows as derived aixle_flow usage items and ignores every other channel" do
    flow_event(cost: 2.0)
    flow_event(cost: 1.0)
    flow_event(cost: 9.0, ingest_channel: "package")

    expect(rows.size).to eq(1)
    expect(rows.first).to include(provider: "aixle_flow", billing_model: "usage", cost_source: "derived",
                                  period_grain: "day", organization_connector_id: nil, user_id: user.id)
    expect(rows.first[:cost_usd]).to eq(3.0)
    expect(rows.first[:tokens_in]).to eq(2000)
    expect(rows.first[:metadata]).to include("source" => "aixle_flow")
  end

  it "keeps the cost of Kiro (cost-only) rows but does not turn NULL tokens into zero" do
    flow_event(tool_name: "kiro", model: "auto", tokens_in: nil, tokens_out: nil, cost: 0.2, basis: "credits")
    flow_event(tool_name: "kiro", model: "auto", tokens_in: nil, tokens_out: nil, cost: 0.3, basis: "credits")

    unknown = rows.first[:metadata]["unknown_tokens"]
    expect(rows.first[:cost_usd]).to eq(0.5)
    expect(unknown).to include("events" => 2, "rate_excluded_tokens" => 0, "cache_excluded_input_tokens" => 0)
    expect(unknown["rate_excluded_cost_usd"]).to eq(0.5)
    expect(unknown["premium_excluded_cost_usd"]).to eq(0.5)
  end

  it "excludes a tokens-without-cost row from the rate and a no-cache row from the cache hit rate" do
    flow_event(tokens_in: 400, tokens_out: 100, cost: nil, cache_read_tokens: 50, basis: "unknown")
    flow_event(tokens_in: 600, tokens_out: 200, cost: 1.0, cache_read_tokens: nil)

    unknown = rows.first[:metadata]["unknown_tokens"]
    expect(rows.first[:cost_usd]).to eq(1.0)
    expect(unknown["rate_excluded_tokens"]).to eq(500)
    expect(unknown["cache_excluded_input_tokens"]).to eq(600)
    expect(unknown["cache_excluded_cache_read_tokens"]).to eq(0)
    expect(unknown["premium_excluded_cost_usd"]).to eq(0.0)
    expect(unknown["events"]).to eq(2)
  end

  it "omits unknown_tokens when every token is known" do
    flow_event(cache_read_tokens: 10)

    expect(rows.first[:metadata]).not_to have_key("unknown_tokens")
  end

  it "splits cost by basis, mapping priced to estimated" do
    flow_event(cost: 1.0, basis: "reported")
    flow_event(cost: 2.0, basis: "priced")
    flow_event(cost: 3.0, basis: "credits")
    flow_event(cost: 4.0, basis: "unknown")

    expect(rows.first[:metadata]["cost_by_basis"])
      .to eq("reported" => 1.0, "estimated" => 2.0, "credit_based" => 3.0, "unknown" => 4.0)
  end

  it "marks a row without a person as untracked, never pooled" do
    flow_event(owner: nil)

    expect(rows.first[:user_id]).to be_nil
    expect(rows.first[:metadata]["attribution"]).to eq("untracked")
  end

  it "projects raw agent rows with usage and leaves out raw activity rows without any (FLOW-fix)" do
    raw = { "aixle_flow_ingest_format" => "raw_otlp", "aixle_flow_cost_basis" => "reported" }
    create(:tool_event, organization: organization, user: user, tool_name: "claude_code", event_type: "api_request",
                        model: "claude-sonnet-4-6", tokens_in: 100, tokens_out: 50, cost_usd: 0.4,
                        cache_read_tokens: 0, cache_write_tokens: 0, ingest_channel: "partner", metadata: raw,
                        occurred_at: today.to_time(:utc) + 12.hours)
    %w[user_prompt tool_use].each do |type|
      create(:tool_event, organization: organization, user: user, tool_name: "claude_code", event_type: type,
                          model: nil, tokens_in: nil, tokens_out: nil, tokens_total: nil, cost_usd: nil,
                          cache_read_tokens: nil, cache_write_tokens: nil, ingest_channel: "partner", metadata: raw,
                          occurred_at: today.to_time(:utc) + 12.hours)
    end

    expect(rows.size).to eq(1)
    expect(rows.first).to include(model: "claude-sonnet-4-6", tokens_in: 100, cost_usd: 0.4)
    expect(rows.first[:metadata]).not_to have_key("unknown_tokens")
  end
end
