# frozen_string_literal: true

require "rails_helper"

RSpec.describe Invoices::Reparser do
  let(:organization) { create(:organization) }
  let(:raw_mime) { File.read(Rails.root.join("spec/fixtures/anthropic_invoices/subscription.eml")) }

  # An invoice ingested by an older parser: no tier, no invoiced_at, generic lines.
  let!(:stale_invoice) do
    organization.provider_invoices.create!(
      provider: "anthropic",
      message_id: "<reparse-me@anthropic>",
      received_at: 2.days.ago,
      raw_status: "received",
      source: "inbound",
      trust: "verified",
      parse_status: "parsed",
      raw_key: "org/2026/08/21/12/subscription.eml.enc",
      total: 375.0,
      invoiced_at: nil,
      parsed_lines: [ { "kind" => "subscription", "amount" => 375.0 } ]
    )
  end

  before do
    allow(InvoiceRawStore).to receive(:fetch_bytes)
      .with(stale_invoice.raw_key).and_return(raw_mime)
  end

  it "re-parses from raw MIME, backfilling tier and invoiced_at" do
    result = described_class.call(scope: organization.provider_invoices.inbound)

    expect(result.reparsed).to eq(1)
    stale_invoice.reload
    expect(stale_invoice.invoiced_at.to_date).to eq(Date.new(2026, 8, 21))
    tiers = stale_invoice.parsed_lines.map { |l| l["tier"] }
    expect(tiers).to contain_exactly("premium", "standard")
  end

  it "skips invoices whose raw MIME has aged out of retention" do
    allow(InvoiceRawStore).to receive(:fetch_bytes)
      .with(stale_invoice.raw_key).and_return(nil)

    result = described_class.call(scope: organization.provider_invoices.inbound)

    expect(result.reparsed).to eq(0)
    expect(result.skipped).to eq(1)
  end
end
