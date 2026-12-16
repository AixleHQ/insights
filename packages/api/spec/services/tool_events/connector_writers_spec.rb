# frozen_string_literal: true

require "rails_helper"

RSpec.describe "connector tool_event writers — canonical columns" do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }

  let(:base) do
    { organization_id: organization.id, tool_name: "github", event_type: "commit",
      occurred_at: Time.current, metadata: { "sha" => "abc" } }
  end

  describe ToolEvents::ConnectorUpsert do
    it "stamps a v2 event that satisfies the contract" do
      event = described_class.call(unique_key: "sha", unique_value: "abc", ingest_channel: "webhook",
                                   user_resolution: "inferred", user_id: user.id, **base)

      expect(event).to have_attributes(
        schema_version: "v2", ingest_channel: "webhook", principal_resolution: "inferred",
        aggregation_level: "raw", cost_source: "server_estimated"
      )
      expect(event).to satisfy_event_contract
    end

    it "is unresolved without a user" do
      event = described_class.call(unique_key: "sha", unique_value: "abc", ingest_channel: "webhook",
                                   user_resolution: "inferred", **base)

      expect(event.principal_resolution).to eq("unresolved")
    end

    it "requires an ingest_channel" do
      expect { described_class.call(unique_key: "sha", unique_value: "abc", **base) }
        .to raise_error(ArgumentError, /ingest_channel/)
    end

    it "does not relabel the row on re-sync" do
      first = described_class.call(unique_key: "sha", unique_value: "abc", ingest_channel: "webhook", **base)
      again = described_class.call(unique_key: "sha", unique_value: "abc", ingest_channel: "provider_sync",
                                   **base.merge(model: "m-2"))

      expect(again.id).to eq(first.id)
      expect(again.reload).to have_attributes(ingest_channel: "webhook", schema_version: "v2", model: "m-2")
    end

    it "keeps a legacy v1 row at v1 on re-sync" do
      legacy = described_class.call(unique_key: "sha", unique_value: "abc", ingest_channel: "webhook", **base)
      legacy.update_columns(schema_version: "v1", ingest_channel: "other")

      described_class.call(unique_key: "sha", unique_value: "abc", ingest_channel: "webhook",
                           **base.merge(model: "m-3"))

      expect(legacy.reload).to have_attributes(schema_version: "v1", ingest_channel: "other", model: "m-3")
    end
  end

  describe ToolEvents::BatchConnectorUpsert do
    let(:records) do
      %w[r1 r2].map do |id|
        base.merge(event_type: "completion", tool_name: "bedrock_api", unique_value: id, metadata: { "request_id" => id })
      end
    end

    it "stamps every inserted row, including through the raw-SQL insert" do
      ids = described_class.call(unique_key: "request_id", records: records, ingest_channel: "cloudwatch")

      events = ToolEvent.where(id: ids.values)
      expect(events.count).to eq(2)
      events.each do |event|
        expect(event).to have_attributes(schema_version: "v2", ingest_channel: "cloudwatch", aggregation_level: "raw")
        expect(event).to satisfy_event_contract
      end
    end

    it "requires an ingest_channel" do
      expect { described_class.call(unique_key: "request_id", records: records) }
        .to raise_error(ArgumentError, /ingest_channel/)
    end

    it "does not relabel existing rows on re-sync" do
      described_class.call(unique_key: "request_id", records: records, ingest_channel: "cloudwatch")
      described_class.call(unique_key: "request_id", records: records.map { |r| r.merge(model: "m-9") },
                           ingest_channel: "provider_sync")

      expect(ToolEvent.where(tool_name: "bedrock_api").pluck(:ingest_channel, :model).uniq)
        .to eq([ %w[cloudwatch m-9] ])
    end
  end
end
