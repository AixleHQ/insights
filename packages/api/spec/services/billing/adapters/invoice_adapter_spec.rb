# frozen_string_literal: true

require "rails_helper"

RSpec.describe Billing::Adapters::InvoiceAdapter do
  let(:organization) { create(:organization) }
  let(:today) { Date.current }

  subject(:rows) { described_class.new(organization: organization, start_date: today - 30, end_date: today).call }

  def parsed_invoice(lines:, total:, **overrides)
    organization.provider_invoices.create!(
      {
        provider: "anthropic",
        message_id: "<#{SecureRandom.hex}@anthropic>",
        received_at: today.to_time,
        raw_status: "received",
        source: "inbound",
        trust: "verified",
        parse_status: "parsed",
        invoice_number: "TESTACCT-0001",
        vendor_account_id: "TESTACCT",
        currency: "USD",
        total: total,
        parsed_lines: lines
      }.merge(overrides)
    )
  end

  context "with the billing plane present (real BillingLineItem)" do
    it "maps subscription lines to seat billing_model, billed cost" do
      parsed_invoice(lines: [ { "kind" => "subscription", "amount" => 375.0, "description" => "Team plan - Premium" } ], total: 375.0)

      row = rows.find { |r| r[:billing_model] == "seat" }
      expect(row[:provider]).to eq("anthropic")
      expect(row[:cost_source]).to eq("billed")
      expect(row[:cost_usd]).to eq(375.0)
      expect(row[:period_grain]).to eq("day")
      expect(row[:metadata]["source"]).to eq("email_invoice")
      expect(row[:metadata]["source_ref"]).to include("provider_invoice_id")
    end

    it "keeps one net seat row but records the per-tier breakdown in metadata" do
      parsed_invoice(
        lines: [
          { "kind" => "subscription", "amount" => 250.0, "tier" => "premium", "description" => "Team plan - Premium" },
          { "kind" => "subscription", "amount" => 125.0, "tier" => "standard", "description" => "Team plan - Standard" }
        ],
        total: 375.0
      )

      seat_rows = rows.select { |r| r[:billing_model] == "seat" }
      expect(seat_rows.length).to eq(1)
      row = seat_rows.first
      expect(row[:cost_usd]).to eq(375.0)
      expect(row[:metadata]["tier_breakdown"]).to eq("premium" => 250.0, "standard" => 125.0)
    end

    it "maps seat_proration to seat and extra_usage to usage" do
      parsed_invoice(
        lines: [
          { "kind" => "seat_proration", "amount" => 200.0, "description" => "Remaining" },
          { "kind" => "seat_proration", "amount" => -190.0, "description" => "Unused" }
        ],
        total: 10.0
      )
      usage_invoice = parsed_invoice(
        lines: [ { "kind" => "extra_usage", "amount" => 950.0, "description" => "Overage" } ],
        total: 950.0, message_id: "<usage@anthropic>", invoice_number: "TESTACCT-0002"
      )

      expect(rows.select { |r| r[:billing_model] == "seat" }.sum { |r| r[:cost_usd] }).to eq(10.0)
      expect(rows.find { |r| r[:billing_model] == "usage" }[:cost_usd]).to eq(950.0)
    end

    it "never projects prepaid_credits as a cost row" do
      parsed_invoice(lines: [ { "kind" => "prepaid_credits", "amount" => 100.0, "description" => "Auto-recharge" } ], total: 100.0)
      expect(rows).to be_empty
    end

    it "excludes tax/discount/other from period cost" do
      parsed_invoice(
        lines: [
          { "kind" => "subscription", "amount" => 100.0, "description" => "Plan" },
          { "kind" => "tax", "amount" => 8.0, "description" => "VAT" },
          { "kind" => "other", "amount" => 1.0, "description" => "misc" }
        ],
        total: 109.0
      )
      expect(rows.map { |r| r[:billing_model] }).to eq([ "seat" ])
      expect(rows.first[:cost_usd]).to eq(100.0)
    end

    it "ignores invoices that are not cleanly parsed" do
      parsed_invoice(lines: [ { "kind" => "subscription", "amount" => 5.0, "description" => "x" } ], total: 99.0, parse_status: "needs_review")
      expect(rows).to be_empty
    end
  end
end
