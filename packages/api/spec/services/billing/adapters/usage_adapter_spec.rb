# frozen_string_literal: true

require "rails_helper"

RSpec.describe Billing::Adapters::UsageAdapter do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:today) { Date.current }

  before { create(:organization_membership, user: user, organization: organization) }

  def usage_event(tool_name:, model:, day: today, tokens_in: 1000, tokens_out: 500, cost: 1.5,
                  cache_read_tokens: 0, cache_write_tokens: 0, metadata: {}, project: nil)
    create(:tool_event,
           organization: organization, user: user, project: project, tool_name: tool_name, event_type: "completion",
           model: model, tokens_in: tokens_in, tokens_out: tokens_out, cost_usd: cost,
           cache_read_tokens: cache_read_tokens, cache_write_tokens: cache_write_tokens,
           metadata: metadata, occurred_at: day.to_time(:utc) + 12.hours)
  end

  subject(:rows) { described_class.new(organization: organization, start_date: today - 7, end_date: today).call }

  it "aggregates tool_events into usage line items grouped by provider, model, and day" do
    usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet-20241022", tokens_in: 1000, tokens_out: 200, cost: 2.0)
    usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet-20241022", tokens_in: 500, tokens_out: 100, cost: 1.0)

    expect(rows.size).to eq(1)
    row = rows.first
    expect(row[:provider]).to eq("anthropic")
    expect(row[:billing_model]).to eq("usage")
    expect(row[:period_grain]).to eq("day")
    expect(row[:model]).to eq("claude-3-5-sonnet")
    expect(row[:tokens_in]).to eq(1500)
    expect(row[:tokens_out]).to eq(300)
    expect(row[:cost_usd]).to eq(3.0)
    expect(row[:user_id]).to eq(user.id)
  end

  it "projects Kiro credit-priced events as derived usage rows, never billed" do
    usage_event(tool_name: "kiro", model: "auto", tokens_in: nil, tokens_out: nil, cost: 0.0016)
    usage_event(tool_name: "kiro", model: "auto", tokens_in: nil, tokens_out: nil, cost: 0.03)

    expect(rows.size).to eq(1)
    expect(rows.first).to include(provider: "kiro", billing_model: "usage", cost_source: "derived")
    expect(rows.first[:cost_usd]).to be_within(1e-9).of(0.0316)
    expect(described_class::BILLED_PROVIDERS).not_to include("kiro")
  end

  it "ignores partner rows even when their tool_name maps to a provider (Kiro Flow rows are aixle_flow only)" do
    usage_event(tool_name: "kiro", model: "auto", tokens_in: nil, tokens_out: nil, cost: 0.5)
    partner = usage_event(tool_name: "kiro", model: "auto", tokens_in: nil, tokens_out: nil, cost: 7.0)
    partner.update_columns(ingest_channel: "partner")

    expect(rows.size).to eq(1)
    expect(rows.first[:cost_usd]).to eq(0.5)
  end

  it "attributes usage to the individual user and separates distinct users" do
    other = create(:user)
    create(:organization_membership, user: other, organization: organization)
    usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet", cost: 2.0)
    create(:tool_event,
           organization: organization, user: other, tool_name: "anthropic_api", event_type: "completion",
           model: "claude-3-5-sonnet", tokens_in: 100, tokens_out: 50, cost_usd: 4.0,
           occurred_at: today.to_time(:utc) + 12.hours)

    by_user = rows.group_by { |r| r[:user_id] }
    expect(by_user.keys).to contain_exactly(user.id, other.id)
    expect(by_user[user.id].sum { |r| r[:cost_usd] }).to eq(2.0)
    expect(by_user[other.id].sum { |r| r[:cost_usd] }).to eq(4.0)
  end

  it "carries project_id from tool_events and separates distinct projects (nil kept as-is)" do
    project_a = create(:project, organization: organization)
    project_b = create(:project, organization: organization)
    usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet", cost: 2.0, project: project_a)
    usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet", cost: 3.0, project: project_b)
    usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet", cost: 4.0, project: nil)

    by_project = rows.group_by { |r| r[:project_id] }
    expect(by_project.keys).to contain_exactly(project_a.id, project_b.id, nil)
    expect(by_project[project_a.id].sum { |r| r[:cost_usd] }).to eq(2.0)
    expect(by_project[project_b.id].sum { |r| r[:cost_usd] }).to eq(3.0)
    expect(by_project[nil].sum { |r| r[:cost_usd] }).to eq(4.0)
  end

  it "collapses distinct raw models that share a canonical key on the same provider+day" do
    # Two date-suffixed variants of the same model reported on the same day must sum
    # into one line item, not two rows that collide on the idempotency key.
    usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet-20241022", tokens_in: 1000, tokens_out: 200, cost: 2.0)
    usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet-20250101", tokens_in: 500, tokens_out: 100, cost: 1.5)

    expect(rows.size).to eq(1)
    row = rows.first
    expect(row[:model]).to eq("claude-3-5-sonnet")
    expect(row[:tokens_in]).to eq(1500)
    expect(row[:tokens_out]).to eq(300)
    expect(row[:cost_usd]).to eq(3.5)
  end

  it "stamps derived provenance for token-only providers" do
    usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet")

    row = rows.first
    expect(row[:cost_source]).to eq("derived")
    expect(row[:estimated_cost_usd]).to eq(row[:cost_usd])
  end

  it "stamps billed provenance for providers that report real cost" do
    usage_event(tool_name: "openrouter_api", model: "gpt-4o")

    expect(rows.first[:cost_source]).to eq("billed")
  end

  it "separates rows per provider and per day" do
    usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet", day: today)
    usage_event(tool_name: "openai_api", model: "gpt-4o", day: today)
    usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet", day: today - 1)

    expect(rows.size).to eq(3)
  end

  it "ignores non-billing tool events" do
    usage_event(tool_name: "claude_code", model: "claude-3-5-sonnet")

    expect(rows).to be_empty
  end

  it "carries cache tokens from tool_events onto the usage line item, summed per canonical model" do
    usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet-20241022",
                cache_read_tokens: 4000, cache_write_tokens: 500)
    usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet-20250101",
                cache_read_tokens: 1000, cache_write_tokens: 200)

    expect(rows.size).to eq(1)
    row = rows.first
    expect(row[:model]).to eq("claude-3-5-sonnet")
    expect(row[:cache_read_tokens]).to eq(5000)
    expect(row[:cache_write_tokens]).to eq(700)
  end

  it "defaults cache tokens to zero when the event has none" do
    usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet")

    expect(rows.first[:cache_read_tokens]).to eq(0)
    expect(rows.first[:cache_write_tokens]).to eq(0)
  end

  describe "token_breakdown (AIX-719)" do
    it "maps carried token columns onto the five typed token_type values" do
      usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet-20241022",
                  tokens_in: 1200, tokens_out: 450,
                  cache_read_tokens: 8000, cache_write_tokens: 300)

      breakdown = rows.first[:token_breakdown]
      expect(breakdown).to eq(
        "input_uncached" => 1200,
        "output" => 450,
        "cache_read" => 8000,
        "cache_write_5m" => 300,
        "cache_write_1h" => 0,
        "other" => 0
      )
    end

    it "re-aggregates the breakdown per canonical model across raw variants" do
      usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet-20241022",
                  tokens_in: 1000, tokens_out: 200,
                  cache_read_tokens: 4000, cache_write_tokens: 500)
      usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet-20250101",
                  tokens_in: 500, tokens_out: 100,
                  cache_read_tokens: 1000, cache_write_tokens: 200)

      expect(rows.size).to eq(1)
      breakdown = rows.first[:token_breakdown]
      expect(breakdown["input_uncached"]).to eq(1500)
      expect(breakdown["output"]).to eq(300)
      expect(breakdown["cache_read"]).to eq(5000)
      expect(breakdown["cache_write_5m"]).to eq(700)
    end

    it "flags cache_split approximate when cache-write is present (5m/1h collapsed upstream)" do
      usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet",
                  cache_write_tokens: 300)

      expect(rows.first[:metadata]["cache_split"]).to eq("approximate")
      expect(rows.first[:token_breakdown]["cache_write_1h"]).to eq(0)
    end

    it "does not flag approximate when there is no cache-write" do
      usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet",
                  cache_read_tokens: 4000)

      expect(rows.first[:metadata]).not_to have_key("cache_split")
    end

    it "reconciles token_type sums to the carried token columns" do
      usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet",
                  tokens_in: 900, tokens_out: 400,
                  cache_read_tokens: 2500, cache_write_tokens: 150)

      row = rows.first
      breakdown = row[:token_breakdown]
      expect(breakdown["input_uncached"]).to eq(row[:tokens_in])
      expect(breakdown["output"]).to eq(row[:tokens_out])
      expect(breakdown["cache_read"]).to eq(row[:cache_read_tokens])
      expect(breakdown["cache_write_5m"] + breakdown["cache_write_1h"]).to eq(row[:cache_write_tokens])
    end
  end

  describe "unattributed attribution hint (AIX-719)" do
    def unattributed_event(metadata: {}, cost: 3.0)
      create(:tool_event,
             organization: organization, user: nil, tool_name: "anthropic_api", event_type: "completion",
             model: "claude-3-5-sonnet", tokens_in: 100, tokens_out: 50, cost_usd: cost,
             metadata: metadata, occurred_at: today.to_time(:utc) + 12.hours)
    end

    it "stamps __Pooled__ (pooled) when a null-user row has no actor hint at all" do
      unattributed_event(metadata: {})

      row = rows.find { |r| r[:user_id].nil? }
      expect(row[:metadata]["attribution"]).to eq("pooled")
    end

    it "stamps __Untracked__ (untracked) when a null-user row had an unresolved actor hint" do
      unattributed_event(metadata: { "external_user_id" => "u_999" })

      row = rows.find { |r| r[:user_id].nil? }
      expect(row[:metadata]["attribution"]).to eq("untracked")
    end

    it "treats any of the correlation-ladder hints as an untracked signal" do
      unattributed_event(metadata: { "git_author_email" => "ghost@example.com" })

      expect(rows.find { |r| r[:user_id].nil? }[:metadata]["attribution"]).to eq("untracked")
    end

    it "treats a Bedrock identity_arn as an untracked actor hint (AIX-719)" do
      unattributed_event(metadata: { "identity_arn" => "arn:aws:sts::123456789012:assumed-role/x/jane.doe" })

      expect(rows.find { |r| r[:user_id].nil? }[:metadata]["attribution"]).to eq("untracked")
    end

    it "does not stamp attribution on an attributed (real user) row" do
      usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet")

      expect(rows.find { |r| r[:user_id] == user.id }[:metadata]).not_to have_key("attribution")
    end
  end

  it "excludes events outside the window" do
    usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet", day: today - 30)

    expect(rows).to be_empty
  end

  it "does not query tool_names absent from the Postgres enum (drift-safe)" do
    # If TOOL_NAMES (the Ruby constant) lists a value the DB enum lacks, passing it in
    # the IN clause makes Postgres reject the whole query and the projector silently
    # writes nothing. The adapter must filter against the live enum, not the constant.
    stub_const("Billing::Adapters::UsageAdapter::PROVIDER_BY_TOOL_NAME",
               { "anthropic_api" => "anthropic", "not_a_real_enum_value" => "ghost" })
    usage_event(tool_name: "anthropic_api", model: "claude-3-5-sonnet")

    expect { rows }.not_to raise_error
    expect(rows.size).to eq(1)
    expect(rows.first[:provider]).to eq("anthropic")
  end

  describe "token provider mapping" do
    it "keeps the billing mapping to its seven keys" do
      expect(described_class::PROVIDER_BY_TOOL_NAME.keys).to contain_exactly(
        "anthropic_api", "openai_api", "openrouter_api", "gemini_api", "github_copilot", "bedrock_api", "kiro"
      )
    end

    it "includes every billing key unchanged in the token mapping" do
      expect(described_class::TOKEN_PROVIDER_BY_TOOL_NAME).to include(described_class::PROVIDER_BY_TOOL_NAME)
    end

    it "keeps mapped and non-AI tool names disjoint and known to ToolEvent" do
      mapped = described_class::TOKEN_PROVIDER_BY_TOOL_NAME.keys

      expect(mapped & described_class::NON_AI_TOOL_NAMES).to be_empty
      expect(mapped - ToolEvent::TOOL_NAMES).to be_empty
      expect(described_class::NON_AI_TOOL_NAMES - ToolEvent::TOOL_NAMES).to be_empty
    end

    it "resolves every AI ToolEvent tool to a provider key, unmapped ones to other" do
      ai_tools = ToolEvent::TOOL_NAMES - described_class::NON_AI_TOOL_NAMES
      providers = ai_tools.map { |name| described_class::TOKEN_PROVIDER_BY_TOOL_NAME.fetch(name, "other") }

      expect(providers).to all(be_present)
      expect(described_class::TOKEN_PROVIDER_BY_TOOL_NAME.fetch("custom", "other")).to eq("other")
    end

    it "emits no billing line items for usage-only coding tools" do
      usage_event(tool_name: "claude_code", model: "claude-3-5-sonnet-20241022")
      usage_event(tool_name: "cursor", model: "claude-3-5-sonnet-20241022")

      expect(rows).to be_empty
    end
  end
end
