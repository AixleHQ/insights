# frozen_string_literal: true

module Projects
  # Read-time set of user ids that count as *contributors* of a project
  # (AIX-861). The write-path counterpart is
  # +ProjectContributionEnforcement#can_contribute_to_project?+ — this is the
  # bulk, read-time version used by project-scoped per-user views to decide
  # which authors are shown under their own name and which collapse into the
  # Unattributed row.
  #
  # Contributor = organization owner, project owner, or project member
  # (membership role owner/member — viewers are NOT contributors). Evaluated
  # against *current* membership, so adding/removing a member re-attributes
  # their past project events on the next read.
  class ContributorUserIds
    def self.call(project)
      new(project).call
    end

    def initialize(project)
      @project = project
    end

    # @return [Set<String>] user ids (UUIDs) that contribute to the project
    def call
      return personal_contributor_ids if project.personal?

      organization_owner_ids | project_member_ids
    end

    private

    attr_reader :project

    def personal_contributor_ids
      Set.new([ project.owner_id ].compact)
    end

    def organization_owner_ids
      return Set.new if project.organization_id.blank?

      OrganizationMembership
        .owners
        .where(organization_id: project.organization_id)
        .pluck(:user_id)
        .to_set
    end

    def project_member_ids
      project.project_memberships
             .where(role: ProjectMembership::EDIT_ROLES)
             .pluck(:user_id)
             .to_set
    end
  end
end
