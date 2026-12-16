# frozen_string_literal: true

require "rails_helper"
require "rake"

# Staging data for card #43 (US 24): idempotent seed + exact cleanup.
RSpec.describe "db90:seed_card43_us24 / db90:cleanup_card43_us24" do
  before(:all) { Rails.application.load_tasks }

  let(:seed) { Rake::Task["db90:seed_card43_us24"] }
  let(:cleanup) { Rake::Task["db90:cleanup_card43_us24"] }
  let!(:owner) { create(:user) }
  let(:org) { Organization.find_by!(slug: "card43-us24-test") }
  let(:month) { Date.current.beginning_of_month }

  before do
    seed.reenable
    cleanup.reenable
  end

  def run_seed
    seed.reenable
    seed.invoke(owner.email)
  end

  it "seeds the invoice-wins month, the connector-only fallback and the held invoice" do
    run_seed
    query = lambda do |start|
      Billing::SpendQuery.new(organization: org, start_date: start, end_date: start.end_of_month).summary
    end

    expect(query.call(month)[:by_billing_model]["seat"]).to eq(375.0)
    expect(query.call(month - 1.month)[:by_billing_model]["seat"]).to eq(200.0)
    expect(query.call(month - 2.months)[:by_billing_model]["seat"]).to eq(100.0)
    expect(OrganizationMembership.find_by(organization: org, user: owner).role).to eq("owner")
  end

  it "is idempotent" do
    run_seed
    counts = [ BillingLineItem.count, ProviderInvoice.count ]
    run_seed

    expect([ BillingLineItem.count, ProviderInvoice.count ]).to eq(counts)
  end

  it "cleans up only the card's org and rows" do
    other = create(:billing_line_item, :usage, organization: create(:organization))
    run_seed
    cleanup.invoke

    expect(Organization.find_by(slug: "card43-us24-test")).to be_nil
    expect(BillingLineItem.where(id: other.id)).to exist
    expect(ProviderInvoice.where("message_id LIKE 'card43-us24-%'")).to be_empty
  end
end
