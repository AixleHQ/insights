# frozen_string_literal: true

require 'rails_helper'

RSpec.describe UserExportPolicy, type: :policy do
  let(:org) { create(:organization) }
  let(:org_owner_user) { create(:user) }
  let(:org_member_user) { create(:user) }
  let(:unrelated_user) { create(:user) }
  let(:global_admin) { create(:user, :global_admin) }

  let!(:owner_membership) { create(:organization_membership, user: org_owner_user, organization: org, role: 'owner') }
  let!(:member_membership) { create(:organization_membership, user: org_member_user, organization: org, role: 'member') }

  def policy(record, current_user:)
    described_class.new(record, user: current_user, organization: nil)
  end

  describe '#show?' do
    it 'allows an org owner to export their own data' do
      expect(policy(org_owner_user, current_user: org_owner_user).apply(:show?)).to be true
    end

    it 'denies an org member from exporting their own data' do
      expect(policy(org_member_user, current_user: org_member_user).apply(:show?)).to be false
    end

    it "denies an org owner from exporting another user's data" do
      expect(policy(org_member_user, current_user: org_owner_user).apply(:show?)).to be false
    end

    it 'denies a user with no org membership' do
      expect(policy(unrelated_user, current_user: unrelated_user).apply(:show?)).to be false
    end

    it 'allows a global admin to export their own data' do
      expect(policy(global_admin, current_user: global_admin).apply(:show?)).to be true
    end
  end
end
