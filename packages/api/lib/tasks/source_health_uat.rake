# frozen_string_literal: true

# Staging verification data for the Sources panel health states (card #50, US 14 / A12).
# Creates ONE dedicated test organization with five fake connectors, one per derived state.
# Idempotent: re-running resets the five rows to their target state. Fake keys only.
#
#   rails source_health:uat_seed
#   rails source_health:uat_cleanup
#
# AI-provider connectors are seeded with is_active=false so AiUsageSyncJob (which selects
# is_active connectors) never picks them up and turns a fake key into key_revoked.
module SourceHealthUat
  ORG_SLUG = "uat-50-source-health"
  DEFAULT_OWNER_EMAIL = "uat-owner@uat.insights.example.com"
  DEFAULT_MEMBER_EMAIL = "uat-member@uat.insights.example.com"
  ORG_NAME = "UAT #50 source health"
  PREFIX = "[#50-uat]"

  def self.organization
    Organization.find_by(slug: ORG_SLUG)
  end

  def self.email(*names, default:)
    names.filter_map { |name| ENV[name].presence }.first || default
  end

  def self.connector(org, type, label, token)
    c = org.organization_connectors.find_or_initialize_by(connector_type: type, label: "#{PREFIX} #{label}")
    c.assign_attributes(access_token: token, is_active: false, external_org_name: "uat-50-#{type}") if c.new_record?
    c.save!
    c
  end
end

namespace :source_health do
  desc "Seed the test org + connectors for the Sources health states (env: UAT_OWNER_EMAIL, UAT_MEMBER_EMAIL)"
  task uat_seed: :environment do
    owner_email = SourceHealthUat.email("UAT_OWNER_EMAIL", "OWNER_EMAIL", default: SourceHealthUat::DEFAULT_OWNER_EMAIL)
    member_email = SourceHealthUat.email("UAT_MEMBER_EMAIL", "MEMBER_EMAIL", default: SourceHealthUat::DEFAULT_MEMBER_EMAIL)
    owner = User.find_by(email: owner_email)
    member = User.find_by(email: member_email)
    raise ArgumentError, "No user with email #{owner_email.inspect} to own the seeded org" unless owner

    org = Organization.find_or_create_by!(slug: SourceHealthUat::ORG_SLUG) { |o| o.name = SourceHealthUat::ORG_NAME }
    OrganizationMembership.find_or_create_by!(organization: org, user: owner) { |m| m.role = "owner" }.update!(role: "owner")
    if member
      OrganizationMembership.find_or_create_by!(organization: org, user: member) { |m| m.role = "member" }.update!(role: "member")
    end

    pending_c = SourceHealthUat.connector(org, "openrouter", "data pending", "fake-uat-openrouter-key")
    revoked = SourceHealthUat.connector(org, "openai", "key revoked", "fake-uat-openai-key")
    quiet = SourceHealthUat.connector(org, "anthropic", "no usage", "fake-uat-anthropic-key")
    healthy = SourceHealthUat.connector(org, "gemini", "healthy", "fake-uat-gemini-key")
    legacy = SourceHealthUat.connector(org, "github_copilot", "legacy error", "fake-uat-copilot-key")

    pending_c.mark_testing!
    revoked.mark_error!("HTTP 401 · key revoked at vendor (UAT fixture)", error_kind: OrganizationConnector::ERROR_KIND_AUTH_REVOKED)
    quiet.mark_synced!
    healthy.mark_synced!
    legacy.mark_error!("HTTP 500 upstream (UAT fixture)")
    # mark_synced! flips is_active back on; keep every seeded row out of the sync jobs.
    [ pending_c, revoked, quiet, healthy, legacy ].each { |c| c.update!(is_active: false) }

    # Association#delete_all would NULLIFY organization_id (has_many is restrict_with_error); delete rows directly.
    ToolEvent.where(organization_id: org.id, tool_name: "gemini_api").delete_all
    ToolEvent.create!(organization: org, user: owner, tool_name: "gemini_api", event_type: "chat",
                      model: "gemini-1.5-pro", tokens_in: 10, tokens_out: 10, cost_usd: 0,
                      occurred_at: 1.hour.ago, ingest_channel: "provider_sync",
                      cost_source: "server_estimated", principal_resolution: "unresolved",
                      aggregation_level: "raw", schema_version: "v2", metadata: { "uat" => "card-50" })

    puts "Seeded org #{org.slug} (#{org.id}) with 5 connectors; owner=#{owner.email} member=#{member&.email || 'n/a'}"
  end

  desc "Remove exactly the org and rows created by source_health:uat_seed"
  task uat_cleanup: :environment do
    org = SourceHealthUat.organization
    if org.nil?
      puts "Nothing to clean up"
    else
      ToolEvent.where(organization_id: org.id).delete_all
      org.destroy!
      puts "Removed org #{SourceHealthUat::ORG_SLUG}"
    end
  end
end
