# frozen_string_literal: true

require "rails_helper"

RSpec.describe Billing::Adapters::SeatAdapter do
  let(:organization) { create(:organization) }
  let(:today) { Date.current }

  subject(:rows) { described_class.new(organization: organization, start_date: today - 31, end_date: today).call }

  def cost_by_model(items)
    items.group_by { |r| r[:billing_model] }.transform_values { |group| group.sum { |r| r[:cost_usd] } }
  end

  it "materializes a Cursor seat row from the config blob, converting cents to USD" do
    create(:organization_connector, :cursor, organization: organization,
           config: { "overall_spend_cents" => 4500, "seat_count" => 5,
                     "billing_cycle_start" => "2026-06-01T00:00:00Z" })

    expect(rows.size).to eq(1)
    row = rows.first
    expect(row[:provider]).to eq("cursor")
    expect(row[:billing_model]).to eq("seat")
    expect(row[:period_grain]).to eq("cycle")
    expect(row[:cost_source]).to eq("billed")
    expect(row[:cost_usd]).to eq(45.0)
    expect(row[:native_amount]).to eq(4500)
    expect(row[:native_unit]).to eq("cents")
    expect(row[:quantity]).to eq(5)
    expect(row[:period_start]).to eq(Date.new(2026, 6, 1))
    expect(row[:period_end]).to eq(Date.new(2026, 6, 30))
  end

  it "keeps the cycle row at the full invoice and carries prorated daily cost in metadata" do
    create(:organization_connector, :cursor, organization: organization,
           config: { "overall_spend_cents" => 30_000, "seat_count" => 5,
                     "billing_cycle_start" => "2026-06-01T00:00:00Z" })

    row = rows.first
    # Stored cycle grain stays authoritative: the full invoice, never prorated away.
    expect(row[:cost_usd]).to eq(300.0)
    expect(row[:metadata]["days_in_cycle"]).to eq(30)
    expect(row[:metadata]["daily_seat_cost_usd"]).to eq(10.0)
  end

  it "materializes a Copilot seat row from a net amount" do
    create(:organization_connector, :github_copilot, organization: organization,
           config: { "net_amount" => 120.5, "seat_count" => 8 })

    row = rows.first
    expect(row[:provider]).to eq("github_copilot")
    expect(row[:cost_usd]).to eq(120.5)
    expect(row[:native_unit]).to eq("usd")
    expect(row[:quantity]).to eq(8)
  end

  it "skips connectors whose config has no spend figure" do
    create(:organization_connector, :cursor, organization: organization, config: { "seat_count" => 3 })

    expect(rows).to be_empty
  end

  it "ignores non-seat connectors" do
    create(:organization_connector, :anthropic, organization: organization)

    expect(rows).to be_empty
  end

  describe "Anthropic claude.ai subscription seats (AIX-719)" do
    it "materializes a seat row = seat_count x operator price_per_seat_usd" do
      create(:organization_connector, :anthropic, organization: organization,
             config: { "seat_count" => 12, "price_per_seat_usd" => 30.0,
                       "active_users" => 9, "billing_cycle_start" => today.beginning_of_month.iso8601 })

      row = rows.first
      expect(row[:provider]).to eq("anthropic")
      expect(row[:billing_model]).to eq("seat")
      expect(row[:cost_source]).to eq("billed")
      expect(row[:cost_usd]).to eq(360.0)
      expect(row[:native_amount]).to eq(12)
      expect(row[:native_unit]).to eq("seats")
      expect(row[:quantity]).to eq(12)
    end

    it "emits no row when the operator price is absent or zero (never a fabricated dollar)" do
      create(:organization_connector, :anthropic, organization: organization,
             config: { "seat_count" => 12 })
      create(:organization_connector, :anthropic, organization: create(:organization),
             config: { "seat_count" => 12, "price_per_seat_usd" => 0 })

      expect(rows).to be_empty
    end

    it "emits no row when seat_count is zero even with a price set" do
      create(:organization_connector, :anthropic, organization: organization,
             config: { "seat_count" => 0, "price_per_seat_usd" => 30.0 })

      expect(rows).to be_empty
    end

    it "lights up dead-seat waste from the synced active_users signal" do
      # 12 seats, 9 active -> 3 dead; $360 / 12 = $30 per seat -> $90 wasted.
      create(:organization_connector, :anthropic, organization: organization,
             config: { "seat_count" => 12, "price_per_seat_usd" => 30.0, "active_users" => 9 })

      row = rows.first
      expect(row[:metadata]["dead_seats"]).to eq(3)
      expect(row[:metadata]["waste_usd"]).to eq(90.0)
    end
  end

  describe "committed-pool vs on-demand-overage split (AIX-759)" do
    it "splits Cursor spend into pool (included allowance) + overage" do
      create(:organization_connector, :cursor, organization: organization,
             config: { "included_spend_cents" => 7_500, "overage_spend_cents" => 2_500,
                       "seat_count" => 5, "billing_cycle_start" => "2026-06-01T00:00:00Z" })

      totals = cost_by_model(rows)
      expect(totals.keys).to contain_exactly("pool", "overage")
      # pool = included = 7500c = $75; overage = 2500c = $25
      expect(totals["pool"]).to be_within(0.000001).of(75.0)
      expect(totals["overage"]).to be_within(0.000001).of(25.0)
      expect(rows.map { |r| r[:native_unit] }.uniq).to eq([ "cents" ])
      expect(rows).to all(include(cost_source: "billed", provider: "cursor"))
    end

    it "conserves the invoice: pool + overage == included + overage (no dollar moved)" do
      create(:organization_connector, :cursor, organization: organization,
             config: { "included_spend_cents" => 4_000, "overage_spend_cents" => 500,
                       "seat_count" => 5, "billing_cycle_start" => "2026-06-01T00:00:00Z" })

      total = rows.sum { |r| r[:cost_usd] }
      expect(total).to be_within(0.000001).of(45.0) # (4000 + 500) / 100
    end

    it "surfaces included-allowance spend even when overage is zero (AIX-759 regression)" do
      # The live bug: spend sat entirely inside the included allowance, overage was 0, and
      # the old code (keyed off overallSpendCents) dropped it to $0. It must now show as pool.
      create(:organization_connector, :cursor, organization: organization,
             config: { "included_spend_cents" => 32.84921, "overage_spend_cents" => 0,
                       "seat_count" => 2, "billing_cycle_start" => "2026-09-10T02:29:36Z" })

      totals = cost_by_model(rows)
      expect(totals["pool"]).to be_within(0.0001).of(0.3285)
      expect(totals["overage"]).to eq(0.0)
    end

    it "stamps the real subscription cycle window, not the calendar month (AIX-759)" do
      create(:organization_connector, :cursor, organization: organization,
             config: { "included_spend_cents" => 100, "overage_spend_cents" => 0,
                       "seat_count" => 2, "billing_cycle_start" => "2026-09-10T02:29:36Z" })

      pool_rows = rows.select { |r| r[:billing_model] == "pool" }
      # Cycle runs 2026-09-10 .. 2026-10-09 (start + 1 month - 1 day), NOT Sep 1 .. Sep 30.
      expect(pool_rows.map { |r| r[:period_start] }.minmax).to eq([ Date.new(2026, 9, 10), Date.new(2026, 10, 9) ])
      expect(pool_rows.map { |r| r[:metadata]["cycle_end"] }.uniq).to eq([ "2026-10-09" ])
    end

    it "falls back to a single seat row for legacy configs (only overall_spend_cents)" do
      create(:organization_connector, :cursor, organization: organization,
             config: { "overall_spend_cents" => 4_500, "seat_count" => 5,
                       "billing_cycle_start" => "2026-06-01T00:00:00Z" })

      expect(rows.map { |r| r[:billing_model] }).to eq([ "seat" ])
      expect(rows.first[:cost_usd]).to eq(45.0)
    end

    it "keeps Copilot as a single seat row (net_amount vs overage additivity is ambiguous)" do
      create(:organization_connector, :github_copilot, organization: organization,
             config: { "net_amount" => 120.5, "overage_cost_usd" => 30.0, "seat_count" => 8 })

      expect(rows.map { |r| r[:billing_model] }).to eq([ "seat" ])
      expect(rows.first[:cost_usd]).to eq(120.5)
    end
  end

  describe "Cursor daily allocation of the cycle total (AIX-844)" do
    around { |example| travel_to(Date.new(2026, 10, 6)) { example.run } }

    let(:config) do
      { "included_spend_cents" => 6_000, "overage_spend_cents" => 2_000, "seat_count" => 2,
        "billing_cycle_start" => "2026-10-01T00:00:00Z" }
    end

    def cursor_event(day)
      create(:tool_event, organization: organization, tool_name: "cursor", tokens_in: 0, tokens_out: 0,
             cost_usd: 0, occurred_at: day.in_time_zone("UTC").change(hour: 12))
    end

    before { create(:organization_connector, :cursor, organization: organization, config: config) }

    it "emits one day-grain row per elapsed cycle day instead of a single cycle lump" do
      pool = rows.select { |r| r[:billing_model] == "pool" }

      expect(pool.map { |r| r[:period_grain] }.uniq).to eq([ "day" ])
      expect(pool.map { |r| r[:period_start] }).to eq((Date.new(2026, 10, 1)..Date.new(2026, 10, 6)).to_a)
      expect(pool).to all(satisfy { |r| r[:period_end] == r[:period_start] })
    end

    it "does not accrue spend on days after today (the cycle total is cycle-to-date)" do
      expect(rows.map { |r| r[:period_start] }.max).to eq(Date.new(2026, 10, 6))
    end

    it "weights each day by that day's Cursor event count" do
      3.times { cursor_event(Date.new(2026, 10, 2)) }
      cursor_event(Date.new(2026, 10, 5))

      pool = rows.select { |r| r[:billing_model] == "pool" }.index_by { |r| r[:period_start] }

      expect(pool[Date.new(2026, 10, 2)][:cost_usd]).to eq(45.0)
      expect(pool[Date.new(2026, 10, 5)][:cost_usd]).to eq(15.0)
      expect(pool[Date.new(2026, 10, 1)][:cost_usd]).to eq(0.0)
      expect(pool.values.map { |r| r[:metadata]["allocation"] }.uniq).to eq([ "events" ])
    end

    it "splits evenly over the elapsed days when there are no Cursor events" do
      pool = rows.select { |r| r[:billing_model] == "pool" }

      expect(pool.map { |r| r[:cost_usd] }).to all(eq(10.0))
      expect(pool.map { |r| r[:metadata]["allocation"] }.uniq).to eq([ "even" ])
    end

    it "conserves the cycle total per billing model and keeps the pool/overage ratio per day" do
      cursor_event(Date.new(2026, 10, 3))
      cursor_event(Date.new(2026, 10, 4))
      cursor_event(Date.new(2026, 10, 4))

      totals = cost_by_model(rows)
      expect(totals["pool"]).to be_within(0.000001).of(60.0)
      expect(totals["overage"]).to be_within(0.000001).of(20.0)

      by_day = rows.group_by { |r| r[:period_start] }
      by_day.each_value do |day|
        pool = day.find { |r| r[:billing_model] == "pool" }[:cost_usd]
        overage = day.find { |r| r[:billing_model] == "overage" }[:cost_usd]
        expect(pool).to be_within(0.00001).of(overage * 3)
      end
    end

    it "ignores Cursor events of other organizations and other tools" do
      create(:tool_event, organization: create(:organization), tool_name: "cursor", occurred_at: Time.utc(2026, 10, 2, 12))
      create(:tool_event, organization: organization, tool_name: "claude_code", occurred_at: Time.utc(2026, 10, 2, 12))

      expect(rows.map { |r| r[:metadata]["allocation"] }.uniq).to eq([ "even" ])
    end

    it "stamps the vendor cycle boundaries on every daily row so the cycle stays visible" do
      expect(rows.map { |r| r[:metadata]["cycle_start"] }.uniq).to eq([ "2026-10-01" ])
      expect(rows.map { |r| r[:metadata]["cycle_end"] }.uniq).to eq([ "2026-10-31" ])
    end

    context "with the vendor's per-day spend synced" do
      let(:config) do
        super().merge("daily_spend_cents" => {
          "2026-09-15" => { "included" => 900.0, "overage" => 0.0 },
          "2026-10-02" => { "included" => 300.0, "overage" => 0.0 },
          "2026-10-04" => { "included" => 100.0, "overage" => 50.0 }
        })
      end

      it "weights pool and overage by their own vendor per-day spend over Cursor events" do
        cursor_event(Date.new(2026, 10, 6))

        pool = rows.select { |r| r[:billing_model] == "pool" }.index_by { |r| r[:period_start] }
        overage = rows.select { |r| r[:billing_model] == "overage" }.index_by { |r| r[:period_start] }

        expect(pool[Date.new(2026, 10, 2)][:cost_usd]).to eq(45.0)
        expect(pool[Date.new(2026, 10, 4)][:cost_usd]).to eq(15.0)
        expect(pool[Date.new(2026, 10, 6)][:cost_usd]).to eq(0.0)
        expect(overage[Date.new(2026, 10, 4)][:cost_usd]).to eq(20.0)
        expect(rows.map { |r| r[:metadata]["allocation"] }.uniq).to eq([ "vendor_spend" ])
      end

      it "conserves the /teams/spend totals, ignoring vendor days outside the cycle" do
        totals = cost_by_model(rows)

        expect(totals["pool"]).to be_within(0.000001).of(60.0)
        expect(totals["overage"]).to be_within(0.000001).of(20.0)
      end
    end

    context "when the vendor breakdown has no spend inside the cycle" do
      let(:config) { super().merge("daily_spend_cents" => { "2026-09-15" => { "included" => 500.0, "overage" => 0.0 } }) }

      it "falls back to Cursor event counts" do
        cursor_event(Date.new(2026, 10, 3))

        pool = rows.select { |r| r[:billing_model] == "pool" }.index_by { |r| r[:period_start] }

        expect(pool[Date.new(2026, 10, 3)][:cost_usd]).to eq(60.0)
        expect(pool.values.map { |r| r[:metadata]["allocation"] }.uniq).to eq([ "events" ])
      end
    end

    it "keeps non-Cursor providers on a single cycle-grain row" do
      create(:organization_connector, :github_copilot, organization: organization,
             config: { "net_amount" => 120.5, "seat_count" => 8 })

      copilot = rows.select { |r| r[:provider] == "github_copilot" }

      expect(copilot.size).to eq(1)
      expect(copilot.first[:period_grain]).to eq("cycle")
    end
  end

  # QA retest 2026-11-03: a Cloud Agent run on 3 Nov emits no telemetry, while October days of
  # the same cycle do have hook events. The vendor breakdown must date the spend on 3 Nov.
  describe "Cursor Cloud Agent spend with no telemetry (AIX-844 retest)" do
    around { |example| travel_to(Time.utc(2026, 11, 3, 21, 19)) { example.run } }

    before do
      create(:organization_connector, :cursor, organization: organization, config: {
        "included_spend_cents" => 28.38453, "overage_spend_cents" => 0.0, "seat_count" => 2,
        "billing_cycle_start" => "2026-10-10T02:29:36Z",
        "daily_spend_cents" => { "2026-11-03" => { "included" => 28.38453, "overage" => 0.0 } }
      })
      2.times do
        create(:tool_event, organization: organization, tool_name: "cursor", tokens_in: 0, tokens_out: 0,
               cost_usd: 0, occurred_at: Time.utc(2026, 10, 20, 12))
      end
    end

    it "files the spend on 3 Nov, not on October days or the cycle start" do
      pool = rows.select { |r| r[:billing_model] == "pool" }

      nov3 = pool.find { |r| r[:period_start] == Date.new(2026, 11, 3) }
      expect(nov3[:cost_usd]).to be_within(0.000001).of(0.2838453)
      expect(pool.select { |r| r[:period_start].month == 10 }.sum { |r| r[:cost_usd] }).to eq(0.0)
      expect(pool.map { |r| r[:metadata]["cycle_start"] }.uniq).to eq([ "2026-10-10" ])
    end
  end

  describe "dead-seat waste (AIX-719)" do
    it "computes dead_seats and waste_usd from a Copilot activity signal" do
      # 10 paid seats, 6 active -> 4 dead; $200 / 10 = $20 per seat -> $80 wasted.
      create(:organization_connector, :github_copilot, organization: organization,
             config: { "net_amount" => 200.0, "seat_count" => 10, "active_users" => 6 })

      row = rows.first
      expect(row[:metadata]["dead_seats"]).to eq(4)
      expect(row[:metadata]["waste_usd"]).to eq(80.0)
    end

    it "reports zero waste when every seat is active" do
      create(:organization_connector, :github_copilot, organization: organization,
             config: { "net_amount" => 200.0, "seat_count" => 10, "active_users" => 10 })

      expect(rows.first[:metadata]["dead_seats"]).to eq(0)
      expect(rows.first[:metadata]["waste_usd"]).to eq(0.0)
    end

    it "never goes negative when active exceeds paid seats (data skew)" do
      create(:organization_connector, :github_copilot, organization: organization,
             config: { "net_amount" => 200.0, "seat_count" => 10, "active_users" => 12 })

      expect(rows.first[:metadata]["dead_seats"]).to eq(0)
      expect(rows.first[:metadata]["waste_usd"]).to eq(0.0)
    end

    it "omits waste metadata when the connector exposes no activity signal (Cursor)" do
      create(:organization_connector, :cursor, organization: organization,
             config: { "included_spend_cents" => 7_500, "overage_spend_cents" => 2_500,
                       "seat_count" => 5, "billing_cycle_start" => "2026-06-01T00:00:00Z" })

      pool_row = rows.find { |r| r[:billing_model] == "pool" }
      expect(pool_row[:metadata]).not_to have_key("waste_usd")
    end

    it "stamps waste only on the fixed pool form, never on variable overage" do
      # A Cursor connector that DID expose active_users would still only waste-stamp pool.
      create(:organization_connector, :cursor, organization: organization,
             config: { "included_spend_cents" => 7_500, "overage_spend_cents" => 2_500,
                       "seat_count" => 5, "active_users" => 3,
                       "billing_cycle_start" => "2026-06-01T00:00:00Z" })

      overage_row = rows.find { |r| r[:billing_model] == "overage" }
      pool_row = rows.find { |r| r[:billing_model] == "pool" }
      expect(overage_row[:metadata]).not_to have_key("waste_usd")
      expect(pool_row[:metadata]["dead_seats"]).to eq(2)
    end
  end

  describe "Copilot metered overage (AIX-886)" do
    let!(:connector) do
      create(:organization_connector, :github_copilot, organization: organization,
             config: {
               "seat_count" => 8, "overage_cost_usd" => 15.0, "billing_model" => "ai_credits",
               "billing_period_start" => "2026-11-01", "billing_period_end" => "2026-11-30",
               "closed_cycles" => [
                 { "overage_cost_usd" => 4.5, "billing_model" => "ai_credits",
                   "billing_period_start" => "2026-10-01", "billing_period_end" => "2026-10-31" }
               ]
             })
    end

    it "projects the synced overage_cost_usd (the sync never writes net_amount)" do
      nov = rows.find { |r| r[:period_start] == Date.new(2026, 11, 1) }

      expect(nov).to include(billing_model: "overage", cost_usd: 15.0, period_end: Date.new(2026, 11, 30),
                             native_unit: "usd", quantity: 8)
    end

    it "emits a row per backfilled closed month with its own calendar window" do
      oct = rows.find { |r| r[:period_start] == Date.new(2026, 10, 1) }

      expect(oct).to include(billing_model: "overage", cost_usd: 4.5, period_end: Date.new(2026, 10, 31), quantity: nil)
      expect(rows.size).to eq(2)
    end
  end

  describe "Cursor closed-cycle backfill (AIX-886)" do
    around { |example| travel_to(Time.utc(2026, 11, 3, 21, 19)) { example.run } }

    let(:closed) do
      [ { "billing_cycle_start" => "2026-09-10T02:29:36Z", "included_spend_cents" => 67.0,
          "overage_spend_cents" => 0.0, "overall_spend_cents" => 67.0 } ]
    end
    let(:config) do
      { "included_spend_cents" => 0, "overage_spend_cents" => 0, "seat_count" => 4,
        "billing_cycle_start" => "2026-10-10T02:29:36Z", "closed_cycles" => closed }
    end
    let!(:connector) { create(:organization_connector, :cursor, organization: organization, config: config) }

    def cycle_rows(model, from, to)
      rows.select { |r| r[:billing_model] == model && r[:period_start] >= from && r[:period_start] <= to }
    end

    it "emits pool + overage rows for the closed cycle alongside the open one" do
      expect(cycle_rows("pool", Date.new(2026, 9, 10), Date.new(2026, 10, 9))).not_to be_empty
      expect(cycle_rows("overage", Date.new(2026, 9, 10), Date.new(2026, 10, 9))).not_to be_empty
      expect(cycle_rows("pool", Date.new(2026, 10, 10), Date.new(2026, 11, 3))).not_to be_empty
    end

    it "conserves the closed cycle's spend across its day rows, inside its own window" do
      sep_pool = cycle_rows("pool", Date.new(2026, 9, 1), Date.new(2026, 10, 9))

      expect(sep_pool.sum { |r| r[:cost_usd] }).to be_within(0.000001).of(0.67)
      expect(sep_pool.map { |r| r[:period_start] }.minmax).to eq([ Date.new(2026, 9, 10), Date.new(2026, 10, 9) ])
      expect(sep_pool.map { |r| r[:organization_connector_id] }.uniq).to eq([ connector.id ])
    end

    it "leaves quantity blank on closed cycles (today's seat count is not that cycle's)" do
      sep_pool = cycle_rows("pool", Date.new(2026, 9, 1), Date.new(2026, 10, 9))

      expect(sep_pool.map { |r| r[:quantity] }.uniq).to eq([ nil ])
    end

    context "when a closed entry shares the open snapshot's start (finalized after rollover)" do
      let(:closed) do
        [ { "billing_cycle_start" => "2026-10-10T02:29:36Z", "included_spend_cents" => 999.0,
            "overage_spend_cents" => 0.0, "overall_spend_cents" => 999.0 } ]
      end

      it "lets the closed entry win over the stale open snapshot" do
        oct_pool = cycle_rows("pool", Date.new(2026, 10, 10), Date.new(2026, 11, 9))

        expect(oct_pool.map { |r| r[:period_start] }.uniq.size).to eq(oct_pool.size)
        expect(oct_pool.sum { |r| r[:cost_usd] }).to be_within(0.000001).of(9.99)
      end
    end
  end
end
