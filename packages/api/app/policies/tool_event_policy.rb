# frozen_string_literal: true

class ToolEventPolicy < ApplicationPolicy
  def index?
    org_member?(record_organization) || global_admin?
  end

  def show?
    return true if global_admin?
    return false unless org_member?(record_organization)

    visible_event?(record)
  end

  # Viewers are read-only (PRD US 7): denied by org role, and by project role when the
  # event carries a project the user is a viewer on.
  def create?
    return true if global_admin?

    org_member?(record_organization) &&
      org_role(record_organization) != "viewer" &&
      !record_project_viewer?
  end

  def update?
    org_owner?(record_organization) || global_admin?
  end

  def destroy?
    org_owner?(record_organization) || global_admin?
  end

  def attribute?
    org_owner?(record_organization) || global_admin?
  end

  # Scoped query for authorized events (PRD US 10 [AMENDED 2026-10-30]):
  # OO/SA all org events; PO events of owned projects plus own; PM own events only.
  # V (viewer): events of the projects the user is a project viewer of (same rule a PO has
  # for owned projects; PRD US 10 [AMENDED 2026-11-09]). A viewer is untracked, so no own events.
  # An org-role viewer without a project-viewer membership sees nothing.
  relation_scope do |scope|
    if global_admin?
      scope.all
    elsif organization
      scoped_for_org(scope, organization)
    else
      user.organization_ids.map { |org_id| scoped_for_org(scope, Organization.find(org_id)) }
          .reduce { |memo, rel| memo.or(rel) } || scope.none
    end
  end

  private

  def record_project_viewer?
    project = record.project if record.is_a?(ToolEvent)
    return false unless project

    project.project_memberships.find_by(user_id: user.id)&.role == "viewer"
  end

  # PM = member with no owned projects (own only); PO = member plus owned-project events.
  def scoped_for_org(scope, org)
    in_org = scope.where(organization_id: org.id)
    case org_role(org)
    when "owner"
      in_org
    when "member"
      owned_ids = user.all_owned_projects.where(organization_id: org.id).select(:id)
      in_org.where(user_id: user.id)
            .or(in_org.where(project_id: owned_ids))
            .or(in_org.where(project_id: viewed_project_ids(org)))
    when nil
      in_org.none
    else
      in_org.where(project_id: viewed_project_ids(org))
    end
  end

  # Projects of the org the user is a project viewer of. Stale rows after leaving the org
  # grant nothing: the org role is checked by the caller (nil => none).
  def viewed_project_ids(org)
    user.project_memberships.where(role: "viewer")
        .joins(:project).where(projects: { organization_id: org.id })
        .select(:project_id)
  end

  # Record-level twin of scoped_for_org; keep the two in step.
  def visible_event?(event)
    case org_role(event.organization)
    when "owner" then true
    when "member"
      event.user_id == user.id ||
        (event.project.present? && (project_owner?(event.project) || project_viewer?(event.project)))
    when nil then false
    else event.project.present? && project_viewer?(event.project)
    end
  end

  def record_organization
    @record_organization ||= if record.is_a?(ToolEvent)
                               record.organization
    else
                               organization
    end
  end
end
