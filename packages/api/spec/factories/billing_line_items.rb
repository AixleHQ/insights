FactoryBot.define do
  factory :billing_line_item do
    organization
    provider { "anthropic" }
    billing_model { "usage" }
    period_grain { "day" }
    period_start { Date.current }
    period_end { Date.current }
    cost_usd { 12.345678 }
    cost_source { "derived" }
    metadata { {} }

    # provider × model × day, read from tool_events. Derived cost is the norm for
    # token-only providers (Anthropic, Gemini); billed for OpenAI/OpenRouter.
    trait :usage do
      billing_model { "usage" }
      period_grain { "day" }
      provider { "anthropic" }
      model { "claude-sonnet-4-6" }
      cost_source { "derived" }
      tokens_in { 12_000 }
      tokens_out { 3_400 }
      estimated_cost_usd { 12.345678 }
      # Typed token_type breakdown mirrors what UsageAdapter writes (AIX-719):
      # input_uncached = tokens_in, output = tokens_out, cache_* from the cache columns.
      token_breakdown do
        {
          "input_uncached" => tokens_in.to_i,
          "output" => tokens_out.to_i,
          "cache_read" => cache_read_tokens.to_i,
          "cache_write_5m" => cache_write_tokens.to_i,
          "cache_write_1h" => 0,
          "other" => 0
        }
      end
    end

    # Usage row carrying cache-token counts (from tool_events.metadata via UsageAdapter).
    trait :with_cache_tokens do
      cache_read_tokens { 8_000 }
      cache_write_tokens { 1_000 }
      token_breakdown do
        {
          "input_uncached" => tokens_in.to_i,
          "output" => tokens_out.to_i,
          "cache_read" => cache_read_tokens.to_i,
          "cache_write_5m" => cache_write_tokens.to_i,
          "cache_write_1h" => 0,
          "other" => 0
        }
      end
    end

    # one row per billing cycle, materialized from connector.config. Cursor bills in
    # cents (native_unit), Copilot in premium requests -- native_amount keeps the original.
    trait :seat do
      billing_model { "seat" }
      period_grain { "cycle" }
      provider { "cursor" }
      cost_source { "billed" }
      cost_usd { 240.00 }
      native_amount { 24_000 }
      native_unit { "cents" }
      quantity { 12 }
    end

    # subproduct × day from AWS Cost Explorer. Billed is authoritative; the derived
    # tool_events estimate rides along as estimated/variance for reconciliation.
    trait :cloud_cost do
      billing_model { "cloud_cost" }
      period_grain { "day" }
      provider { "bedrock" }
      subproduct { "claude-sonnet-4-6" }
      cost_source { "billed" }
      cost_usd { 100.00 }
      estimated_cost_usd { 92.50 }
      variance_usd { 7.50 }
      variance_pct { 8.108108 }
    end

    # Committed prepaid pool consumed over a cycle (AIX-719). Fixed-ish like seat.
    trait :pool do
      billing_model { "pool" }
      period_grain { "cycle" }
      provider { "cursor" }
      cost_source { "billed" }
      cost_usd { 75.00 }
      native_amount { 7_500 }
      native_unit { "cents" }
    end

    # On-demand overage above the committed pool, billed post-fact (AIX-719). Variable.
    trait :overage do
      billing_model { "overage" }
      period_grain { "cycle" }
      provider { "cursor" }
      cost_source { "billed" }
      cost_usd { 25.00 }
      native_amount { 2_500 }
      native_unit { "cents" }
    end
  end
end
