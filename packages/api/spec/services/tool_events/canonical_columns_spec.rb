# frozen_string_literal: true

require "rails_helper"

RSpec.describe ToolEvents::CanonicalColumns do
  describe ".for" do
    it "returns the v2 columns for a channel" do
      expect(described_class.for(ingest_channel: "webhook")).to eq(
        schema_version: "v2", ingest_channel: "webhook", cost_source: "server_estimated",
        principal_resolution: "unresolved", aggregation_level: "raw"
      )
    end

    it "records the given resolution only when a user is present" do
      with_user = described_class.for(ingest_channel: "webhook", user_id: "u-1", user_resolution: "inferred")
      without   = described_class.for(ingest_channel: "webhook", user_resolution: "inferred")

      expect(with_user[:principal_resolution]).to eq("inferred")
      expect(without[:principal_resolution]).to eq("unresolved")
    end

    it "rejects a channel outside the contract" do
      expect { described_class.for(ingest_channel: "carrier_pigeon") }.to raise_error(ArgumentError, /carrier_pigeon/)
    end

    it "requires a channel" do
      expect { described_class.for }.to raise_error(ArgumentError)
    end
  end

  describe ".stamp" do
    it "merges the columns into the attributes and reads user_id from them" do
      stamped = described_class.stamp({ tool_name: "jira", user_id: "u-1" }, ingest_channel: "webhook")

      expect(stamped).to include(tool_name: "jira", ingest_channel: "webhook", principal_resolution: "native")
    end
  end
end
