# frozen_string_literal: true

class OrganizationPolicy < ApplicationPolicy
  # Members can view their organization
  def show?
    org_member?(record) || global_admin?
  end

  # Only admins can update the organization
  def update?
    org_owner?(record) || global_admin?
  end

  # Only owners can destroy the organization
  def destroy?
    org_owner?(record) || global_admin?
  end

  # Only Super Admins can create an organization; everyone else joins by invitation
  def create?
    global_admin?
  end

  # Members can view the organization list (their own orgs)
  def index?
    user.present?
  end

  # Only admins can view/update retention policy
  def retention_policy?
    org_owner?(record) || global_admin?
  end

  # Only owners can view retention preview (estimated purge count)
  def retention_preview?
    org_owner?(record) || global_admin?
  end

  # Only admins can manage settings
  def settings?
    org_owner?(record) || global_admin?
  end

  # Admins can view the model pricing table
  def model_pricing?
    org_owner?(record) || global_admin?
  end

  # Admins can manage per-org pricing overrides (index, create, update, destroy)
  def manage_pricing_override?
    org_owner?(record) || global_admin?
  end

  # Owners and members create events (telemetry ingestion); viewers are read-only (PRD US 7)
  def create_event?
    (org_member?(record) && org_role(record) != "viewer") || global_admin?
  end

  def list_unattributed?
    org_owner?(record) || global_admin?
  end

  def attribute_bulk?
    org_owner?(record) || global_admin?
  end

  def map_actor?
    org_owner?(record) || global_admin?
  end

  def run_attribution?
    org_owner?(record) || global_admin?
  end

  # Only owners can export aggregated reports
  def export_report?
    org_owner?(record) || global_admin?
  end

  # Only org owners may export org-level events
  def export_events?
    org_owner?(record) || global_admin?
  end

  # Org-wide analytics (Team dashboard stats) are Owner-only. Members see only their
  # own per-member stats, never org-aggregate data (insights-dashboard spec §4).
  # post-AIX-201 there is no distinct org "admin" role — admin == owner.
  def org_stats?
    org_owner?(record) || global_admin?
  end

  # Org-wide billing/spend (Team spend) is Owner-only for the same reason as org_stats?.
  # Per-user self billing (a member viewing their own spend) is gated elsewhere.
  def org_billing?
    org_owner?(record) || global_admin?
  end

  relation_scope do |scope|
    if global_admin?
      scope.all
    else
      scope.joins(:organization_memberships)
           .where(organization_memberships: { user_id: user.id })
    end
  end
end
