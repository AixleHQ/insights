# frozen_string_literal: true

require "rails_helper"

RSpec.describe JiraSyncJob, type: :job do
  let(:organization) { create(:organization) }
  let(:connector) { create(:organization_connector, :jira, organization: organization) }

  describe "#perform — webhook issue event" do
    let(:issue_payload) do
      {
        "issue" => {
          "key" => "PROJ-42",
          "id" => "10042",
          "fields" => {
            "summary" => "Fix the thing",
            "status" => { "name" => "In Progress" },
            "issuetype" => { "name" => "Bug" },
            "project" => { "key" => "PROJ" },
            "assignee" => { "displayName" => "Dev User", "accountId" => "5f8a1b2c3d4e5f6a7b8c9d0e" },
            "reporter" => { "displayName" => "Reporter User" }
          }
        }
      }
    end

    it "creates an issue tool event" do
      expect {
        described_class.new.perform(connector.id, "webhook", {
          "event_type" => "jira:issue_created",
          "payload" => issue_payload
        })
      }.to change(ToolEvent, :count).by(1)

      event = ToolEvent.last
      expect(event).to have_attributes(ingest_channel: "webhook", schema_version: "v2", principal_resolution: "unresolved")
      expect(event.tool_name).to eq("jira")
      expect(event.event_type).to eq("issue")
    end

    it "captures the assignee's raw Jira accountId in metadata (AIX-637 tier 2 prep)" do
      described_class.new.perform(connector.id, "webhook", {
        "event_type" => "jira:issue_created",
        "payload" => issue_payload
      })

      event = ToolEvent.last
      expect(event.metadata["jira_assignee_account_id"]).to eq("5f8a1b2c3d4e5f6a7b8c9d0e")
      expect(event.metadata["assignee"]).to eq("Dev User")
    end

    it "leaves jira_assignee_account_id nil when the issue has no assignee" do
      issue_payload["issue"]["fields"]["assignee"] = nil

      described_class.new.perform(connector.id, "webhook", {
        "event_type" => "jira:issue_created",
        "payload" => issue_payload
      })

      event = ToolEvent.last
      expect(event.metadata["jira_assignee_account_id"]).to be_nil
    end

    it "does not set user_id (Jira webhook issue events are never auto-attributed)" do
      described_class.new.perform(connector.id, "webhook", {
        "event_type" => "jira:issue_created",
        "payload" => issue_payload
      })

      expect(ToolEvent.last.user_id).to be_nil
    end
  end
end
