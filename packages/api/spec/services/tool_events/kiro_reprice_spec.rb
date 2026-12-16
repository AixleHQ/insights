# frozen_string_literal: true

require "rails_helper"

RSpec.describe ToolEvents::KiroReprice do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }

  before { create(:organization_membership, user: user, organization: organization) }

  def kiro_event(credits:, cost:, tool_name: "kiro")
    metadata = credits.nil? ? {} : { "kiro.credits" => credits }
    create(:tool_event, organization: organization, user: user, tool_name: tool_name, event_type: "api_request",
                        model: "auto", tokens_in: nil, tokens_out: nil, cost_usd: cost, metadata: metadata,
                        occurred_at: Time.current)
  end

  let!(:old_rate) { kiro_event(credits: 1.5, cost: 0.06) }
  let!(:no_credits) { kiro_event(credits: nil, cost: 0.5) }
  let!(:other_tool) { kiro_event(credits: 1.5, cost: 0.06, tool_name: "codex") }

  it "changes nothing on a dry run but reports the candidates" do
    result = described_class.call(dry_run: true)

    expect(result).to have_attributes(candidates: 1, updated: 0)
    expect(result.before_usd).to eq(0.06)
    expect(result.after_usd).to eq(0.03)
    expect(old_rate.reload.cost_usd.to_f).to eq(0.06)
  end

  it "re-prices old-rate Kiro rows, skips rows without credits and non-Kiro rows, and is idempotent" do
    expect(described_class.call(dry_run: false).updated).to eq(1)

    expect(old_rate.reload.cost_usd.to_f).to eq(0.03)
    expect(no_credits.reload.cost_usd.to_f).to eq(0.5)
    expect(other_tool.reload.cost_usd.to_f).to eq(0.06)
    expect(described_class.call(dry_run: false).updated).to eq(0)
  end

  it "re-projects billing so the Kiro line item reflects the new rate without duplicates" do
    Billing::LineItemProjector.call(organization: organization, start_date: Date.current, end_date: Date.current)
    described_class.call(dry_run: false)

    items = BillingLineItem.where(organization: organization, provider: "kiro")
    expect(items.count).to eq(1)
    expect(items.first.cost_usd.to_f).to eq(0.03 + 0.5)
    expect(items.first.cost_source).to eq("derived")
  end
end
