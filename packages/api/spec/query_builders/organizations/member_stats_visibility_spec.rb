# frozen_string_literal: true

require "rails_helper"

RSpec.describe Organizations::MemberStatsVisibility do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization: organization, owner: nil) }
  let(:caller_user) { create(:user) }
  let(:peer) { create(:user) }
  let(:stranger) { create(:user) }
  let(:user_ids) { [ caller_user.id, peer.id, stranger.id ] }

  before do
    [ caller_user, peer, stranger ].each do |u|
      create(:organization_membership, user: u, organization: organization, role: "member")
    end
  end

  def visible
    described_class.call(user: caller_user, organization: organization, user_ids: user_ids)
  end

  it "returns :all for an org owner" do
    OrganizationMembership.find_by(user: caller_user).update!(role: "owner")

    expect(visible).to eq(:all)
  end

  it "returns :all for a global admin" do
    caller_user.update!(global_admin: true)

    expect(visible).to eq(:all)
  end

  it "returns only the caller for a plain member" do
    expect(visible).to eq(Set[caller_user.id])
  end

  it "adds members who share a project the caller owns" do
    create(:project_membership, project: project, user: caller_user, role: "owner")
    create(:project_membership, project: project, user: peer, role: "member")

    expect(visible).to eq(Set[caller_user.id, peer.id])
  end

  it "grants nothing for a project the caller only belongs to as member or viewer" do
    create(:project_membership, project: project, user: caller_user, role: "member")
    create(:project_membership, project: project, user: peer, role: "member")

    expect(visible).to eq(Set[caller_user.id])
  end

  it "ignores projects owned in another organization" do
    other_org = create(:organization)
    other_project = create(:project, organization: other_org, owner: nil)
    create(:organization_membership, user: caller_user, organization: other_org, role: "member")
    create(:organization_membership, user: peer, organization: other_org, role: "member")
    create(:project_membership, project: other_project, user: caller_user, role: "owner")
    create(:project_membership, project: other_project, user: peer, role: "member")

    expect(visible).to eq(Set[caller_user.id])
  end

  it "grants nothing beyond the own row when the caller left the organization (orphaned owner row)" do
    create(:project_membership, project: project, user: caller_user, role: "owner")
    create(:project_membership, project: project, user: peer, role: "member")
    OrganizationMembership.find_by(user: caller_user).delete

    expect(visible).to eq(Set[caller_user.id])
  end
end
