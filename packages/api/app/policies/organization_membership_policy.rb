# frozen_string_literal: true

class OrganizationMembershipPolicy < ApplicationPolicy
  # Members can view membership list of their org
  def index?
    org_member?(record.organization) || global_admin?
  end

  # Members can view individual memberships
  def show?
    org_member?(record.organization) || global_admin?
  end

  # Only self, org owners, or project owners over this member may view stats.
  def stats?
    global_admin? ||
      same_user?(record.user) ||
      org_owner?(record.organization) ||
      project_owner_over_member?
  end

  # Personal dashboard endpoints: self, org owner, super admin, or a project owner
  # over the member (owned project shared with the member, same org).
  def dashboard_stats?
    global_admin? ||
      org_owner?(record.organization) ||
      (org_member?(record.organization) && record.user_id == user.id) ||
      project_owner_over_member?
  end

  # Per-user billing detail stays self / org owner / super admin only — a project
  # owner does not gain money visibility through the personal-dashboard rule.
  def billing_detail?
    global_admin? ||
      org_owner?(record.organization) ||
      (org_member?(record.organization) && record.user_id == user.id)
  end

  alias_method :member_heatmap?,   :dashboard_stats?
  alias_method :prompt_insights?,  :dashboard_stats?
  alias_method :cost_profile?,     :dashboard_stats?
  alias_method :connected_principals?, :dashboard_stats?
  alias_method :member_daily_by_tool?, :dashboard_stats?
  alias_method :member_daily_by_model?, :dashboard_stats?

  alias_method :events?, :stats?

  # Only owners can add members (post-AIX-201: admin org role removed)
  def create?
    org_owner?(record.organization) || global_admin?
  end

  # Owners can update memberships, but cannot change their own role.
  # The last-owner downgrade guard is enforced at the model layer.
  def update?
    return true if global_admin?
    return false unless org_owner?(record.organization)
    return false if record.user_id == user.id

    true
  end

  # Owners/global admins can remove other members.
  # Any org member may leave themselves unless they are the sole org owner
  # (last-owner guard is also enforced at the model layer).
  def destroy?
    return true if global_admin?

    if record.user_id == user.id
      return org_member?(record.organization) && !sole_org_owner?(record)
    end

    org_owner?(record.organization)
  end

  alias_method :removal_preview?, :destroy?

  relation_scope do |scope|
    if global_admin?
      scope.all
    elsif organization
      scope.where(organization: organization)
    else
      scope.none
    end
  end

  private

  # Two subqueries per call — safe for per-record checks; avoid calling in list loops.
  # Only projects in the membership's organization count (no cross-org grant).
  def project_owner_over_member?
    org_id = record.organization_id
    shared_project_ids = record.user.project_memberships
      .joins(:project)
      .where(projects: { organization_id: org_id })
      .select(:project_id)
    user.project_memberships.owners.where(project_id: shared_project_ids).exists?
  end

  def sole_org_owner?(membership)
    membership.owner? && membership.organization.organization_memberships.owners.count == 1
  end
end
