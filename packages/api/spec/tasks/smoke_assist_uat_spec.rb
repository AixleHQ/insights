# frozen_string_literal: true

require "rails_helper"
require "rake"

RSpec.describe "smoke_assist:uat_seed" do
  before(:all) { Rails.application.load_tasks }

  let!(:owner) { create(:user, email: "uat-owner@uat.insights.example.com") }
  let!(:member) { create(:user, email: "uat-member@uat.insights.example.com") }
  let!(:viewer) { create(:user, email: "uat-viewer@uat.insights.example.com") }

  def run
    Rake::Task["smoke_assist:uat_seed"].reenable
    Rake::Task["smoke_assist:uat_seed"].invoke
  end

  def sandbox
    Organization.find_by(slug: "uat-assist-sandbox")
  end

  def snapshot
    org = sandbox
    {
      roles: org.organization_memberships.map { |m| [ m.user.email, m.role ] }.sort,
      projects: org.projects.order(:slug).map { |p| [ p.slug, p.project_memberships.map { |m| [ m.user_id, m.role ] }.sort ] },
      events: ToolEvent.where(organization_id: org.id).count,
      connectors: org.organization_connectors.order(:label).pluck(:connector_type, :status, :is_active),
      invitations: org.invitations.count
    }
  end

  it "seeds the sandbox org with UAT roles, projects, events and connectors" do
    expect { run }.to output(/smoke_assist sandbox seeded/).to_stdout

    expect(snapshot).to eq(
      roles: [ [ owner.email, "owner" ], [ member.email, "member" ], [ viewer.email, "viewer" ] ].sort,
      projects: [
        [ "uat-assist-alpha", [ [ member.id, "member" ], [ viewer.id, "viewer" ] ].sort ],
        [ "uat-assist-beta", [] ]
      ],
      events: 30,
      connectors: [ [ "openai", "error", false ], [ "openrouter", "connected", false ] ],
      invitations: 0
    )
  end

  it "is idempotent" do
    run
    first = snapshot

    expect { run }.not_to change { [ Organization.count, Project.count, ToolEvent.count, OrganizationConnector.count ] }
    expect(snapshot).to eq(first)
  end

  it "removes and restores whatever a walk changed inside the sandbox" do
    run
    expected = snapshot
    org = sandbox
    stranger = create(:user)
    create(:organization_membership, organization: org, user: stranger, role: "member")
    org.organization_memberships.find_by(user: member).update!(role: "viewer")
    create(:project, organization: org, owner: nil, slug: "uat-assist-205-new", name: "Walk project")
    create(:invitation, organization: org, email: "walk@example.com")
    create(:organization_connector, organization: org, connector_type: "github", label: "walk")
    ToolEvent.where(organization_id: org.id).first.destroy

    run

    expect(snapshot).to eq(expected)
  end

  it "does not touch other organizations" do
    other = create(:organization)
    create(:organization_membership, organization: other, user: member, role: "owner")
    project = create(:project, organization: other, owner: nil)

    run

    expect(other.organization_memberships.find_by(user: member).role).to eq("owner")
    expect(Project.exists?(project.id)).to be(true)
  end

  it "skips missing member and viewer users instead of aborting" do
    member.destroy!
    viewer.destroy!

    run

    expect(snapshot[:roles]).to eq([ [ owner.email, "owner" ] ])
  end

  it "does nothing without the owner user and exits cleanly" do
    owner.destroy!

    expect { run }.to output(/skipped/).to_stdout
    expect(sandbox).to be_nil
  end
end
