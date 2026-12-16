# frozen_string_literal: true

# Staging verification data for card #52 (secondary repository links, US 35).
# Everything is namespaced "uat-52" and tagged metadata { "uat" => "card-52" } so
# cleanup removes exactly what seed created. Both tasks are idempotent.
#
#   ORG_SLUG=<org slug> bundle exec rails tasks:uat_52:seed
#   ORG_SLUG=<org slug> bundle exec rails tasks:uat_52:cleanup
namespace :tasks do
  namespace :uat_52 do
    PRIMARY_SLUG = "uat-52-primary"
    SECONDARY_SLUG = "uat-52-secondary"
    RAW_REMOTE_URL = "https://example.invalid/uat-52/shared-repo.git"
    EVENT_TAG = { "uat" => "card-52" }.freeze

    # Repository normalizes git_remote_url on save (drops ".git"), so look it up by the stored form.
    def uat_52_remote_url
      Project.normalize_git_remote(RAW_REMOTE_URL)
    end

    def uat_52_org
      slug = ENV.fetch("ORG_SLUG") { abort "ORG_SLUG is required" }
      Organization.find_by(slug: slug) || abort("Organization not found: #{slug}")
    end

    desc "Seed UAT-52 projects, a shared repository with a secondary link, and ~20 events"
    task seed: :environment do
      org = uat_52_org
      owner = org.organization_memberships.find_by(role: "owner")&.user || abort("Organization has no owner")

      ApplicationRecord.transaction do
        primary = Project.find_or_create_by!(organization: org, slug: PRIMARY_SLUG) do |p|
          p.name = "UAT-52 Primary"
        end
        secondary = Project.find_or_create_by!(organization: org, slug: SECONDARY_SLUG) do |p|
          p.name = "UAT-52 Secondary"
        end
        repo = Repository.find_or_create_by!(organization: org, git_remote_url: uat_52_remote_url) do |r|
          r.name = "shared-repo"
          r.full_name = "uat-52/shared-repo"
          r.project = primary
        end
        ProjectRepository.find_or_create_by!(project: secondary, repository: repo) { |pr| pr.is_primary = false }

        missing = 20 - ToolEvent.where(repository_id: repo.id).where("metadata @> ?", EVENT_TAG.to_json).count
        missing.times do |i|
          ToolEvent.create!(
            organization: org, user: owner, project: primary, repository: repo,
            tool_name: "claude_code", event_type: "chat", model: "claude-3-opus",
            tokens_in: 100 + i, tokens_out: 50 + i, cost_usd: 0.01 * (i + 1),
            occurred_at: (i + 1).hours.ago, metadata: EVENT_TAG,
            schema_version: "v2", ingest_channel: "package", cost_source: "client",
            principal_resolution: "native", aggregation_level: "raw"
          )
        end
        puts "uat-52 seeded: projects #{primary.id}, #{secondary.id}; repository #{repo.id}; events added: #{[ missing, 0 ].max}"
      end
    end

    desc "Remove everything tasks:uat_52:seed created"
    task cleanup: :environment do
      org = uat_52_org
      ApplicationRecord.transaction do
        ToolEvent.where(organization_id: org.id).where("metadata @> ?", EVENT_TAG.to_json).delete_all
        repo = Repository.find_by(organization: org, git_remote_url: uat_52_remote_url)
        ProjectRepository.where(repository_id: repo.id).delete_all if repo
        repo&.destroy
        Project.where(organization: org, slug: [ PRIMARY_SLUG, SECONDARY_SLUG ]).destroy_all
      end
      puts "uat-52 cleaned up"
    end
  end
end
