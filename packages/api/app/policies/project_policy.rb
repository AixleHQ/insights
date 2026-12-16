# frozen_string_literal: true

class ProjectPolicy < ApplicationPolicy
  # Tenant project access follows org/project membership — including for global admins.
  # Leaving an org must revoke /projects/:id (404 via authorized_scope). Platform
  # break-glass stays in Administrate, not the member-facing API (AIX-611).
  def show?
    return own_personal_project? if record.personal?
    return project_member?(record) || project_owner?(record) if record.organization_project?
    false
  end

  # Organization members can list org projects
  def index?
    user.present?
  end

  # Org owners can create org projects; users can create personal projects.
  # No global_admin tenant bypass — same membership rules as show? (AIX-611).
  def create?
    return true if record.personal? && record.owner_id == user&.id
    return org_owner?(record.organization) if record.organization_project?
    false
  end

  # Admins can update org projects
  # Owners can update personal projects
  def update?
    return own_personal_project? if record.personal?
    return project_admin?(record) if record.organization_project?
    false
  end

  # Only owners can destroy projects
  def destroy?
    return own_personal_project? if record.personal?
    return project_owner?(record) || org_owner?(record.organization) if record.organization_project?
    false
  end

  # Per-person figures inside one project (commits_by_user) — owners and viewers of
  # the project; a plain project member gets 403 (US 10, A6; viewer per card #68).
  def view_per_person_stats?
    return own_personal_project? if record.personal?
    return project_owner?(record) || project_viewer?(record) if record.organization_project?
    false
  end

  # Project settings access
  def settings?
    update?
  end

  # Linking a Jira project requires the same permission as updating the project
  def link_jira?
    update?
  end

  def link_linear?
    update?
  end

  def sync_issues?
    update?
  end

  def unlink_issues?
    update?
  end

  # Only project admins/owners can view audit logs
  def audit_logs?
    return own_personal_project? if record.personal?
    return project_admin?(record) if record.organization_project?
    false
  end

  # Aggregate stats across all project members — owner only (AIX-853)
  def view_aggregate_stats?
    return own_personal_project? if record.personal?
    return project_owner?(record) if record.organization_project?
    false
  end

  # Project aggregates (events, cost, tokens, usage by tool): owners and viewers (PRD US 6/10, card #226).
  # Deliberately NOT the export gate — export? and project_stats? stay on view_aggregate_stats? (AIX-819).
  def view_project_aggregates?
    return true if view_aggregate_stats?

    record.organization_project? && project_viewer?(record)
  end

  # Project-wide per-repository usage: owners (incl. implicit org owners) and viewers.
  # A plain contributor (member) only sees their own usage, so is refused.
  def view_project_usage?
    return true if view_aggregate_stats?
    return false unless record.organization_project?

    project_viewer?(record)
  end

  # StatsController#overview with project_id — same as view_aggregate_stats? but also
  # allows global admins to filter the org overview by any project (AIX-843).
  def project_stats?
    global_admin? || view_aggregate_stats?
  end

  # StatsController only: project_stats? plus viewers of an organization project (PRD US 10
  # [AMENDED 2026-11-09]). Kept separate so billing (which delegates to project_stats?) and
  # view_aggregate_stats? / export? stay closed to viewers (AIX-819).
  def project_events_stats?
    project_stats? || (record.organization_project? && project_viewer?(record))
  end

  # Billing endpoints called with ?project_id — same bar as project_stats? (global admin,
  # org owner, project owner). Org-wide billing stays on OrganizationPolicy#org_billing?.
  def project_billing?
    project_stats?
  end

  # Exporting events CSV scoped to this project — same bar as aggregate stats, plus global admins (AIX-853)
  def export?
    global_admin? || view_aggregate_stats?
  end

  # Copying the org OTLP ingest token from the project-level setup instructions is allowed for
  # contributors — project owners (including org owners, who are implicit owners) and members — but
  # not viewers (AIX-864). The token is an
  # org-wide secret, so viewers (who only observe usage, never send telemetry) must never read
  # it back, in the UI or via the API. Every read is still audit-logged by the controller.
  def reveal_otel_token?
    return false if record.personal?

    # Org owners are implicit project owners (no project_memberships row needed), matching the
    # `current_user_role: "owner"` the UI is given, so the Copy token button and the API agree.
    project_owner?(record) || project_can_edit?(record) || global_admin?
  end

  private

  # Project viewer who still belongs to the project's org — an orphaned
  # project_memberships row left after leaving the org grants nothing (AIX-611).
  def project_viewer?(project)
    return false unless user && project
    return false unless project.project_memberships.find_by(user: user)&.role == "viewer"

    org_member?(project.organization)
  end

  def own_personal_project?
    record.personal? && record.owner_id == user&.id
  end

  relation_scope do |scope|
    if user
      personal = scope.where(owner_id: user.id)
      # Projects the user has an explicit membership for — but only while they still
      # belong to that project's org. A stale/orphaned project_membership left behind
      # after leaving an org must not keep granting access (AIX-611).
      # Global admins use the same scope: leaving an org must 404 /projects/:id for them too.
      member_project_ids = user.project_memberships.select(:project_id)
      current_org_ids = user.organization_memberships.select(:organization_id)
      member_org_projects = scope.where(id: member_project_ids)
                                 .where(organization_id: current_org_ids)
      # Org owners see all projects in their owned orgs
      owned_org_ids = user.organization_memberships.owners.select(:organization_id)
      owned_org_projects = scope.where(organization_id: owned_org_ids)
      personal.or(member_org_projects).or(owned_org_projects)
    else
      scope.none
    end
  end
end
