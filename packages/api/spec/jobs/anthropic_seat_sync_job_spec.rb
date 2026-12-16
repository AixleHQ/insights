# frozen_string_literal: true

require "rails_helper"

RSpec.describe AnthropicSeatSyncJob, type: :job do
  let(:organization) { create(:organization) }
  let(:connector) { create(:organization_connector, :anthropic, organization: organization) }

  let(:summary) do
    { assigned_seat_count: 12, monthly_active_user_count: 9, pending_invite_count: 2 }
  end
  let(:provider_double) { instance_double(Oauth::AnthropicProvider) }

  describe "#perform" do
    before do
      allow(Oauth::AnthropicProvider).to receive(:new).with(connector).and_return(provider_double)
      allow(provider_double).to receive(:fetch_seat_summary).and_return(summary)
      allow(BillingProjectionJob).to receive(:enqueue_debounced)
    end
    it "writes seat counts into connector config from the analytics summary" do
      described_class.new.perform(connector.id)

      config = connector.reload.config
      expect(config["seat_count"]).to eq(12)
      expect(config["active_users"]).to eq(9)
      expect(config["pending_invites"]).to eq(2)
      expect(config["billing_cycle_start"]).to eq(Date.current.beginning_of_month.iso8601)
    end

    it "preserves an operator-entered price_per_seat_usd already in config" do
      connector.update!(config: { "price_per_seat_usd" => 30.0 })

      described_class.new.perform(connector.id)

      expect(connector.reload.config).to include("price_per_seat_usd" => 30.0, "seat_count" => 12)
    end

    it "re-runs the billing projection so the seat fee materializes" do
      described_class.new.perform(connector.id)

      expect(BillingProjectionJob).to have_received(:enqueue_debounced).with(organization.id)
    end

    it "does not touch last_sync_at (usage sync owns that watermark)" do
      expect { described_class.new.perform(connector.id) }
        .not_to change { connector.reload.last_sync_at }
    end

    it "no-ops when the summary is unavailable (never wipes config)" do
      connector.update!(config: { "price_per_seat_usd" => 30.0 })
      allow(provider_double).to receive(:fetch_seat_summary).and_return(nil)

      described_class.new.perform(connector.id)

      expect(connector.reload.config).to eq("price_per_seat_usd" => 30.0)
      expect(BillingProjectionJob).not_to have_received(:enqueue_debounced)
    end

    it "does not raise when the connector is missing" do
      expect { described_class.new.perform("nonexistent-id") }.not_to raise_error
    end
  end

  describe ".enqueue_all" do
    include ActiveJob::TestHelper

    around do |example|
      adapter = ActiveJob::Base.queue_adapter
      ActiveJob::Base.queue_adapter = :test
      example.run
      ActiveJob::Base.queue_adapter = adapter
    end

    it "enqueues one job per active anthropic connector" do
      connector
      expect { described_class.enqueue_all }.to have_enqueued_job(described_class).with(connector.id)
    end

    it "does not enqueue for other connector types" do
      create(:organization_connector, :cursor, organization: organization)

      expect { described_class.enqueue_all }.not_to have_enqueued_job(described_class)
    end
  end
end
