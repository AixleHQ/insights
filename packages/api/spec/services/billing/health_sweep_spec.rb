# frozen_string_literal: true

require "rails_helper"

RSpec.describe Billing::HealthSweep do
  let(:organization) { create(:organization) }
  let(:member) { create(:user) }
  let(:today) { Date.current }

  before { create(:organization_membership, user: member, organization: organization, role: "member") }

  subject(:sweep) { described_class.new(organization: organization) }

  describe "negative_cost" do
    it "records a critical anomaly for a negative-cost row and resolves when it clears" do
      row = create(:billing_line_item, :usage, organization: organization, user: member,
                                               cost_usd: 5.0, period_start: today, period_end: today)
      row.update_column(:cost_usd, -5.0) # bypass validation: models how bad provider data lands
      sweep.call
      anomaly = BillingAnomaly.for_organization(organization).by_kind("negative_cost").active.first
      expect(anomaly).to be_present
      expect(anomaly.severity).to eq("critical")

      row.update_column(:cost_usd, 5.0)
      described_class.new(organization: organization).call
      expect(BillingAnomaly.by_kind("negative_cost").active).to be_empty
    end
  end

  describe "invoice precedence (US 24)" do
    it "ignores a connector seat row superseded by an invoice seat row" do
      connector = create(:billing_line_item, :seat, organization: organization, provider: "anthropic",
                         period_start: today.beginning_of_month, period_end: today.end_of_month,
                         metadata: { "source" => "connector_config" })
      connector.update_column(:cost_usd, -5.0)
      # Dated the 2nd so its idempotency key differs from the connector row (same org/provider/seat).
      invoice_day = today.beginning_of_month + 1
      create(:billing_line_item, :seat, organization: organization, provider: "anthropic", period_grain: "day",
             period_start: invoice_day, period_end: invoice_day,
             metadata: { "source" => "email_invoice" })

      sweep.call

      expect(BillingAnomaly.for_organization(organization).by_kind("negative_cost").active).to be_empty
    end
  end

  describe "orphan_user" do
    it "flags usage attributed to a non-member and clears once membership exists" do
      orphan = create(:user)
      create(:billing_line_item, :usage, organization: organization, user: orphan,
                                         cost_usd: 12.0, period_start: today, period_end: today)
      sweep.call
      anomaly = BillingAnomaly.by_kind("orphan_user").active.find_by(scope_id: orphan.id.to_s)
      expect(anomaly).to be_present

      create(:organization_membership, user: orphan, organization: organization, role: "member")
      described_class.new(organization: organization).call
      expect(BillingAnomaly.by_kind("orphan_user").active.find_by(scope_id: orphan.id.to_s)).to be_nil
    end
  end

  describe "daily_spike" do
    it "flags a user whose latest day is >3x their baseline" do
      # Baseline days ~1 each, latest day 20 => ratio 20x.
      create(:billing_line_item, :usage, organization: organization, user: member, model: "m1",
                                         cost_usd: 1.0, period_start: today - 2, period_end: today - 2)
      create(:billing_line_item, :usage, organization: organization, user: member, model: "m2",
                                         cost_usd: 1.0, period_start: today - 1, period_end: today - 1)
      create(:billing_line_item, :usage, organization: organization, user: member, model: "m3",
                                         cost_usd: 20.0, period_start: today, period_end: today)

      sweep.call
      anomaly = BillingAnomaly.by_kind("daily_spike").active.find_by(scope_id: member.id.to_s)
      expect(anomaly).to be_present
      expect(anomaly.detail["ratio"]).to be > 3.0
    end
  end

  describe "unattributed_share" do
    it "flags when nil-user usage exceeds the share threshold" do
      create(:billing_line_item, :usage, organization: organization, user: member,
                                         cost_usd: 50.0, period_start: today, period_end: today)
      create(:billing_line_item, :usage, organization: organization, user: nil, model: "pool",
                                         cost_usd: 50.0, period_start: today, period_end: today)

      sweep.call
      expect(BillingAnomaly.by_kind("unattributed_share").active).to be_present
    end
  end

  describe "billed_vs_derived_divergence" do
    it "flags a provider whose reconciliation status is fail" do
      # Invoice 100 but our estimate was only 50 => +50% variance => fail.
      create(:billing_line_item, :usage, organization: organization, provider: "anthropic", model: "billed-m",
                                         cost_source: "billed", cost_usd: 100.0, estimated_cost_usd: 50.0,
                                         period_start: today, period_end: today)

      sweep.call
      anomaly = BillingAnomaly.by_kind("billed_vs_derived_divergence").active.find_by(scope_id: "anthropic")
      expect(anomaly).to be_present
    end

    # WAL §7a: a billed-only provider whose invoice equals its own estimate must NOT
    # raise a spurious divergence anomaly (the old bucket-diff read it as 100% variance).
    it "does not flag a billed-only provider whose invoice matches its estimate" do
      create(:billing_line_item, :usage, organization: organization, provider: "openai", model: "gpt-4o",
                                         cost_source: "billed", cost_usd: 0.0093, estimated_cost_usd: 0.0093,
                                         period_start: today, period_end: today)

      sweep.call
      expect(BillingAnomaly.by_kind("billed_vs_derived_divergence").active.find_by(scope_id: "openai")).to be_nil
    end
  end

  describe "idempotency" do
    it "does not duplicate active anomalies on re-run" do
      create(:billing_line_item, :usage, organization: organization, user: create(:user),
                                         cost_usd: 12.0, period_start: today, period_end: today)
      sweep.call
      described_class.new(organization: organization).call

      expect(BillingAnomaly.by_kind("orphan_user").active.count).to eq(1)
    end
  end
end
