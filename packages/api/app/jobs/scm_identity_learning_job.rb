# frozen_string_literal: true

# Learns GitHub logins from commits that are already attributed by email, then re-attributes
# the organization's GitHub events (e.g. older web-UI merges signed with a noreply address).
# Syncs learn from the commits they fetch (30-day window); this covers the rest of the history
# without anyone running a rake task. Runs daily via sidekiq-cron for every organization with a
# GitHub connector, and per organization at the start of each GitHub sync.
class ScmIdentityLearningJob
  include Sidekiq::Job

  sidekiq_options queue: "ai", retry: 3

  def perform(organization_id = nil)
    organizations(organization_id).find_each { |organization| learn(organization) }
  end

  private

  def organizations(organization_id)
    return Organization.where(id: organization_id) if organization_id

    Organization.where(id: OrganizationConnector.where(connector_type: "github").select(:organization_id))
  end

  def learn(organization)
    resolver = Scm::CommitAuthorResolver.new(organization: organization)

    # The resolver only learns on an email match, so an event attributed to the wrong person
    # can't seed someone else's login.
    ToolEvent.where(organization_id: organization.id, tool_name: "github")
      .where.not(user_id: nil)
      .where("metadata->>'github_author_login' IS NOT NULL")
      .distinct
      .pluck(Arel.sql("metadata->>'git_author_email'"), Arel.sql("metadata->>'github_author_login'"))
      .each { |email, login| resolver.resolve(email: email, login: login) }

    ScmIdentityReattributionJob.perform_async(organization.id, "github") if resolver.learned_count.positive?
    Rails.logger.info("[ScmIdentityLearningJob] #{organization.slug}: learned #{resolver.learned_count} GitHub login(s)")
  end
end
