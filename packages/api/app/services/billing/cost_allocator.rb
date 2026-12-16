# frozen_string_literal: true

module Billing
  # Splits an org/workspace-level cost pool down to individuals by their share of the SAME
  # token_type (PDF allocation rule §03/§05, mirroring the ce_rates algorithm):
  #
  #   person_cost = Σ_tt  P(period, model, tt) × user_tok(person, tt) / total_tok(tt)
  #
  # RESCALES an existing pool — never invents a parallel dollar. Cache is allocated by its OWN
  # token_type share (allocating cache-heavy users by raw totals overpays ~8-10×). Conservation
  # is exact: Σ(allocated) == pool to the cent; rounding drift is absorbed into the largest
  # recipient. A token_type with zero tokens is unallocatable and returns {} (caller keeps it
  # in __Unattributed__).
  class CostAllocator
    ROUND = 6

    Pool = Data.define(:cost_usd, :tokens_by_actor) do
      def total_tokens = tokens_by_actor.values.sum(&:to_i)
    end

    # Allocate a single pool across actors by their token share.
    # @param cost_usd [Numeric] the dollar pool to split.
    # @param tokens_by_actor [Hash{Object=>Integer}] actor => tokens of the SAME token_type.
    # @return [Hash{Object=>Float}] actor => allocated cost; {} when total tokens is zero.
    def self.allocate(cost_usd:, tokens_by_actor:)
      new.allocate_pool(Pool.new(cost_usd: cost_usd.to_f, tokens_by_actor: tokens_by_actor))
    end

    # Allocate many pools (one per model×token_type) and sum per actor. Each pool is
    # split independently by its own token_type share, so cache and fresh input never
    # cross-subsidize. Returns actor => summed allocated cost across all pools.
    # @param pools [Array<Pool>]
    def self.allocate_all(pools)
      allocator = new
      pools.each_with_object(Hash.new(0.0)) do |pool, acc|
        allocator.allocate_pool(pool).each { |actor, cost| acc[actor] += cost }
      end.transform_values { |v| v.round(ROUND) }
    end

    def allocate_pool(pool)
      total = pool.total_tokens
      return {} if total.zero? || pool.cost_usd.zero?

      allocated = pool.tokens_by_actor.each_with_object({}) do |(actor, tokens), acc|
        next if tokens.to_i.zero?

        acc[actor] = (pool.cost_usd * tokens.to_i / total.to_f).round(ROUND)
      end
      return {} if allocated.empty?

      absorb_drift(allocated, pool.cost_usd)
    end

    private

    # Push the sum onto the pool exactly by folding rounding residue into the largest recipient.
    def absorb_drift(allocated, pool_cost)
      drift = (pool_cost - allocated.values.sum).round(ROUND)
      return allocated if drift.zero?

      largest_actor = allocated.max_by { |_actor, cost| cost }.first
      allocated[largest_actor] = (allocated[largest_actor] + drift).round(ROUND)
      allocated
    end
  end
end
