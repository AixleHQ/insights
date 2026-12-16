# frozen_string_literal: true

# Staging data for card #59 (per-role events scope). Idempotent; only creates records
# marked metadata.test_marker = "flow-59" so they can be removed again.
#
#   bundle exec rake "staging:seed_flow59_events[ORG_ID,PROJECT_ID,USER_A_EMAIL,USER_B_EMAIL]"
#   bundle exec rake "staging:cleanup_flow59_events[ORG_ID]"
namespace :staging do
  flow59_marker = "flow-59"

  desc "Seed flow-59 test events (two users, one project) with prompt text"
  task :seed_flow59_events, %i[org_id project_id user_a_email user_b_email] => :environment do |_t, args|
    org = Organization.find(args[:org_id])
    project = org.projects.find(args[:project_id])
    users = [ args[:user_a_email], args[:user_b_email] ].map { |e| org.members.find_by!(email: e) }

    users.each_with_index do |user, idx|
      occurred_at = Time.utc(2026, 11, 1, 12, idx)
      event = ToolEvent.find_or_create_by!(
        organization: org, project: project, user: user,
        occurred_at: occurred_at, tool_name: "claude_code", event_type: "chat"
      ) do |e|
        e.model = "claude-3-opus"
        e.tokens_in = 100
        e.tokens_out = 200
        e.cost_usd = 0.01
        e.metadata = { "test_marker" => flow59_marker }
        e.schema_version = "v2"
        e.ingest_channel = "package"
        e.cost_source = "client"
        e.principal_resolution = "native"
        e.aggregation_level = "raw"
      end
      EventText.find_or_create_by!(tool_event_id: event.id, occurred_at: event.occurred_at) do |t|
        t.user_text = "flow-59 prompt from #{user.email}"
        t.assistant_text = "flow-59 reply"
        t.sanitized_at = Time.current
        t.sanitizer_version = "v2"
      end
    end
    puts "flow-59 events present: #{ToolEvent.where(organization: org).where("metadata ->> 'test_marker' = ?", flow59_marker).count}"
  end

  desc "Remove flow-59 test events and their texts"
  task :cleanup_flow59_events, [ :org_id ] => :environment do |_t, args|
    events = ToolEvent.where(organization_id: args[:org_id]).where("metadata ->> 'test_marker' = ?", flow59_marker)
    ids = events.pluck(:id)
    EventText.where(tool_event_id: ids).delete_all
    puts "removed #{events.delete_all} flow-59 events"
  end
end
