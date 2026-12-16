# frozen_string_literal: true

# FLOW-102: staging data for verifying the Events repository filter (repository_id=none).
# Idempotent; every record is namespaced (project "FLOW-102 UAT project", repository
# "flow-102/uat-repo", tool_events stamped metadata["seed"] = "flow-102") so cleanup removes
# only what the seed created.
#
#   rails "flow102:seed_repository_filter_events[<org-slug>]"
#   rails "flow102:cleanup[<org-slug>]"
namespace :flow102 do
  SEED_MARK = "flow-102"
  SEED_PROJECT_NAME = "FLOW-102 UAT project"
  SEED_REPO_FULL_NAME = "flow-102/uat-repo"

  def flow102_org(args)
    slug = args[:org_slug].to_s
    abort "Usage: rails \"flow102:<task>[<org-slug>]\"" if slug.blank?
    Organization.find_by(slug: slug) || abort("Organization not found: #{slug}")
  end

  desc "FLOW-102: create test project, repository and tool events (with and without repository) in an organization"
  task :seed_repository_filter_events, [ :org_slug ] => :environment do |_t, args|
    org = flow102_org(args)
    owner = org.organization_memberships.find_by(role: "owner")&.user

    project = Project.find_or_create_by!(organization: org, name: SEED_PROJECT_NAME)
    repository = Repository.find_by(organization_id: org.id, full_name: SEED_REPO_FULL_NAME) ||
                 Repository.create!(organization: org, project: project, name: "uat-repo",
                                    full_name: SEED_REPO_FULL_NAME,
                                    git_remote_url: "https://github.com/#{SEED_REPO_FULL_NAME}")

    # seed_key => attributes; the key makes re-runs a no-op.
    specs = {
      "with-repo-1"   => { project: project, repository: repository, tool_name: "kiro" },
      "with-repo-2"   => { project: project, repository: repository, tool_name: "kiro" },
      "no-repo-1"     => { project: project, repository: nil, tool_name: "claude_code" },
      "no-repo-2"     => { project: project, repository: nil, tool_name: "cursor" },
      "no-project-1"  => { project: nil, repository: nil, tool_name: "claude_code" }
    }

    created = 0
    specs.each_with_index do |(key, attrs), i|
      next if org.tool_events.where("metadata->>'seed' = ? AND metadata->>'seed_key' = ?", SEED_MARK, key).exists?

      org.tool_events.create!(
        user: owner, project: attrs[:project], repository: attrs[:repository],
        tool_name: attrs[:tool_name], event_type: "chat", model: "claude-3-opus",
        tokens_in: 100, tokens_out: 200, cost_usd: 0.001,
        occurred_at: (i + 1).hours.ago,
        schema_version: "v2", ingest_channel: "package", cost_source: "client",
        principal_resolution: "native", aggregation_level: "raw",
        metadata: { "seed" => SEED_MARK, "seed_key" => key }
      )
      created += 1
    end

    seeded = org.tool_events.where("metadata->>'seed' = ?", SEED_MARK)
    puts "FLOW-102 seed: created #{created} events (total #{seeded.count}: " \
         "#{seeded.where.not(repository_id: nil).count} with repository, " \
         "#{seeded.where(repository_id: nil).count} without, " \
         "#{seeded.where(project_id: nil).count} without project)"
    puts "project_id=#{project.id} repository_id=#{repository.id}"
  end

  desc "FLOW-102: remove only the records created by flow102:seed_repository_filter_events"
  task :cleanup, [ :org_slug ] => :environment do |_t, args|
    org = flow102_org(args)

    events = org.tool_events.where("metadata->>'seed' = ?", SEED_MARK).delete_all
    org_repo = Repository.find_by(organization_id: org.id, full_name: SEED_REPO_FULL_NAME)
    org_repo&.destroy!
    project = Project.find_by(organization: org, name: SEED_PROJECT_NAME)
    project&.destroy!

    puts "FLOW-102 cleanup: removed #{events} events, #{org_repo ? 1 : 0} repository, #{project ? 1 : 0} project"
  end
end
