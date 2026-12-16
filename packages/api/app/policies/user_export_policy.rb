# frozen_string_literal: true

class UserExportPolicy < ApplicationPolicy
  # Only org owners (and global admins) may export personal data.
  def show?
    global_admin? ||
      (same_user?(record) && record.organization_memberships.exists?(role: "owner"))
  end
end
