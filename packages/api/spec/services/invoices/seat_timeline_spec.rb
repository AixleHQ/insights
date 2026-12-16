# frozen_string_literal: true

require "rails_helper"

# Seat timeline reconstruction + self-check (AIX-821 acceptance criterion).
RSpec.describe Invoices::SeatTimeline do
  let(:organization) { create(:organization) }

  def invoice(lines:, received_at:, parse_status: "parsed", source: "inbound", **overrides)
    organization.provider_invoices.create!(
      {
        provider: "anthropic",
        message_id: "<#{SecureRandom.hex}@anthropic>",
        received_at: received_at,
        raw_status: "received",
        source: source,
        trust: "verified",
        parse_status: parse_status,
        parsed_lines: lines
      }.merge(overrides)
    )
  end

  subject(:result) { described_class.call(organization: organization) }

  it "reconstructs a running seat count across subscription and proration invoices" do
    invoice(
      received_at: 30.days.ago,
      lines: [ { "kind" => "subscription", "qty" => 10, "amount" => 250.0 } ]
    )
    # Proration carries absolute levels: charge line = new level (15), credit line = old (10).
    invoice(
      received_at: 20.days.ago,
      lines: [
        { "kind" => "seat_proration", "qty" => 15, "amount" => 100.0 },
        { "kind" => "seat_proration", "qty" => 10, "amount" => -10.0 }
      ]
    )
    # New level 17, old level 15.
    invoice(
      received_at: 10.days.ago,
      lines: [
        { "kind" => "seat_proration", "qty" => 17, "amount" => 40.0 },
        { "kind" => "seat_proration", "qty" => 15, "amount" => -8.0 }
      ]
    )

    expect(result.entries.map(&:seats_after)).to eq([ 10, 15, 17 ])
    expect(result.entries.map(&:delta)).to eq([ 10, 5, 2 ])
    expect(result.final_seats).to eq(17)
    expect(result).to be_self_checks_pass
  end

  it "reconstructs the new seat level from an Anthropic plan-change proration (AIX-821)" do
    # Real forwarded receipt: remaining time on the NEW 9-seat plan (charge) +
    # unused time on the OLD 8-seat plan (credit). Net change +1, new level 9 —
    # not a running +1 that would read as 1 seat.
    invoice(
      received_at: 1.day.ago,
      lines: [
        { "kind" => "seat_proration", "qty" => 9, "amount" => 2893.51 },
        { "kind" => "seat_proration", "qty" => 8, "amount" => -2793.73 }
      ]
    )

    entry = result.entries.sole
    expect(entry.seats_after).to eq(9)
    expect(entry.delta).to eq(1)
    expect(result.final_seats).to eq(9)
    expect(result).to be_self_checks_pass
  end

  it "treats a subscription as an authoritative reset of the seat level" do
    invoice(received_at: 20.days.ago, lines: [ { "kind" => "subscription", "qty" => 10, "amount" => 250.0 } ])
    invoice(received_at: 5.days.ago, lines: [ { "kind" => "subscription", "qty" => 7, "amount" => 175.0 } ])

    expect(result.entries.map(&:seats_after)).to eq([ 10, 7 ])
    expect(result.final_seats).to eq(7)
    expect(result).to be_self_checks_pass
  end

  it "flags an inconsistency when history has a gap (proration drives seats negative)" do
    # No subscription anchor forwarded; a removal proration alone would go negative.
    invoice(
      received_at: 5.days.ago,
      lines: [ { "kind" => "seat_proration", "qty" => 3, "amount" => -60.0 } ]
    )

    expect(result.final_seats).to eq(-3)
    expect(result).not_to be_self_checks_pass
    expect(result.entries.last.consistent).to be(false)
  end

  it "ignores non-seat invoices (extra_usage, prepaid) and self-tests" do
    invoice(received_at: 20.days.ago, lines: [ { "kind" => "subscription", "qty" => 8, "amount" => 200.0 } ])
    invoice(received_at: 15.days.ago, lines: [ { "kind" => "extra_usage", "qty" => 1, "amount" => 950.0 } ])
    invoice(received_at: 12.days.ago, lines: [ { "kind" => "prepaid_credits", "qty" => 1, "amount" => 100.0 } ])
    invoice(received_at: 10.days.ago, source: "self_test",
            lines: [ { "kind" => "subscription", "qty" => 99, "amount" => 1.0 } ])

    expect(result.entries.size).to eq(1)
    expect(result.final_seats).to eq(8)
  end

  it "excludes needs_review invoices from the timeline" do
    invoice(received_at: 10.days.ago, parse_status: "needs_review",
            lines: [ { "kind" => "subscription", "qty" => 50, "amount" => 1.0 } ])

    expect(result.entries).to be_empty
    expect(result.final_seats).to eq(0)
  end

  describe "per-tier reconstruction (Premium / Standard)" do
    it "tracks tiers independently and sums them into the total" do
      # Subscription anchor carries both tiers.
      invoice(
        received_at: 30.days.ago,
        lines: [
          { "kind" => "subscription", "qty" => 8, "amount" => 1000.0, "tier" => "premium" },
          { "kind" => "subscription", "qty" => 15, "amount" => 375.0, "tier" => "standard" }
        ]
      )
      # A later proration touches ONLY Standard (17 new / 16 old) — Premium must persist.
      invoice(
        received_at: 10.days.ago,
        lines: [
          { "kind" => "seat_proration", "qty" => 17, "amount" => 2355.28, "tier" => "standard" },
          { "kind" => "seat_proration", "qty" => 16, "amount" => -2335.15, "tier" => "standard" }
        ]
      )

      anchor, change = result.entries
      expect(anchor.seats_after).to eq(23)
      expect(anchor.seats_after_by_tier).to eq("premium" => 8, "standard" => 15)

      # Premium unchanged (8), Standard 15 → 17, total 25.
      expect(change.seats_after_by_tier).to eq("premium" => 8, "standard" => 17)
      expect(change.seats_after).to eq(25)
      expect(result.final_seats).to eq(25)
      expect(result).to be_self_checks_pass
    end

    it "keeps other tiers intact when a subscription lists only one tier" do
      invoice(
        received_at: 20.days.ago,
        lines: [
          { "kind" => "subscription", "qty" => 10, "amount" => 1250.0, "tier" => "premium" },
          { "kind" => "subscription", "qty" => 40, "amount" => 1000.0, "tier" => "standard" }
        ]
      )
      # Standard-only subscription update: Premium must NOT reset to 0.
      invoice(
        received_at: 5.days.ago,
        lines: [ { "kind" => "subscription", "qty" => 50, "amount" => 1250.0, "tier" => "standard" } ]
      )

      expect(result.entries.last.seats_after_by_tier).to eq("premium" => 10, "standard" => 50)
      expect(result.final_seats).to eq(60)
      expect(result).to be_self_checks_pass
    end

    it "reports only Standard when a Premium invoice has never arrived" do
      # Org has only ever forwarded Standard-tier billing. Premium must not be
      # invented — the breakdown shows Standard alone, never premium => 0.
      invoice(
        received_at: 20.days.ago,
        lines: [ { "kind" => "subscription", "qty" => 40, "amount" => 1000.0, "tier" => "standard" } ]
      )
      invoice(
        received_at: 5.days.ago,
        lines: [
          { "kind" => "seat_proration", "qty" => 42, "amount" => 50.0, "tier" => "standard" },
          { "kind" => "seat_proration", "qty" => 40, "amount" => -47.0, "tier" => "standard" }
        ]
      )

      expect(result.final_seats).to eq(42)
      expect(result.final_seats_by_tier).to eq("standard" => 42)
      expect(result.final_seats_by_tier).not_to have_key("premium")
      expect(result.entries.last.seats_after_by_tier).to eq("standard" => 42)
      expect(result).to be_self_checks_pass
    end
  end
end
