FactoryBot.define do
  factory :repository do
    project
    organization_connector
    sequence(:external_id) { |n| "repo-#{n}" }
    sequence(:name) { |n| "repo-#{n}" }
    sequence(:full_name) { |n| "org/repo-#{n}" }
    url { "https://github.com/#{full_name}" }
    default_branch { 'main' }
    is_private { false }

    trait :private do
      is_private { true }
    end

    # Local git remote origin (no VCS connector). external_id is not applicable;
    # identity is the normalized git_remote_url scoped to org (or owner).
    trait :local do
      organization_connector { nil }
      external_id { nil }
      organization
      owner { nil }
      sequence(:git_remote_url) { |n| "https://github.com/org/local-repo-#{n}" }
    end

    trait :personal_local do
      organization_connector { nil }
      external_id { nil }
      organization { nil }
      project { nil }
      owner factory: :user
      sequence(:git_remote_url) { |n| "https://github.com/user/personal-repo-#{n}" }
    end
  end
end
