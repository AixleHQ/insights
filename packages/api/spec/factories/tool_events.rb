FactoryBot.define do
  factory :tool_event do
    user
    organization
    project { nil }
    repository { nil }
    tool_name { 'claude_code' }
    event_type { 'chat' }
    model { 'claude-3-opus' }
    tokens_in { rand(100..1000) }
    tokens_out { rand(100..2000) }
    cost_usd { rand(0.001..0.1).round(6) }
    metadata { {} }
    occurred_at { Time.current }

    schema_version { 'v2' }
    ingest_channel { 'package' }
    cost_source { 'client' }
    principal_resolution { 'native' }
    aggregation_level { 'raw' }

    trait :legacy do
      schema_version { 'v1' }
      ingest_channel { 'other' }
      cost_source { 'server_estimated' }
    end

    trait :with_project do
      project
    end

    trait :completion do
      event_type { 'completion' }
    end

    trait :edit do
      event_type { 'edit' }
    end

    # Source-control commit: event_type=commit, tool_name in github/gitlab/bitbucket, and
    # zero cost (commits are activity, not spend). metadata carries the recoverable
    # git_author_email so unattributed rows (no matched member) stay recoverable.
    trait :commit do
      event_type { 'commit' }
      tool_name { 'github' }
      model { nil }
      tokens_in { 0 }
      tokens_out { 0 }
      cost_usd { 0.0 }
      metadata { { 'sha' => SecureRandom.hex(20), 'git_author_email' => Faker::Internet.email } }
    end

    # Source-control pull/merge request: event_type=review, tool_name in github/gitlab/bitbucket,
    # zero cost (PRs are activity, not spend). Same semantic as the "review" rows the GitLab and
    # Bitbucket sync jobs already persist.
    trait :review do
      event_type { 'review' }
      # PR events always carry repository_id (Scm::PullRequestUpsert); the rollups exclude legacy rows without it.
      repository { association :repository }
      tool_name { 'github' }
      model { nil }
      tokens_in { 0 }
      tokens_out { 0 }
      cost_usd { 0.0 }
      metadata { { 'pr_number' => rand(1..9999), 'author' => Faker::Internet.username } }
    end
  end
end
