FactoryBot.define do
  factory :organization_connector do
    organization
    connector_type { 'github' }
    external_org_id { SecureRandom.hex(8) }
    external_org_name { Faker::Company.name }
    is_active { true }

    trait :github do
      connector_type { 'github' }
    end

    trait :gitlab do
      connector_type { 'gitlab' }
    end

    trait :jira do
      connector_type { 'jira' }
    end

    trait :linear do
      connector_type { 'linear' }
    end

    trait :anthropic do
      connector_type { 'anthropic' }
      access_token { 'sk-ant-admin-test-key' }
    end

    trait :openrouter do
      connector_type { 'openrouter' }
      access_token { "or-#{SecureRandom.hex(24)}" }
      status { 'connected' }
    end

    trait :slack do
      connector_type { 'slack' }
      access_token { 'https://hooks.slack.com/services/T12345678/B12345678/EXAMPLE-WEBHOOK-SECRET' }
    end

    trait :inactive do
      is_active { false }
    end

    trait :github_copilot do
      connector_type { "github_copilot" }
      external_org_name { "acme-org" }
      access_token { SecureRandom.hex(32) }
    end

    trait :cursor do
      connector_type { "cursor" }
      access_token { "cursor_test_api_key_#{SecureRandom.hex(8)}" }
      status { "connected" }
    end

    trait :email_invoice do
      connector_type { "email_invoice" }
      status { "connected" }
    end

    trait :bedrock do
      connector_type { "bedrock" }
      config { { "log_group_name" => "bedrock-invocation-logs", "region" => "us-east-1" } }
      status { "connected" }
    end

    trait :otel do
      connector_type { "otel" }
      status { "connected" }
    end

    trait :aixle_flow do
      connector_type { "aixle_flow" }
      external_org_id { nil }
      external_org_name { nil }
      status { "connected" }
      config do
        {
          "flow_deployment_id" => SecureRandom.uuid,
          "flow_company_id" => "company-#{SecureRandom.hex(4)}",
          "flow_company_name" => "Acme Flow"
        }
      end
    end

    trait :with_tokens do
      access_token { SecureRandom.hex(32) }
      refresh_token { SecureRandom.hex(32) }
      token_expires_at { 1.hour.from_now }
    end
  end
end
