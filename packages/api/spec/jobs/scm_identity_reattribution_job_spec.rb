# frozen_string_literal: true

require "rails_helper"

RSpec.describe ScmIdentityReattributionJob do
  let(:organization) { create(:organization) }
  let(:member) { create(:user, email: "daniel@corp.com") }
  let!(:membership) { create(:organization_membership, user: member, organization: organization) }
  let(:noreply) { { "git_author_email" => "58302710+octodev@users.noreply.github.com" } }

  before do
    create(:user_tool_account, organization_membership: membership, tool_name: "github", external_user_id: "octodev")
  end

  it "uses the ai queue" do
    expect(described_class.get_sidekiq_options["queue"]).to eq("ai")
  end

  it "attributes unattributed github events from the last 90 days" do
    event = create(:tool_event, organization: organization, user: nil, tool_name: "github",
                                occurred_at: 40.days.ago, metadata: noreply)

    described_class.new.perform(organization.id)

    expect(event.reload.user_id).to eq(member.id)
  end

  it "leaves github events older than 90 days alone" do
    event = create(:tool_event, organization: organization, user: nil, tool_name: "github",
                                occurred_at: 120.days.ago, metadata: noreply)

    described_class.new.perform(organization.id)

    expect(event.reload.user_id).to be_nil
  end

  it "does not touch events of other tools" do
    event = create(:tool_event, organization: organization, user: nil, tool_name: "cursor",
                                occurred_at: 2.days.ago, metadata: { "email" => member.email })

    described_class.new.perform(organization.id)

    expect(event.reload.user_id).to be_nil
  end
end
