# frozen_string_literal: true

require "rails_helper"

RSpec.describe Billing::CostAllocator do
  describe ".allocate (single pool)" do
    it "gives the whole pool to a single actor" do
      result = described_class.allocate(cost_usd: 10.0, tokens_by_actor: { "a" => 1_000 })

      expect(result).to eq("a" => 10.0)
    end

    it "splits proportionally by token share" do
      result = described_class.allocate(cost_usd: 100.0, tokens_by_actor: { "a" => 750, "b" => 250 })

      expect(result["a"]).to eq(75.0)
      expect(result["b"]).to eq(25.0)
    end

    it "conserves the pool to the cent even with rounding drift" do
      # 10.0 / 3 = 3.333333 each -> sum 9.999999; drift folds into the largest recipient.
      result = described_class.allocate(cost_usd: 10.0, tokens_by_actor: { "a" => 1, "b" => 1, "c" => 1 })

      expect(result.values.sum.round(6)).to eq(10.0)
      expect(result.values).to all(be_within(0.000002).of(3.333333))
    end

    it "returns {} when the token total is zero (unallocatable pool)" do
      expect(described_class.allocate(cost_usd: 10.0, tokens_by_actor: { "a" => 0, "b" => 0 })).to eq({})
    end

    it "returns {} when the pool is zero" do
      expect(described_class.allocate(cost_usd: 0.0, tokens_by_actor: { "a" => 100 })).to eq({})
    end

    it "skips zero-token actors but still conserves" do
      result = described_class.allocate(cost_usd: 50.0, tokens_by_actor: { "a" => 100, "b" => 0 })

      expect(result).to eq("a" => 50.0)
    end
  end

  describe ".allocate_all (many pools, cache by its OWN share)" do
    # Two token_type pools for one model×day: fresh input priced high, cache_read priced
    # low. A cache-heavy actor must be charged the cache pool by CACHE share, not by raw
    # total-token share — otherwise cache-heavy users overpay ~8-10x.
    let(:pools) do
      [
        # input pool: $90, split by input tokens
        Billing::CostAllocator::Pool.new(cost_usd: 90.0, tokens_by_actor: { "heavy" => 100, "light" => 900 }),
        # cache_read pool: $10, split by cache tokens (heavy reads a lot of cache)
        Billing::CostAllocator::Pool.new(cost_usd: 10.0, tokens_by_actor: { "heavy" => 9_000, "light" => 1_000 })
      ]
    end

    it "allocates each pool by its own token_type share and sums per actor" do
      result = described_class.allocate_all(pools)

      # input: heavy 100/1000 -> $9;  light 900/1000 -> $81
      # cache: heavy 9000/10000 -> $9; light 1000/10000 -> $1
      expect(result["heavy"]).to eq(18.0)
      expect(result["light"]).to eq(82.0)
    end

    it "conserves the sum of all pools" do
      result = described_class.allocate_all(pools)

      expect(result.values.sum.round(6)).to eq(100.0)
    end

    it "does not let a cache-heavy actor's cache tokens distort the input pool" do
      # If input were (wrongly) allocated by TOTAL tokens, heavy (100+9000=9100) would grab
      # most of the $90 input pool. By-own-share keeps heavy's input charge at $9.
      input_only = described_class.allocate_all([ pools.first ])

      expect(input_only["heavy"]).to eq(9.0)
    end

    it "ignores unallocatable pools (zero tokens) without breaking conservation of the rest" do
      pools_with_dead = pools + [ Billing::CostAllocator::Pool.new(cost_usd: 5.0, tokens_by_actor: {}) ]
      result = described_class.allocate_all(pools_with_dead)

      # the $5 dead pool is dropped (caller keeps it unattributed); the rest still sums to 100
      expect(result.values.sum.round(6)).to eq(100.0)
    end
  end
end
