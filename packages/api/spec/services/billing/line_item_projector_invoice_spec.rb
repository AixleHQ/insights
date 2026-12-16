# frozen_string_literal: true

require "rails_helper"

# End-to-end projection of parsed email invoices (AIX-821): the InvoiceAdapter is
# registered in LineItemProjector::ADAPTERS, so this exercises the full path
# provider_invoices (parsed) -> LineItemProjector -> persisted billing_line_items,
# including the upsert idempotency the projector guarantees.
RSpec.describe Billing::LineItemProjector do
  let(:organization) { create(:organization) }
  let(:today) { Date.current }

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

  subject(:project) do
    described_class.call(organization: organization, start_date: today - 30, end_date: today)
  end

  it "registers the InvoiceAdapter" do
    expect(described_class::ADAPTERS).to include(Billing::Adapters::InvoiceAdapter)
  end

  it "persists a seat billing_line_item from a subscription invoice" do
    invoice = parsed_invoice(
      lines: [ { "kind" => "subscription", "amount" => 375.0, "description" => "Team plan" } ],
      total: 375.0
    )

    expect { project }.to change(BillingLineItem, :count).by(1)

    row = BillingLineItem.last
    expect(row.organization_id).to eq(organization.id)
    expect(row.provider).to eq("anthropic")
    expect(row.billing_model).to eq("seat")
    expect(row.cost_usd).to eq(375.0)
    expect(row.cost_source).to eq("billed")
    expect(row.metadata["source"]).to eq("email_invoice")
    expect(row.metadata.dig("source_ref", "provider_invoice_id")).to eq(invoice.id)
  end

  it "collapses a seat_proration pair to its net seat cost and splits usage" do
    parsed_invoice(
      lines: [
        { "kind" => "seat_proration", "amount" => 200.0, "description" => "Remaining" },
        { "kind" => "seat_proration", "amount" => -190.0, "description" => "Unused" },
        { "kind" => "extra_usage", "amount" => 950.0, "description" => "Overage" }
      ],
      total: 960.0
    )

    project

    expect(BillingLineItem.where(billing_model: "seat").sum(:cost_usd)).to eq(10.0)
    expect(BillingLineItem.where(billing_model: "usage").sum(:cost_usd)).to eq(950.0)
  end

  describe "held invoices vs connector seat row (US 24, edge case 7)" do
    let(:month_start) { today.beginning_of_month }
    let(:lines) { [ { "kind" => "subscription", "amount" => 375.0, "description" => "Team plan" } ] }
    let(:spend) do
      Billing::SpendQuery.new(organization: organization, start_date: month_start, end_date: month_start.end_of_month)
    end

    before do
      create(:billing_line_item, :seat, organization: organization, provider: "anthropic", cost_usd: 300.0,
             period_start: month_start, period_end: month_start.end_of_month,
             metadata: { "source" => "connector_config" })
    end

    {
      "a forwarded invoice" => { trust: "forwarded", parse_status: "parsed" },
      "an unverified invoice" => { trust: "unverified", parse_status: "parsed" },
      "a needs_review invoice" => { trust: "verified", parse_status: "needs_review" }
    }.each do |label, attrs|
      it "keeps the connector figure for #{label}" do
        parsed_invoice(lines: lines, total: 375.0, **attrs)

        project

        expect(BillingLineItem.where(metadata: { source: "email_invoice" }).count).to eq(0)
        expect(spend.summary[:by_billing_model]).to eq("seat" => 300.0)
      end
    end

    it "swaps connector for invoice once a held invoice is vouched for and reprojected" do
      invoice = parsed_invoice(lines: lines, total: 375.0, trust: "forwarded")
      project
      expect(spend.summary[:by_billing_model]).to eq("seat" => 300.0)

      invoice.verify!(create(:user)) # same transition as PATCH .../invoices/:id/verify
      # `project` is a memoized subject — call the projector again explicitly to reproject.
      described_class.call(organization: organization, start_date: today - 30, end_date: today)

      expect(BillingLineItem.where(provider: "anthropic", billing_model: "seat").count).to eq(2)
      expect(spend.summary[:by_billing_model]).to eq("seat" => 375.0)
      expect(spend.summary[:total_cost_usd]).to eq(375.0)
    end
  end

  it "is idempotent — re-running the same window upserts instead of duplicating" do
    parsed_invoice(
      lines: [ { "kind" => "subscription", "amount" => 375.0, "description" => "Team plan" } ],
      total: 375.0
    )

    expect { project }.to change(BillingLineItem, :count).by(1)
    expect do
      described_class.call(organization: organization, start_date: today - 30, end_date: today)
    end.not_to change(BillingLineItem, :count)
  end

  it "never projects prepaid_credits and excludes tax/other" do
    parsed_invoice(
      lines: [
        { "kind" => "prepaid_credits", "amount" => 100.0, "description" => "Auto-recharge" },
        { "kind" => "tax", "amount" => 8.0, "description" => "VAT" }
      ],
      total: 108.0
    )

    expect { project }.not_to change(BillingLineItem, :count)
  end
end
