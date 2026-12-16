# frozen_string_literal: true

require "rails_helper"

RSpec.describe Projects::ContributorUserIds do
  describe ".call" do
    context "with an organization project" do
      let(:organization) { create(:organization) }
      let(:project) { create(:project, organization: organization) }

      it "includes organization owners even without a project membership row" do
        owner = create(:user)
        create(:organization_membership, organization: organization, user: owner, role: "owner")

        expect(described_class.call(project)).to include(owner.id)
      end

      it "includes project members and owners but excludes viewers" do
        member = create(:user)
        project_owner = create(:user)
        viewer = create(:user)
        [ member, project_owner, viewer ].each do |u|
          create(:organization_membership, organization: organization, user: u, role: "member")
        end
        create(:project_membership, project: project, user: member, role: "member")
        create(:project_membership, project: project, user: project_owner, role: "owner")
        create(:project_membership, project: project, user: viewer, role: "viewer")

        ids = described_class.call(project)

        expect(ids).to include(member.id, project_owner.id)
        expect(ids).not_to include(viewer.id)
      end

      it "excludes plain organization members and viewers who are not in the project" do
        org_member = create(:user)
        org_viewer = create(:user)
        create(:organization_membership, organization: organization, user: org_member, role: "member")
        create(:organization_membership, organization: organization, user: org_viewer, role: "viewer")

        ids = described_class.call(project)

        expect(ids).not_to include(org_member.id, org_viewer.id)
      end
    end

    context "with a personal project" do
      it "returns only the project owner" do
        owner = create(:user)
        project = create(:project, :personal, owner: owner)

        expect(described_class.call(project)).to contain_exactly(owner.id)
      end
    end
  end
end
