# frozen_string_literal: true

require "rails_helper"

# End-to-end regression for the AIX-759 / AIX-844 staging bugs (Acme Corp):
# Cursor's /teams/spend returns one cycle-to-date total, so ~$0.33 of included spend was
# first lost (759), then shown whole under every calendar month the cycle touched (844).
# Exercised through the real path (connector config -> LineItemProjector -> SpendQuery).
#
# The connector config mirrors what CursorSyncJob writes from the live /teams/spend shape:
# includedSpendCents per member, no overallSpendCents, subscriptionCycleStart in config.
RSpec.describe "Cursor included-allowance spend path (AIX-759, AIX-844)", type: :model do
  let(:organization) { create(:organization) }

  def project!
    Billing::LineItemProjector.call(organization: organization, start_date: Date.new(2026, 9, 6), end_date: Date.current)
  end

  def summary_for(range)
    Billing::SpendQuery.new(organization: organization, start_date: range.begin, end_date: range.end).summary
  end

  def cursor_event(day)
    create(:tool_event, organization: organization, tool_name: "cursor", tokens_in: 0, tokens_out: 0,
           cost_usd: 0, occurred_at: day.in_time_zone("UTC").change(hour: 12))
  end

  context "cycle 10 Sep..9 Oct, synced 9 Oct, activity on 5 Oct and 8 Oct" do
    around { |example| travel_to(Date.new(2026, 10, 9)) { example.run } }

    before do
      create(:organization_connector, :cursor, organization: organization,
             config: {
               "seat_count"           => 2,
               "overage_spend_cents"  => 0.0,
               "included_spend_cents" => 32.84921,
               "overall_spend_cents"  => 32.84921,
               "billing_cycle_start"  => "2026-09-10T02:29:36Z"
             })
      cursor_event(Date.new(2026, 10, 5))
      cursor_event(Date.new(2026, 10, 8))
      project!
    end

    it "projects the included allowance as day-grain pool rows on the days activity happened" do
      pool = BillingLineItem.by_billing_model("pool").where.not(cost_usd: 0)

      expect(pool.pluck(:period_start)).to contain_exactly(Date.new(2026, 10, 5), Date.new(2026, 10, 8))
      expect(pool.pluck(:period_grain).uniq).to eq([ "day" ])
      expect(pool.pluck(:cost_usd)).to all(be_within(0.0001).of(0.16425))
      expect(BillingLineItem.by_billing_model("pool").sum(:cost_usd)).to be_within(0.0001).of(0.3285)
    end

    it "keeps the vendor cycle boundaries on every row" do
      metadata = BillingLineItem.by_billing_model("pool").pluck(:metadata)

      expect(metadata.map { |m| m["cycle_start"] }.uniq).to eq([ "2026-09-10" ])
      expect(metadata.map { |m| m["cycle_end"] }.uniq).to eq([ "2026-10-09" ])
    end

    it "is idempotent: re-syncing the same cycle updates the rows, never double-counts" do
      expect { project! }.not_to change(BillingLineItem, :count)

      expect(BillingLineItem.by_billing_model("pool").sum(:cost_usd)).to be_within(0.0001).of(0.3285)
    end

    it "shows the spend in the October filter and keeps Cursor in the provider filter" do
      october = Date.new(2026, 10, 1)..Date.new(2026, 10, 31)
      cursor = Billing::SpendQuery.new(organization: organization, start_date: october.begin, end_date: october.end)
        .by_provider.find { |row| row[:provider] == "cursor" }

      expect(summary_for(october)[:total_cost_usd]).to be_within(0.0001).of(0.3285)
      expect(cursor[:cost_usd]).to be_within(0.0001).of(0.3285)
    end

    it "does not carry the cycle total into September (usage was all in October)" do
      expect(summary_for(Date.new(2026, 9, 1)..Date.new(2026, 9, 30))[:total_cost_usd]).to eq(0.0)
    end

    it "makes September + October equal the full range (no double-count)" do
      september = summary_for(Date.new(2026, 9, 1)..Date.new(2026, 9, 30))[:total_cost_usd]
      october = summary_for(Date.new(2026, 10, 1)..Date.new(2026, 10, 31))[:total_cost_usd]
      whole = summary_for(Date.new(2026, 1, 1)..Date.new(2026, 12, 31))[:total_cost_usd]

      expect(september + october).to be_within(0.0001).of(whole)
      expect(whole).to be_within(0.0001).of(0.3285)
    end

    it "does not bleed the cycle into November" do
      expect(summary_for(Date.new(2026, 11, 1)..Date.new(2026, 11, 30))[:total_cost_usd]).to eq(0.0)
    end

    it "plots the October trend by day, not as a lump clamped to the window start" do
      trend = Billing::SpendQuery.new(organization: organization, start_date: Date.new(2026, 10, 1),
                                      end_date: Date.new(2026, 10, 31)).trend
      by_date = trend.index_by { |row| row[:date] }

      expect(by_date["2026-10-05"][:fixed_cost_usd]).to be_within(0.0001).of(0.16425)
      expect(by_date["2026-10-08"][:fixed_cost_usd]).to be_within(0.0001).of(0.16425)
      expect(by_date["2026-10-01"][:fixed_cost_usd]).to eq(0.0)
    end
  end

  context "next cycle 10 Oct..9 Nov, synced 9 Nov, activity on 8 Nov" do
    around { |example| travel_to(Date.new(2026, 11, 9)) { example.run } }

    before do
      create(:organization_connector, :cursor, organization: organization,
             config: { "seat_count" => 2, "overage_spend_cents" => 0.0, "included_spend_cents" => 100.0,
                       "billing_cycle_start" => "2026-10-10T02:29:36Z" })
      cursor_event(Date.new(2026, 11, 8))
      project!
    end

    it "files the 8 Nov spend under November, not under the 10 Oct cycle start" do
      expect(summary_for(Date.new(2026, 11, 1)..Date.new(2026, 11, 30))[:total_cost_usd]).to be_within(0.0001).of(1.0)
      expect(summary_for(Date.new(2026, 10, 1)..Date.new(2026, 10, 31))[:total_cost_usd]).to eq(0.0)
    end
  end
end
