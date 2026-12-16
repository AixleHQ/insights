# frozen_string_literal: true

# Sandbox organization for Smoke assist on staging (FLOW-315). staging-ops.yml runs this
# hourly on weekdays, so a walk may write inside the org and every sweep starts from the
# same state. The whole org belongs to this task: whatever a walk added is removed here.
#
#   bundle exec rails smoke_assist:uat_seed
#
# OWNER_EMAIL / MEMBER_EMAIL / VIEWER_EMAIL default to the staging UAT users. Connectors
# stay is_active=false so the sync jobs never call a vendor with the fake keys.
module SmokeAssistUat
  ORG_SLUG = "uat-assist-sandbox"
  ORG_NAME = "UAT Smoke assist sandbox"
  ALPHA = "uat-assist-alpha"
  BETA = "uat-assist-beta"
  PROJECTS = { ALPHA => "UAT Assist Alpha", BETA => "UAT Assist Beta" }.freeze
  EVENT_TAG = { "uat" => "assist" }.freeze
  EVENT_COUNT = 30
  CONNECTOR_PREFIX = "[assist]"

  module_function

  def user(env, default)
    User.find_by(email: ENV.fetch(env, default))
  end

  def reset_memberships(org, roles)
    roles.each do |user, role|
      OrganizationMembership.find_or_create_by!(organization: org, user: user) { |m| m.role = role }.update!(role: role)
    end
    org.organization_memberships.where.not(user_id: roles.keys.map(&:id)).destroy_all
  end

  def reset_projects(org, alpha_roles)
    ToolEvent.where(organization_id: org.id).delete_all
    org.projects.where.not(slug: PROJECTS.keys).destroy_all

    PROJECTS.to_h do |slug, name|
      project = Project.find_or_create_by!(organization: org, slug: slug) { |p| p.name = name }
      project.update!(name: name, is_active: true)
      roles = slug == ALPHA ? alpha_roles : {}
      project.project_memberships.where.not(user_id: roles.keys.map(&:id)).delete_all
      roles.each do |user, role|
        ProjectMembership.find_or_create_by!(project: project, user: user) { |m| m.role = role }.update!(role: role)
      end
      [ slug, project ]
    end
  end

  def seed_events(org, owner, projects)
    tools = %w[claude_code cursor]
    EVENT_COUNT.times do |i|
      ToolEvent.create!(
        organization: org, user: owner, project: projects.values[i % 2],
        tool_name: tools[i % 2], event_type: "chat", model: "claude-3-opus",
        tokens_in: 1000 + (i * 10), tokens_out: 500 + (i * 5), cost_usd: 0.01 * (i + 1),
        occurred_at: (i * 11).hours.ago, metadata: EVENT_TAG,
        schema_version: "v2", ingest_channel: "package", cost_source: "client",
        principal_resolution: "native", aggregation_level: "raw"
      )
    end
  end

  def connector(org, type, label)
    org.organization_connectors.find_or_create_by!(connector_type: type, label: "#{CONNECTOR_PREFIX} #{label}") do |c|
      c.access_token = "fake-uat-assist-#{type}-key"
    end
  end

  def reset_connectors(org)
    org.organization_connectors.where.not("label LIKE ?", "#{CONNECTOR_PREFIX} %").destroy_all
    synced = connector(org, "openrouter", "synced")
    revoked = connector(org, "openai", "key revoked")
    synced.mark_synced!
    revoked.mark_error!("HTTP 401 · key revoked at vendor (UAT fixture)")
    [ synced, revoked ].each { |c| c.update!(is_active: false) }
  end
end

namespace :smoke_assist do
  desc "Create or reset the Smoke assist sandbox org on staging"
  task uat_seed: :environment do
    owner = SmokeAssistUat.user("OWNER_EMAIL", "uat-owner@uat.insights.example.com")
    member = SmokeAssistUat.user("MEMBER_EMAIL", "uat-member@uat.insights.example.com")
    viewer = SmokeAssistUat.user("VIEWER_EMAIL", "uat-viewer@uat.insights.example.com")
    unless owner
      puts "smoke_assist sandbox skipped: no owner user"
      next
    end

    roles = { owner => "owner", member => "member", viewer => "viewer" }.reject { |user, _| user.nil? }
    alpha_roles = roles.except(owner)

    ApplicationRecord.transaction do
      org = Organization.find_or_create_by!(slug: SmokeAssistUat::ORG_SLUG) { |o| o.name = SmokeAssistUat::ORG_NAME }
      org.update!(name: SmokeAssistUat::ORG_NAME, is_active: true)
      SmokeAssistUat.reset_memberships(org, roles)
      org.invitations.destroy_all
      projects = SmokeAssistUat.reset_projects(org, alpha_roles)
      SmokeAssistUat.seed_events(org, owner, projects)
      SmokeAssistUat.reset_connectors(org)

      puts "smoke_assist sandbox seeded: org #{org.slug} (#{org.id}), #{roles.size} members, " \
           "#{projects.size} projects, #{SmokeAssistUat::EVENT_COUNT} events, 2 connectors"
    end
  end
end
