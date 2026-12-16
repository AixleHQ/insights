# frozen_string_literal: true

require "rails_helper"

RSpec.describe Billing::CollidingOrphanLineItems do
  let(:organization) { create(:organization) }
  let(:connector) { create(:organization_connector, organization: organization) }

  def usage_item(**attrs)
    create(:billing_line_item, :usage, organization: organization, **attrs)
  end

  it "deletes an orphan that shares the idempotency key with a connector row" do
    orphan = usage_item(organization_connector: nil)
    usage_item(organization_connector: connector, period_start: orphan.period_start, period_end: orphan.period_end)

    expect(described_class.call(connector)).to eq(1)
    expect(BillingLineItem.exists?(orphan.id)).to be(false)
  end

  it "keeps the connector's own rows" do
    orphan = usage_item(organization_connector: nil)
    mine = usage_item(organization_connector: connector, period_start: orphan.period_start,
                      period_end: orphan.period_end)

    described_class.call(connector)

    expect(BillingLineItem.exists?(mine.id)).to be(true)
  end

  it "keeps an orphan for a different period" do
    orphan = usage_item(organization_connector: nil, period_start: Date.current - 10, period_end: Date.current - 10)
    usage_item(organization_connector: connector, period_start: Date.current, period_end: Date.current)

    expect(described_class.call(connector)).to eq(0)
    expect(BillingLineItem.exists?(orphan.id)).to be(true)
  end

  it "keeps orphans of another organization" do
    other = create(:organization)
    orphan = create(:billing_line_item, :usage, organization: other, organization_connector: nil)
    usage_item(organization_connector: connector, period_start: orphan.period_start, period_end: orphan.period_end)

    expect(described_class.call(connector)).to eq(0)
    expect(BillingLineItem.exists?(orphan.id)).to be(true)
  end
end
