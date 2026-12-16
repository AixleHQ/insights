# frozen_string_literal: true

require "rails_helper"

RSpec.describe Scm::CommitAuthorResolver do
  let(:organization) { create(:organization) }
  let(:daniel) { create(:user, email: "daniel@corp.com") }
  let(:kirill) { create(:user, email: "kirill@corp.com") }
  let!(:daniel_membership) { create(:organization_membership, user: daniel, organization: organization) }

  subject(:resolver) { described_class.new(organization: organization) }

  def github_accounts
    UserToolAccount.where(tool_name: "github")
  end

  it "resolves by email case-insensitively" do
    expect(resolver.resolve(email: "DANIEL@corp.com", login: nil)).to eq(daniel)
  end

  it "learns the login on an email match" do
    expect(resolver.resolve(email: "daniel@corp.com", login: "Octodev")).to eq(daniel)

    account = github_accounts.sole
    expect(account).to have_attributes(organization_membership_id: daniel_membership.id, external_user_id: "octodev")
    expect(resolver.learned_count).to eq(1)
  end

  it "fills a github account that has no identity yet" do
    blank = create(:user_tool_account, organization_membership: daniel_membership, tool_name: "github", external_user_id: nil)

    resolver.resolve(email: "daniel@corp.com", login: "octodev")

    expect(github_accounts.count).to eq(1)
    expect(blank.reload.external_user_id).to eq("octodev")
    expect(resolver.learned_count).to eq(1)
  end

  it "does not overwrite a different identity" do
    existing = create(:user_tool_account, organization_membership: daniel_membership, tool_name: "github", external_user_id: "other-login")
    allow(Rails.logger).to receive(:warn)

    expect(resolver.resolve(email: "daniel@corp.com", login: "octodev")).to eq(daniel)

    expect(existing.reload.external_user_id).to eq("other-login")
    expect(resolver.learned_count).to eq(0)
    expect(Rails.logger).to have_received(:warn).with(/octodev/)
  end

  it "takes the lock and warns only once per rejected member/login in a run" do
    create(:user_tool_account, organization_membership: daniel_membership, tool_name: "github", external_user_id: "other-login")
    allow(Rails.logger).to receive(:warn)
    allow(organization).to receive(:with_lock).and_call_original

    3.times { expect(resolver.resolve(email: "daniel@corp.com", login: "octodev")).to eq(daniel) }

    expect(organization).to have_received(:with_lock).at_most(:once)
    expect(Rails.logger).to have_received(:warn).once
  end

  it "does not lock when the member already owns the login" do
    create(:user_tool_account, organization_membership: daniel_membership, tool_name: "github", external_user_id: "octodev")
    allow(organization).to receive(:with_lock).and_call_original

    resolver.resolve(email: "daniel@corp.com", login: "Octodev")

    expect(organization).not_to have_received(:with_lock)
  end

  it "does not steal a login linked to another member" do
    kirill_membership = create(:organization_membership, user: kirill, organization: organization)
    create(:user_tool_account, organization_membership: kirill_membership, tool_name: "github", external_user_id: "octodev")
    allow(Rails.logger).to receive(:warn)

    expect { expect(resolver.resolve(email: "daniel@corp.com", login: "octodev")).to eq(daniel) }
      .not_to change { github_accounts.count }
    expect(resolver.learned_count).to eq(0)
  end

  it "resolves a noreply merge via a learned login" do
    create(:user_tool_account, organization_membership: daniel_membership, tool_name: "github", external_user_id: "octodev")

    expect(resolver.resolve(email: "58302710+octodev@users.noreply.github.com", login: nil)).to eq(daniel)
  end

  it "resolves a manually mapped mixed-case login case-insensitively" do
    create(:user_tool_account, organization_membership: daniel_membership, tool_name: "github", external_user_id: "Octodev")

    expect(resolver.resolve(email: nil, login: "octodev")).to eq(daniel)
  end

  it "reuses a login learned earlier in the same run" do
    resolver.resolve(email: "daniel@corp.com", login: "octodev")

    expect(resolver.resolve(email: "1+octodev@users.noreply.github.com", login: nil)).to eq(daniel)
    expect(github_accounts.count).to eq(1)
  end

  it "returns nil for a non-member and learns nothing" do
    expect(resolver.resolve(email: "kirill@corp.com", login: "linu-valds")).to be_nil
    expect(github_accounts).to be_empty
  end

  it "ignores identities of members of other organizations" do
    other_membership = create(:organization_membership, user: kirill)
    create(:user_tool_account, organization_membership: other_membership, tool_name: "github", external_user_id: "linu-valds")

    expect(resolver.resolve(email: nil, login: "linu-valds")).to be_nil
  end
end
