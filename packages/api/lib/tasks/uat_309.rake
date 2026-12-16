# frozen_string_literal: true

# Staging verification data for card #309 (tokens per provider per month, AIX-877).
# Everything is namespaced "uat-309" and tagged metadata { "uat" => "card-309" }.
# Idempotent: re-running replaces only its own rows. Pass `reset` to remove them.
#
#   bundle exec rails tasks:uat_309:seed
#   bundle exec rails "tasks:uat_309:seed[reset]"
namespace :tasks do
  namespace :uat_309 do
    UAT_309_SLUGS = %w[uat-309-alpha uat-309-beta].freeze
    UAT_309_TAG = { "uat" => "card-309" }.freeze

    def uat_309_org
      email = ENV.fetch("UAT_OWNER_EMAIL", "uat-owner@uat.insights.example.com")
      user = User.find_by(email: email) || abort("UAT owner not found: #{email}")
      user.organizations.first || abort("UAT owner has no organization")
    end

    def uat_309_remove(org)
      ToolEvent.where(organization_id: org.id).where("metadata @> ?", UAT_309_TAG.to_json).delete_all
      Project.where(organization: org, slug: UAT_309_SLUGS).destroy_all
    end

    desc "Seed UAT-309 projects and token events in the current and previous month (arg: reset)"
    task :seed, [ :mode ] => :environment do |_t, args|
      org = uat_309_org
      owner = User.find_by!(email: ENV.fetch("UAT_OWNER_EMAIL", "uat-owner@uat.insights.example.com"))

      ApplicationRecord.transaction do
        uat_309_remove(org)
        if args[:mode] == "reset"
          puts "uat-309 reset"
          next
        end

        alpha, beta = UAT_309_SLUGS.map do |slug|
          Project.create!(organization: org, slug: slug, name: slug.tr("-", " ").upcase)
        end

        now = Time.current.utc
        this_month = now.beginning_of_month
        prev_month = (this_month - 1.month)
        month_end = this_month - 30.minutes

        make = lambda do |tool, at, tokens_in, tokens_out, project, metadata = {}|
          ToolEvent.create!(
            organization: org, user: owner, project: project, tool_name: tool, event_type: "chat",
            model: "claude-3-opus", tokens_in: tokens_in, tokens_out: tokens_out, cost_usd: 0.01,
            occurred_at: at, metadata: UAT_309_TAG.merge(metadata),
            schema_version: "v2", ingest_channel: "package", cost_source: "client",
            principal_resolution: "native", aggregation_level: "raw"
          )
        end

        [ [ this_month + 1.hour, 1 ], [ prev_month + 2.days, 2 ] ].each do |at, k|
          make.call("claude_code", at, 1000 * k, 200 * k, alpha)
          make.call("cursor", at, 300 * k, 100 * k, alpha)
          make.call("cursor", at + 1.hour, nil, nil, beta, { "tokens_estimated_in" => 999, "tokens_estimated_out" => 999 })
          make.call("openrouter_api", at, 40 * k, 10 * k, beta)
          make.call("anthropic_api", at, 70 * k, 30 * k, nil)
          make.call("custom", at, 5 * k, 5 * k, nil)
          make.call("jira", at, 900, 900, nil)
        end
        # 23:30 UTC on the last day of the previous month: October-equivalent in UTC, next month in Auckland.
        make.call("claude_code", month_end, 111, 0, alpha)

        puts "uat-309 seeded: projects #{alpha.id} (alpha), #{beta.id} (beta); org #{org.id}"
      end
    end
  end
end
