# frozen_string_literal: true

require "rails_helper"

RSpec.describe EventsUnmappedActorsQuery do
  let(:organization) { create(:organization) }

  def call
    described_class.new(organization: organization).call
  end

  it "groups unattributed github events by github_author_login" do
    create(:tool_event, organization: organization, user: nil, tool_name: "github",
           metadata: { "github_author_login" => "octocat" })
    create(:tool_event, organization: organization, user: nil, tool_name: "github",
           metadata: { "github_author_login" => "octocat" })
    create(:tool_event, organization: organization, user: nil, tool_name: "github",
           metadata: { "github_author_login" => "someone-else" })

    result = call

    octocat_row = result.find { |r| r[:identifier] == "octocat" }
    expect(octocat_row).to include(tool_name: "github", event_count: 2)
  end

  it "groups by bitbucket_author_account_id, linear assignee_id, and jira_assignee_account_id" do
    create(:tool_event, organization: organization, user: nil, tool_name: "bitbucket",
           metadata: { "bitbucket_author_account_id" => "557058:abc-123" })
    create(:tool_event, organization: organization, user: nil, tool_name: "linear",
           metadata: { "assignee_id" => "linear-user-1" })
    create(:tool_event, organization: organization, user: nil, tool_name: "jira",
           metadata: { "jira_assignee_account_id" => "jira-acct-1" })

    result = call

    expect(result.map { |r| r[:identifier] }).to contain_exactly("557058:abc-123", "linear-user-1", "jira-acct-1")
  end

  it "excludes events without any raw identifier" do
    create(:tool_event, organization: organization, user: nil, tool_name: "gitlab", metadata: {})

    expect(call).to eq([])
  end

  it "excludes already-attributed events" do
    user = create(:user)
    create(:tool_event, organization: organization, user: user, tool_name: "github",
           metadata: { "github_author_login" => "octocat" })

    expect(call).to eq([])
  end

  it "sorts by event_count descending" do
    create(:tool_event, organization: organization, user: nil, tool_name: "github",
           metadata: { "github_author_login" => "low-volume" })
    3.times do
      create(:tool_event, organization: organization, user: nil, tool_name: "github",
             metadata: { "github_author_login" => "high-volume" })
    end

    expect(call.first[:identifier]).to eq("high-volume")
  end

  it "surfaces an existing candidate_user_id when one was already recorded" do
    member = create(:user)
    create(:tool_event, organization: organization, user: nil, tool_name: "github",
           metadata: { "github_author_login" => "octocat", "candidate_user_id" => member.id.to_s })

    expect(call.first[:candidate_user_id]).to eq(member.id.to_s)
  end

  it "scopes to the given organization only" do
    other_organization = create(:organization)
    create(:tool_event, organization: other_organization, user: nil, tool_name: "github",
           metadata: { "github_author_login" => "octocat" })

    expect(call).to eq([])
  end
end
