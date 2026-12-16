# frozen_string_literal: true

namespace :tasks do
  namespace :uat_283 do
    UAT_283_TAG = { "uat" => "card-283" }.freeze
    UAT_283_PROJECTS = {
      "uat-283-micro" => [ 0.000004, 0.000002 ],
      "uat-283-cent" => [ 0.0042, 0.0021 ],
      "uat-283-mixed" => [ 1234.5, 0.000004 ],
      "uat-283-zero" => []
    }.freeze

    def uat_283_owner
      email = ENV.fetch("UAT_OWNER_EMAIL", "uat-owner@uat.insights.example.com")
      User.find_by(email: email) || abort("UAT owner not found: #{email}")
    end

    def uat_283_remove(org)
      ToolEvent.where(organization_id: org.id).where("metadata @> ?", UAT_283_TAG.to_json).delete_all
      Project.where(organization: org, slug: UAT_283_PROJECTS.keys).destroy_all
    end

    def uat_283_event(org, owner, project, tool, event_type, at, cost)
      ToolEvent.create!(
        organization: org, user: owner, project: project, tool_name: tool, event_type: event_type,
        model: tool == "github" ? nil : "openrouter/auto", tokens_in: tool == "github" ? nil : 10,
        tokens_out: tool == "github" ? nil : 5, cost_usd: cost, occurred_at: at, metadata: UAT_283_TAG,
        schema_version: "v2", ingest_channel: "package", cost_source: "client",
        principal_resolution: "native", aggregation_level: "raw"
      )
    end

    desc "Seed UAT-283 projects with sub-cent, mixed and zero daily cost series plus commits (arg: reset)"
    task :seed, [ :mode ] => :environment do |_t, args|
      owner = uat_283_owner
      org = owner.organizations.first || abort("UAT owner has no organization")

      ApplicationRecord.transaction do
        uat_283_remove(org)
        if args[:mode] == "reset"
          puts "uat-283 reset"
          next
        end

        today = Time.current.utc.beginning_of_day
        created = UAT_283_PROJECTS.map do |slug, costs|
          project = Project.create!(organization: org, slug: slug, name: slug.tr("-", " ").upcase)
          uat_283_event(org, owner, project, "github", "commit", today - 3.days + 10.hours, 0)
          costs.each_with_index do |cost, i|
            at = today - (2 - i).days + 10.hours
            uat_283_event(org, owner, project, "openrouter_api", "chat", at, cost)
            uat_283_event(org, owner, project, "github", "commit", at + 1.hour, 0)
          end
          "#{slug}=#{project.id}"
        end

        puts "uat-283 seeded: org #{org.id}; #{created.join(', ')}"
      end
    end
  end
end
