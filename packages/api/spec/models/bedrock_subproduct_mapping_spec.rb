# frozen_string_literal: true

require "rails_helper"

RSpec.describe BedrockSubproductMapping, type: :model do
  it "has a valid factory" do
    expect(build(:bedrock_subproduct_mapping)).to be_valid
  end

  describe "validations" do
    it { is_expected.to validate_presence_of(:subproduct) }
    it { is_expected.to validate_inclusion_of(:subproduct).in_array(described_class::SUBPRODUCTS) }

    it "rejects a subproduct not in the known list" do
      mapping = build(:bedrock_subproduct_mapping, subproduct: "not-a-real-subproduct")

      expect(mapping).not_to be_valid
      expect(mapping.errors[:subproduct]).to be_present
    end

    it "enforces uniqueness of subproduct scoped to the organization_connector" do
      existing = create(:bedrock_subproduct_mapping, subproduct: "insights")
      duplicate = build(:bedrock_subproduct_mapping, subproduct: "insights",
                                                      organization_connector: existing.organization_connector,
                                                      project: create(:project, organization: existing.organization_connector.organization))

      expect(duplicate).not_to be_valid
      expect(duplicate.errors[:subproduct]).to be_present
    end

    it "allows the same subproduct across two different connectors" do
      first = create(:bedrock_subproduct_mapping, subproduct: "insights")
      other_connector = create(:organization_connector, :bedrock, organization: create(:organization))
      duplicate = build(:bedrock_subproduct_mapping, subproduct: "insights",
                                                      organization_connector: other_connector,
                                                      project: create(:project, organization: other_connector.organization))

      expect(duplicate).to be_valid
      expect(first).to be_persisted
    end
  end

  describe "associations" do
    it { is_expected.to belong_to(:organization_connector) }
    it { is_expected.to belong_to(:project) }
  end

  it "is destroyed when its project is destroyed (cascade)" do
    mapping = create(:bedrock_subproduct_mapping)
    project = mapping.project

    project.destroy!

    expect(described_class.exists?(mapping.id)).to be false
  end
end
