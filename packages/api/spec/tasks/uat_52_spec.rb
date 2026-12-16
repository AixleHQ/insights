# frozen_string_literal: true

require "rails_helper"
require "rake"

RSpec.describe "tasks:uat_52" do
  before(:all) { Rails.application.load_tasks }

  let(:organization) { create(:organization) }
  let(:owner) { create(:user) }

  before do
    create(:organization_membership, organization: organization, user: owner, role: "owner")
    stub_const("ENV", ENV.to_hash.merge("ORG_SLUG" => organization.slug))
    %w[seed cleanup].each { |t| Rake::Task["tasks:uat_52:#{t}"].reenable }
  end

  def run(task)
    Rake::Task["tasks:uat_52:#{task}"].reenable
    Rake::Task["tasks:uat_52:#{task}"].invoke
  end

  it "seeds a primary and a secondary project sharing one repository" do
    expect { run(:seed) }.to output(/uat-52 seeded/).to_stdout

    primary = Project.find_by!(organization: organization, slug: "uat-52-primary")
    secondary = Project.find_by!(organization: organization, slug: "uat-52-secondary")
    repo = Repository.find_by!(organization: organization, full_name: "uat-52/shared-repo")

    expect(repo.project).to eq(primary)
    expect(ProjectRepository.find_by!(project: secondary, repository: repo).is_primary).to be(false)
    expect(ToolEvent.where(repository: repo, project: primary).count).to eq(20)
  end

  it "is idempotent" do
    run(:seed)
    expect { run(:seed) }.not_to change { [ Project.count, Repository.count, ToolEvent.count, ProjectRepository.count ] }
  end

  it "cleanup removes exactly the seeded rows" do
    other = create(:project, organization: organization, owner: nil)
    run(:seed)

    expect { run(:cleanup) }.to output(/cleaned up/).to_stdout

    expect(Project.where(slug: %w[uat-52-primary uat-52-secondary])).to be_empty
    expect(ToolEvent.where(organization: organization)).to be_empty
    expect(Repository.where(organization: organization)).to be_empty
    expect(Project.exists?(other.id)).to be(true)
  end
end
