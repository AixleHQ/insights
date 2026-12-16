# frozen_string_literal: true

# Re-runs attribution over a connector's events once a sync learned a new SCM identity
# (Scm::CommitAuthorResolver). The hourly AttributionJob only looks back 7 days, but a freshly
# learned login also explains older noreply commits in the sync window.
class ScmIdentityReattributionJob
  include Sidekiq::Job

  sidekiq_options queue: "ai", retry: 3

  LOOKBACK = 90.days

  def perform(organization_id, tool_name = "github")
    organization = Organization.find_by(id: organization_id)
    return unless organization

    Ai::CorrelationService.correlate_unattributed(
      organization: organization,
      tool_name: tool_name,
      since: LOOKBACK.ago,
      min_confidence: OrganizationSetting.get(organization, "min_attribution_confidence", default: AttributionJob::MIN_CONFIDENCE).to_f
    )
  end
end
