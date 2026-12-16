# frozen_string_literal: true

# Staging data for card #80 (viewer events scope). Idempotent; only creates records
# marked metadata.test_marker = "flow-80" so they can be removed again.
# Two org members get one event each, with prompt text, in project A and in project B.
#
#   bundle exec rake "staging:seed_flow80_events[ORG_ID,PROJECT_A_ID,PROJECT_B_ID,USER_A_EMAIL,USER_B_EMAIL]"
#   bundle exec rake "staging:cleanup_flow80_events[ORG_ID]"
namespace :staging do
  flow80_marker = "flow-80"

  desc "Seed flow-80 test events (two users, two projects) with prompt text"
  task :seed_flow80_events, %i[org_id project_a_id project_b_id user_a_email user_b_email] => :environment do |_t, args|
    org = Organization.find(args[:org_id])
    projects = [ args[:project_a_id], args[:project_b_id] ].map { |id| org.projects.find(id) }
    users = [ args[:user_a_email], args[:user_b_email] ].map { |e| org.members.find_by!(email: e) }

    projects.each_with_index do |project, p_idx|
      users.each_with_index do |user, u_idx|
        occurred_at = Time.utc(2026, 11, 1, 12 + p_idx, u_idx)
        event = ToolEvent.find_or_create_by!(
          organization: org, project: project, user: user,
          occurred_at: occurred_at, tool_name: "claude_code", event_type: "chat"
        ) do |e|
          e.model = "claude-3-opus"
          e.tokens_in = 100
          e.tokens_out = 200
          e.cost_usd = 0.01
          e.metadata = { "test_marker" => flow80_marker }
          e.schema_version = "v2"
          e.ingest_channel = "package"
          e.cost_source = "client"
          e.principal_resolution = "native"
          e.aggregation_level = "raw"
        end
        EventText.find_or_create_by!(tool_event_id: event.id, occurred_at: event.occurred_at) do |t|
          t.user_text = "flow-80 prompt from #{user.email} in #{project.name}"
          t.assistant_text = "flow-80 reply"
          t.sanitized_at = Time.current
          t.sanitizer_version = "v2"
        end
      end
    end
    puts "flow-80 events present: #{ToolEvent.where(organization: org).where("metadata ->> 'test_marker' = ?", flow80_marker).count}"
  end

  desc "Remove flow-80 test events and their texts"
  task :cleanup_flow80_events, [ :org_id ] => :environment do |_t, args|
    events = ToolEvent.where(organization_id: args[:org_id]).where("metadata ->> 'test_marker' = ?", flow80_marker)
    ids = events.pluck(:id)
    EventText.where(tool_event_id: ids).delete_all
    puts "removed #{events.delete_all} flow-80 events"
  end
end
