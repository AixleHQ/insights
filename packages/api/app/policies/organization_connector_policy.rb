# frozen_string_literal: true

class OrganizationConnectorPolicy < ApplicationPolicy
  # Members can view connectors
  def index?
    org_member?(record.organization) || global_admin?
  end

  def show?
    org_member?(record.organization) || global_admin?
  end

  # Only admins can create connectors
  def create?
    org_owner?(record.organization) || global_admin?
  end

  # Only admins can update connectors
  def update?
    org_owner?(record.organization) || global_admin?
  end

  # Only admins can delete connectors
  def destroy?
    org_owner?(record.organization) || global_admin?
  end

  # Only admins can test connectors
  def test?
    org_owner?(record.organization) || global_admin?
  end

  # Only admins can send a synthetic test email through the invoice inbox
  def send_test?
    org_owner?(record.organization) || global_admin?
  end

  # Only admins can rotate the invoice inbox token
  def regenerate_token?
    org_owner?(record.organization) || global_admin?
  end

  # Only admins can soft-disable a connector. The org-level OTLP token is being
  # replaced by personal tokens: switching it off (and back on) is a Super Admin call.
  def disable?
    return global_admin? if record.connector_type == "otel"

    org_owner?(record.organization) || global_admin?
  end

  # Only admins can re-enable a disabled connector
  def enable?
    return global_admin? if record.connector_type == "otel"

    org_owner?(record.organization) || global_admin?
  end

  # Only admins can trigger sync
  def sync?
    org_owner?(record.organization) || global_admin?
  end

  # Members can view sync status
  def sync_status?
    org_member?(record.organization) || global_admin?
  end

  # Org owners, project owners of the org, and global admins can list available
  # repositories from the provider
  def available_repos?
    org_owner?(record.organization) || org_project_owner?(record.organization) || global_admin?
  end

  # Org owners, project owners of the org, and global admins can list available
  # Jira / Linear projects from the provider
  def available_projects?
    org_owner?(record.organization) || org_project_owner?(record.organization) || global_admin?
  end

  # Only admins can start OAuth flow
  def authorize?
    org_owner?(record.organization) || global_admin?
  end

  # OAuth callback (same as authorize)
  def callback?
    org_owner?(record.organization) || global_admin?
  end

  # The org ingest token authenticates OTLP ingest for the whole organization, so
  # only owners and platform admins can read it back; every read is audit-logged.
  def reveal_token?
    org_owner?(record.organization) || global_admin?
  end

  # Only admins can view health rollup (contains error details)
  def health?
    org_owner?(record.organization) || global_admin?
  end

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

  # PO = owner of at least one project of THIS organization. Requires current org
  # membership (orphaned project_memberships grant nothing) and excludes personal
  # projects (organization_id nil) and projects of other orgs.
  def org_project_owner?(org)
    return false unless user && org && org_member?(org)

    user.all_owned_projects.where(organization_id: org.id).exists?
  end
end
