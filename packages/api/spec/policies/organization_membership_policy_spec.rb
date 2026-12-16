# frozen_string_literal: true

require 'rails_helper'

RSpec.describe OrganizationMembershipPolicy, type: :policy do
  let(:owner) { create(:user) }
  let(:admin) { create(:user) }
  let(:member) { create(:user) }
  let(:non_member) { create(:user) }
  let(:global_admin) { create(:user, :global_admin) }
  let(:organization) { create(:organization) }
  let!(:owner_membership) { create(:organization_membership, user: owner, organization: organization, role: 'owner') }
  let!(:admin_membership) { create(:organization_membership, user: admin, organization: organization, role: 'owner') }
  let!(:member_membership) { create(:organization_membership, user: member, organization: organization, role: 'member') }

  def policy(record, current_user:, org: nil)
    described_class.new(record, user: current_user, organization: org || record&.organization)
  end

  describe '#index?' do
    it 'allows members to list memberships' do
      expect(policy(member_membership, current_user: member).apply(:index?)).to be true
    end

    it 'denies non-members' do
      expect(policy(member_membership, current_user: non_member).apply(:index?)).to be false
    end
  end

  describe '#create?' do
    let(:new_membership) { organization.organization_memberships.new(role: 'member') }

    it 'allows admins to add members' do
      expect(policy(new_membership, current_user: admin).apply(:create?)).to be true
    end

    it 'denies regular members' do
      expect(policy(new_membership, current_user: member).apply(:create?)).to be false
    end
  end

  describe '#update?' do
    it 'allows owners to update non-owner memberships' do
      expect(policy(member_membership, current_user: admin).apply(:update?)).to be true
    end

    it 'denies members from updating any memberships' do
      expect(policy(member_membership, current_user: member).apply(:update?)).to be false
    end

    it 'allows owners to update other owner memberships' do
      other_owner = create(:user)
      other_owner_membership = create(:organization_membership, user: other_owner, organization: organization, role: 'owner')

      expect(policy(other_owner_membership, current_user: owner).apply(:update?)).to be true
    end

    it 'denies an owner from updating their own membership' do
      expect(policy(owner_membership, current_user: owner).apply(:update?)).to be false
    end

    it 'allows global admins' do
      expect(policy(owner_membership, current_user: global_admin).apply(:update?)).to be true
    end
  end

  describe '#destroy?' do
    it 'allows owners to remove non-owner members' do
      expect(policy(member_membership, current_user: admin).apply(:destroy?)).to be true
    end

    it 'denies members from removing other members' do
      other_member = create(:user)
      other_membership = create(:organization_membership, user: other_member, organization: organization, role: 'member')

      expect(policy(other_membership, current_user: member).apply(:destroy?)).to be false
    end

    it 'allows members to leave themselves' do
      expect(policy(member_membership, current_user: member).apply(:destroy?)).to be true
    end

    it 'allows viewers to leave themselves' do
      viewer = create(:user)
      viewer_membership = create(:organization_membership, user: viewer, organization: organization, role: 'viewer')

      expect(policy(viewer_membership, current_user: viewer).apply(:destroy?)).to be true
    end

    it 'allows owners to remove other owners' do
      other_owner = create(:user)
      other_owner_membership = create(:organization_membership, user: other_owner, organization: organization, role: 'owner')

      expect(policy(other_owner_membership, current_user: owner).apply(:destroy?)).to be true
    end

    it 'allows an owner to leave when another owner exists' do
      expect(policy(owner_membership, current_user: owner).apply(:destroy?)).to be true
    end

    it 'denies a sole owner from leaving' do
      admin_membership.destroy!

      expect(policy(owner_membership, current_user: owner).apply(:destroy?)).to be false
    end

    it 'allows global admins to remove members' do
      expect(policy(member_membership, current_user: global_admin).apply(:destroy?)).to be true
    end
  end

  describe '#removal_preview?' do
    it 'mirrors destroy?' do
      expect(policy(member_membership, current_user: owner).apply(:removal_preview?)).to be true
      expect(policy(member_membership, current_user: member).apply(:removal_preview?)).to be true
      expect(policy(owner_membership, current_user: member).apply(:removal_preview?)).to be false
    end
  end

  describe '#dashboard_stats?' do
    it 'allows a member to view their own dashboard stats' do
      expect(policy(member_membership, current_user: member).apply(:dashboard_stats?)).to be true
    end

    it 'denies a member from viewing another member dashboard stats' do
      other_member = create(:user)
      other_membership = create(:organization_membership, user: other_member, organization: organization, role: 'member')

      expect(policy(member_membership, current_user: other_member).apply(:dashboard_stats?)).to be false
      expect(policy(other_membership, current_user: member).apply(:dashboard_stats?)).to be false
    end

    it 'allows an owner to view any member dashboard stats' do
      expect(policy(member_membership, current_user: owner).apply(:dashboard_stats?)).to be true
    end

    it 'allows a global admin to view any member dashboard stats' do
      expect(policy(member_membership, current_user: global_admin).apply(:dashboard_stats?)).to be true
    end

    it 'denies a non-member' do
      expect(policy(member_membership, current_user: non_member).apply(:dashboard_stats?)).to be false
    end
  end

  describe '#member_heatmap?' do
    it 'delegates to dashboard_stats? — member can view own, denied for another member' do
      other_member = create(:user)
      create(:organization_membership, user: other_member, organization: organization, role: 'member')

      expect(policy(member_membership, current_user: member).apply(:member_heatmap?)).to be true
      expect(policy(member_membership, current_user: other_member).apply(:member_heatmap?)).to be false
      expect(policy(member_membership, current_user: owner).apply(:member_heatmap?)).to be true
    end
  end

  describe '#member_daily_by_tool?' do
    it 'delegates to dashboard_stats? — member can view own, denied for another member' do
      other_member = create(:user)
      create(:organization_membership, user: other_member, organization: organization, role: 'member')

      expect(policy(member_membership, current_user: member).apply(:member_daily_by_tool?)).to be true
      expect(policy(member_membership, current_user: other_member).apply(:member_daily_by_tool?)).to be false
      expect(policy(member_membership, current_user: owner).apply(:member_daily_by_tool?)).to be true
    end
  end

  describe '#member_daily_by_model?' do
    it 'delegates to dashboard_stats? — member can view own, denied for another member' do
      other_member = create(:user)
      create(:organization_membership, user: other_member, organization: organization, role: 'member')

      expect(policy(member_membership, current_user: member).apply(:member_daily_by_model?)).to be true
      expect(policy(member_membership, current_user: other_member).apply(:member_daily_by_model?)).to be false
      expect(policy(member_membership, current_user: owner).apply(:member_daily_by_model?)).to be true
    end
  end

  describe '#prompt_insights?' do
    it 'delegates to dashboard_stats? — member can view own, denied for another member' do
      other_member = create(:user)
      create(:organization_membership, user: other_member, organization: organization, role: 'member')

      expect(policy(member_membership, current_user: member).apply(:prompt_insights?)).to be true
      expect(policy(member_membership, current_user: other_member).apply(:prompt_insights?)).to be false
      expect(policy(member_membership, current_user: owner).apply(:prompt_insights?)).to be true
    end
  end

  describe 'project owner over a member (FLOW-45)' do
    let(:project) { create(:project, organization: organization, owner: nil) }
    let(:po_user) { create(:user) }
    let!(:po_org_membership) { create(:organization_membership, user: po_user, organization: organization) }
    let!(:po_project_membership) { create(:project_membership, user: po_user, project: project, role: 'owner') }
    let!(:member_project_membership) { create(:project_membership, user: member, project: project, role: 'member') }

    personal_rules = %i[dashboard_stats? member_heatmap? prompt_insights? cost_profile?
                        connected_principals? member_daily_by_tool?]

    personal_rules.each do |rule|
      describe "##{rule}" do
        it 'allows self, org owner and global admin' do
          expect(policy(member_membership, current_user: member).apply(rule)).to be true
          expect(policy(member_membership, current_user: owner).apply(rule)).to be true
          expect(policy(member_membership, current_user: global_admin).apply(rule)).to be true
        end

        it 'allows a project owner over a member of the owned project' do
          expect(policy(member_membership, current_user: po_user).apply(rule)).to be true
        end

        it 'denies a project owner of an unrelated project' do
          other_project = create(:project, organization: organization, owner: nil)
          other_po = create(:user)
          create(:organization_membership, user: other_po, organization: organization)
          create(:project_membership, user: other_po, project: other_project, role: 'owner')
          expect(policy(member_membership, current_user: other_po).apply(rule)).to be false
        end

        it 'denies a project member and a viewer peer' do
          %w[member viewer].each do |role|
            peer = create(:user)
            create(:organization_membership, user: peer, organization: organization)
            create(:project_membership, user: peer, project: project, role: role)
            expect(policy(member_membership, current_user: peer).apply(rule)).to be false
          end
        end

        it 'denies a project owner demoted to member' do
          po_project_membership.update_columns(role: 'member')
          expect(policy(member_membership, current_user: po_user).apply(rule)).to be false
        end

        it 'denies a project owner whose shared owned project is in another organization' do
          other_org = create(:organization)
          other_project = create(:project, organization: other_org, owner: nil)
          create(:organization_membership, user: po_user, organization: other_org)
          create(:organization_membership, user: member, organization: other_org)
          create(:project_membership, user: po_user, project: other_project, role: 'owner')
          create(:project_membership, user: member, project: other_project, role: 'member')
          po_project_membership.delete
          expect(policy(member_membership, current_user: po_user).apply(rule)).to be false
        end
      end
    end

    describe '#billing_detail?' do
      it 'allows self, org owner and global admin' do
        expect(policy(member_membership, current_user: member).apply(:billing_detail?)).to be true
        expect(policy(member_membership, current_user: owner).apply(:billing_detail?)).to be true
        expect(policy(member_membership, current_user: global_admin).apply(:billing_detail?)).to be true
      end

      it 'denies a project owner over the member' do
        expect(policy(member_membership, current_user: po_user).apply(:billing_detail?)).to be false
      end
    end
  end

  describe '#stats?' do
    let(:project) { create(:project, organization: organization, owner: nil) }
    let(:project_owner_user) { create(:user) }
    let(:unrelated_user) { create(:user) }
    let!(:project_owner_org_membership) { create(:organization_membership, user: project_owner_user, organization: organization) }
    let!(:unrelated_org_membership) { create(:organization_membership, user: unrelated_user, organization: organization) }
    let!(:project_owner_membership) { create(:project_membership, user: project_owner_user, project: project, role: 'owner') }
    let!(:member_project_membership) { create(:project_membership, user: member, project: project, role: 'member') }

    it 'allows a member to view their own stats' do
      expect(policy(member_membership, current_user: member).apply(:stats?)).to be true
    end

    it 'allows an org owner to view any member\'s stats' do
      expect(policy(member_membership, current_user: owner).apply(:stats?)).to be true
    end

    it 'allows a project owner to view a shared project member\'s stats' do
      expect(policy(member_membership, current_user: project_owner_user).apply(:stats?)).to be true
    end

    it 'denies a plain org member from viewing another member\'s stats' do
      expect(policy(member_membership, current_user: unrelated_user).apply(:stats?)).to be false
    end

    it 'denies a project member from viewing a peer\'s stats' do
      peer = create(:user)
      create(:organization_membership, user: peer, organization: organization)
      create(:project_membership, user: peer, project: project, role: 'member')
      expect(policy(member_membership, current_user: peer).apply(:stats?)).to be false
    end

    it 'denies a project owner whose shared project is in another organization' do
      other_org = create(:organization)
      other_project = create(:project, organization: other_org, owner: nil)
      create(:organization_membership, user: project_owner_user, organization: other_org)
      create(:organization_membership, user: member, organization: other_org)
      create(:project_membership, user: project_owner_user, project: other_project, role: 'owner')
      create(:project_membership, user: member, project: other_project, role: 'member')
      # Drop same-org project ownership so only the cross-org share remains.
      # Use delete (bypass callbacks) — ensure_not_last_owner would abort destroy!
      # when this user is the sole owner; direct DB removal is correct for policy setup.
      project_owner_membership.delete

      expect(policy(member_membership, current_user: project_owner_user).apply(:stats?)).to be false
    end

    it 'allows a global admin' do
      expect(policy(member_membership, current_user: global_admin).apply(:stats?)).to be true
    end
  end

  describe '#events?' do
    it 'matches stats? behavior (alias smoke test)' do
      expect(policy(member_membership, current_user: member).apply(:events?)).to be true
      plain_peer = create(:user)
      create(:organization_membership, user: plain_peer, organization: organization)
      expect(policy(member_membership, current_user: plain_peer).apply(:events?)).to be false
    end
  end
end
