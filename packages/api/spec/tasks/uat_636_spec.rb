require "rails_helper"
require "rake"

RSpec.describe "uat_636 rake tasks" do
  let(:user) { create(:user) }
  let(:organization) { create(:organization) }

  before do
    Rails.application.load_tasks unless Rake::Task.task_defined?("uat_636:seed")
    create(:organization_membership, user: user, organization: organization)
    stub_const("ENV", ENV.to_hash.merge("UAT_636_USER_EMAIL" => user.email))
    %w[seed touch cleanup].each { |t| Rake::Task["uat_636:#{t}"].reenable }
  end

  def run(task)
    Rake::Task["uat_636:#{task}"].reenable
    expect { Rake::Task["uat_636:#{task}"].invoke }.to output(/uat_636/).to_stdout
  end

  def marked
    ToolEvent.where(user_id: user.id).where("metadata ->> 'uat' = 'card-66'")
  end

  it "seeds gemini_cli and codex events idempotently" do
    run("seed")
    run("seed")

    expect(marked.pluck(:tool_name)).to contain_exactly("gemini_cli", "codex")
    expect(marked.find_by(tool_name: "codex").occurred_at).to be_within(5.seconds).of(20.minutes.ago)
  end

  it "touch keeps a single fresh claude_code event" do
    run("touch")
    run("touch")

    expect(marked.where(tool_name: "claude_code").count).to eq(1)
  end

  it "cleanup removes only marked rows" do
    own = create(:tool_event, user: user, organization: organization, tool_name: "cursor")
    run("seed")
    run("cleanup")

    expect(marked.count).to eq(0)
    expect(ToolEvent.exists?(own.id)).to be(true)
  end
end
