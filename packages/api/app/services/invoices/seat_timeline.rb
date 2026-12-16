# frozen_string_literal: true

module Invoices
  # Reconstructs an organization's seat count over time from its parsed provider
  # invoices (AIX-821 / AC "seat timeline reconstructs and self-checks").
  #
  # Two seat-affecting line kinds feed the timeline:
  #   * subscription   — an absolute seat level for the period (Qty = seats billed).
  #   * seat_proration — a mid-cycle change; the charge line carries the new level and
  #                      the credit line the old level (Anthropic bills the remaining
  #                      time on the NEW count and credits the unused time on the OLD).
  #
  # Seats are tracked PER TIER (premium / standard / untiered). Anthropic Team plans
  # bill Premium and Standard seats separately, and a mid-cycle change often arrives as
  # a proration for a SINGLE tier — so a single scalar counter would corrupt the other
  # tier. Each invoice updates only the tiers it mentions; tiers it omits keep their
  # prior level (never reset to 0 unless a change explicitly removes them). The public
  # seats_before/after/delta remain the tier-summed totals for backward compatibility;
  # seats_*_by_tier exposes the per-tier breakdown.
  #
  # The self-check verifies the walk is internally consistent — a one-sided proration
  # applied to a running count that drives any tier negative flags the entry
  # (consistent: false) so a gap in the forwarded-email history surfaces instead of
  # silently corrupting cost.
  class SeatTimeline
    Entry = Data.define(
      :invoice_id, :received_at, :kind,
      :seats_before, :delta, :seats_after,
      :seats_before_by_tier, :seats_after_by_tier, :consistent
    )

    Result = Data.define(:entries, :final_seats, :final_seats_by_tier, :consistent) do
      def self_checks_pass? = consistent
    end

    SEAT_KINDS = %w[subscription seat_proration].freeze
    UNTIERED = "untiered"

    def self.call(...)
      new(...).call
    end

    def initialize(organization:)
      @organization = organization
    end

    def call
      running = Hash.new(0)
      all_consistent = true

      entries = seat_invoices.map do |invoice|
        kind = seat_kind(invoice)
        before = running.dup
        after = apply(kind, invoice, running)
        entry_delta = delta_for(kind, invoice, before, after)
        consistent = consistent?(kind, after)
        all_consistent &&= consistent
        running = after

        Entry.new(
          invoice_id: invoice.id,
          received_at: invoice.received_at,
          kind: kind,
          seats_before: total(before),
          delta: entry_delta,
          seats_after: total(after),
          seats_before_by_tier: present_tiers(before),
          seats_after_by_tier: present_tiers(after),
          consistent: consistent
        )
      end

      Result.new(
        entries: entries,
        final_seats: total(running),
        final_seats_by_tier: present_tiers(running),
        consistent: all_consistent
      )
    end

    private

    attr_reader :organization

    # Parsed, inbound (not self-test) invoices carrying at least one seat-affecting
    # line, oldest first — the timeline is a forward walk.
    def seat_invoices
      organization.provider_invoices
                  .inbound
                  .parsed
                  .order(:received_at)
                  .select { |invoice| seat_kind(invoice).present? }
    end

    def seat_kind(invoice)
      kinds = Array(invoice.parsed_lines).map { |line| line["kind"] }
      SEAT_KINDS.find { |k| kinds.include?(k) }
    end

    # Returns the new per-tier state (a fresh Hash). Only tiers mentioned on this invoice
    # are updated; omitted tiers keep their prior level.
    def apply(kind, invoice, running)
      state = running.dup
      case kind
      when "subscription"
        subscription_levels(invoice).each { |tier, seats| state[tier] = seats }
      when "seat_proration"
        proration_levels(invoice, running).each { |tier, level| state[tier] = level }
      end
      state
    end

    # Absolute seat level per tier from a subscription's lines (summed within a tier in
    # case a tier appears on multiple lines).
    def subscription_levels(invoice)
      Array(invoice.parsed_lines)
        .select { |line| line["kind"] == "subscription" }
        .each_with_object(Hash.new(0)) do |line, acc|
          acc[tier_of(line)] += line["qty"].to_i
        end
    end

    # New absolute level per tier from a proration. The charge (positive) line carries
    # the new count; the credit (negative) line the old count. Grouped by tier so a
    # single-tier proration only moves that tier. When only the credit side is present
    # (rare), fall back to a relative delta off the running count for that tier.
    def proration_levels(invoice, running)
      by_tier = Array(invoice.parsed_lines)
        .select { |line| line["kind"] == "seat_proration" }
        .group_by { |line| tier_of(line) }

      by_tier.transform_values do |lines|
        charge_qty = lines.select { |l| l["amount"].to_f.positive? }.map { |l| l["qty"].to_i }.max
        credit_qty = lines.select { |l| l["amount"].to_f.negative? }.map { |l| l["qty"].to_i }.max
        tier = tier_of(lines.first)

        if charge_qty
          charge_qty
        else
          running[tier] - (credit_qty || 0)
        end
      end
    end

    def tier_of(line)
      line["tier"].presence || UNTIERED
    end

    # Delta semantics: a subscription is an absolute reset, so its delta is simply the
    # change in the tier-summed total. A proration carries its own new/old levels per
    # tier — its delta is Σ(new − old) across the tiers it touches, independent of the
    # running count (so a plan-change 29←28 reads as +1 even with no prior anchor).
    def delta_for(kind, invoice, before, after)
      return total(after) - total(before) unless kind == "seat_proration"

      Array(invoice.parsed_lines)
        .select { |line| line["kind"] == "seat_proration" }
        .group_by { |line| tier_of(line) }
        .sum do |tier, lines|
          charge_qty = lines.select { |l| l["amount"].to_f.positive? }.map { |l| l["qty"].to_i }.max
          credit_qty = lines.select { |l| l["amount"].to_f.negative? }.map { |l| l["qty"].to_i }.max
          new_level = charge_qty || after[tier]
          old_level = credit_qty || before[tier]
          new_level - old_level
        end
    end

    def total(state)
      state.values.sum
    end

    # Drops zero/empty tiers so the serialized breakdown stays clean.
    def present_tiers(state)
      state.reject { |_tier, seats| seats.zero? }
    end

    # Self-check: no tier may go negative. A subscription is authoritative; a two-sided
    # proration carries its own levels; a one-sided proration applies a relative delta
    # whose negative result means the forwarded-email history has a gap.
    def consistent?(_kind, after)
      after.values.all? { |seats| seats >= 0 }
    end
  end
end
