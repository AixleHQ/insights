FactoryBot.define do
  factory :flow_deployment do
    sequence(:name) { |n| "Flow deployment #{n}" }
    kind { "hosted" }
    secret_hash { FlowDeployment.hash_secret(SecureRandom.urlsafe_base64(32)) }

    trait :disabled do
      disabled_at { Time.current }
    end
  end
end
