require "rails_helper"

RSpec.describe Invoices::AnthropicParser do
  def fixture(name)
    Mail.read(Rails.root.join("spec/fixtures/anthropic_invoices/#{name}.eml"))
  end

  describe ".call" do
    context "seat proration receipt" do
      subject(:result) { described_class.call(fixture("seat_proration")) }

      it "extracts the invoice identity and totals" do
        expect(result.invoice_number).to eq("TESTACCT-0001")
        expect(result.vendor_account_id).to eq("TESTACCT")
        expect(result.currency).to eq("USD")
        expect(result.total).to eq(10.00)
        expect(result.amount_paid).to eq(10.00)
      end

      it "classifies the remaining/unused pair as seat_proration with a seat delta" do
        kinds = result.lines.map { |l| l[:kind] }
        expect(kinds).to all(eq("seat_proration"))

        remaining = result.lines.find { |l| l[:amount].positive? }
        unused = result.lines.find { |l| l[:amount].negative? }
        expect(remaining[:amount]).to eq(200.00)
        expect(unused[:amount]).to eq(-190.00)
        # 10 seats remaining minus 9 unused = +1 net seat.
        expect(result.seat_delta).to eq(1)
      end

      it "captures the Standard seat tier on each proration line" do
        expect(result.lines.map { |l| l[:tier] }).to all(eq("standard"))
      end
    end

    context "subscription receipt" do
      subject(:result) { described_class.call(fixture("subscription")) }

      it "classifies plan lines as subscription with quantities" do
        expect(result.invoice_number).to eq("TESTACCT-0002")
        expect(result.total).to eq(375.00)
        expect(result.lines.map { |l| l[:kind] }).to all(eq("subscription"))
        premium = result.lines.find { |l| l[:description].include?("Premium") }
        expect(premium[:qty]).to eq(2)
        expect(premium[:amount]).to eq(250.00)
      end

      it "captures the Premium and Standard tiers as a structured field" do
        premium = result.lines.find { |l| l[:tier] == "premium" }
        standard = result.lines.find { |l| l[:tier] == "standard" }
        expect(premium[:qty]).to eq(2)
        expect(premium[:amount]).to eq(250.00)
        expect(standard[:qty]).to eq(5)
        expect(standard[:amount]).to eq(125.00)
      end

      it "extracts the invoice date from the receipt body ('Paid <Month DD, YYYY>')" do
        # The receipt was paid Aug 21, 2026 — this drives which calendar month the
        # invoice rolls up into, independent of when the email was forwarded.
        expect(result.invoiced_at).to eq(Date.new(2026, 8, 21))
      end
    end

    context "auto-recharge receipt" do
      subject(:result) { described_class.call(fixture("prepaid_credits")) }

      it "classifies the auto-recharge line as extra_usage (overage), not prepaid" do
        expect(result.invoice_number).to eq("CREDACCT-0003")
        expect(result.vendor_account_id).to eq("CREDACCT")
        expect(result.total).to eq(100.00)
        expect(result.lines.map { |l| l[:kind] }).to eq([ "extra_usage" ])
        expect(result.lines.first[:amount]).to eq(100.00)
      end
    end

    context "real AIX-755 staging receipts (regression)" do
      # Three actual receipts forwarded during staging QA. They surfaced two bugs:
      # (1) Premium tier missing on proration lines, (2) all three "Paid" dates landing
      # in August, so they must roll up into August — not the September arrival month.
      it "parses the Premium seat proration with the premium tier and August date" do
        result = described_class.call(fixture("real_premium_proration"))
        expect(result.invoice_number).to eq("EXAMPLE1-0127")
        expect(result.total).to eq(99.78)
        expect(result.lines.map { |l| l[:kind] }).to all(eq("seat_proration"))
        expect(result.lines.map { |l| l[:tier] }).to all(eq("premium"))
        expect(result.seat_delta).to eq(1)
        expect(result.invoiced_at).to eq(Date.new(2026, 8, 27))
      end

      it "parses the Standard seat proration with the standard tier and August date" do
        result = described_class.call(fixture("real_standard_proration"))
        expect(result.invoice_number).to eq("EXAMPLE1-0125")
        expect(result.total).to eq(20.13)
        expect(result.lines.map { |l| l[:tier] }).to all(eq("standard"))
        expect(result.seat_delta).to eq(1)
        expect(result.invoiced_at).to eq(Date.new(2026, 8, 27))
      end

      it "classifies the auto-recharge as billed extra_usage with its August date" do
        result = described_class.call(fixture("real_auto_recharge"))
        expect(result.invoice_number).to eq("EXAMPLE2-0125")
        expect(result.total).to eq(950.63)
        expect(result.lines.map { |l| l[:kind] }).to eq([ "extra_usage" ])
        expect(result.lines.first[:amount]).to eq(950.63)
        expect(result.invoiced_at).to eq(Date.new(2026, 8, 31))
      end
    end

    it "sums line amounts to the invoice total for well-formed receipts" do
      # The five AIX-755 sample shapes (total_mismatch is the deliberate negative
      # case, covered separately) round-trip through the parser with the integrity
      # gate holding: Σlines == total.
      %w[seat_proration subscription prepaid_credits extra_usage].each do |name|
        result = described_class.call(fixture(name))
        sum = result.lines.sum { |l| l[:amount] }
        expect(sum).to be_within(0.01).of(result.total), "#{name}: Σlines #{sum} != total #{result.total}"
      end
    end
  end
end
