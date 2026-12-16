# frozen_string_literal: true

require "rails_helper"

RSpec.describe BillingProjectionJob, type: :job do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:today) { Date.current }

  before { create(:organization_membership, user: user, organization: organization) }

  describe "#perform" do
    before do
      create(:tool_event, organization: organization, user: user, tool_name: "anthropic_api",
             event_type: "completion", model: "claude-3-5-sonnet",
             tokens_in: 1000, tokens_out: 200, cost_usd: 2.0, occurred_at: today.to_time(:utc) + 12.hours)
    end

    it "projects billing_line_items for a single organization" do
      expect { described_class.new.perform(organization.id) }.to change(BillingLineItem, :count).by(1)
    end

    it "projects all organizations when no id is given" do
      other = create(:organization)
      other_user = create(:user)
      create(:organization_membership, user: other_user, organization: other)
      create(:tool_event, organization: other, user: other_user, tool_name: "openai_api",
             event_type: "completion", model: "gpt-4o",
             tokens_in: 500, tokens_out: 100, cost_usd: 1.0, occurred_at: today.to_time(:utc) + 12.hours)

      described_class.new.perform

      expect(BillingLineItem.where(organization: organization)).to be_present
      expect(BillingLineItem.where(organization: other)).to be_present
    end

    it "is idempotent across runs" do
      described_class.new.perform(organization.id)
      expect { described_class.new.perform(organization.id) }.not_to change(BillingLineItem, :count)
    end

    it "isolates a failing organization but re-raises after the run so Sidekiq retries" do
      other = create(:organization)
      other_user = create(:user)
      create(:organization_membership, user: other_user, organization: other)
      create(:tool_event, organization: other, user: other_user, tool_name: "openai_api",
             event_type: "completion", model: "gpt-4o",
             tokens_in: 500, tokens_out: 100, cost_usd: 1.0, occurred_at: today.to_time(:utc) + 12.hours)

      allow(Billing::LineItemProjector).to receive(:call).and_call_original
      allow(Billing::LineItemProjector).to receive(:call)
        .with(hash_including(organization: organization)).and_raise(StandardError, "boom")

      expect { described_class.new.perform }.to raise_error(/BillingProjectionJob failed/)
      # the healthy org was still projected before the failure surfaced
      expect(BillingLineItem.where(organization: other)).to be_present
    end
  end

  describe "Sidekiq configuration" do
    it "runs on the default queue with retries" do
      expect(described_class.sidekiq_options["queue"]).to eq("default")
      expect(described_class.sidekiq_options["retry"]).to eq(3)
    end
  end

  describe ".enqueue_debounced" do
    around do |example|
      original = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      example.run
      Rails.cache = original
    end

    before { allow(described_class).to receive(:perform_async) }

    it "enqueues the first time for an org" do
      described_class.enqueue_debounced(organization.id)
      expect(described_class).to have_received(:perform_async).with(organization.id).once
    end

    it "suppresses a second enqueue for the same org within the window" do
      described_class.enqueue_debounced(organization.id)
      described_class.enqueue_debounced(organization.id)
      expect(described_class).to have_received(:perform_async).with(organization.id).once
    end

    it "still enqueues a different org during the same window" do
      other = create(:organization)
      described_class.enqueue_debounced(organization.id)
      described_class.enqueue_debounced(other.id)
      expect(described_class).to have_received(:perform_async).with(organization.id).once
      expect(described_class).to have_received(:perform_async).with(other.id).once
    end

    it "fails open and enqueues when the cache raises" do
      allow(Rails.cache).to receive(:write).and_raise(StandardError, "redis down")
      described_class.enqueue_debounced(organization.id)
      expect(described_class).to have_received(:perform_async).with(organization.id).once
    end
  end
end
