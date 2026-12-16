# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ProjectPolicy, type: :policy do
  let(:user) { create(:user) }
  let(:other_user) { create(:user) }
  let(:global_admin) { create(:user, :global_admin) }
  let(:organization) { create(:organization) }

  before do
    create(:organization_membership, user: user, organization: organization)
  end

  def policy(record, current_user:, org: nil)
    described_class.new(record, user: current_user, organization: org)
  end

  describe 'personal projects' do
    let(:personal_project) { create(:project, owner: user, organization: nil) }
    let(:other_personal_project) { create(:project, owner: other_user, organization: nil) }

    describe '#show?' do
      it 'allows owner to view' do
        expect(policy(personal_project, current_user: user).apply(:show?)).to be true
      end

      it 'denies non-owners' do
        expect(policy(personal_project, current_user: other_user).apply(:show?)).to be false
      end

      it 'denies global admins who do not own the personal project' do
        expect(policy(personal_project, current_user: global_admin).apply(:show?)).to be false
      end
    end

    describe '#update?' do
      it 'allows owner to update' do
        expect(policy(personal_project, current_user: user).apply(:update?)).to be true
      end

      it 'denies non-owners' do
        expect(policy(personal_project, current_user: other_user).apply(:update?)).to be false
      end
    end

    describe '#destroy?' do
      it 'allows owner to destroy' do
        expect(policy(personal_project, current_user: user).apply(:destroy?)).to be true
      end

      it 'denies non-owners' do
        expect(policy(personal_project, current_user: other_user).apply(:destroy?)).to be false
      end
    end
  end

  describe 'organization projects' do
    let(:org_project) { create(:project, organization: organization, owner: nil) }
    let!(:project_membership) { create(:project_membership, user: user, project: org_project, role: "owner") }

    describe '#show?' do
      it 'allows users with an explicit project membership to view' do
        expect(policy(org_project, current_user: user).apply(:show?)).to be true
      end

      it 'denies non-members' do
        expect(policy(org_project, current_user: other_user).apply(:show?)).to be false
      end

      it 'denies an org member who has no explicit project membership (AIX-381)' do
        bare_member = create(:user)
        create(:organization_membership, user: bare_member, organization: organization, role: 'member')

        expect(policy(org_project, current_user: bare_member).apply(:show?)).to be false
      end

      it 'denies a global admin with no org/project membership (AIX-611)' do
        expect(policy(org_project, current_user: global_admin).apply(:show?)).to be false
      end

      it 'denies show? when only an orphaned project_membership remains (AIX-611)' do
        former = create(:user)
        org_membership = create(:organization_membership, user: former, organization: organization, role: 'member')
        create(:project_membership, user: former, project: org_project, role: 'member')
        org_membership.delete

        expect(policy(org_project, current_user: former).apply(:show?)).to be false
      end

      it 'allows an org owner without a project membership row (implicit owner)' do
        org_owner = create(:user)
        create(:organization_membership, user: org_owner, organization: organization, role: 'owner')

        expect(policy(org_project, current_user: org_owner).apply(:show?)).to be true
      end
    end

    describe '#update?' do
      it 'allows project admins to update' do
        expect(policy(org_project, current_user: user).apply(:update?)).to be true
      end

      it 'denies non-admins' do
        viewer = create(:user)
        create(:organization_membership, user: viewer, organization: organization)
        create(:project_membership, user: viewer, project: org_project, role: 'viewer')

        expect(policy(org_project, current_user: viewer).apply(:update?)).to be false
      end
    end

    describe '#destroy?' do
      it 'allows project owners to destroy' do
        project_membership.update!(role: 'owner')
        expect(policy(org_project, current_user: user).apply(:destroy?)).to be true
      end

      it 'denies project members who are not org owners from destroying' do
        member_actor = create(:user)
        create(:organization_membership, user: member_actor, organization: organization, role: 'member')
        create(:project_membership, user: member_actor, project: org_project, role: 'member')
        expect(policy(org_project, current_user: member_actor).apply(:destroy?)).to be false
      end

      it 'allows org owners to destroy' do
        org_owner = create(:user)
        create(:organization_membership, user: org_owner, organization: organization, role: 'owner')
        expect(policy(org_project, current_user: org_owner).apply(:destroy?)).to be true
      end

      it 'denies org members without project ownership from destroying' do
        org_member = create(:user)
        create(:organization_membership, user: org_member, organization: organization, role: 'member')
        expect(policy(org_project, current_user: org_member).apply(:destroy?)).to be false
      end

      it 'denies global admins without org/project ownership (AIX-611)' do
        expect(policy(org_project, current_user: global_admin).apply(:destroy?)).to be false
      end
    end
  end

  describe '#create?' do
    let(:org_owner) { create(:user) }

    before do
      create(:organization_membership, user: org_owner, organization: organization, role: 'owner')
    end

    it 'allows creating personal projects' do
      project = Project.new(owner: user)
      expect(policy(project, current_user: user).apply(:create?)).to be true
    end

    it 'allows org owners to create org projects' do
      project = Project.new(organization: organization)
      expect(policy(project, current_user: org_owner).apply(:create?)).to be true
    end

    it 'denies org members (non-owners) from creating org projects' do
      # user has a member-role membership (created in outer before block)
      project = Project.new(organization: organization)
      expect(policy(project, current_user: user).apply(:create?)).to be false
    end
  end

  describe 'relation_scope' do
    let(:org_owner_user) { create(:user) }
    let(:member_user) { create(:user) }
    let(:assigned_project) { create(:project, organization: organization, owner: nil) }
    let(:unassigned_project) { create(:project, organization: organization, owner: nil) }

    before do
      create(:organization_membership, user: org_owner_user, organization: organization, role: 'owner')
      create(:organization_membership, user: member_user, organization: organization, role: 'member')
      create(:project_membership, user: member_user, project: assigned_project, role: 'member')
      # unassigned_project intentionally has no project_membership for member_user
    end

    def scope_for(actor)
      p = policy(assigned_project, current_user: actor)
      p.apply_scope(Project.all, type: :active_record_relation)
    end

    it 'org owners see all org projects' do
      result = scope_for(org_owner_user)
      expect(result).to include(assigned_project, unassigned_project)
    end

    it 'members see only projects they have an explicit membership for' do
      result = scope_for(member_user)
      expect(result).to include(assigned_project)
      expect(result).not_to include(unassigned_project)
    end

    it 'users see their personal projects' do
      personal = create(:project, owner: user, organization: nil)
      p = policy(personal, current_user: user)
      result = p.apply_scope(Project.all, type: :active_record_relation)
      expect(result).to include(personal)
    end

    it 'excludes org projects once the user is no longer an org member (AIX-611)' do
      former_member = create(:user)
      org_membership = create(:organization_membership, user: former_member, organization: organization, role: 'member')
      create(:project_membership, user: former_member, project: assigned_project, role: 'member')
      # Simulate an orphaned project_membership left behind by a bypass removal path:
      # delete only the org membership, leaving the project_membership row in place.
      org_membership.delete

      p = policy(assigned_project, current_user: former_member)
      result = p.apply_scope(Project.all, type: :active_record_relation)
      expect(result).not_to include(assigned_project)
    end

    it 'excludes org projects for a global admin who left the org (AIX-611)' do
      admin = create(:user, :global_admin)
      org_membership = create(:organization_membership, user: admin, organization: organization, role: 'member')
      create(:project_membership, user: admin, project: assigned_project, role: 'member')
      org_membership.destroy!

      result = scope_for(admin)
      expect(result).not_to include(assigned_project, unassigned_project)
      expect(policy(assigned_project, current_user: admin).apply(:show?)).to be false
    end

    it 'global admins only see projects via the same membership rules as everyone else' do
      result = scope_for(global_admin)
      expect(result).not_to include(assigned_project, unassigned_project)
    end
  end

  describe '#view_project_aggregates? (card #226)' do
    let(:org_project) { create(:project, organization: organization, owner: nil) }
    let(:person) { create(:user) }

    before { create(:organization_membership, user: person, organization: organization, role: 'member') }

    it 'allows an org owner, a project owner and a project viewer' do
      create(:organization_membership, user: other_user, organization: organization, role: 'owner')
      expect(policy(org_project, current_user: other_user).apply(:view_project_aggregates?)).to be true

      create(:project_membership, project: org_project, user: person, role: 'owner')
      expect(policy(org_project, current_user: person).apply(:view_project_aggregates?)).to be true

      ProjectMembership.where(user: person).update_all(role: 'viewer')
      expect(policy(org_project, current_user: person).apply(:view_project_aggregates?)).to be true
    end

    it 'denies a project member and an outsider' do
      create(:project_membership, project: org_project, user: person, role: 'member')

      expect(policy(org_project, current_user: person).apply(:view_project_aggregates?)).to be false
      expect(policy(org_project, current_user: create(:user)).apply(:view_project_aggregates?)).to be false
    end

    it 'denies a viewer whose org membership was removed' do
      outsider = create(:user)
      org_membership = create(:organization_membership, user: outsider, organization: organization, role: 'member')
      create(:project_membership, project: org_project, user: outsider, role: 'viewer')
      org_membership.delete

      expect(policy(org_project, current_user: outsider).apply(:view_project_aggregates?)).to be false
    end

    it 'allows only the owner of a personal project' do
      personal = create(:project, owner: person, organization: nil)

      expect(policy(personal, current_user: person).apply(:view_project_aggregates?)).to be true
      expect(policy(personal, current_user: other_user).apply(:view_project_aggregates?)).to be false
    end

    it 'keeps export, project stats and owner-only aggregates closed to a viewer (AIX-819)' do
      create(:project_membership, project: org_project, user: person, role: 'viewer')
      pol = policy(org_project, current_user: person)

      expect(pol.apply(:view_aggregate_stats?)).to be false
      expect(pol.apply(:project_stats?)).to be false
      expect(pol.apply(:export?)).to be false
    end
  end

  describe '#view_per_person_stats? (US 10)' do
    let(:org_project) { create(:project, organization: organization, owner: nil) }
    let(:person) { create(:user) }

    before { create(:organization_membership, user: person, organization: organization, role: 'member') }

    it 'allows an org owner' do
      create(:organization_membership, user: other_user, organization: organization, role: 'owner')

      expect(policy(org_project, current_user: other_user).apply(:view_per_person_stats?)).to be true
    end

    it 'allows a project owner and a project viewer' do
      create(:project_membership, project: org_project, user: person, role: 'owner')
      expect(policy(org_project, current_user: person).apply(:view_per_person_stats?)).to be true

      ProjectMembership.where(user: person).update_all(role: 'viewer')
      expect(policy(org_project, current_user: person).apply(:view_per_person_stats?)).to be true
    end

    it 'denies a project member' do
      create(:project_membership, project: org_project, user: person, role: 'member')

      expect(policy(org_project, current_user: person).apply(:view_per_person_stats?)).to be false
    end

    it 'denies a viewer whose org membership was removed' do
      outsider = create(:user)
      org_membership = create(:organization_membership, user: outsider, organization: organization, role: 'member')
      create(:project_membership, project: org_project, user: outsider, role: 'viewer')
      org_membership.delete

      expect(policy(org_project, current_user: outsider).apply(:view_per_person_stats?)).to be false
    end

    it 'allows only the owner of a personal project' do
      personal = create(:project, owner: person, organization: nil)

      expect(policy(personal, current_user: person).apply(:view_per_person_stats?)).to be true
      expect(policy(personal, current_user: other_user).apply(:view_per_person_stats?)).to be false
    end
  end

  describe '#reveal_otel_token? (AIX-864)' do
    let(:org_project) { create(:project, organization: organization) }
    let(:owner_user) { create(:user) }
    let(:member_user) { create(:user) }
    let(:viewer_user) { create(:user) }

    before do
      create(:organization_membership, user: owner_user, organization: organization, role: 'owner')
      create(:organization_membership, user: member_user, organization: organization, role: 'member')
      create(:organization_membership, user: viewer_user, organization: organization, role: 'viewer')
      create(:project_membership, user: owner_user, project: org_project, role: 'owner')
      create(:project_membership, user: member_user, project: org_project, role: 'member')
      create(:project_membership, user: viewer_user, project: org_project, role: 'viewer')
    end

    it 'allows a project owner' do
      expect(policy(org_project, current_user: owner_user).apply(:reveal_otel_token?)).to be true
    end

    it 'allows a project member' do
      expect(policy(org_project, current_user: member_user).apply(:reveal_otel_token?)).to be true
    end

    it 'allows an org owner without a project membership row' do
      rowless = create(:user)
      create(:organization_membership, user: rowless, organization: organization, role: 'owner')
      expect(policy(org_project, current_user: rowless).apply(:reveal_otel_token?)).to be true
    end

    it 'allows an org owner who has a project viewer row' do
      owner_viewer = create(:user)
      create(:organization_membership, user: owner_viewer, organization: organization, role: 'owner')
      create(:project_membership, user: owner_viewer, project: org_project, role: 'viewer')
      expect(policy(org_project, current_user: owner_viewer).apply(:reveal_otel_token?)).to be true
    end

    it 'denies an org member who is a project viewer' do
      member_viewer = create(:user)
      create(:organization_membership, user: member_viewer, organization: organization, role: 'member')
      create(:project_membership, user: member_viewer, project: org_project, role: 'viewer')
      expect(policy(org_project, current_user: member_viewer).apply(:reveal_otel_token?)).to be false
    end

    it 'denies a project viewer' do
      expect(policy(org_project, current_user: viewer_user).apply(:reveal_otel_token?)).to be false
    end

    it 'denies a non-member' do
      expect(policy(org_project, current_user: other_user).apply(:reveal_otel_token?)).to be false
    end

    it 'denies on a personal project (no org token to reveal)' do
      personal = create(:project, owner: owner_user, organization: nil)
      expect(policy(personal, current_user: owner_user).apply(:reveal_otel_token?)).to be false
    end

    it 'allows an org owner with no project membership (implicit owner)' do
      implicit_owner = create(:user)
      create(:organization_membership, user: implicit_owner, organization: organization, role: 'owner')

      expect(policy(org_project, current_user: implicit_owner).apply(:reveal_otel_token?)).to be true
    end

    it 'allows an org owner who also holds a project viewer row' do
      implicit_owner = create(:user)
      create(:organization_membership, user: implicit_owner, organization: organization, role: 'owner')
      create(:project_membership, user: implicit_owner, project: org_project, role: 'viewer')

      expect(policy(org_project, current_user: implicit_owner).apply(:reveal_otel_token?)).to be true
    end

    it 'denies an org member or viewer with no project membership' do
      %w[member viewer].each do |role|
        user = create(:user)
        create(:organization_membership, user: user, organization: organization, role: role)

        expect(policy(org_project, current_user: user).apply(:reveal_otel_token?)).to be false
      end
    end

    it 'denies an owner of a different organization' do
      other_org_owner = create(:user)
      create(:organization_membership, user: other_org_owner, organization: create(:organization), role: 'owner')

      expect(policy(org_project, current_user: other_org_owner).apply(:reveal_otel_token?)).to be false
    end

    it 'follows the current org role of a downgraded former owner' do
      former = create(:user)
      membership = create(:organization_membership, user: former, organization: organization, role: 'owner')
      membership.update!(role: 'member')

      expect(policy(org_project, current_user: former).apply(:reveal_otel_token?)).to be false
    end

    it 'denies an org owner on a personal project' do
      personal = create(:project, owner: create(:user), organization: nil)
      expect(policy(personal, current_user: owner_user).apply(:reveal_otel_token?)).to be false
    end
  end

  describe '#project_can_edit? (AIX-202)' do
    let(:org_project) { create(:project, organization: organization) }
    let(:actor) { create(:user) }

    def can_edit?(project, as:)
      policy(project, current_user: as).send(:project_can_edit?, project)
    end

    def org_role(actor, role)
      create(:organization_membership, user: actor, organization: organization, role: role)
    end

    it 'is true for an org owner without a project membership' do
      org_role(actor, 'owner')
      expect(can_edit?(org_project, as: actor)).to be true
    end

    it 'is true for a project owner and a project member' do
      %w[owner member].each do |role|
        u = create(:user)
        org_role(u, 'member')
        create(:project_membership, user: u, project: org_project, role: role)
        expect(can_edit?(org_project, as: u)).to be true
      end
    end

    it 'is false for a project viewer' do
      org_role(actor, 'viewer')
      create(:project_membership, user: actor, project: org_project, role: 'viewer')
      expect(can_edit?(org_project, as: actor)).to be false
    end

    it 'is false for an org member or viewer without a project row' do
      %w[member viewer].each do |role|
        u = create(:user)
        org_role(u, role)
        expect(can_edit?(org_project, as: u)).to be false
      end
    end

    it 'is false for an owner of another organization' do
      create(:organization_membership, user: actor, organization: create(:organization), role: 'owner')
      expect(can_edit?(org_project, as: actor)).to be false
    end

    it 'is true for the owner of a personal project' do
      personal = create(:project, owner: actor, organization: nil)
      expect(can_edit?(personal, as: actor)).to be true
    end
  end

  describe 'project viewer and aggregate stats (FLOW-80)' do
    let(:org_project) { create(:project, organization: organization) }
    let(:viewer_user) { create(:user) }

    before do
      create(:organization_membership, user: viewer_user, organization: organization, role: 'member')
      create(:project_membership, :viewer, user: viewer_user, project: org_project)
    end

    it 'admits a project viewer to project_events_stats?' do
      expect(policy(org_project, current_user: viewer_user).apply(:project_events_stats?)).to be true
    end

    it 'does not admit a viewer of another project' do
      other = create(:project, organization: organization)
      expect(policy(other, current_user: viewer_user).apply(:project_events_stats?)).to be false
    end

    it 'keeps project_stats? closed to a viewer (billing delegates to it)' do
      expect(policy(org_project, current_user: viewer_user).apply(:project_stats?)).to be false
    end

    it 'does not widen view_aggregate_stats? or export? for a viewer' do
      expect(policy(org_project, current_user: viewer_user).apply(:view_aggregate_stats?)).to be false
      expect(policy(org_project, current_user: viewer_user).apply(:export?)).to be false
    end
  end

  describe '#view_project_usage?' do
    let(:org_project) { create(:project, organization: organization, owner: nil) }
    let(:org_owner) { create(:user) }
    let(:project_owner) { create(:user) }
    let(:member_user) { create(:user) }
    let(:viewer_user) { create(:user) }

    before do
      create(:organization_membership, user: org_owner, organization: organization, role: 'owner')
      create(:organization_membership, user: project_owner, organization: organization, role: 'member')
      create(:organization_membership, user: member_user, organization: organization, role: 'member')
      create(:organization_membership, user: viewer_user, organization: organization, role: 'viewer')
      create(:project_membership, user: project_owner, project: org_project, role: 'owner')
      create(:project_membership, user: member_user, project: org_project, role: 'member')
      create(:project_membership, user: viewer_user, project: org_project, role: 'viewer')
    end

    it 'allows an org owner without a project membership row' do
      expect(policy(org_project, current_user: org_owner).apply(:view_project_usage?)).to be true
    end

    it 'allows a project owner' do
      expect(policy(org_project, current_user: project_owner).apply(:view_project_usage?)).to be true
    end

    it 'allows a project viewer' do
      expect(policy(org_project, current_user: viewer_user).apply(:view_project_usage?)).to be true
    end

    it 'denies a plain project member' do
      expect(policy(org_project, current_user: member_user).apply(:view_project_usage?)).to be false
    end

    it 'denies a viewer whose org membership was removed' do
      viewer_user.organization_memberships.find_by(organization: organization).delete
      expect(policy(org_project, current_user: viewer_user.reload).apply(:view_project_usage?)).to be false
    end

    it 'denies a non-member' do
      expect(policy(org_project, current_user: other_user).apply(:view_project_usage?)).to be false
    end

    it 'allows the owner of a personal project and denies others' do
      personal = create(:project, owner: user, organization: nil)
      expect(policy(personal, current_user: user).apply(:view_project_usage?)).to be true
      expect(policy(personal, current_user: other_user).apply(:view_project_usage?)).to be false
    end
  end
end
