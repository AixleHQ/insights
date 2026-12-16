FactoryBot.define do
  factory :bedrock_subproduct_mapping do
    organization_connector { association :organization_connector, :bedrock }
    project { association :project, organization: organization_connector.organization }
    subproduct { "insights" }
  end
end
