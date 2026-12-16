FactoryBot.define do
  factory :project_repository do
    project
    repository
    is_primary { false }

    trait :primary do
      is_primary { true }
    end
  end
end
