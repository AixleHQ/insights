# frozen_string_literal: true

require "rails_helper"

RSpec.describe ConnectorStuckSyncReaperJob, type: :job do
  subject(:job) { described_class.new }

  let(:organization) { create(:organization) }

  it "reclaims connectors wedged in testing past the stuck threshold" do
    stuck = create(:organization_connector, organization: organization, status: "testing")
    stuck.update_columns(testing_started_at: 2.hours.ago)

    result = job.perform

    expect(result).to eq(reaped: 1, failed: 0)
    stuck.reload
    expect(stuck.status).to eq("error")
    expect(stuck.last_error).to match(/timed out/i)
  end

  it "does not touch connectors still inside the stuck window" do
    fresh = create(:organization_connector, organization: organization, status: "testing")
    fresh.update_columns(testing_started_at: 5.minutes.ago)

    expect(job.perform).to eq(reaped: 0, failed: 0)
    expect(fresh.reload.status).to eq("testing")
  end

  it "does not touch connected connectors" do
    connected = create(:organization_connector, organization: organization, status: "connected")

    expect(job.perform).to eq(reaped: 0, failed: 0)
    expect(connected.reload.status).to eq("connected")
  end

  it "does not retry — avoids re-reporting a transient, self-healing condition to Rollbar" do
    expect(described_class.sidekiq_options["retry"]).to eq(0)
  end
end
