FactoryBot.define do
  factory :billing_anomaly do
    organization
    kind { "daily_spike" }
    scope_type { "user" }
    scope_id { SecureRandom.uuid }
    detail { {} }
    cost_usd { 10.0 }
    severity { "warn" }
    status { "active" }
    detected_at { Time.current }
  end
end
