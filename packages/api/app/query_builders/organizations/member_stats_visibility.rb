# frozen_string_literal: true

module Organizations
  # Which members' per-person totals (tokens / events / cost) the caller may see
  # on the org members list (US 10, A5). Bulk counterpart of
  # +OrganizationMembershipPolicy#stats?+ — one subquery, no per-row policy call.
  #
  # Visible: everything for org owners and global admins; otherwise the caller's
  # own row plus members who share a project the caller owns in this org.
  class MemberStatsVisibility
    ALL = :all

    def self.call(...)
      new(...).call
    end

    def initialize(user:, organization:, user_ids:)
      @user = user
      @organization = organization
      @user_ids = user_ids
    end

    # @return [Symbol, Set<String>] +:all+ or the set of visible user ids
    def call
      return ALL if user.global_admin? || user.role_in(organization) == "owner"

      visible = Set.new
      visible << user.id if user_ids.include?(user.id)
      return visible unless user.member_of?(organization)

      owned_project_ids = user.project_memberships.owners
        .joins(:project)
        .where(projects: { organization_id: organization.id })
        .select(:project_id)

      visible.merge(
        ProjectMembership.where(project_id: owned_project_ids, user_id: user_ids).distinct.pluck(:user_id)
      )
    end

    private

    attr_reader :user, :organization, :user_ids
  end
end
