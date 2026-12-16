# frozen_string_literal: true

require "rails_helper"
require "rake"

RSpec.describe "tasks:uat_336:seed" do
  before(:all) { Rails.application.load_tasks }

  let!(:member) { create(:user, email: "uat-member@uat.insights.example.com") }

  before do
    stub_const("ENV", ENV.to_hash.except("UAT_MEMBER_EMAIL", "MEMBER_EMAIL"))
  end

  def run
    Rake::Task["tasks:uat_336:seed"].reenable
    Rake::Task["tasks:uat_336:seed"].invoke
  end

  it "gives the default UAT member 12 uat-336 organizations without any env" do
    expect { run }.to output(/uat-336 seeded/).to_stdout

    expect(member.organizations.where("slug LIKE 'uat-336-%'").count).to eq(12)
    expect(OrganizationMembership.where(user: member).pluck(:role).uniq).to eq([ "member" ])
  end

  it "is idempotent and leaves other organizations alone" do
    other = create(:organization)
    run
    expect { run }.not_to change { Organization.where("slug LIKE 'uat-336-%'").count }
    expect(Organization.exists?(other.id)).to be(true)
  end

  it "skips instead of aborting when the member does not exist" do
    member.destroy
    expect { run }.to output(/uat-336 skipped/).to_stdout
    expect(Organization.where("slug LIKE 'uat-336-%'")).to be_empty
  end
end
