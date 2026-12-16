# frozen_string_literal: true

require "rails_helper"
require "rake"

RSpec.describe "tasks:uat_326:seed" do
  let(:owner_email) { "uat-owner@uat.insights.example.com" }
  let!(:owner) { create(:user, email: owner_email) }
  let!(:home_org) { create(:organization) }
  let!(:membership) { create(:organization_membership, user: owner, organization: home_org, role: "owner") }

  before do
    Rails.application.load_tasks unless Rake::Task.task_defined?("tasks:uat_326:seed")
    Rake::Task["tasks:uat_326:seed"].reenable
  end

  def run_seed
    Rake::Task["tasks:uat_326:seed"].reenable
    expect { Rake::Task["tasks:uat_326:seed"].invoke }.to output(/uat-326 seeded/).to_stdout
  end

  it "creates a favorite in the home org, in a second org, and a personal one, with defaults only" do
    run_seed

    favorites = owner.favorited_projects.where("projects.slug LIKE 'uat-326-%'")
    expect(favorites.count).to eq(3)
    expect(favorites.where(organization_id: home_org.id).count).to eq(1)
    expect(favorites.where(organization_id: nil).pick(:owner_id)).to eq(owner.id)
    other = favorites.where.not(organization_id: [ nil, home_org.id ]).first
    expect(other.organization.members).to include(owner)
  end

  it "is idempotent" do
    run_seed
    expect { run_seed }.not_to change { [ Project.count, Organization.count, UserProjectFavorite.count, OrganizationMembership.count ] }
  end

  it "skips quietly when the UAT owner does not exist" do
    owner.update_column(:email, "someone-else@example.com")
    Rake::Task["tasks:uat_326:seed"].reenable
    expect { Rake::Task["tasks:uat_326:seed"].invoke }.to output(/uat-326 skipped/).to_stdout
  end
end
