# frozen_string_literal: true

require "rails_helper"

RSpec.describe BedrockInvocationLogs::SubproductProjectResolver do
  describe ".call" do
    it "returns the mapped project_id for a known subproduct" do
      mapping = create(:bedrock_subproduct_mapping, subproduct: "insights")

      expect(described_class.call(subproduct: "insights", connector: mapping.organization_connector)).to eq(mapping.project_id)
    end

    it "returns nil when the subproduct has no mapping" do
      mapping = create(:bedrock_subproduct_mapping, subproduct: "insights")

      expect(described_class.call(subproduct: "plan", connector: mapping.organization_connector)).to be_nil
    end

    it "returns nil when the connector has no mappings at all" do
      connector = create(:organization_connector, :bedrock)

      expect(described_class.call(subproduct: "insights", connector: connector)).to be_nil
    end

    it "returns nil when subproduct is blank" do
      mapping = create(:bedrock_subproduct_mapping, subproduct: "insights")

      expect(described_class.call(subproduct: nil, connector: mapping.organization_connector)).to be_nil
    end

    it "returns nil when connector is nil" do
      expect(described_class.call(subproduct: "insights", connector: nil)).to be_nil
    end
  end
end
