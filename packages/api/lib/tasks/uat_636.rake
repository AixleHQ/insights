# frozen_string_literal: true

# Staging UAT data for card #66 (AIX-636, Profile → Tools status).
# Creates only ToolEvent rows marked metadata->>'uat' = 'card-66' so they can be removed again.
#
#   UAT_636_USER_EMAIL=member@example.com bundle exec rails uat_636:seed     # gemini_cli 3 h ago, codex 20 min ago
#   UAT_636_USER_EMAIL=member@example.com bundle exec rails uat_636:touch    # claude_code event at now (re-run right before Verify)
#   UAT_636_USER_EMAIL=member@example.com bundle exec rails uat_636:cleanup  # delete every marked row
#
# Optional UAT_636_ORG_ID picks the organization; default is the user's only membership
# (the task aborts when the user has several and none is named).
module Uat636
  MARKER = { "uat" => "card-66" }.freeze
  SEED = { "gemini_cli" => 3.hours, "codex" => 20.minutes }.freeze

  module_function

  def target
    email = ENV.fetch("UAT_636_USER_EMAIL") { abort "UAT_636_USER_EMAIL is required" }
    user = User.find_by!(email: email)
    memberships = user.organization_memberships
    memberships = memberships.where(organization_id: ENV["UAT_636_ORG_ID"]) if ENV["UAT_636_ORG_ID"].present?
    abort "#{email} has #{memberships.count} memberships; set UAT_636_ORG_ID" unless memberships.count == 1
    [ user, memberships.first.organization ]
  end

  def marked(user, organization)
    ToolEvent.where(user_id: user.id, organization_id: organization.id).where("metadata ->> 'uat' = ?", MARKER["uat"])
  end

  def create_event(user, organization, tool_name, age)
    ToolEvent.create!(
      user: user, organization: organization, tool_name: tool_name, event_type: "other",
      occurred_at: age.ago, ingest_channel: "other", metadata: MARKER,
      cost_source: "client", principal_resolution: "native", aggregation_level: "raw", schema_version: "v2"
    )
  end
end

namespace :uat_636 do
  desc "Create marked gemini_cli (3 h ago) and codex (20 min ago) events for the UAT user (idempotent)"
  task seed: :environment do
    user, organization = Uat636.target
    Uat636.marked(user, organization).where(tool_name: Uat636::SEED.keys).delete_all
    Uat636::SEED.each { |tool, age| Uat636.create_event(user, organization, tool, age) }
    puts "[uat_636:seed] #{user.email} @ #{organization.id}: seeded #{Uat636::SEED.keys.join(', ')}"
  end

  desc "Re-create a marked claude_code event at now so the row reads Sending"
  task touch: :environment do
    user, organization = Uat636.target
    Uat636.marked(user, organization).where(tool_name: "claude_code").delete_all
    Uat636.create_event(user, organization, "claude_code", 0.seconds)
    puts "[uat_636:touch] #{user.email} @ #{organization.id}: claude_code event at #{Time.current.iso8601}"
  end

  desc "Delete every ToolEvent marked for card-66 for the UAT user"
  task cleanup: :environment do
    user, organization = Uat636.target
    count = Uat636.marked(user, organization).delete_all
    puts "[uat_636:cleanup] #{user.email} @ #{organization.id}: deleted #{count} rows"
  end
end
