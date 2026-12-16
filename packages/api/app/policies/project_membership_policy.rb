# frozen_string_literal: true

class ProjectMembershipPolicy < ApplicationPolicy
  def index?
    can_view_membership_list?
  end

  def show?
    can_view_membership_list?
  end

  # Aggregate stats (collection) and per-member breakdown — intentionally tighter than
  # index?/show? because these expose cost/token data that plain members should not see.
  def stats?
    return true if global_admin?

    project_owner?(record.project)
  end

  def create?
    can_mutate_membership?
  end

  def update?
    can_mutate_membership?
  end

  def destroy?
    can_mutate_membership?
  end

  private

  def can_view_membership_list?
    return true if global_admin?

    project = record.project
    return project.owner_id == user&.id if project.personal?

    project_owner?(project) || project_member?(project)
  end

  def can_mutate_membership?
    return true if global_admin?

    # project_owner? covers the personal-project owner, the org owner (implicit)
    # and a project `owner` row held by a current org member (US 41).
    project_owner?(record.project)
  end

  relation_scope do |scope|
    if global_admin?
      scope.all
    elsif user
      org_ids = user.organization_ids
      project_ids = Project.where(owner_id: user.id)
                           .or(Project.where(organization_id: org_ids))
                           .pluck(:id)
      scope.where(project_id: project_ids)
    else
      scope.none
    end
  end
end
