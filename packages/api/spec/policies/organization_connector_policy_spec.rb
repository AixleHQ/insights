# frozen_string_literal: true

require 'rails_helper'

RSpec.describe OrganizationConnectorPolicy, type: :policy do
  let(:owner) { create(:user) }
  let(:admin) { create(:user) }
  let(:member) { create(:user) }
  let(:non_member) { create(:user) }
  let(:global_admin) { create(:user, :global_admin) }
  let(:organization) { create(:organization) }
  let(:connector) { create(:organization_connector, organization: organization) }

  before do
    create(:organization_membership, user: owner, organization: organization, role: 'owner')
    create(:organization_membership, user: admin, organization: organization, role: 'owner')
    create(:organization_membership, user: member, organization: organization, role: 'member')
  end

  def policy(record, current_user:)
    described_class.new(record, user: current_user, organization: organization)
  end

  describe 'otel org token switch-off (FLOW-222)' do
    let(:otel_connector) { create(:organization_connector, :otel, organization: organization) }

    %i[disable? enable?].each do |rule|
      it "allows only a platform admin to #{rule} the otel connector" do
        expect(policy(otel_connector, current_user: global_admin).apply(rule)).to be true
        expect(policy(otel_connector, current_user: owner).apply(rule)).to be false
        expect(policy(otel_connector, current_user: member).apply(rule)).to be false
      end

      it "still lets an owner #{rule} other connector types" do
        expect(policy(connector, current_user: owner).apply(rule)).to be true
      end
    end
  end

  describe '#reveal_token?' do
    it 'allows owners' do
      expect(policy(connector, current_user: owner).apply(:reveal_token?)).to be true
    end

    it 'allows platform admins' do
      expect(policy(connector, current_user: global_admin).apply(:reveal_token?)).to be true
    end

    it 'denies plain members and non-members' do
      expect(policy(connector, current_user: member).apply(:reveal_token?)).to be false
      expect(policy(connector, current_user: non_member).apply(:reveal_token?)).to be false
    end
  end

  %i[available_repos? available_projects?].each do |rule|
    describe "##{rule}" do
      let(:other_org) { create(:organization) }

      def make_po(user, project_org)
        OrganizationMembership.find_or_create_by!(user: user, organization: project_org) { |m| m.role = 'member' }
        project = create(:project, organization: project_org)
        create(:project_membership, :owner, user: user, project: project)
        project
      end

      it 'allows org owners and global admins' do
        expect(policy(connector, current_user: owner).apply(rule)).to be true
        expect(policy(connector, current_user: global_admin).apply(rule)).to be true
      end

      it 'allows an org member who owns a project of the org via project_memberships' do
        make_po(member, organization)
        expect(policy(connector, current_user: member).apply(rule)).to be true
      end

      it 'denies an org member who is only a project member or viewer' do
        create(:project_membership, user: member, project: create(:project, organization: organization))
        create(:project_membership, :viewer, user: member, project: create(:project, organization: organization))
        expect(policy(connector, current_user: member).apply(rule)).to be false
      end

      it 'denies an org member without projects' do
        expect(policy(connector, current_user: member).apply(rule)).to be false
      end

      it 'denies an owner of a project in another org only' do
        create(:organization_membership, user: member, organization: other_org, role: 'member')
        make_po(member, other_org)
        expect(policy(connector, current_user: member).apply(rule)).to be false
      end

      it 'denies an owner of a personal project only' do
        create(:project, :personal, owner: member)
        expect(policy(connector, current_user: member).apply(rule)).to be false
      end

      it 'denies a project owner whose org membership was removed' do
        make_po(non_member, organization)
        OrganizationMembership.where(user: non_member, organization: organization).destroy_all
        expect(policy(connector, current_user: non_member).apply(rule)).to be false
      end

      it 'denies non-members' do
        expect(policy(connector, current_user: non_member).apply(rule)).to be false
      end
    end
  end

  describe '#index? and #sync_status?' do
    let(:org_viewer) { create(:user) }
    let(:project_owner) { create(:user) }
    let(:other_org_owner) { create(:user) }

    before do
      create(:organization_membership, user: org_viewer, organization: organization, role: 'viewer')
      create(:organization_membership, user: project_owner, organization: organization, role: 'member')
      project = create(:project, organization: organization, owner: nil)
      create(:project_membership, user: project_owner, project: project, role: 'owner')
      create(:organization_membership, user: other_org_owner, organization: create(:organization), role: 'owner')
    end

    %i[index? sync_status?].each do |rule|
      it "#{rule} allows owners, members, viewers, project owners and platform admins" do
        [ owner, admin, member, org_viewer, project_owner, global_admin ].each do |user|
          expect(policy(connector, current_user: user).apply(rule)).to be true
        end
      end

      it "#{rule} denies non-members and another org's owner" do
        expect(policy(connector, current_user: non_member).apply(rule)).to be false
        expect(policy(connector, current_user: other_org_owner).apply(rule)).to be false
      end
    end
  end

  describe '#show?' do
    it 'allows members to view' do
      expect(policy(connector, current_user: member).apply(:show?)).to be true
    end

    it 'denies non-members' do
      expect(policy(connector, current_user: non_member).apply(:show?)).to be false
    end

    it 'allows global admins' do
      expect(policy(connector, current_user: global_admin).apply(:show?)).to be true
    end
  end

  describe '#create?' do
    it 'allows admins to create' do
      expect(policy(connector, current_user: admin).apply(:create?)).to be true
    end

    it 'allows owners to create' do
      expect(policy(connector, current_user: owner).apply(:create?)).to be true
    end

    it 'denies regular members' do
      expect(policy(connector, current_user: member).apply(:create?)).to be false
    end

    it 'denies non-members' do
      expect(policy(connector, current_user: non_member).apply(:create?)).to be false
    end

    it 'allows global admins' do
      expect(policy(connector, current_user: global_admin).apply(:create?)).to be true
    end
  end

  describe '#update?' do
    it 'allows admins to update' do
      expect(policy(connector, current_user: admin).apply(:update?)).to be true
    end

    it 'allows owners to update' do
      expect(policy(connector, current_user: owner).apply(:update?)).to be true
    end

    it 'denies regular members' do
      expect(policy(connector, current_user: member).apply(:update?)).to be false
    end

    it 'allows global admins' do
      expect(policy(connector, current_user: global_admin).apply(:update?)).to be true
    end
  end

  describe '#destroy?' do
    it 'allows admins to destroy' do
      expect(policy(connector, current_user: admin).apply(:destroy?)).to be true
    end

    it 'allows owners to destroy' do
      expect(policy(connector, current_user: owner).apply(:destroy?)).to be true
    end

    it 'denies regular members' do
      expect(policy(connector, current_user: member).apply(:destroy?)).to be false
    end

    it 'allows global admins' do
      expect(policy(connector, current_user: global_admin).apply(:destroy?)).to be true
    end
  end

  describe '#test?' do
    it 'allows admins to test' do
      expect(policy(connector, current_user: admin).apply(:test?)).to be true
    end

    it 'denies regular members' do
      expect(policy(connector, current_user: member).apply(:test?)).to be false
    end

    it 'allows global admins' do
      expect(policy(connector, current_user: global_admin).apply(:test?)).to be true
    end
  end

  describe '#sync?' do
    it 'allows admins to sync' do
      expect(policy(connector, current_user: admin).apply(:sync?)).to be true
    end

    it 'denies regular members' do
      expect(policy(connector, current_user: member).apply(:sync?)).to be false
    end

    it 'allows global admins' do
      expect(policy(connector, current_user: global_admin).apply(:sync?)).to be true
    end
  end

  describe '#authorize?' do
    it 'allows admins to authorize' do
      expect(policy(connector, current_user: admin).apply(:authorize?)).to be true
    end

    it 'denies regular members' do
      expect(policy(connector, current_user: member).apply(:authorize?)).to be false
    end

    it 'allows global admins' do
      expect(policy(connector, current_user: global_admin).apply(:authorize?)).to be true
    end
  end

  describe '#callback?' do
    it 'allows admins' do
      expect(policy(connector, current_user: admin).apply(:callback?)).to be true
    end

    it 'denies regular members' do
      expect(policy(connector, current_user: member).apply(:callback?)).to be false
    end

    it 'allows global admins' do
      expect(policy(connector, current_user: global_admin).apply(:callback?)).to be true
    end
  end
end
