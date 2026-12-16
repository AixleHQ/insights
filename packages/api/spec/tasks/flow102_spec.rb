# frozen_string_literal: true

require "rails_helper"
require "rake"

RSpec.describe "flow102 rake tasks" do
  before(:all) do
    Rails.application.load_tasks
  end

  let(:organization) { create(:organization) }
  let!(:owner) { create(:organization_membership, organization: organization, role: "owner").user }

  def run(name)
    task = Rake::Task["flow102:#{name}"]
    task.reenable
    expect { task.invoke(organization.slug) }.to output.to_stdout
  end

  it "seeds namespaced events with and without a repository, idempotently" do
    run("seed_repository_filter_events")
    run("seed_repository_filter_events")

    seeded = organization.tool_events.where("metadata->>'seed' = ?", "flow-102")
    expect(seeded.count).to eq(5)
    expect(seeded.where.not(repository_id: nil).count).to eq(2)
    expect(seeded.where(repository_id: nil, project_id: nil).count).to eq(1)
    expect(Repository.where(organization_id: organization.id, full_name: "flow-102/uat-repo").count).to eq(1)
  end

  it "cleanup removes only the seeded records" do
    unrelated = create(:tool_event, organization: organization, user: owner)
    run("seed_repository_filter_events")
    run("cleanup")

    expect(organization.tool_events.to_a).to eq([ unrelated ])
    expect(Repository.where(full_name: "flow-102/uat-repo")).to be_empty
    expect(Project.where(organization: organization, name: "FLOW-102 UAT project")).to be_empty
  end
end
