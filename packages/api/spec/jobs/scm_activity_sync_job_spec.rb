# frozen_string_literal: true

require "rails_helper"

RSpec.describe ScmActivitySyncJob, type: :job do
  describe "#perform" do
    it "enqueues a connector sync for each active source-control connector" do
      github    = create(:organization_connector, :github, status: "connected")
      gitlab    = create(:organization_connector, :gitlab, status: "connected")
      bitbucket = create(:organization_connector, connector_type: "bitbucket", status: "connected")

      enqueued = []
      allow(ConnectorSyncService).to receive(:enqueue) { |c| enqueued << c.id }

      described_class.new.perform

      expect(enqueued).to contain_exactly(github.id, gitlab.id, bitbucket.id)
    end

    it "ignores non source-control connectors" do
      create(:organization_connector, :anthropic, status: "connected")
      create(:organization_connector, :jira, status: "connected")

      expect(ConnectorSyncService).not_to receive(:enqueue)

      described_class.new.perform
    end

    it "ignores disconnected source-control connectors" do
      create(:organization_connector, :github, status: "disconnected")

      expect(ConnectorSyncService).not_to receive(:enqueue)

      described_class.new.perform
    end

    it "is enqueued on the connectors queue" do
      expect(described_class.new.queue_name).to eq("connectors")
    end

    it "loads connectors inside a with_connection block so the DB connection is released before enqueuing" do
      create(:organization_connector, :github, status: "connected")
      allow(ConnectorSyncService).to receive(:enqueue)

      expect(ActiveRecord::Base.connection_pool).to receive(:with_connection).at_least(:once).and_call_original

      described_class.new.perform

      expect(ConnectorSyncService).to have_received(:enqueue).once
    end
  end
end
