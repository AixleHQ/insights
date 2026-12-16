# frozen_string_literal: true

require "rails_helper"

RSpec.describe ToolEvents::BatchConnectorUpsert do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization: organization) }
  let(:connector) { create(:organization_connector, organization: organization, connector_type: "linear") }

  def build_record(external_id, title = "Issue #{external_id}", updated_at = "2026-04-01T00:00:00Z", user_id: nil, project_id: nil, event_type: "issue")
    {
      unique_value:    external_id,
      organization_id: organization.id,
      tool_name:       "linear",
      event_type:      event_type,
      occurred_at:     Time.zone.parse(updated_at),
      user_id:         user_id,
      project_id:      project_id,
      metadata: {
        issue_snapshot_id: external_id,
        title:             title,
        action:            "synced"
      }
    }
  end

  describe ".call" do
    it "returns immediately when records is empty" do
      expect {
        described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook", records: [])
      }.not_to change(ToolEvent, :count)
    end

    it "returns an empty Hash when records is empty" do
      result = described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook", records: [])
      expect(result).to eq({})
    end

    it "inserts new ToolEvents and dedup rows for a batch" do
      records = [ build_record("issue-1"), build_record("issue-2"), build_record("issue-3") ]

      expect {
        described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook", records:)
      }.to change(ToolEvent, :count).by(3)
        .and change(ConnectorEventDedup, :count).by(3)
    end

    it "returns a unique_value => tool_event_id mapping for newly-inserted records" do
      records = [ build_record("issue-1"), build_record("issue-2") ]

      result = described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook", records:)

      expect(result.keys).to contain_exactly("issue-1", "issue-2")
      expect(ToolEvent.find(result["issue-1"]).metadata["issue_snapshot_id"]).to eq("issue-1")
      expect(ToolEvent.find(result["issue-2"]).metadata["issue_snapshot_id"]).to eq("issue-2")
    end

    it "returns the same tool_event_id for an already-existing record on a second call" do
      described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook", records: [ build_record("issue-1") ])
      first_id = ToolEvent.where(organization_id: organization.id, tool_name: "linear").first.id

      result = described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook", records: [ build_record("issue-1", "New Title") ])

      expect(result["issue-1"]).to eq(first_id)
    end

    it "does not duplicate rows on a second call with the same batch" do
      records = [ build_record("issue-1"), build_record("issue-2") ]

      described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook", records:)

      expect {
        described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook", records:)
      }.not_to change(ToolEvent, :count)
    end

    it "updates mutable metadata on existing events" do
      described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook", records: [ build_record("issue-1", "Old Title") ])

      described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook", records: [ build_record("issue-1", "New Title") ])

      event = ToolEvent
        .where(organization_id: organization.id, tool_name: "linear")
        .where("metadata ->> 'issue_snapshot_id' = ?", "issue-1")
        .first

      expect(event.metadata["title"]).to eq("New Title")
      expect(ToolEvent.where(organization_id: organization.id, tool_name: "linear").count).to eq(1)
    end

    it "handles mixed batches (some new, some existing)" do
      described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook", records: [ build_record("issue-1") ])

      expect {
        described_class.call(
          unique_key: "issue_snapshot_id", ingest_channel: "webhook",
          records: [ build_record("issue-1", "Updated"), build_record("issue-2") ]
        )
      }.to change(ToolEvent, :count).by(1)

      expect(ToolEvent.where(organization_id: organization.id, tool_name: "linear").count).to eq(2)
    end

    describe "mixed event_type batches" do
      it "writes each dedup row with its own record's event_type, not the batch sample's" do
        records = [
          build_record("issue-1", event_type: "chat"),
          build_record("issue-2", event_type: "completion")
        ]

        described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook", records:)

        expect(ConnectorEventDedup.find_by(unique_value: "issue-1").event_type).to eq("chat")
        expect(ConnectorEventDedup.find_by(unique_value: "issue-2").event_type).to eq("completion")
      end

      it "does not double-insert a record when it is later re-synced alone as the batch sample" do
        described_class.call(
          unique_key: "issue_snapshot_id", ingest_channel: "webhook",
          records: [ build_record("issue-1", event_type: "chat"), build_record("issue-2", event_type: "completion") ]
        )

        expect {
          described_class.call(
            unique_key: "issue_snapshot_id", ingest_channel: "webhook",
            records: [ build_record("issue-2", "Updated", event_type: "completion") ]
          )
        }.not_to change(ToolEvent, :count)
      end

      it "updates mutable fields on a non-sample-event_type record from an earlier mixed batch" do
        described_class.call(
          unique_key: "issue_snapshot_id", ingest_channel: "webhook",
          records: [
            build_record("issue-1", "Old Title", event_type: "chat"),
            build_record("issue-2", "Old Title", event_type: "completion")
          ]
        )

        described_class.call(
          unique_key: "issue_snapshot_id", ingest_channel: "webhook",
          records: [ build_record("issue-2", "New Title", event_type: "completion") ]
        )

        event = ToolEvent
          .where(organization_id: organization.id, tool_name: "linear")
          .where("metadata ->> 'issue_snapshot_id' = ?", "issue-2")
          .first

        expect(event.metadata["title"]).to eq("New Title")
        expect(ToolEvent.where(organization_id: organization.id, tool_name: "linear").count).to eq(2)
      end

      it "returns a unique_value-keyed mapping covering every event_type in the batch" do
        records = [
          build_record("issue-1", event_type: "chat"),
          build_record("issue-2", event_type: "completion")
        ]

        result = described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook", records:)

        expect(result.keys).to contain_exactly("issue-1", "issue-2")
        expect(ToolEvent.find(result["issue-1"]).metadata["issue_snapshot_id"]).to eq("issue-1")
        expect(ToolEvent.find(result["issue-2"]).metadata["issue_snapshot_id"]).to eq("issue-2")
      end
    end

    # AIX-861: ingest no longer auto-adds the author to the project — a
    # non-contributor's events show as Unattributed until someone assigns them.
    describe "project membership" do
      let(:user) { create(:user) }

      before { create(:organization_membership, user: user, organization: organization) }

      it "does not create a membership for the author on insert" do
        records = [ build_record("issue-1", user_id: user.id, project_id: project.id) ]

        expect {
          described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook", records:)
        }.not_to change(ProjectMembership, :count)
      end

      it "does not create a membership when an existing event is updated" do
        described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook", records: [ build_record("issue-1") ])
        records = [ build_record("issue-1", "Updated", user_id: user.id, project_id: project.id) ]

        expect {
          described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook", records:)
        }.not_to change(ProjectMembership, :count)
      end

      it "does not downgrade an existing membership role" do
        create(:project_membership, user: user, project: project, role: "member")
        records = [ build_record("issue-1", user_id: user.id, project_id: project.id) ]

        described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook", records:)

        expect(ProjectMembership.find_by(user: user, project: project).role).to eq("member")
      end
    end
  end

  describe "dedup_tool_name:" do
    def call_with(records, **opts)
      described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook", records:, **opts)
    end

    it "keys the dedup rows by the given namespace instead of the record's tool_name" do
      call_with([ build_record("issue-1") ], dedup_tool_name: "ns_one")

      expect(ConnectorEventDedup.find_by(unique_value: "issue-1").tool_name).to eq("ns_one")
    end

    it "updates the same event after its tool_name changed, instead of inserting" do
      call_with([ build_record("issue-1") ], dedup_tool_name: "ns_one")
      ToolEvent.where(organization_id: organization.id).update_all(tool_name: "jira")

      expect {
        call_with([ build_record("issue-1", "Updated") ], dedup_tool_name: "ns_one")
      }.not_to change(ToolEvent, :count)
      expect(ToolEvent.find_by(organization_id: organization.id).metadata["title"]).to eq("Updated")
    end

    it "keeps the default namespace (the record's tool_name) when omitted" do
      call_with([ build_record("issue-1") ])

      expect(ConnectorEventDedup.find_by(unique_value: "issue-1").tool_name).to eq("linear")
    end
  end

  describe "refresh_canonical_columns:" do
    it "keeps the record's cost_source and refreshes it and principal_resolution on re-send" do
      user = create(:user)
      first = build_record("issue-1").merge(cost_source: "client")
      described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook", records: [ first ],
                           refresh_canonical_columns: true)
      event = ToolEvent.find_by(organization_id: organization.id)
      expect([ event.cost_source, event.principal_resolution ]).to eq(%w[client unresolved])

      second = build_record("issue-1", user_id: user.id).merge(cost_source: "server_estimated")
      described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook", records: [ second ],
                           refresh_canonical_columns: true)

      event.reload
      expect([ event.cost_source, event.principal_resolution ]).to eq(%w[server_estimated native])
    end

    it "leaves the canonical columns alone by default" do
      user = create(:user)
      described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook", records: [ build_record("issue-1") ])
      described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook",
                           records: [ build_record("issue-1", user_id: user.id) ])

      expect(ToolEvent.find_by(organization_id: organization.id).principal_resolution).to eq("unresolved")
    end
  end

  describe "load (FLOW-fix)" do
    it "maps each new record to the id it was inserted with, without reading tool_events back" do
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] }
      result = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook",
                             records: [ build_record("issue-1"), build_record("issue-2") ])
      end

      expect(queries.grep(/SELECT .*tool_events/i)).to be_empty
      expect(result.keys).to contain_exactly("issue-1", "issue-2")
      result.each do |value, id|
        expect(ToolEvent.find(id).metadata["issue_snapshot_id"]).to eq(value)
        expect(ConnectorEventDedup.find_by(unique_value: value).tool_event_id).to eq(id)
      end
    end

    it "finds an existing row within the batch's time window" do
      described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook", records: [ build_record("issue-1") ])
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] }

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook",
                             records: [ build_record("issue-1", "New Title") ])
      end

      lookups = queries.grep(/\ASELECT .*FROM "timeseries"."tool_events"/)
      expect(lookups.size).to eq(1)
      expect(lookups.first).to include("occurred_at")
    end

    it "still updates a row whose occurred_at moved (within its chunk) since it was stored" do
      described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook",
                           records: [ build_record("issue-1", "Old", "2026-04-01T01:00:00Z") ])

      described_class.call(unique_key: "issue_snapshot_id", ingest_channel: "webhook",
                           records: [ build_record("issue-1", "New", "2026-04-01T05:00:00Z") ])

      expect(ToolEvent.where(organization_id: organization.id).count).to eq(1)
      expect(ToolEvent.find_by(organization_id: organization.id).metadata["title"]).to eq("New")
    end
  end
end
