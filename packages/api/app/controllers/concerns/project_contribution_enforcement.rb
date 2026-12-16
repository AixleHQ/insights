# frozen_string_literal: true

module ProjectContributionEnforcement
  extend ActiveSupport::Concern

  class ProjectContributionDenied < StandardError; end

  private

  def resolve_project_id!(raw_project_id)
    return nil if raw_project_id.blank?

    unless raw_project_id.to_s.match?(/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i)
      Rails.logger.warn("[ProjectContribution] project_id #{raw_project_id.inspect} is not a valid UUID — stripped")
      return nil
    end

    project = accessible_projects.find_by(id: raw_project_id)
    if project.nil?
      Rails.logger.warn("[ProjectContribution] project_id #{raw_project_id} not accessible — stripped")
      return nil
    end

    return project.id if can_contribute_to_project?(project)

    Rails.logger.warn("[ProjectContribution] project_id #{raw_project_id} rejected — user lacks Owner/Member role")
    raise ProjectContributionDenied
  end

  # OTLP variant (AIX-859): resolves a marker project_id WITHOUT the contributor
  # role check. A project's usage is never dropped because of the author's role — it
  # is stored in the project with the author's user_id, and project views surface
  # non-contributors as Unattributed (AIX-861). The other guards still apply: the
  # project must be valid, active, and inside the org or the ingest user's scope.
  def resolve_project_id_without_role_check!(raw_project_id)
    return nil if raw_project_id.blank?

    unless raw_project_id.to_s.match?(/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i)
      Rails.logger.warn("[ProjectContribution] project_id #{raw_project_id.inspect} is not a valid UUID — stripped")
      return nil
    end

    project = accessible_projects.find_by(id: raw_project_id)
    if project.nil?
      Rails.logger.warn("[ProjectContribution] project_id #{raw_project_id} not accessible — stripped")
      return nil
    end

    project.id
  end

  def contributing_user
    return @ingest_user if defined?(@ingest_user)

    @tool_account&.user
  end

  def can_contribute_to_project?(project)
    user = contributing_user

    return project.organization_project? if user.nil?

    return true if project.personal? && project.owner_id == user.id
    return true if project.organization_project? && user.role_in(project.organization) == "owner"

    membership = project.project_memberships.find_by(user_id: user.id)
    membership&.can_edit? || false
  end
end
