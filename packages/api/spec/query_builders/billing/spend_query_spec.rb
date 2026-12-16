# frozen_string_literal: true

require "rails_helper"

RSpec.describe Billing::SpendQuery do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:today) { Date.current }

  subject(:query) do
    described_class.new(organization: organization, start_date: today - 7, end_date: today)
  end

  describe "#summary" do
    before do
      create(:billing_line_item, :usage, organization: organization, user: user,
                                          cost_usd: 10.0, cost_source: "derived", period_start: today, period_end: today)
      create(:billing_line_item, :seat, organization: organization,
                                        cost_usd: 40.0, cost_source: "billed", period_start: today, period_end: today)
      create(:billing_line_item, :usage, organization: organization, provider: "openai",
                                         cost_usd: 5.0, cost_source: "billed", period_start: today, period_end: today)
    end

    it "splits total into billed vs derived and by billing_model" do
      result = query.summary

      expect(result[:total_cost_usd]).to eq(55.0)
      expect(result[:billed_cost_usd]).to eq(45.0)
      expect(result[:derived_cost_usd]).to eq(10.0)
      expect(result[:by_billing_model]).to eq("usage" => 15.0, "seat" => 40.0)
    end

    it "reports the metered token-rate estimate and the accrued (derived) lane distinctly" do
      result = query.summary

      # AI usage · tokens × rate = the derived (estimate) share of the metered lane only.
      # The 5.0 billed usage row is a real invoice line and belongs to billed_cost_usd, not
      # here — otherwise the card would fold billed spend into the token estimate.
      expect(result[:usage_cost_usd]).to eq(10.0)
      # Accrued = the derived/estimate lane, an accrual of consumption, not a forecast.
      expect(result[:accrued_cost_usd]).to eq(10.0)
      # Billed and the usage estimate are distinct lenses; never assume billed == usage.
      expect(result[:usage_cost_usd]).not_to eq(result[:billed_cost_usd])
    end

    it "exposes coverage by person and by project" do
      result = query.summary

      # Person coverage excludes the openai usage row (no user_id): (55 - 5) / 55.
      expect(result[:coverage_by_person]).to eq(0.9091)
      # Project coverage excludes both usage rows (no project_id): (55 - 15) / 55.
      expect(result[:coverage_by_project]).to eq(0.7273)
      expect(result[:coverage_ratio]).to eq(result[:coverage_by_person])
    end

    it "ignores rows outside the date range" do
      create(:billing_line_item, :usage, organization: organization,
                                         cost_usd: 999.0, period_start: today - 30, period_end: today - 30)

      expect(query.summary[:total_cost_usd]).to eq(55.0)
    end

    # AIX-831: nil bounds mean a true unbounded "All Time" aggregate, not a silent
    # 30-day window. The out-of-window 999.0 row MUST be included, so the unbounded total is
    # never smaller than any bounded sub-window inside it.
    it "treats nil bounds as unbounded and includes rows outside any sub-window" do
      create(:billing_line_item, :usage, organization: organization,
                                         cost_usd: 999.0, period_start: today - 30, period_end: today - 30)

      unbounded = described_class.new(organization: organization, start_date: nil, end_date: nil)

      expect(unbounded.summary[:total_cost_usd]).to eq(1054.0)
      expect(unbounded.summary[:total_cost_usd]).to be >= query.summary[:total_cost_usd]
    end

    # AIX-831 edge case: a single bound is a half-open window, never an empty result.
    context "with only one date bound" do
      before do
        create(:billing_line_item, :usage, organization: organization,
                                           cost_usd: 999.0, period_start: today - 30, period_end: today - 30)
      end

      it "returns rows from start_date onward when end_date is nil" do
        start_only = described_class.new(organization: organization, start_date: today - 5, end_date: nil)

        expect(start_only.summary[:total_cost_usd]).to eq(55.0)
      end

      it "returns rows up to end_date when start_date is nil" do
        end_only = described_class.new(organization: organization, start_date: nil, end_date: today - 10)

        expect(end_only.summary[:total_cost_usd]).to eq(999.0)
      end
    end

    it "ignores rows from other organizations" do
      other = create(:organization)
      create(:billing_line_item, :usage, organization: other, cost_usd: 999.0,
                                         period_start: today, period_end: today)

      expect(query.summary[:total_cost_usd]).to eq(55.0)
    end

    it "splits each lane into invoiced (billed) vs accrued (derived estimate)" do
      ledger = query.summary[:billing_model_ledger]

      # Metered lane: 5.0 billed usage (openai) invoiced, 10.0 derived usage accrued.
      expect(ledger["metered"]).to eq(invoiced_usd: 5.0, accrued_usd: 10.0)
      # Fixed lane: the 40.0 seat is billed; nothing derived.
      expect(ledger["fixed"]).to eq(invoiced_usd: 40.0, accrued_usd: 0.0)
    end
  end

  describe "conservation invariant" do
    let(:other_user) { create(:user) }

    before do
      create(:billing_line_item, :usage, organization: organization, user: user,
                                         cost_usd: 15.0, period_start: today, period_end: today)
      create(:billing_line_item, :usage, organization: organization, user: other_user,
                                         cost_usd: 5.0, period_start: today, period_end: today)
      # Unattributed usage (no user).
      create(:billing_line_item, :usage, organization: organization, user: nil,
                                         cost_usd: 3.0, period_start: today, period_end: today)
      # Org-level: seat + cloud_cost.
      create(:billing_line_item, :seat, organization: organization,
                                        cost_usd: 40.0, period_start: today, period_end: today)
      create(:billing_line_item, :cloud_cost, organization: organization,
                                              cost_usd: 7.0, period_start: today, period_end: today)
    end

    it "ties Σ(by_user) + unattributed + org_level to the total to the cent" do
      summary = query.summary
      by_user_total = query.by_user.sum { |row| row[:cost_usd] }

      expect(summary[:unattributed_cost_usd]).to eq(3.0)
      expect(summary[:org_level_cost_usd]).to eq(47.0)
      expect(by_user_total + summary[:unattributed_cost_usd] + summary[:org_level_cost_usd])
        .to be_within(0.01).of(summary[:total_cost_usd])
    end

    it "publishes coverage_ratio = (total - unattributed) / total in [0,1]" do
      summary = query.summary

      # total 70.0, unattributed 3.0 -> (70 - 3) / 70 = 0.9571
      expect(summary[:total_cost_usd]).to eq(70.0)
      expect(summary[:coverage_ratio]).to eq(0.9571)
      expect(summary[:coverage_ratio]).to be_between(0.0, 1.0)
    end
  end

  describe "#summary coverage_ratio edge cases" do
    it "is 1.0 when every dollar has a home (no unattributed)" do
      create(:billing_line_item, :usage, organization: organization, user: user,
                                         cost_usd: 20.0, period_start: today, period_end: today)
      create(:billing_line_item, :seat, organization: organization,
                                        cost_usd: 30.0, period_start: today, period_end: today)

      expect(query.summary[:coverage_ratio]).to eq(1.0)
    end

    it "is nil when there is no spend (never a fabricated 1.0)" do
      empty = described_class.new(organization: create(:organization), start_date: today - 7, end_date: today)

      expect(empty.summary[:coverage_ratio]).to be_nil
    end
  end

  describe "#pool_vs_overage (AIX-719)" do
    before do
      create(:billing_line_item, :pool, organization: organization,
                                        cost_usd: 75.0, period_start: today, period_end: today)
      create(:billing_line_item, :overage, organization: organization,
                                           cost_usd: 25.0, period_start: today, period_end: today)
    end

    it "splits committed pool from on-demand overage" do
      result = query.pool_vs_overage

      expect(result[:pool_cost_usd]).to eq(75.0)
      expect(result[:overage_cost_usd]).to eq(25.0)
    end

    it "is surfaced on #summary and zero when absent" do
      expect(query.summary[:pool_vs_overage]).to eq(pool_cost_usd: 75.0, overage_cost_usd: 25.0)

      empty = described_class.new(organization: create(:organization), start_date: today - 7, end_date: today)
      expect(empty.summary[:pool_vs_overage]).to eq(pool_cost_usd: 0.0, overage_cost_usd: 0.0)
    end

    it "counts pool + overage as org-level so conservation still holds" do
      create(:billing_line_item, :usage, organization: organization, user: user,
                                         cost_usd: 10.0, period_start: today, period_end: today)
      summary = query.summary
      by_user_total = query.by_user.sum { |row| row[:cost_usd] }

      # pool 75 + overage 25 are org-level; usage 10 is per-user; nothing unattributed.
      expect(summary[:org_level_cost_usd]).to eq(100.0)
      expect(by_user_total + summary[:unattributed_cost_usd] + summary[:org_level_cost_usd])
        .to be_within(0.01).of(summary[:total_cost_usd])
      expect(summary[:total_cost_usd]).to eq(110.0)
    end
  end

  describe "#at_api_rates (C5, AIX-719)" do
    it "reprices consumed tokens at list rates and reports the fixed-plan saving" do
      # A fixed seat (invoiced 5) whose tokens, at API rates, would cost more → positive saving.
      create(:billing_line_item, :seat, :with_cache_tokens, organization: organization,
             model: "claude-sonnet-4", cost_usd: 5.0, tokens_in: 1_000_000, tokens_out: 500_000,
             cache_read_tokens: 0, cache_write_tokens: 0, period_start: today, period_end: today)

      summary = query.summary
      repriced = ModelPricingService.calculate_cost(
        tokens_in: 1_000_000, tokens_out: 500_000, model: "claude-sonnet-4",
        cache_read_tokens: 0, cache_write_tokens: 0, organization: organization
      )[:total_cost]

      expect(summary[:at_api_rates_usd]).to be_within(0.01).of(repriced)
      expect(summary[:pool_vs_api_savings_usd]).to be_within(0.01).of(repriced - 5.0)
    end

    it "floors the saving at zero when the fixed invoice exceeds API rates" do
      create(:billing_line_item, :seat, :with_cache_tokens, organization: organization,
             model: "claude-sonnet-4", cost_usd: 9_999.0, tokens_in: 100, tokens_out: 100,
             cache_read_tokens: 0, cache_write_tokens: 0, period_start: today, period_end: today)

      expect(query.summary[:pool_vs_api_savings_usd]).to eq(0.0)
    end
  end

  describe "#unattributed_by_bucket (AIX-719)" do
    before do
      create(:billing_line_item, :usage, organization: organization, user: nil,
             cost_usd: 30.0, period_start: today, period_end: today,
             model: "claude-sonnet-4", metadata: { "attribution" => "pooled" })
      create(:billing_line_item, :usage, organization: organization, user: nil,
             cost_usd: 12.0, period_start: today, period_end: today,
             model: "claude-opus-4", metadata: { "attribution" => "untracked" })
      # A null-user row with no attribution hint defaults to __Pooled__.
      create(:billing_line_item, :usage, organization: organization, user: nil,
             cost_usd: 8.0, period_start: today, period_end: today,
             model: "gpt-4o", metadata: {})
    end

    it "partitions the unattributed total into named buckets" do
      result = query.unattributed_by_bucket

      expect(result["__Pooled__"]).to eq(38.0)     # 30 explicit + 8 defaulted
      expect(result["__Untracked__"]).to eq(12.0)
      expect(result["__Deleted__"]).to eq(0.0)
    end

    it "guarantees the partition: Σ buckets == unattributed_cost_usd" do
      summary = query.summary
      bucket_sum = summary[:unattributed_by_bucket].values.sum

      expect(bucket_sum).to be_within(0.0001).of(summary[:unattributed_cost_usd])
      expect(summary[:unattributed_cost_usd]).to eq(50.0)
    end

    it "is all zeros when there is no unattributed spend" do
      empty = described_class.new(organization: create(:organization), start_date: today - 7, end_date: today)

      expect(empty.unattributed_by_bucket).to eq("__Untracked__" => 0.0, "__Pooled__" => 0.0, "__Deleted__" => 0.0)
    end
  end

  describe "#summary mappable slice (AIX-719)" do
    it "exposes mappable_cost_usd equal to the __Untracked__ bucket without changing the total" do
      create(:billing_line_item, :usage, organization: organization, user: nil,
             cost_usd: 30.0, period_start: today, period_end: today,
             model: "claude-sonnet-4", metadata: { "attribution" => "pooled" })
      create(:billing_line_item, :usage, organization: organization, user: nil,
             cost_usd: 12.0, period_start: today, period_end: today,
             model: "claude-opus-4", metadata: { "attribution" => "untracked" })

      summary = query.summary
      expect(summary[:mappable_cost_usd]).to eq(summary[:unattributed_by_bucket]["__Untracked__"])
      expect(summary[:mappable_cost_usd]).to eq(12.0)
      expect(summary[:total_cost_usd]).to eq(42.0)
    end

    it "counts distinct unresolved actor identifiers behind the mappable spend" do
      create(:tool_event, organization: organization, user: nil, tool_name: "anthropic_api",
             model: "claude-3-5-sonnet", cost_usd: 5.0,
             metadata: { "identity_arn" => "arn/jane" }, occurred_at: today.to_time(:utc) - 1.hour)
      create(:tool_event, organization: organization, user: nil, tool_name: "anthropic_api",
             model: "claude-3-5-sonnet", cost_usd: 2.0,
             metadata: { "identity_arn" => "arn/bob" }, occurred_at: today.to_time(:utc) - 1.hour)

      expect(query.summary[:unmapped_actor_count]).to eq(2)
    end

    it "reports zero mappable and zero actors when nothing is unattributed" do
      empty = described_class.new(organization: create(:organization), start_date: today - 7, end_date: today)

      expect(empty.summary[:mappable_cost_usd]).to eq(0.0)
      expect(empty.summary[:unmapped_actor_count]).to eq(0)
    end
  end

  describe "#seat_waste (AIX-719)" do
    it "aggregates dead-seat waste stamped on fixed seat/pool rows" do
      create(:billing_line_item, :seat, organization: organization,
             cost_usd: 200.0, period_start: today, period_end: today,
             metadata: { "dead_seats" => 4, "waste_usd" => 80.0 })
      create(:billing_line_item, :pool, organization: organization,
             cost_usd: 75.0, period_start: today, period_end: today,
             metadata: { "dead_seats" => 1, "waste_usd" => 15.0 })

      result = query.seat_waste
      expect(result[:dead_seats]).to eq(5)
      expect(result[:waste_usd]).to eq(95.0)
    end

    it "is zero when no row carries a waste signal" do
      create(:billing_line_item, :seat, organization: organization,
             cost_usd: 200.0, period_start: today, period_end: today)

      expect(query.seat_waste).to eq(dead_seats: 0, waste_usd: 0.0)
    end
  end

  describe "project conservation invariant" do
    let(:project_a) { create(:project, organization: organization) }
    let(:project_b) { create(:project, organization: organization) }

    before do
      create(:billing_line_item, :usage, organization: organization, project: project_a,
                                         cost_usd: 12.0, period_start: today, period_end: today)
      create(:billing_line_item, :usage, organization: organization, project: project_b,
                                         cost_usd: 8.0, period_start: today, period_end: today)
      # Usage with no project.
      create(:billing_line_item, :usage, organization: organization, project: nil,
                                         cost_usd: 4.0, period_start: today, period_end: today)
      # Org-level: seat + cloud_cost (project-less by nature).
      create(:billing_line_item, :seat, organization: organization,
                                        cost_usd: 40.0, period_start: today, period_end: today)
      create(:billing_line_item, :cloud_cost, organization: organization,
                                              cost_usd: 6.0, period_start: today, period_end: today)
    end

    it "ties Σ(by_project) + no_project + org_level to the total to the cent" do
      summary = query.summary
      by_project_total = query.by_project.sum { |row| row[:cost_usd] }

      expect(summary[:no_project_cost_usd]).to eq(4.0)
      expect(summary[:org_level_cost_usd]).to eq(46.0)
      expect(by_project_total + summary[:no_project_cost_usd] + summary[:org_level_cost_usd])
        .to be_within(0.01).of(summary[:total_cost_usd])
    end

    it "#by_project returns per-project usage joined to project name/slug, sorted by cost" do
      result = query.by_project

      expect(result.map { |r| r[:project_id] }).to eq([ project_a.id, project_b.id ])
      expect(result.first).to include(project_id: project_a.id, name: project_a.name, slug: project_a.slug, cost_usd: 12.0)
    end

    it "#by_project excludes seat/cloud (org-level) and nil-project usage" do
      expect(query.by_project.sum { |r| r[:cost_usd] }).to eq(20.0)
    end

    it "#by_project splits billed vs usage and carries token totals, mirroring by_user" do
      create(:billing_line_item, :usage, organization: organization, project: project_a,
                                         provider: "openai", model: "gpt-4o",
                                         cost_source: "billed", cost_usd: 5.0,
                                         tokens_in: 100, tokens_out: 40, period_start: today, period_end: today)

      row = query.by_project.find { |r| r[:project_id] == project_a.id }

      # project_a: 12.0 derived + 5.0 billed = 17.0 total.
      expect(row[:cost_usd]).to eq(17.0)
      expect(row[:billed_cost_usd]).to eq(5.0)
      expect(row[:usage_cost_usd]).to eq(12.0)
      # Tokens sum across the project's rows: derived (12_000/3_400) + billed (100/40).
      expect(row[:tokens_in]).to eq(12_100)
      expect(row[:tokens_out]).to eq(3_440)
    end

    it "#by_project derives project_source from the dominant tool_events tool_name" do
      create(:tool_event, organization: organization, project: project_a, tool_name: "anthropic_api",
                          occurred_at: today.to_time)
      create(:tool_event, organization: organization, project: project_a, tool_name: "anthropic_api",
                          occurred_at: today.to_time)
      create(:tool_event, organization: organization, project: project_a, tool_name: "cursor",
                          occurred_at: today.to_time)

      row = query.by_project.find { |r| r[:project_id] == project_a.id }
      expect(row[:project_source]).to eq("anthropic_api")
    end

    it "#by_project leaves project_source nil when the project has no tool_events" do
      row = query.by_project.find { |r| r[:project_id] == project_b.id }
      expect(row[:project_source]).to be_nil
    end
  end

  describe "#unattributed_breakdown" do
    before do
      create(:billing_line_item, :usage, organization: organization, user: user,
                                         cost_usd: 15.0, period_start: today, period_end: today)
      create(:billing_line_item, :usage, organization: organization, user: nil, provider: "anthropic",
                                         model: "claude-sonnet-4", cost_usd: 8.0, period_start: today, period_end: today)
      create(:billing_line_item, :usage, organization: organization, user: nil, provider: "openai",
                                         model: "gpt-4o", cost_usd: 2.0, period_start: today, period_end: today)
    end

    it "returns only nil-user usage rows grouped by provider/model, sorted by cost" do
      result = query.unattributed_breakdown

      expect(result.length).to eq(2)
      expect(result.first).to include(provider: "anthropic", model: "claude-sonnet-4", cost_usd: 8.0, line_item_count: 1)
      expect(result.map { |r| r[:cost_usd] }).to eq([ 8.0, 2.0 ])
    end
  end

  describe "#reconciliation" do
    it "computes per-provider variance of the invoice against the row estimate" do
      # anthropic: billed 100 with estimate 90 => +10, +10% => warn.
      create(:billing_line_item, :usage, organization: organization, provider: "anthropic", model: "claude-opus-4",
                                         cost_source: "billed", cost_usd: 100.0, estimated_cost_usd: 90.0,
                                         period_start: today, period_end: today)
      # openai: billed 100 with estimate 100 => 0% => ok (even with no separate derived row).
      create(:billing_line_item, :usage, organization: organization, provider: "openai", model: "gpt-4o",
                                         cost_source: "billed", cost_usd: 100.0, estimated_cost_usd: 100.0,
                                         period_start: today, period_end: today)
      # cursor: billed 100 with estimate 50 => +50% => fail.
      create(:billing_line_item, :usage, organization: organization, provider: "cursor", model: "auto",
                                         cost_source: "billed", cost_usd: 100.0, estimated_cost_usd: 50.0,
                                         period_start: today, period_end: today)

      result = query.reconciliation.index_by { |r| r[:provider] }

      expect(result["anthropic"]).to include(billed_cost_usd: 100.0, variance_usd: 10.0, variance_pct: 10.0, status: "warn")
      expect(result["openai"]).to include(variance_usd: 0.0, variance_pct: 0.0, status: "ok")
      expect(result["cursor"]).to include(variance_usd: 50.0, variance_pct: 50.0, status: "fail")
    end

    # WAL §7a regression: a billed-only provider whose invoice exactly equals its own
    # token estimate must reconcile to `ok`, not the false `fail` the old billed-bucket
    # vs derived-bucket diff produced (derived bucket was 0 -> 100% variance).
    it "reconciles a billed-only provider to ok when the invoice matches its estimate" do
      create(:billing_line_item, :usage, organization: organization, provider: "openai", model: "gpt-4o",
                                         cost_source: "billed", cost_usd: 0.0093, estimated_cost_usd: 0.0093,
                                         period_start: today, period_end: today)

      row = query.reconciliation.find { |r| r[:provider] == "openai" }

      expect(row[:billed_cost_usd]).to eq(0.0093)
      expect(row[:derived_cost_usd]).to eq(0.0)
      expect(row[:variance_usd]).to eq(0.0)
      expect(row[:variance_pct]).to eq(0.0)
      expect(row[:status]).to eq("ok")
    end

    it "still flags a genuine divergence on a billed-only provider" do
      # Invoice 0.02 but our estimate was only 0.01 => +50% => fail (real variance, not noise).
      create(:billing_line_item, :usage, organization: organization, provider: "openai", model: "gpt-4o",
                                         cost_source: "billed", cost_usd: 0.02, estimated_cost_usd: 0.01,
                                         period_start: today, period_end: today)

      row = query.reconciliation.find { |r| r[:provider] == "openai" }

      expect(row[:variance_usd]).to eq(0.01)
      expect(row[:variance_pct]).to eq(50.0)
      expect(row[:status]).to eq("fail")
    end

    it "handles a provider mixing billed and separate derived rows" do
      # billed invoice 100 (estimate 100 on the row) + a separate derived-only row of 20.
      # Estimate side = 100 (billed row) + 20 (derived) = 120; billed = 100 => -20 => -20% => fail.
      create(:billing_line_item, :usage, organization: organization, provider: "openai", model: "gpt-4o",
                                         cost_source: "billed", cost_usd: 100.0, estimated_cost_usd: 100.0,
                                         period_start: today, period_end: today)
      create(:billing_line_item, :usage, organization: organization, provider: "openai", model: "gpt-4o-mini",
                                         cost_source: "derived", cost_usd: 20.0, estimated_cost_usd: 20.0,
                                         period_start: today, period_end: today)

      row = query.reconciliation.find { |r| r[:provider] == "openai" }

      expect(row[:billed_cost_usd]).to eq(100.0)
      expect(row[:derived_cost_usd]).to eq(20.0)
      expect(row[:variance_usd]).to eq(-20.0)
      expect(row[:variance_pct]).to eq(-20.0)
    end

    # Fixed seats carry no per-token estimate (estimated_cost_usd is nil). They must fall
    # back to their own cost and add zero variance, never a spurious fail.
    it "treats a fixed seat with no estimate as reconciled (zero variance)" do
      create(:billing_line_item, :seat, organization: organization, provider: "cursor",
                                        cost_source: "billed", cost_usd: 240.0, estimated_cost_usd: nil,
                                        period_start: today, period_end: today)

      row = query.reconciliation.find { |r| r[:provider] == "cursor" }

      expect(row[:billed_cost_usd]).to eq(240.0)
      expect(row[:variance_usd]).to eq(0.0)
      expect(row[:status]).to eq("ok")
    end

    it "preserves the Bedrock cloud-cost variance path (billed CUR vs derived estimate)" do
      # cloud_cost trait: billed 100, estimate 92.50 => +7.5 => +7.5% => warn.
      create(:billing_line_item, :cloud_cost, organization: organization, provider: "bedrock",
                                              period_start: today, period_end: today)

      row = query.reconciliation.find { |r| r[:provider] == "bedrock" }

      expect(row[:billed_cost_usd]).to eq(100.0)
      expect(row[:variance_usd]).to eq(7.5)
      expect(row[:variance_pct]).to eq(7.5)
      expect(row[:status]).to eq("warn")
    end

    it "returns nil variance_pct (not a fabricated 0%) when billed cost is zero" do
      create(:billing_line_item, :usage, organization: organization, provider: "gemini",
                                         cost_source: "derived", cost_usd: 25.0, period_start: today, period_end: today)

      row = query.reconciliation.find { |r| r[:provider] == "gemini" }

      expect(row[:billed_cost_usd]).to eq(0.0)
      expect(row[:variance_pct]).to be_nil
      expect(row[:status]).to eq("ok")
    end
  end

  describe "Anthropic seat + usage lanes (AIX-719)" do
    # claude.ai seat fee (billing_model seat, fixed lane) and API usage (billing_model
    # usage, metered lane) are separate lanes that sum without overlap, matching the
    # Anthropic invoice structure. No dollar is counted in both.
    before do
      create(:billing_line_item, :seat, organization: organization, provider: "anthropic",
                                        billing_model: "seat", cost_usd: 360.0, native_unit: "seats",
                                        period_start: today, period_end: today)
      create(:billing_line_item, :usage, organization: organization, provider: "anthropic",
                                         cost_usd: 15.0, cost_source: "derived",
                                         period_start: today, period_end: today)
    end

    it "keeps the seat fee in the fixed lane and usage in the metered lane" do
      summary = query.summary

      expect(summary[:total_cost_usd]).to eq(375.0)
      # Seat is org-level/fixed; usage is the metered lane. No overlap.
      expect(summary[:org_level_cost_usd]).to eq(360.0)
      expect(summary[:usage_cost_usd]).to eq(15.0)
      expect(summary[:by_billing_model]).to eq("seat" => 360.0, "usage" => 15.0)
    end

    it "carries the seat fee in the trend fixed lane, apart from consumption" do
      row = query.trend.find { |r| r[:date] == today.iso8601 }

      expect(row[:fixed_cost_usd]).to eq(360.0)
      expect(row[:derived_cost_usd]).to eq(15.0)
    end
  end

  describe "#by_provider" do
    before do
      create(:billing_line_item, :usage, organization: organization, provider: "anthropic",
                                         cost_usd: 30.0, period_start: today, period_end: today)
      create(:billing_line_item, :seat, organization: organization, provider: "cursor",
                                        cost_usd: 100.0, period_start: today, period_end: today)
    end

    it "groups by provider sorted by cost descending" do
      result = query.by_provider

      expect(result.map { |r| r[:provider] }).to eq(%w[cursor anthropic])
      expect(result.first).to include(provider: "cursor", cost_usd: 100.0, line_item_count: 1)
    end

    it "carries provider-truth billed/usage split, tokens, and the billing_model set" do
      by_provider = query.by_provider.index_by { |r| r[:provider] }

      # Anthropic usage is a derived (estimate) row: it lands in usage, not billed, and carries tokens.
      anthropic = by_provider["anthropic"]
      expect(anthropic[:usage_cost_usd]).to eq(30.0)
      expect(anthropic[:billed_cost_usd]).to eq(0.0)
      expect(anthropic[:tokens_in]).to eq(12_000)
      expect(anthropic[:tokens_out]).to eq(3_400)
      expect(anthropic[:billing_models]).to eq(%w[usage])

      # Cursor is a billed seat: it lands in billed, and its plan set marks it fixed.
      cursor = by_provider["cursor"]
      expect(cursor[:billed_cost_usd]).to eq(100.0)
      expect(cursor[:usage_cost_usd]).to eq(0.0)
      expect(cursor[:billing_models]).to eq(%w[seat])
    end

    it "narrows to a single vendor when a provider filter is given" do
      scoped = described_class.new(
        organization: organization, start_date: today - 7, end_date: today, provider: "anthropic"
      )
      result = scoped.by_provider

      expect(result.map { |r| r[:provider] }).to eq(%w[anthropic])
      expect(result.first[:usage_cost_usd]).to eq(30.0)
    end
  end

  describe "#by_model" do
    before do
      create(:billing_line_item, :usage, organization: organization, model: "claude-sonnet-4",
                                         cost_usd: 20.0, tokens_in: 100, tokens_out: 50, period_start: today, period_end: today)
      create(:billing_line_item, :seat, organization: organization, model: nil,
                                        cost_usd: 100.0, period_start: today, period_end: today)
    end

    it "returns only rows with a model, with token totals" do
      result = query.by_model

      expect(result.length).to eq(1)
      expect(result.first).to include(model: "claude-sonnet-4", cost_usd: 20.0, tokens_in: 100, tokens_out: 50)
    end

    it "splits each model's cost into the billed invoice and the derived estimate" do
      create(:billing_line_item, :usage, organization: organization, model: "claude-sonnet-4", provider: "openai",
                                         cost_usd: 8.0, cost_source: "billed", period_start: today, period_end: today)

      row = query.by_model.find { |r| r[:model] == "claude-sonnet-4" }

      expect(row[:cost_usd]).to eq(28.0)
      expect(row[:billed_cost_usd]).to eq(8.0)
      expect(row[:usage_cost_usd]).to eq(20.0)
    end

    it "surfaces cached/uncached input split from token_breakdown and per-model request count" do
      create(:billing_line_item, :usage, :with_cache_tokens, organization: organization, model: "claude-opus-4",
                                         cost_usd: 12.0, tokens_in: 3_000, tokens_out: 500,
                                         cache_read_tokens: 9_000, period_start: today, period_end: today)
      create(:tool_event, organization: organization, model: "claude-opus-4", occurred_at: today.noon)
      create(:tool_event, organization: organization, model: "claude-opus-4", occurred_at: today.noon)

      row = query.by_model.find { |r| r[:model] == "claude-opus-4" }

      expect(row[:input_cached]).to eq(9_000)
      expect(row[:input_uncached]).to eq(3_000)
      expect(row[:requests]).to eq(2)
    end

    context "with no dates (All Time)" do
      let(:unbounded) { described_class.new(organization: organization, start_date: nil, end_date: nil) }

      it "bounds event-plane request counts to the earliest line item period while keeping spend All Time" do
        create(:billing_line_item, :usage, organization: organization, model: "claude-opus-4",
                                           cost_usd: 12.0, period_start: today - 10, period_end: today - 10)
        create(:tool_event, organization: organization, model: "claude-opus-4", occurred_at: (today - 10).noon)
        create(:tool_event, organization: organization, model: "claude-opus-4", occurred_at: (today - 200).noon)

        row = unbounded.by_model.find { |r| r[:model] == "claude-opus-4" }

        expect(row[:cost_usd]).to eq(12.0)
        expect(row[:requests]).to eq(1)
      end

      it "caps the event window at the hard maximum when line items reach further back" do
        create(:billing_line_item, :usage, organization: organization, model: "claude-opus-4",
                                           cost_usd: 7.0, period_start: today - 400, period_end: today - 400)
        create(:billing_line_item, :usage, organization: organization, model: "claude-opus-4",
                                           cost_usd: 3.0, period_start: today, period_end: today)
        create(:tool_event, organization: organization, model: "claude-opus-4", occurred_at: (today - 200).noon)
        create(:tool_event, organization: organization, model: "claude-opus-4", occurred_at: (today - 5).noon)

        row = unbounded.by_model.find { |r| r[:model] == "claude-opus-4" }

        expect(row[:cost_usd]).to eq(10.0)
        expect(row[:requests]).to eq(1)
      end

      it "falls back to the hard maximum window when there are no line items" do
        create(:tool_event, organization: organization, model: "claude-opus-4", occurred_at: (today - 200).noon)

        expect(unbounded.send(:request_count_by_model)).to eq({})
      end
    end

    it "no longer includes forecast_tokens (removed per spec §6 #13)" do
      row = query.by_model.find { |r| r[:model] == "claude-sonnet-4" }

      expect(row).not_to have_key(:forecast_tokens)
    end
  end

  describe "premium tier" do
    before do
      create(:billing_line_item, :usage, organization: organization, model: "claude-opus-4",
                                         cost_usd: 30.0, period_start: today, period_end: today)
      create(:billing_line_item, :usage, organization: organization, model: "claude-sonnet-4",
                                         cost_usd: 10.0, period_start: today, period_end: today)
    end

    it "#summary reports premium_cost_usd and premium_pct over total" do
      result = query.summary

      expect(result[:premium_cost_usd]).to eq(30.0)
      expect(result[:premium_pct]).to eq(75.0)
    end

    it "#by_model flags each row's tier via the single classifier" do
      by_model = query.by_model.index_by { |r| r[:model] }

      expect(by_model["claude-opus-4"][:premium]).to be(true)
      expect(by_model["claude-sonnet-4"][:premium]).to be(false)
    end

    it "premium + standard reconcile to the model-bearing total (no leakage)" do
      premium = query.summary[:premium_cost_usd]
      model_total = query.by_model.sum { |r| r[:cost_usd] }
      standard = query.by_model.reject { |r| r[:premium] }.sum { |r| r[:cost_usd] }

      expect(premium + standard).to be_within(0.01).of(model_total)
    end

    it "premium_pct is nil when there is no spend" do
      empty = described_class.new(organization: create(:organization), start_date: today - 7, end_date: today)
      expect(empty.summary[:premium_pct]).to be_nil
    end
  end

  describe "cache-hit rate and $/Mtok" do
    before do
      create(:billing_line_item, :usage, :with_cache_tokens, organization: organization, model: "claude-sonnet-4",
                                         cost_usd: 6.0, tokens_in: 2_000, tokens_out: 0,
                                         cache_read_tokens: 8_000, cache_write_tokens: 1_000,
                                         period_start: today, period_end: today)
    end

    it "#summary computes cache_hit_rate and blended_cost_per_mtok over usage" do
      result = query.summary

      # cache_hit_rate = 8000 / (8000 + 2000) = 0.8
      expect(result[:cache_hit_rate]).to eq(0.8)
      # $/Mtok = 6.0 / ((2000 + 0) / 1e6) = 3000
      expect(result[:blended_cost_per_mtok]).to eq(3_000.0)
    end

    it "returns nil cache metrics when there are no usage tokens" do
      empty = described_class.new(organization: create(:organization), start_date: today - 7, end_date: today)
      expect(empty.summary[:cache_hit_rate]).to be_nil
      expect(empty.summary[:blended_cost_per_mtok]).to be_nil
    end

    it "#user_summary computes the same cache metrics scoped to the user" do
      create(:billing_line_item, :usage, :with_cache_tokens, organization: organization, user: user,
                                         model: "claude-opus-4", cost_usd: 10.0, tokens_in: 5_000, tokens_out: 5_000,
                                         cache_read_tokens: 5_000, cache_write_tokens: 0,
                                         period_start: today, period_end: today)

      result = query.user_summary(user.id)
      # cache_hit_rate = 5000 / (5000 + 5000) = 0.5
      expect(result[:cache_hit_rate]).to eq(0.5)
      expect(result[:blended_cost_per_mtok]).to eq(1_000.0)
    end
  end

  describe "#by_token_type (AIX-719)" do
    before do
      create(:billing_line_item, :usage, :with_cache_tokens, organization: organization, user: user,
                                         model: "claude-sonnet-4", tokens_in: 1_000, tokens_out: 400,
                                         cache_read_tokens: 8_000, cache_write_tokens: 300,
                                         period_start: today, period_end: today)
      create(:billing_line_item, :usage, :with_cache_tokens, organization: organization, user: user,
                                         model: "claude-opus-4", tokens_in: 500, tokens_out: 100,
                                         cache_read_tokens: 2_000, cache_write_tokens: 200,
                                         period_start: today, period_end: today)
      # seat rows carry no token_breakdown and must not contribute
      create(:billing_line_item, :seat, organization: organization, period_start: today, period_end: today)
    end

    it "sums each token_type across usage rows with all six keys present" do
      result = query.by_token_type

      expect(result.keys).to match_array(BillingLineItem::TOKEN_TYPES)
      expect(result["input_uncached"]).to eq(1_500)
      expect(result["output"]).to eq(500)
      expect(result["cache_read"]).to eq(10_000)
      expect(result["cache_write_5m"]).to eq(500)
      expect(result["cache_write_1h"]).to eq(0)
      expect(result["other"]).to eq(0)
    end

    it "is surfaced on #summary" do
      expect(query.summary[:by_token_type]["cache_read"]).to eq(10_000)
    end

    it "scopes to a single user via #user_by_token_type" do
      other = create(:user)
      create(:billing_line_item, :usage, :with_cache_tokens, organization: organization, user: other,
                                         tokens_in: 9_999, tokens_out: 0,
                                         cache_read_tokens: 0, cache_write_tokens: 0,
                                         period_start: today, period_end: today)

      expect(query.user_by_token_type(user.id)["input_uncached"]).to eq(1_500)
      expect(query.user_by_token_type(other.id)["input_uncached"]).to eq(9_999)
    end

    it "returns all-zero totals when there are no usage rows" do
      empty = described_class.new(organization: create(:organization), start_date: today - 7, end_date: today)

      expect(empty.by_token_type).to eq(BillingLineItem::TOKEN_TYPES.index_with { 0 })
    end
  end

  describe "#by_user" do
    let(:other_user) { create(:user) }

    before do
      create(:billing_line_item, :usage, organization: organization, user: user,
                                         cost_usd: 15.0, period_start: today, period_end: today)
      create(:billing_line_item, :usage, organization: organization, user: other_user,
                                         cost_usd: 5.0, period_start: today, period_end: today)
      create(:billing_line_item, :seat, organization: organization, user: nil,
                                        cost_usd: 100.0, period_start: today, period_end: today)
    end

    it "returns only rows with a user, sorted by cost descending" do
      result = query.by_user

      expect(result.map { |r| r[:user_id] }).to eq([ user.id, other_user.id ])
      expect(result.first).to include(name: user.name, email: user.email, cost_usd: 15.0)
    end

    it "labels identity_source from the dominant tool_events correlation_method" do
      create(:tool_event, organization: organization, user: user, occurred_at: today.to_time,
                          metadata: { "correlation_method" => "email" })
      create(:tool_event, organization: organization, user: user, occurred_at: today.to_time,
                          metadata: { "correlation_method" => "email" })
      create(:tool_event, organization: organization, user: user, occurred_at: today.to_time,
                          metadata: { "correlation_method" => "git_email" })

      row = query.by_user.find { |r| r[:user_id] == user.id }
      expect(row[:identity_source]).to eq("email")
    end

    it "falls back to the connected tool_name when no correlation_method exists" do
      membership = create(:organization_membership, organization: organization, user: other_user)
      create(:user_tool_account, :cursor, organization_membership: membership)

      row = query.by_user.find { |r| r[:user_id] == other_user.id }
      expect(row[:identity_source]).to eq("cursor")
    end

    context "project-scoped with a non-contributor author (AIX-861)" do
      let(:project) { create(:project, organization: organization) }
      let(:contributor) { create(:user) }
      let(:non_contributor) { create(:user) }

      before do
        create(:organization_membership, organization: organization, user: contributor)
        create(:organization_membership, organization: organization, user: non_contributor)
        create(:project_membership, project: project, user: contributor, role: "member")
        create(:billing_line_item, :usage, organization: organization, user: contributor, project: project,
                                           cost_usd: 8.0, period_start: today, period_end: today)
        create(:billing_line_item, :usage, organization: organization, user: non_contributor, project: project,
                                           cost_usd: 3.0, period_start: today, period_end: today)
      end

      subject(:scoped) do
        described_class.new(organization: organization, start_date: today - 7, end_date: today, project_id: project.id)
      end

      it "folds non-contributor spend into an Unattributed row, preserving the project total" do
        rows = scoped.by_user
        expect(rows.map { |r| r[:user_id] }).not_to include(non_contributor.id)
        unattributed = rows.find { |r| r[:name] == "Unattributed" }
        expect(unattributed[:user_id]).to be_nil
        expect(unattributed[:cost_usd]).to be_within(0.001).of(3.0)
        expect(rows.sum { |r| r[:cost_usd] }).to be_within(0.001).of(11.0)
      end
    end
  end

  describe "#coverage_by_connector" do
    let(:connector) { create(:organization_connector, :anthropic, organization: organization, label: "Anthropic Prod") }

    before do
      # Attributed usage on a connector (has user).
      create(:billing_line_item, :usage, organization: organization, user: user,
                                         organization_connector: connector, cost_usd: 80.0,
                                         period_start: today, period_end: today)
      # Unattributed usage on the same connector (no user).
      create(:billing_line_item, :usage, organization: organization, user: nil,
                                         organization_connector: connector, cost_usd: 20.0,
                                         period_start: today, period_end: today)
      # Usage with no connector at all → the "unlinked" bucket.
      create(:billing_line_item, :usage, organization: organization, user: user,
                                         organization_connector: nil, cost_usd: 10.0,
                                         period_start: today, period_end: today)
    end

    it "computes per-connector coverage and surfaces unlinked spend as its own bucket" do
      result = query.coverage_by_connector

      linked = result.find { |r| r[:organization_connector_id] == connector.id }
      expect(linked).to include(provider: "anthropic", label: "Anthropic Prod", unlinked: false,
                                cost_usd: 100.0, unattributed_cost_usd: 20.0, coverage_ratio: 0.8)

      unlinked = result.find { |r| r[:unlinked] }
      expect(unlinked).to include(organization_connector_id: nil, cost_usd: 10.0, coverage_ratio: 1.0)
    end
  end

  describe "#trend" do
    before do
      create(:billing_line_item, :usage, organization: organization, cost_source: "derived",
                                         cost_usd: 10.0, period_start: today - 1, period_end: today - 1)
      create(:billing_line_item, :seat, organization: organization, cost_source: "billed",
                                        cost_usd: 40.0, period_start: today, period_end: today)
      create(:billing_line_item, :usage, organization: organization, cost_source: "derived",
                                         cost_usd: 5.0, period_start: today, period_end: today)
    end

    it "returns a daily series split billed vs derived, sorted ascending" do
      result = query.trend

      expect(result.map { |r| r[:date] }).to eq([ (today - 1).iso8601, today.iso8601 ])
      expect(result.first).to include(date: (today - 1).iso8601, billed_cost_usd: 0.0, derived_cost_usd: 10.0, cost_usd: 10.0)
      expect(result.last).to include(date: today.iso8601, billed_cost_usd: 40.0, derived_cost_usd: 5.0, cost_usd: 45.0)
    end

    it "carries the fixed lane (seat/pool/overage) in its own per-day series" do
      result = query.trend

      # Day -1 has only derived usage, no fixed contract line.
      expect(result.first[:fixed_cost_usd]).to eq(0.0)
      # Today carries the seat (a fixed subscription), kept apart from consumption.
      expect(result.last[:fixed_cost_usd]).to eq(40.0)
    end

    it "returns the series without clamping when the range is unbounded (All Time)" do
      unbounded = described_class.new(organization: organization, start_date: nil, end_date: nil)

      expect(unbounded.trend.map { |r| r[:date] }).to eq([ (today - 1).iso8601, today.iso8601 ])
    end

    it "#trend_as_of is the newest date carrying a billed invoice line" do
      # The only billed row here is the seat dated today; the derived usage rows don't count.
      expect(query.trend_as_of).to eq(today.iso8601)
    end

    it "#trend_as_of is nil when the period has no billed rows" do
      other_org = create(:organization)
      create(:billing_line_item, :usage, organization: other_org,
                                         cost_source: "derived", cost_usd: 3.0, period_start: today, period_end: today)
      empty = described_class.new(organization: other_org, start_date: today - 7, end_date: today)

      expect(empty.trend_as_of).to be_nil
    end
  end

  describe "per-user slices" do
    let(:other_user) { create(:user) }

    before do
      create(:billing_line_item, :usage, organization: organization, user: user, provider: "anthropic",
                                         model: "claude-sonnet-4", cost_source: "derived",
                                         cost_usd: 12.0, tokens_in: 100, tokens_out: 50,
                                         period_start: today, period_end: today)
      create(:billing_line_item, :seat, organization: organization, user: user, provider: "cursor",
                                        cost_source: "billed", cost_usd: 40.0,
                                        period_start: today, period_end: today)
      create(:billing_line_item, :usage, organization: organization, user: other_user,
                                         cost_usd: 999.0, period_start: today, period_end: today)
    end

    it "#user_summary isolates one user and splits billed vs derived" do
      result = query.user_summary(user.id)

      expect(result[:total_cost_usd]).to eq(52.0)
      expect(result[:billed_cost_usd]).to eq(40.0)
      expect(result[:derived_cost_usd]).to eq(12.0)
      expect(result[:by_billing_model]).to eq("usage" => 12.0, "seat" => 40.0)
    end

    it "#user_by_provider is scoped to the user" do
      result = query.user_by_provider(user.id)

      expect(result.map { |r| r[:provider] }).to contain_exactly("cursor", "anthropic")
    end

    it "#user_by_model excludes seat (null model) and other users" do
      result = query.user_by_model(user.id)

      expect(result.length).to eq(1)
      expect(result.first).to include(model: "claude-sonnet-4", cost_usd: 12.0)
    end

    it "#user_trend returns a daily series for the user only" do
      result = query.user_trend(user.id)

      expect(result.last).to include(date: today.iso8601, billed_cost_usd: 40.0, derived_cost_usd: 12.0, cost_usd: 52.0)
    end

    it "#user_by_project scopes usage to the user's own projects" do
      project = create(:project, organization: organization)
      other_project = create(:project, organization: organization)
      create(:billing_line_item, :usage, organization: organization, user: user, project: project,
                                         cost_usd: 7.0, period_start: today, period_end: today)
      create(:billing_line_item, :usage, organization: organization, user: other_user, project: other_project,
                                         cost_usd: 500.0, period_start: today, period_end: today)

      result = query.user_by_project(user.id)

      expect(result.map { |r| r[:project_id] }).to eq([ project.id ])
      expect(result.first).to include(name: project.name, cost_usd: 7.0)
    end

    it "#user_coverage_by_connector reports 1.0 coverage for the user's own spend" do
      connector = create(:organization_connector, :anthropic, organization: organization, label: "Anthropic Prod")
      create(:billing_line_item, :usage, organization: organization, user: user,
                                         organization_connector: connector, cost_usd: 9.0,
                                         period_start: today, period_end: today)

      result = query.user_coverage_by_connector(user.id)
      linked = result.find { |r| r[:organization_connector_id] == connector.id }

      expect(linked).to include(provider: "anthropic", label: "Anthropic Prod", unlinked: false,
                                unattributed_cost_usd: 0.0, coverage_ratio: 1.0)
      expect(linked[:cost_usd]).to be > 0
    end
  end

  describe "#user_forecast" do
    let(:month_start) { Date.current.beginning_of_month }
    let(:today) { Date.current }

    it "extrapolates usage/cloud linearly and adds seat whole" do
      # Two days of usage in the current month.
      create(:billing_line_item, :usage, organization: organization, user: user,
                                         cost_usd: 10.0, period_start: month_start, period_end: month_start)
      create(:billing_line_item, :cloud_cost, organization: organization, user: user,
                                              cost_usd: 5.0, period_start: today, period_end: today) if today != month_start
      create(:billing_line_item, :seat, organization: organization, user: user,
                                        cost_usd: 40.0, period_start: month_start, period_end: Date.current.end_of_month)

      result = query.user_forecast(user.id)
      days_elapsed = (today - month_start).to_i + 1
      days_in_month = Date.current.end_of_month.day
      usage_cloud_mtd = today == month_start ? 10.0 : 15.0
      expected_forecast = 40.0 + (usage_cloud_mtd / days_elapsed * days_in_month)

      expect(result[:days_elapsed]).to eq(days_elapsed)
      expect(result[:days_in_month]).to eq(days_in_month)
      expect(result[:forecast_month_end_usd]).to be_within(0.01).of(expected_forecast.round(6))
      expect(result[:month_to_date_usd]).to be_within(0.01).of(usage_cloud_mtd + 40.0)
    end

    it "returns nil budget fields when no budget is set" do
      result = query.user_forecast(user.id)

      expect(result[:budget_cents]).to be_nil
      expect(result[:projected_vs_budget_pct]).to be_nil
    end

    it "computes projected_vs_budget_pct when a budget is given" do
      create(:billing_line_item, :usage, organization: organization, user: user,
                                         cost_usd: 30.0, period_start: month_start, period_end: month_start)

      result = query.user_forecast(user.id, budget_cents: 10_000)

      expect(result[:budget_usd]).to eq(100.0)
      expect(result[:projected_vs_budget_pct]).to be > 0
    end

    it "never divides by zero on the first day of the month" do
      travel_to(Date.current.beginning_of_month) do
        expect { query.user_forecast(user.id) }.not_to raise_error
      end
    end
  end

  describe "Kiro interim rate (FLOW-53, US 37 / A18)" do
    def kiro_event(cost:, user: nil, metadata: {})
      create(:tool_event, organization: organization, user: user, tool_name: "kiro",
                          event_type: "api_request", model: "auto", tokens_in: nil, tokens_out: nil,
                          cost_usd: cost, metadata: metadata, occurred_at: today.to_time(:utc) + 12.hours)
    end

    # Project the way the billing projector does: tool_events -> UsageAdapter rows -> line items.
    def project_kiro!
      Billing::Adapters::UsageAdapter.new(organization: organization, start_date: today - 7, end_date: today)
                                     .call.each { |row| BillingLineItem.create!(row) }
    end

    context "with attributed Kiro events and no billed data" do
      before do
        create(:organization_membership, user: user, organization: organization)
        kiro_event(cost: 0.0016, user: user)
        kiro_event(cost: 0.03, user: user)
        project_kiro!
      end

      it "lands in the metered lane as accrued (estimate), with nothing invoiced and no billed Kiro row" do
        result = query.summary

        expect(result[:billing_model_ledger]["metered"]).to eq(invoiced_usd: 0.0, accrued_usd: 0.0316)
        expect(result[:billed_cost_usd]).to eq(0.0)
        expect(result[:usage_cost_usd]).to eq(0.0316)
        expect(BillingLineItem.where(provider: "kiro", cost_source: "billed")).to be_empty
        expect(BillingLineItem.where(provider: "kiro").pluck(:cost_source)).to all(eq("derived"))
      end
    end

    context "with a Kiro event that has no resolvable user" do
      before do
        kiro_event(cost: 0.03, metadata: { "external_user_id" => "kiro-ext-1" })
        project_kiro!
      end

      it "counts the spend as unattributed instead of dropping it" do
        result = query.summary

        expect(result[:total_cost_usd]).to eq(0.03)
        expect(result[:unattributed_cost_usd]).to eq(0.03)
        expect(result[:unattributed_by_bucket].values.sum).to eq(0.03)
      end

      it "reports the unresolved actor through UnmappedActorsQuery with provider kiro" do
        actors = Billing::UnmappedActorsQuery.new(organization: organization, start_date: today - 7, end_date: today).call

        expect(actors).to contain_exactly(
          include(identifier: "kiro-ext-1", tool_name: "kiro", provider: "kiro", cost_usd: 0.03)
        )
      end
    end

    context "with a Kiro event that has no user and no actor identifier" do
      it "stays in unattributed spend but is absent from UnmappedActorsQuery (nothing to bind)" do
        kiro_event(cost: 0.03)
        project_kiro!

        expect(query.summary[:unattributed_cost_usd]).to eq(0.03)
        expect(Billing::UnmappedActorsQuery.new(organization: organization, start_date: today - 7, end_date: today).call)
          .to be_empty
      end
    end
  end

  describe "Aixle Flow rows (estimate-only provider, unknown tokens)" do
    let(:day) { { period_start: today, period_end: today } }

    def otlp_usage
      create(:billing_line_item, :usage, organization: organization, user: user, provider: "anthropic",
                                         model: "claude-sonnet-4-6", cost_usd: 10.0, cost_source: "derived",
                                         tokens_in: 2000, tokens_out: 1000, cache_read_tokens: 8000, **day)
      create(:billing_line_item, :seat, organization: organization, cost_usd: 40.0, cost_source: "billed", **day)
    end

    # A Kiro-like Flow item: credits-only cost, every token unknown, no matched person.
    def null_token_flow(cost: 6.0)
      create(:billing_line_item, :usage, organization: organization, user: nil, provider: "aixle_flow",
                                         model: "auto", cost_usd: cost, cost_source: "derived",
                                         tokens_in: 0, tokens_out: 0, cache_read_tokens: 0, **day,
                                         metadata: {
                                           "attribution" => "untracked",
                                           "cost_by_basis" => { "credit_based" => cost },
                                           "unknown_tokens" => { "rate_excluded_cost_usd" => cost,
                                                                 "rate_excluded_tokens" => 0,
                                                                 "premium_excluded_cost_usd" => cost, "events" => 1 }
                                         })
    end

    it "never moves Billed, Accrued, the ledger, the billing-model split or the reconciliation" do
      otlp_usage
      before = query.summary
      reconciliation_before = query.reconciliation
      null_token_flow
      after = query.summary

      %i[billed_cost_usd accrued_cost_usd billing_model_ledger by_billing_model].each do |key|
        expect(after[key]).to eq(before[key]), "#{key} changed"
      end
      expect(query.reconciliation).to eq(reconciliation_before)
      expect(query.reconciliation.map { |r| r[:provider] }).not_to include("aixle_flow")
    end

    it "adds the Flow cost to AI usage and total, split by basis, and to the Untracked bucket" do
      otlp_usage
      before = query.summary
      null_token_flow

      after = query.summary
      expect(after[:usage_cost_usd]).to eq(before[:usage_cost_usd] + 6.0)
      expect(after[:total_cost_usd]).to eq(before[:total_cost_usd] + 6.0)
      expect(after[:partner_usage_cost_usd]).to eq(6.0)
      expect(after[:partner_cost_by_basis]).to eq("reported" => 0.0, "estimated" => 0.0, "credit_based" => 6.0, "unknown" => 0.0)
      expect(after[:untracked_partner_cost_usd]).to eq(6.0)
      expect(after[:unattributed_by_bucket]["__Untracked__"]).to eq(before[:unattributed_by_bucket]["__Untracked__"] + 6.0)
      expect(after[:unattributed_cost_usd]).to eq(before[:unattributed_cost_usd] + 6.0)
    end

    it "leaves cache hit rate, $/Mtok and premium share unchanged by NULL-token rows" do
      otlp_usage
      before = query.summary
      null_token_flow

      after = query.summary
      expect(before[:cache_hit_rate]).to eq(0.8)
      expect(after[:cache_hit_rate]).to eq(0.8)
      expect(after[:blended_cost_per_mtok]).to eq(before[:blended_cost_per_mtok])
      expect(after[:premium_pct]).to eq(before[:premium_pct])
      expect(after[:premium_cost_usd]).to eq(before[:premium_cost_usd])
    end

    it "includes a Flow row with known tokens in the ratios" do
      otlp_usage
      create(:billing_line_item, :usage, organization: organization, user: user, provider: "aixle_flow",
                                         model: "claude-sonnet-4-6", cost_usd: 2.0, cost_source: "derived",
                                         tokens_in: 500, tokens_out: 100, cache_read_tokens: 500, **day)

      result = query.summary
      # (8000 + 500) / (2000 + 500 + 8000 + 500)
      expect(result[:cache_hit_rate]).to eq(0.7727)
      # (10 + 2) / ((3000 + 600) / 1e6)
      expect(result[:blended_cost_per_mtok]).to eq(3333.333333)
    end

    it "shows nil ratios, Flow cost in AI usage and $0 Billed for a credits-only org" do
      null_token_flow

      result = query.summary
      expect([ result[:cache_hit_rate], result[:blended_cost_per_mtok], result[:premium_pct] ]).to all(be_nil)
      expect(result[:usage_cost_usd]).to eq(6.0)
      expect(result[:billed_cost_usd]).to eq(0.0)
      expect(result[:accrued_cost_usd]).to eq(0.0)
    end

    it "excludes a tokens-without-cost row from the rate, not counting it as $0" do
      otlp_usage
      create(:billing_line_item, :usage, organization: organization, user: user, provider: "aixle_flow",
                                         model: "unknown", cost_usd: 0.0, cost_source: "derived",
                                         tokens_in: 5000, tokens_out: 5000, cache_read_tokens: 0, **day,
                                         metadata: { "unknown_tokens" => { "rate_excluded_cost_usd" => 0.0,
                                                                           "rate_excluded_tokens" => 10_000, "events" => 1 } })

      expect(query.summary[:blended_cost_per_mtok]).to eq(3333.333333)
    end

    it "shows only Flow figures under the aixle_flow provider filter" do
      otlp_usage
      null_token_flow

      result = described_class.new(organization: organization, start_date: today - 7, end_date: today,
                                   provider: "aixle_flow").summary
      expect(result[:billed_cost_usd]).to eq(0.0)
      expect(result[:partner_usage_cost_usd]).to eq(6.0)
      expect(result[:by_billing_model]).to eq({})
      expect(described_class.new(organization: organization, start_date: today - 7, end_date: today,
                                 provider: "aixle_flow").reconciliation).to eq([])
    end
  end

  # US 24 / A1: an invoice replaces the connector's seat figure for the same provider+period.
  describe "invoice precedence over connector seat rows" do
    let(:month_start) { today.beginning_of_month }
    let(:month_query) do
      described_class.new(organization: organization, start_date: month_start, end_date: month_start.end_of_month)
    end

    def connector_seat(cost, **attrs)
      create(:billing_line_item, :seat, organization: organization, provider: "anthropic", cost_usd: cost,
             period_start: month_start, period_end: month_start.end_of_month,
             metadata: { "source" => "connector_config", "dead_seats" => 2, "waste_usd" => 20.0 }, **attrs)
    end

    def invoice_seat(cost, date: month_start + 1, **attrs)
      create(:billing_line_item, :seat, organization: organization, provider: "anthropic", cost_usd: cost,
             period_grain: "day", period_start: date, period_end: date,
             metadata: { "source" => "email_invoice" }, **attrs)
    end

    before do
      create(:billing_line_item, :usage, organization: organization, user: user, provider: "openai",
             cost_usd: 10.0, cost_source: "billed", period_start: month_start, period_end: month_start)
    end

    it "counts the invoice once and omits the connector row in totals and the ledger (AC1)" do
      connector_seat(300.0)
      invoice_seat(375.0)

      result = month_query.summary

      expect(result[:total_cost_usd]).to eq(385.0)
      expect(result[:billed_cost_usd]).to eq(385.0)
      expect(result[:by_billing_model]).to eq("usage" => 10.0, "seat" => 375.0)
      expect(result[:org_level_cost_usd]).to eq(375.0)
      expect(BillingLineItem.where(billing_model: "seat").count).to eq(2)
    end

    it "keeps the connector figure where no invoice exists (AC2)" do
      connector_seat(300.0)

      expect(month_query.summary[:by_billing_model]).to eq("usage" => 10.0, "seat" => 300.0)
    end

    it "keeps the conservation guarantee with both sources present (AC3)" do
      connector_seat(300.0)
      invoice_seat(375.0)

      result = month_query.summary
      by_user = month_query.by_user.sum { |row| row[:cost_usd] }

      expect(result[:total_cost_usd])
        .to be_within(0.001).of(by_user + result[:unattributed_cost_usd] + result[:org_level_cost_usd])
    end

    it "does not let an invoice in one month touch another month" do
      prior = month_start - 1.month
      create(:billing_line_item, :seat, organization: organization, provider: "anthropic", cost_usd: 150.0,
             period_start: prior, period_end: prior.end_of_month, metadata: { "source" => "connector_config" })
      invoice_seat(375.0)
      prior_query = described_class.new(organization: organization, start_date: prior, end_date: prior.end_of_month)

      expect(prior_query.summary[:by_billing_model]).to eq("seat" => 150.0)
      expect(month_query.summary[:by_billing_model]["seat"]).to eq(375.0)
    end

    it "does not supersede with an invoice that only carries usage lines" do
      connector_seat(300.0)
      create(:billing_line_item, :usage, organization: organization, provider: "anthropic", cost_source: "billed",
             cost_usd: 20.0, period_start: month_start + 1, period_end: month_start + 1,
             metadata: { "source" => "email_invoice" })

      expect(month_query.summary[:by_billing_model]["seat"]).to eq(300.0)
    end

    it "applies the same precedence under the provider filter and drops seats under a project filter" do
      connector_seat(300.0)
      invoice_seat(375.0)
      scoped = described_class.new(organization: organization, start_date: month_start,
                                   end_date: month_start.end_of_month, provider: "anthropic")

      expect(scoped.summary[:total_cost_usd]).to eq(375.0)

      project = create(:project, organization: organization)
      by_project = described_class.new(organization: organization, start_date: month_start,
                                       end_date: month_start.end_of_month, project_id: project.id)
      expect(by_project.summary[:total_cost_usd]).to eq(0.0)
    end

    context "with a connector cycle row spanning two months (edge case 3)" do
      let(:sep) { Date.new(2026, 9, 1)..Date.new(2026, 9, 30) }
      let(:oct) { Date.new(2026, 10, 1)..Date.new(2026, 10, 31) }

      def window_query(range)
        described_class.new(organization: organization, start_date: range.begin, end_date: range.end)
      end

      before do
        create(:billing_line_item, :pool, organization: organization, provider: "cursor", cost_usd: 400.0,
               period_start: Date.new(2026, 9, 10), period_end: Date.new(2026, 10, 9),
               metadata: { "source" => "connector_config" })
      end

      it "counts the invoice once and never the cycle row, in both the September and October windows" do
        create(:billing_line_item, :seat, organization: organization, provider: "cursor", cost_usd: 380.0,
               period_grain: "day", period_start: Date.new(2026, 10, 3), period_end: Date.new(2026, 10, 3),
               metadata: { "source" => "email_invoice" })

        # The cycle row surfaces whole in both windows (AIX-844); superseded in both.
        expect(window_query(oct).summary[:by_billing_model]).to eq("seat" => 380.0)
        expect(window_query(sep).summary[:total_cost_usd]).to eq(0.0)
        expect(window_query(oct).summary[:total_cost_usd]).to eq(380.0)
      end

      it "keeps the cycle row counted in both windows when the invoice is dated outside the cycle" do
        create(:billing_line_item, :seat, organization: organization, provider: "cursor", cost_usd: 380.0,
               period_grain: "day", period_start: Date.new(2026, 10, 20), period_end: Date.new(2026, 10, 20),
               metadata: { "source" => "email_invoice" })

        expect(window_query(sep).summary[:total_cost_usd]).to eq(400.0)
        expect(window_query(oct).summary[:total_cost_usd]).to eq(780.0)
      end
    end

    it "keeps seat_waste reading the superseded connector row (activity signal, not money)" do
      connector_seat(300.0)
      invoice_seat(375.0)

      expect(month_query.summary[:seat_waste]).to eq(dead_seats: 2, waste_usd: 20.0)
    end

    it "reports fixed_cost_source per provider in by_provider" do
      connector_seat(300.0)
      invoice_seat(375.0)
      create(:billing_line_item, :pool, organization: organization, provider: "cursor",
             period_start: month_start, period_end: month_start.end_of_month,
             metadata: { "source" => "connector_config" })
      by_provider = month_query.by_provider.index_by { |r| r[:provider] }

      expect(by_provider["anthropic"][:fixed_cost_source]).to eq("invoice")
      expect(by_provider["anthropic"][:cost_usd]).to eq(375.0)
      expect(by_provider["cursor"][:fixed_cost_source]).to eq("connector")
      expect(by_provider["openai"][:fixed_cost_source]).to be_nil
    end
  end
end
