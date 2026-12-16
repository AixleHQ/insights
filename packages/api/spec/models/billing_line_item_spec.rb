# frozen_string_literal: true

require "rails_helper"

RSpec.describe BillingLineItem, type: :model do
  describe "associations" do
    it { is_expected.to belong_to(:organization) }
    it { is_expected.to belong_to(:organization_connector).optional }
    it { is_expected.to belong_to(:user).optional }
    it { is_expected.to belong_to(:project).optional }

    it "aliases organization_connector as connector" do
      connector = create(:organization_connector)
      item = build(:billing_line_item, organization_connector: connector)

      expect(item.connector).to eq(connector)
      expect(item.connector_id).to eq(connector.id)
    end
  end

  describe "validations" do
    subject { build(:billing_line_item) }

    it { is_expected.to validate_presence_of(:provider) }
    it { is_expected.to validate_presence_of(:billing_model) }
    it { is_expected.to validate_presence_of(:period_grain) }
    it { is_expected.to validate_presence_of(:cost_source) }
    it { is_expected.to validate_presence_of(:period_start) }
    it { is_expected.to validate_presence_of(:period_end) }

    it { is_expected.to validate_inclusion_of(:provider).in_array(BillingLineItem::PROVIDERS) }
    it "accepts kiro as a provider" do
      expect(BillingLineItem::PROVIDERS).to include("kiro")
      expect(build(:billing_line_item, :usage, provider: "kiro", model: "auto")).to be_valid
    end

    it { is_expected.to validate_inclusion_of(:billing_model).in_array(BillingLineItem::BILLING_MODELS) }
    it { is_expected.to validate_inclusion_of(:period_grain).in_array(BillingLineItem::PERIOD_GRAINS) }
    it { is_expected.to validate_inclusion_of(:cost_source).in_array(BillingLineItem::COST_SOURCES) }
    it { is_expected.to validate_inclusion_of(:native_unit).in_array(BillingLineItem::NATIVE_UNITS).allow_nil }

    it { is_expected.to validate_numericality_of(:cost_usd).is_greater_than_or_equal_to(0) }

    it "rejects a period_end before period_start" do
      item = build(:billing_line_item, period_start: Date.current, period_end: Date.current - 1)

      expect(item).not_to be_valid
      expect(item.errors[:period_end]).to be_present
    end

    it "accepts a period_end equal to period_start" do
      item = build(:billing_line_item, period_start: Date.current, period_end: Date.current)

      expect(item).to be_valid
    end
  end

  describe "traits" do
    it "builds a valid usage line item" do
      expect(build(:billing_line_item, :usage)).to be_valid
    end

    it "builds a valid seat line item" do
      expect(build(:billing_line_item, :seat)).to be_valid
    end

    it "builds a valid cloud_cost line item" do
      expect(build(:billing_line_item, :cloud_cost)).to be_valid
    end
  end

  describe "cost provenance" do
    it "stamps derived cost for token-only usage rows" do
      item = create(:billing_line_item, :usage)

      expect(item.cost_source).to eq("derived")
      expect(item.estimated_cost_usd).to be_present
    end

    it "stamps billed cost with a derived estimate and variance for cloud_cost rows" do
      item = create(:billing_line_item, :cloud_cost)

      expect(item.cost_source).to eq("billed")
      expect(item.cost_usd).to be > item.estimated_cost_usd
      expect(item.variance_usd).to eq(item.cost_usd - item.estimated_cost_usd)
    end
  end

  describe "idempotency uniqueness" do
    let(:organization) { create(:organization) }
    let(:connector) { create(:organization_connector, organization: organization) }

    def line_item_attrs(**overrides)
      {
        organization: organization,
        organization_connector: connector,
        provider: "bedrock",
        billing_model: "cloud_cost",
        period_grain: "day",
        period_start: Date.current,
        period_end: Date.current,
        subproduct: "claude-sonnet-4-6",
        cost_usd: 10,
        cost_source: "billed"
      }.merge(overrides)
    end

    it "rejects a duplicate row for the same connector/provider/attribution/period" do
      create(:billing_line_item, **line_item_attrs)

      expect { create(:billing_line_item, **line_item_attrs) }
        .to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "allows a different subproduct in the same period" do
      create(:billing_line_item, **line_item_attrs)

      expect { create(:billing_line_item, **line_item_attrs(subproduct: "claude-opus-4-6")) }
        .not_to raise_error
    end

    it "allows the same key in a different period" do
      create(:billing_line_item, **line_item_attrs)

      expect { create(:billing_line_item, **line_item_attrs(period_start: Date.current - 1)) }
        .not_to raise_error
    end

    it "distinguishes rows by user within the same provider/model/period" do
      user_one = create(:user)
      user_two = create(:user)
      attrs = line_item_attrs(provider: "anthropic", billing_model: "usage", subproduct: nil,
                              model: "claude-sonnet-4-6", cost_source: "derived")

      create(:billing_line_item, **attrs, user: user_one)

      expect { create(:billing_line_item, **attrs, user: user_two) }.not_to raise_error
      expect { create(:billing_line_item, **attrs, user: user_one) }
        .to raise_error(ActiveRecord::RecordNotUnique)
    end
  end

  describe "scopes" do
    let(:organization) { create(:organization) }

    it ".for_organization returns only rows for the org" do
      mine = create(:billing_line_item, :usage, organization: organization)
      create(:billing_line_item, :usage)

      expect(described_class.for_organization(organization)).to contain_exactly(mine)
    end

    it ".by_provider filters by provider" do
      anthropic = create(:billing_line_item, :usage, organization: organization, provider: "anthropic")
      create(:billing_line_item, :cloud_cost, organization: organization)

      expect(described_class.by_provider("anthropic")).to contain_exactly(anthropic)
    end

    it ".by_billing_model filters by billing model" do
      seat = create(:billing_line_item, :seat, organization: organization)
      create(:billing_line_item, :usage, organization: organization)

      expect(described_class.by_billing_model("seat")).to contain_exactly(seat)
    end

    it ".in_period keeps rows whose window overlaps the range, drops non-overlapping ones" do
      inside = create(:billing_line_item, :usage, organization: organization, period_start: Date.current)
      create(:billing_line_item, :usage, organization: organization,
             period_start: Date.current - 30, period_end: Date.current - 30)

      expect(described_class.in_period((Date.current - 7)..Date.current)).to contain_exactly(inside)
    end

    it ".in_period includes a cycle row that starts before the range but overlaps it (AIX-844)" do
      # Cursor cycle 10 Sep..9 Oct queried for October: starts before the window but its
      # spend falls inside it, so the whole cycle row must surface.
      cycle = create(:billing_line_item, :pool, organization: organization,
                     period_start: Date.new(2026, 9, 10), period_end: Date.new(2026, 10, 9))

      expect(described_class.in_period(Date.new(2026, 10, 1)..Date.new(2026, 10, 31)))
        .to contain_exactly(cycle)
    end

    it ".in_period excludes a cycle row whose window ends before the range (AIX-844)" do
      # The prior Sep..Oct cycle must NOT bleed into a November filter (no double-count).
      create(:billing_line_item, :pool, organization: organization,
             period_start: Date.new(2026, 9, 10), period_end: Date.new(2026, 10, 9))

      expect(described_class.in_period(Date.new(2026, 11, 1)..Date.new(2026, 11, 30))).to be_empty
    end
  end

  # US 24 / A1: a parsed invoice seat row replaces the connector's seat/pool/overage rows
  # of the same org + provider whose window contains the invoice date.
  describe ".without_superseded_connector_rows" do
    let(:organization) { create(:organization) }
    let(:month) { Date.new(2026, 10, 1)..Date.new(2026, 10, 31) }

    def connector_row(**attrs)
      create(:billing_line_item, :seat, organization: organization, provider: "anthropic",
             period_start: month.begin, period_end: month.end,
             metadata: { "source" => "connector_config" }, **attrs)
    end

    def invoice_row(**attrs)
      create(:billing_line_item, :seat, organization: organization, provider: "anthropic",
             period_grain: "day", period_start: Date.new(2026, 10, 15), period_end: Date.new(2026, 10, 15),
             metadata: { "source" => "email_invoice" }, **attrs)
    end

    it "drops the connector seat row and keeps the invoice row when the invoice date is inside its window" do
      connector_row
      invoice = invoice_row

      expect(described_class.without_superseded_connector_rows).to contain_exactly(invoice)
    end

    it "keeps the connector row when no invoice exists, and never deletes it" do
      connector = connector_row

      expect(described_class.without_superseded_connector_rows).to contain_exactly(connector)
    end

    it "keeps rows with NULL source metadata (not connector-derived)" do
      plain = create(:billing_line_item, :seat, organization: organization, provider: "anthropic",
                     period_start: month.begin, period_end: month.end, metadata: {})
      invoice_row

      expect(described_class.without_superseded_connector_rows).to include(plain)
    end

    it "does not let an invoice in month M touch the connector rows of M-1 / M+1" do
      before_row = connector_row(period_start: Date.new(2026, 9, 1), period_end: Date.new(2026, 9, 30))
      after_row = connector_row(period_start: Date.new(2026, 11, 1), period_end: Date.new(2026, 11, 30))
      invoice = invoice_row

      expect(described_class.without_superseded_connector_rows).to contain_exactly(before_row, after_row, invoice)
    end

    it "does not let an invoice with only a usage row (extra_usage) supersede the connector" do
      connector = connector_row
      extra = create(:billing_line_item, :usage, organization: organization, provider: "anthropic",
                     cost_source: "billed", period_start: Date.new(2026, 10, 15), period_end: Date.new(2026, 10, 15),
                     metadata: { "source" => "email_invoice" })

      expect(described_class.without_superseded_connector_rows).to contain_exactly(connector, extra)
    end

    it "leaves other providers' connector rows (cursor pool/overage, copilot seat) untouched" do
      pool = create(:billing_line_item, :pool, organization: organization, provider: "cursor",
                    period_start: month.begin, period_end: month.end, metadata: { "source" => "connector_config" })
      copilot = create(:billing_line_item, :seat, organization: organization, provider: "github_copilot",
                       period_start: month.begin, period_end: month.end, metadata: { "source" => "connector_config" })
      invoice = invoice_row

      expect(described_class.without_superseded_connector_rows).to contain_exactly(pool, copilot, invoice)
    end

    it "supersedes a cursor pool row when the provider's own invoice seat row falls in its window" do
      pool = create(:billing_line_item, :pool, organization: organization, provider: "cursor",
                    period_start: month.begin, period_end: month.end, metadata: { "source" => "connector_config" })
      invoice = create(:billing_line_item, :seat, organization: organization, provider: "cursor",
                       period_grain: "day", period_start: Date.new(2026, 10, 3), period_end: Date.new(2026, 10, 3),
                       metadata: { "source" => "email_invoice" })

      expect(described_class.without_superseded_connector_rows).to contain_exactly(invoice)
      expect(described_class.exists?(pool.id)).to be(true)
    end

    it "ignores invoices of another organization" do
      connector = connector_row
      create(:billing_line_item, :seat, organization: create(:organization), provider: "anthropic",
             period_grain: "day", period_start: Date.new(2026, 10, 15), period_end: Date.new(2026, 10, 15),
             metadata: { "source" => "email_invoice" })

      expect(described_class.for_organization(organization).without_superseded_connector_rows)
        .to contain_exactly(connector)
    end

    it "counts every invoice row of the month and excludes the connector once" do
      connector_row
      first = invoice_row
      second = invoice_row(period_start: Date.new(2026, 10, 20), period_end: Date.new(2026, 10, 20))

      expect(described_class.without_superseded_connector_rows).to contain_exactly(first, second)
    end

    it "supersedes when the invoice row has no connector (connector deleted)" do
      connector_row
      invoice = invoice_row(organization_connector: nil)

      expect(described_class.without_superseded_connector_rows).to contain_exactly(invoice)
    end

    context "when the connector cycle row spans two calendar months (edge case 3)" do
      let!(:cycle) do
        create(:billing_line_item, :pool, organization: organization, provider: "cursor",
               period_start: Date.new(2026, 9, 10), period_end: Date.new(2026, 10, 9),
               metadata: { "source" => "connector_config" })
      end

      def cursor_invoice(date)
        create(:billing_line_item, :seat, organization: organization, provider: "cursor",
               period_grain: "day", period_start: date, period_end: date,
               metadata: { "source" => "email_invoice" })
      end

      it "supersedes the whole cycle row when the invoice falls in its later month" do
        invoice = cursor_invoice(Date.new(2026, 10, 3))

        expect(described_class.without_superseded_connector_rows).to contain_exactly(invoice)
      end

      it "supersedes the whole cycle row when the invoice falls in its earlier month" do
        invoice = cursor_invoice(Date.new(2026, 9, 20))

        expect(described_class.without_superseded_connector_rows).to contain_exactly(invoice)
      end

      it "keeps the cycle row when the invoice is dated outside the cycle" do
        invoice = cursor_invoice(Date.new(2026, 10, 20))

        expect(described_class.without_superseded_connector_rows).to contain_exactly(cycle, invoice)
      end
    end

    it "restores the connector figure when the invoice row disappears" do
      connector = connector_row
      invoice = invoice_row
      invoice.destroy!

      expect(described_class.without_superseded_connector_rows).to contain_exactly(connector)
    end
  end
end
