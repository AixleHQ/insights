# frozen_string_literal: true

require "rails_helper"

RSpec.describe ScmIdentityLearningJob do
  let(:organization) { create(:organization) }
  let(:member) { create(:user, email: "daniel@corp.com") }
  let!(:membership) { create(:organization_membership, user: member, organization: organization) }

  before do
    allow(ScmIdentityReattributionJob).to receive(:perform_async)
    create(:tool_event, organization: organization, user: member, tool_name: "github",
                        metadata: { "github_author_login" => "Octodev", "git_author_email" => "daniel@corp.com" })
  end

  def github_logins
    UserToolAccount.where(tool_name: "github").pluck(:external_user_id)
  end

  it "uses the ai queue" do
    expect(described_class.get_sidekiq_options["queue"]).to eq("ai")
  end

  it "learns logins from already-attributed commits and enqueues re-attribution" do
    described_class.new.perform(organization.id)

    expect(github_logins).to eq([ "octodev" ])
    expect(ScmIdentityReattributionJob).to have_received(:perform_async).with(organization.id, "github").once
  end

  it "attributes an older noreply merge end to end once re-attribution runs" do
    merge = create(:tool_event, organization: organization, user: nil, tool_name: "github", occurred_at: 60.days.ago,
                                metadata: { "git_author_email" => "58302710+octodev@users.noreply.github.com" })
    allow(ScmIdentityReattributionJob).to receive(:perform_async) { |*args| ScmIdentityReattributionJob.new.perform(*args) }

    described_class.new.perform(organization.id)

    expect(merge.reload.user_id).to eq(member.id)
  end

  it "does not learn from an attributed commit whose email is not the member's" do
    ToolEvent.delete_all
    create(:tool_event, organization: organization, user: member, tool_name: "github",
                        metadata: { "github_author_login" => "someone-else", "git_author_email" => "other@corp.com" })

    described_class.new.perform(organization.id)

    expect(github_logins).to be_empty
    expect(ScmIdentityReattributionJob).not_to have_received(:perform_async)
  end

  it "is idempotent" do
    2.times { described_class.new.perform(organization.id) }

    expect(github_logins).to eq([ "octodev" ])
    expect(ScmIdentityReattributionJob).to have_received(:perform_async).once
  end

  it "covers every organization with a GitHub connector when called without an id" do
    create(:organization_connector, organization: organization, connector_type: "github")
    other = create(:organization)
    other_member = create(:user, email: "kirill@corp.com")
    create(:organization_membership, user: other_member, organization: other)
    create(:tool_event, organization: other, user: other_member, tool_name: "github",
                        metadata: { "github_author_login" => "linu-valds", "git_author_email" => "kirill@corp.com" })

    described_class.new.perform

    expect(github_logins).to eq([ "octodev" ])
  end

  it "ignores an unknown organization id" do
    expect { described_class.new.perform(SecureRandom.uuid) }.not_to raise_error
  end
end
