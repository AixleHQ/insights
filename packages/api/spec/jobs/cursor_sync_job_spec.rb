# frozen_string_literal: true

require "rails_helper"

RSpec.describe CursorSyncJob, type: :job do
  let(:organization) { create(:organization) }
  let(:connector)    { create(:organization_connector, :cursor, organization: organization) }

  let(:seats_result) { { seat_count: 5 } }
  let(:spend_result) do
    {
      overage_spend_cents:   1250.75,
      included_spend_cents:  3249.25,
      overall_spend_cents:   4500.0,
      fast_premium_requests: 820,
      billing_cycle_start:   "2026-06-01T00:00:00Z",
      total_members:         5
    }
  end

  let(:closed_cycles) do
    [
      {
        "billing_cycle_start"  => "2026-05-01T00:00:00Z",
        "included_spend_cents" => 67.0,
        "overage_spend_cents"  => 0.0,
        "overall_spend_cents"  => 67.0
      }
    ]
  end

  let(:provider_double) { instance_double(Oauth::CursorProvider) }

  describe "#perform" do
    before do
      allow(Oauth::CursorProvider).to receive(:new).with(connector).and_return(provider_double)
      allow(provider_double).to receive(:fetch_seats).and_return(seats_result)
      allow(provider_double).to receive(:fetch_spend).and_return(spend_result)
      allow(provider_double).to receive(:fetch_daily_spend).and_return(daily_result)
      allow(provider_double).to receive(:fetch_closed_cycles).and_return(closed_cycles)
    end

    let(:daily_result) { { "2026-06-03" => { "included" => 120.5, "overage" => 0.0 } } }

    context "per-day vendor spend (AIX-844)" do
      it "stores the open cycle's per-day breakdown fetched from the cycle start" do
        described_class.new.perform(connector.id)

        expect(provider_double).to have_received(:fetch_daily_spend).with(from: Time.utc(2026, 6, 1))
        expect(connector.reload.config["daily_spend_cents"]).to eq(daily_result)
      end

      it "still syncs the totals and keeps the previous breakdown when the fetch fails" do
        connector.update!(config: { "daily_spend_cents" => { "2026-06-02" => { "included" => 1.0, "overage" => 0.0 } } })
        allow(provider_double).to receive(:fetch_daily_spend).and_raise(RuntimeError, "HTTP 500")

        described_class.new.perform(connector.id)

        connector.reload
        expect(connector.status).to eq("connected")
        expect(connector.config["included_spend_cents"]).to eq(3249.25)
        expect(connector.config["daily_spend_cents"]).to eq("2026-06-02" => { "included" => 1.0, "overage" => 0.0 })
      end
    end

    context "billing sync" do
      it "updates connector config with seat count and spend data" do
        described_class.new.perform(connector.id)

        connector.reload
        expect(connector.config["seat_count"]).to eq(5)
        expect(connector.config["overage_spend_cents"]).to eq(1250.75)
        expect(connector.config["included_spend_cents"]).to eq(3249.25)
        expect(connector.config["overall_spend_cents"]).to eq(4500.0)
        expect(connector.config["fast_premium_requests"]).to eq(820)
        expect(connector.config["billing_cycle_start"]).to eq("2026-06-01T00:00:00Z")
      end

      it "marks the connector as synced" do
        described_class.new.perform(connector.id)

        connector.reload
        expect(connector.status).to eq("connected")
        expect(connector.last_sync_at).to be_present
      end

      it "does not create any ToolEvents" do
        expect {
          described_class.new.perform(connector.id)
        }.not_to change(ToolEvent, :count)
      end
    end

    context "idempotency" do
      it "merges config cleanly on second run without duplicating keys" do
        described_class.new.perform(connector.id)
        described_class.new.perform(connector.id)

        connector.reload
        expect(connector.config.keys).to match_array(
          %w[seat_count overage_spend_cents included_spend_cents overall_spend_cents fast_premium_requests billing_cycle_start daily_spend_cents closed_cycles]
        )
      end
    end

    context "closed-cycle backfill (AIX-886)" do
      it "stores closed cycles on the first sync, walking back from the open cycle" do
        described_class.new.perform(connector.id)

        expect(provider_double).to have_received(:fetch_closed_cycles)
          .with(current_cycle_start: "2026-06-01T00:00:00Z")
        expect(connector.reload.config["closed_cycles"]).to eq(closed_cycles)
      end

      it "does not refetch history once it is stored" do
        described_class.new.perform(connector.id)
        described_class.new.perform(connector.id)

        expect(provider_double).to have_received(:fetch_closed_cycles).once
      end

      it "still syncs the open cycle when the backfill fails, and retries it next sync" do
        allow(provider_double).to receive(:fetch_closed_cycles).and_raise(RuntimeError, "events down")
        allow(Rails.logger).to receive(:warn)

        described_class.new.perform(connector.id)

        connector.reload
        expect(connector.config["included_spend_cents"]).to eq(3249.25)
        expect(connector.config).not_to have_key("closed_cycles")
        expect(connector.status).to eq("connected")
        expect(Rails.logger).to have_received(:warn).with(/Closed-cycle backfill failed.*events down/)
      end
    end

    context "cycle rollover after the backfill (AIX-886)" do
      let(:final_may) do
        { "billing_cycle_start" => "2026-05-01T00:00:00Z", "included_spend_cents" => 90.0,
          "overage_spend_cents" => 5.0, "overall_spend_cents" => 95.0 }
      end

      before do
        allow(provider_double).to receive(:fetch_cycle).and_return(final_may)
        connector.update!(config: { "billing_cycle_start" => "2026-05-01T00:00:00Z", "closed_cycles" => closed_cycles })
      end

      it "refetches the cycle that just closed, replacing its frozen last-snapshot entry" do
        described_class.new.perform(connector.id)

        expect(provider_double).to have_received(:fetch_cycle)
          .with(cycle_start: "2026-05-01T00:00:00Z", cycle_end: "2026-06-01T00:00:00Z")
        expect(connector.reload.config["closed_cycles"]).to eq([ final_may ])
      end

      it "does nothing while the cycle is unchanged" do
        connector.update!(config: connector.config.merge("billing_cycle_start" => "2026-06-01T00:00:00Z"))

        described_class.new.perform(connector.id)

        expect(provider_double).not_to have_received(:fetch_cycle)
      end

      it "keeps the open-cycle sync when the refetch fails" do
        allow(provider_double).to receive(:fetch_cycle).and_raise(RuntimeError, "events down")
        allow(Rails.logger).to receive(:warn)

        described_class.new.perform(connector.id)

        expect(connector.reload.config["billing_cycle_start"]).to eq("2026-06-01T00:00:00Z")
        expect(Rails.logger).to have_received(:warn).with(/Finalizing closed cycle failed.*events down/)
      end
    end

    context "seat count mismatch" do
      before do
        allow(provider_double).to receive(:fetch_spend).and_return(spend_result.merge(total_members: 7))
      end

      it "logs a warning but still uses the /teams/members count" do
        allow(Rails.logger).to receive(:warn)

        described_class.new.perform(connector.id)

        expect(Rails.logger).to have_received(:warn).with(/Seat count mismatch/)
        expect(connector.reload.config["seat_count"]).to eq(5)
      end
    end

    context "error handling" do
      before do
        allow(provider_double).to receive(:fetch_seats).and_raise(RuntimeError, "API exploded")
      end

      it "calls mark_error! on the connector" do
        connector
        expect {
          described_class.new.perform(connector.id)
        }.to raise_error(RuntimeError, "API exploded")

        connector.reload
        expect(connector.status).to eq("error")
        expect(connector.last_error).to eq("API exploded")
      end

      it "re-raises the exception" do
        expect {
          described_class.new.perform(connector.id)
        }.to raise_error(RuntimeError, "API exploded")
      end
    end

    context "when the Cursor API key is dead (ConnectorAuthError)" do
      before do
        allow(provider_double).to receive(:fetch_seats)
          .and_raise(Oauth::ConnectorAuthError, "Cursor /teams/members returned HTTP 401 — invalid or unauthorised API key")
      end

      it "marks the connector in error and discards without raising (no retry storm, AIX-858)" do
        connector
        expect {
          described_class.perform_now(connector.id)
        }.not_to raise_error

        connector.reload
        expect(connector.status).to eq("error")
        expect(connector.last_error).to match(/HTTP 401/)
      end
    end

    context "connector not found" do
      it "logs an error and does not raise" do
        expect {
          described_class.new.perform("nonexistent-id")
        }.not_to raise_error
      end
    end
  end

  describe ".enqueue_all" do
    include ActiveJob::TestHelper

    around do |example|
      queue_adapter = ActiveJob::Base.queue_adapter
      ActiveJob::Base.queue_adapter = :test
      example.run
      ActiveJob::Base.queue_adapter = queue_adapter
    end

    it "enqueues a job for each active cursor connector" do
      connector
      expect {
        described_class.enqueue_all
      }.to have_enqueued_job(described_class).with(connector.id)
    end

    it "does not enqueue jobs for other connector types" do
      create(:organization_connector, :github_copilot, organization: organization)

      expect {
        described_class.enqueue_all
      }.not_to have_enqueued_job(described_class)
    end
  end
end
