# frozen_string_literal: true

require "rails_helper"

RSpec.describe Billing::LineItemProjector do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:today) { Date.current }

  before { create(:organization_membership, user: user, organization: organization) }

  def project
    described_class.call(organization: organization, start_date: today - 31, end_date: today)
  end

  context "with usage and seat sources" do
    before do
      create(:tool_event, organization: organization, user: user, tool_name: "anthropic_api",
             event_type: "completion", model: "claude-3-5-sonnet-20241022",
             tokens_in: 1000, tokens_out: 200, cost_usd: 2.0, occurred_at: today.to_time(:utc) + 12.hours)
      create(:organization_connector, :cursor, organization: organization,
             config: { "overall_spend_cents" => 4500, "seat_count" => 5,
                       "billing_cycle_start" => today.beginning_of_month.iso8601 })
    end

    it "writes one line item per source row" do
      expect { project }.to change(BillingLineItem, :count).by(2)
    end

    it "stamps the right billing models" do
      project
      expect(BillingLineItem.by_billing_model("usage").count).to eq(1)
      expect(BillingLineItem.by_billing_model("seat").count).to eq(1)
    end

    it "is idempotent: a second run does not duplicate rows or change sums" do
      project
      count_after_first = BillingLineItem.count
      sum_after_first = BillingLineItem.sum(:cost_usd)

      project

      expect(BillingLineItem.count).to eq(count_after_first)
      expect(BillingLineItem.sum(:cost_usd)).to eq(sum_after_first)
    end

    it "updates an existing row in place when the source figure changes" do
      project
      row = BillingLineItem.by_billing_model("usage").first

      ToolEvent.where(organization: organization).update_all(cost_usd: 9.0)
      project

      expect(BillingLineItem.by_billing_model("usage").count).to eq(1)
      expect(row.reload.cost_usd).to eq(9.0)
    end
  end

  it "scopes rows to the organization" do
    other_org = create(:organization)
    create(:organization_connector, :cursor, organization: other_org,
           config: { "overall_spend_cents" => 100, "billing_cycle_start" => today.beginning_of_month.iso8601 })

    project

    expect(BillingLineItem.where(organization: other_org)).to be_empty
  end

  context "with a pool/overage split (AIX-759)" do
    before do
      create(:organization_connector, :cursor, organization: organization,
             config: { "included_spend_cents" => 7_500, "overage_spend_cents" => 2_500,
                       "seat_count" => 5, "billing_cycle_start" => today.beginning_of_month.iso8601 })
    end

    it "persists pool and overage as distinct day rows (no idempotency-key collision, AIX-844)" do
      project

      elapsed_days = (today - today.beginning_of_month).to_i + 1
      expect(BillingLineItem.by_billing_model("pool").count).to eq(elapsed_days)
      expect(BillingLineItem.by_billing_model("overage").count).to eq(elapsed_days)
    end

    it "is idempotent across the split: a second run keeps both rows and the same sum" do
      project
      count_after_first = BillingLineItem.count
      sum_after_first = BillingLineItem.sum(:cost_usd)

      project

      expect(BillingLineItem.count).to eq(count_after_first)
      expect(BillingLineItem.sum(:cost_usd)).to eq(sum_after_first)
    end

    it "conserves the invoice: pool + overage sum to the pre-split total" do
      project

      expect(BillingLineItem.where(billing_model: %w[pool overage]).sum(:cost_usd)).to eq(100.0)
    end
  end

  context "when a usage event is re-attributed between projection runs (AIX-719)" do
    let(:mapped_user) { create(:user) }

    before do
      create(:organization_membership, user: mapped_user, organization: organization)
      # An unattributed usage event: first projection writes a (user_id = nil) row.
      create(:tool_event, organization: organization, user: nil, tool_name: "anthropic_api",
             event_type: "completion", model: "claude-3-5-sonnet-20241022",
             tokens_in: 1000, tokens_out: 200, cost_usd: 10.0,
             occurred_at: today.to_time(:utc) + 12.hours)
    end

    it "does not double-count spend after the owning event is re-attributed" do
      project
      sum_before = BillingLineItem.by_billing_model("usage").sum(:cost_usd)
      expect(sum_before).to eq(10.0)

      # Simulate Ai::CorrelationService stamping a user onto the event (update_all path).
      ToolEvent.where(organization: organization, user_id: nil).update_all(user_id: mapped_user.id)
      project

      # The superseded (user_id = nil) row must be gone, not left alongside the new one.
      expect(BillingLineItem.by_billing_model("usage").sum(:cost_usd)).to eq(10.0)
      expect(BillingLineItem.by_billing_model("usage").where(user_id: nil)).to be_empty
      expect(BillingLineItem.by_billing_model("usage").where(user_id: mapped_user.id).count).to eq(1)
    end
  end

  context "with Aixle Flow (partner) rows" do
    let!(:flow_event) do
      create(:tool_event, organization: organization, user: nil, tool_name: "kiro", event_type: "api_request",
             model: "auto", tokens_in: nil, tokens_out: nil, cost_usd: 0.4, ingest_channel: "partner",
             metadata: { "aixle_flow_cost_basis" => "credits" }, occurred_at: today.to_time(:utc) + 12.hours)
    end

    it "writes a single aixle_flow line item (never a kiro one) and is idempotent" do
      project
      expect { project }.not_to change(BillingLineItem, :count)

      expect(BillingLineItem.pluck(:provider)).to eq([ "aixle_flow" ])
      expect(BillingLineItem.first.metadata["attribution"]).to eq("untracked")
    end

    it "moves the cost from Untracked to the person once the row is matched, leaving no stale item" do
      project
      flow_event.update_columns(user_id: user.id)
      project

      expect(BillingLineItem.count).to eq(1)
      expect(BillingLineItem.first.user_id).to eq(user.id)
      expect(BillingLineItem.first.metadata).not_to have_key("attribution")
    end
  end

  context "when projecting after a billing cycle rollover" do
    let(:old_cycle_start) { today - 25 }
    let(:new_cycle_start) { today - 5 }
    let!(:connector) do
      create(:organization_connector, :cursor, organization: organization,
             config: { "overall_spend_cents" => 4500, "seat_count" => 5,
                       "billing_cycle_start" => old_cycle_start.iso8601 })
    end

    it "keeps the previous cycle's seat row (snapshot adapters cannot rebuild it)" do
      project
      connector.update!(config: connector.config.merge("overall_spend_cents" => 800,
                                                        "billing_cycle_start" => new_cycle_start.iso8601))
      project

      seat_rows = BillingLineItem.by_billing_model("seat").order(:period_start)
      expect(seat_rows.pluck(:period_start)).to eq([ old_cycle_start, new_cycle_start ])
      expect(seat_rows.pluck(:cost_usd)).to eq([ 45.0, 8.0 ])
    end
  end

  context "when a freshly connected Cursor connector carries backfilled closed cycles (AIX-886)" do
    let(:open_start) { today - 5 }
    let(:closed_start) { open_start - 1.month }

    before do
      create(:organization_connector, :cursor, organization: organization,
             config: { "included_spend_cents" => 0, "overage_spend_cents" => 0, "seat_count" => 5,
                       "billing_cycle_start" => open_start.iso8601,
                       "closed_cycles" => [
                         { "billing_cycle_start" => closed_start.iso8601, "included_spend_cents" => 67.0,
                           "overage_spend_cents" => 0.0, "overall_spend_cents" => 67.0 }
                       ] })
    end

    it "persists the closed cycle next to the open one, idempotently" do
      project
      count_after_first = BillingLineItem.count
      project

      pool_rows = BillingLineItem.by_billing_model("pool")
      closed_rows = pool_rows.where(period_start: closed_start...open_start)
      expect(BillingLineItem.count).to eq(count_after_first)
      expect(closed_rows.minimum(:period_start)).to eq(closed_start)
      expect(closed_rows.sum(:cost_usd)).to be_within(0.000001).of(0.67)
      expect(pool_rows.where(period_start: open_start..).sum(:cost_usd)).to eq(0.0)
    end
  end

  context "when the source events of a projected day were purged (retention)" do
    before do
      create(:tool_event, organization: organization, user: user, tool_name: "anthropic_api",
             event_type: "completion", model: "claude-3-5-sonnet-20241022",
             tokens_in: 1000, tokens_out: 200, cost_usd: 7.0,
             occurred_at: (today - 10).to_time(:utc) + 12.hours)
    end

    it "keeps the usage row projected before the purge" do
      project
      ToolEvent.where(organization: organization).delete_all
      project

      expect(BillingLineItem.by_billing_model("usage").sum(:cost_usd)).to eq(7.0)
    end
  end
end
