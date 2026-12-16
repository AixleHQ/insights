# frozen_string_literal: true

require "rails_helper"

RSpec.describe Scm::AuthorResolver do
  let(:organization) { create(:organization) }
  let(:user) { create(:user, email: "dev@example.com") }
  let!(:membership) { create(:organization_membership, user: user, organization: organization) }
  let(:member_by_email) { { "dev@example.com" => user } }

  def build(tool_name, commits: [])
    described_class.build(organization_id: organization.id, tool_name: tool_name,
                          member_by_email: member_by_email, commits: commits)
  end

  it "resolves a GitHub login through the member's linked GitHub identity, case-insensitively" do
    create(:user_tool_account, organization_membership: membership, tool_name: "github", external_username: "OctoCat")

    expect(build("github").resolve("octocat")).to eq(user)
  end

  it "resolves a GitHub login through a commit's author login and email" do
    commits = [ { "author" => { "login" => "Octocat", "email" => "dev@example.com" } } ]

    expect(build("github", commits: commits).resolve("OCTOCAT")).to eq(user)
  end

  it "resolves a GitLab username or user id through the linked GitLab identity" do
    create(:user_tool_account, organization_membership: membership, tool_name: "gitlab",
                               external_username: "dev.gl", external_user_id: "4242")
    resolver = build("gitlab")

    expect(resolver.resolve("Dev.GL")).to eq(user)
    expect(resolver.resolve(4242)).to eq(user)
  end

  it "resolves a Bitbucket account_id or uuid through a commit carrying the same account" do
    commits = [ { "author" => { "email" => "dev@example.com", "account_id" => "557058:abc", "uuid" => "{U-1}" } } ]
    resolver = build("bitbucket", commits: commits)

    expect(resolver.resolve("557058:abc")).to eq(user)
    expect(resolver.resolve(nil, "{u-1}")).to eq(user)
  end

  it "tries every identifier in order and returns the first match" do
    create(:user_tool_account, organization_membership: membership, tool_name: "bitbucket",
                               external_user_id: "{linked}")

    expect(build("bitbucket").resolve("557058:unknown", "{LINKED}")).to eq(user)
  end

  it "does not resolve identifiers with no linked identity and no matching commit email" do
    commits = [ { "author" => { "login" => "ghost", "email" => "ghost@nowhere.test" } } ]

    expect(build("github", commits: commits).resolve("ghost")).to be_nil
  end

  it "never compares an identifier to member emails" do
    expect(build("github").resolve("dev@example.com")).to be_nil
  end

  it "ignores identities linked for another tool" do
    create(:user_tool_account, organization_membership: membership, tool_name: "github", external_username: "dev")

    expect(build("gitlab").resolve("dev")).to be_nil
  end

  it "ignores identities linked in other organizations" do
    other_membership = create(:organization_membership, organization: create(:organization))
    create(:user_tool_account, organization_membership: other_membership, tool_name: "github", external_username: "elsewhere")

    expect(build("github").resolve("elsewhere")).to be_nil
  end
end
