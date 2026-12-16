# frozen_string_literal: true

require "rails_helper"

RSpec.describe ToolEvents::ConnectorUpsert do
  describe ".call" do
    let(:organization) { create(:organization) }
    let(:project) { create(:project, organization: organization) }
    let(:connector) { create(:organization_connector, organization: organization, connector_type: "gitlab") }
    let(:repository) { create(:repository, organization_connector: connector, project: project) }

    let(:base_attributes) do
      {
        organization_id: organization.id,
        repository_id: repository.id,
        project_id: project.id,
        tool_name: "gitlab",
        event_type: "commit",
        occurred_at: Time.zone.parse("2025-03-01 12:00:00"),
        user_id: nil,
        metadata: {
          sha: "abc123",
          message: "first"
        }
      }
    end

    it "creates a ToolEvent and a ConnectorEventDedup row on first call" do
      expect {
        described_class.call(unique_key: :sha, ingest_channel: "webhook", unique_value: "abc123", **base_attributes)
      }.to change(ToolEvent, :count).by(1)
        .and change(ConnectorEventDedup, :count).by(1)
    end

    it "updates without duplicating rows on second call" do
      described_class.call(unique_key: :sha, ingest_channel: "webhook", unique_value: "abc123", **base_attributes)

      described_class.call(
        unique_key: :sha, ingest_channel: "webhook",
        unique_value: "abc123",
        **base_attributes.merge(
          occurred_at: Time.zone.parse("2025-03-02 12:00:00"),
          metadata: { sha: "abc123", message: "updated" }
        )
      )

      expect(ToolEvent.where(tool_name: "gitlab", event_type: "commit").count).to eq(1)
      row = ToolEvent.where("metadata ->> 'sha' = ?", "abc123").first
      expect(row.metadata["message"]).to eq("updated")
    end

    it "does not create a duplicate ConnectorEventDedup row on second call" do
      described_class.call(unique_key: :sha, ingest_channel: "webhook", unique_value: "abc123", **base_attributes)
      expect {
        described_class.call(unique_key: :sha, ingest_channel: "webhook", unique_value: "abc123", **base_attributes)
      }.not_to change(ConnectorEventDedup, :count)
    end

    # AIX-861: ingest never auto-adds the author to the project.
    describe "project membership on connector update" do
      let(:user) { create(:user) }

      before { create(:organization_membership, user: user, organization: organization) }

      it "does not create a membership when an event with user and project is updated" do
        described_class.call(
          unique_key: :sha, ingest_channel: "webhook",
          unique_value: "xyz999",
          **base_attributes.merge(user_id: user.id)
        )

        expect {
          described_class.call(
            unique_key: :sha, ingest_channel: "webhook",
            unique_value: "xyz999",
            **base_attributes.merge(user_id: user.id, metadata: { sha: "xyz999", message: "v2" })
          )
        }.not_to change(ProjectMembership, :count)
      end
    end

    context "when project_id appears later on update" do
      let(:user) { create(:user) }
      let(:initial_attributes) { base_attributes.merge(user_id: user.id, project_id: nil) }

      before { create(:organization_membership, user: user, organization: organization) }

      it "does not create a project membership on the update call" do
        described_class.call(unique_key: :sha, ingest_channel: "webhook", unique_value: "abc123", **initial_attributes)

        expect {
          described_class.call(
            unique_key: :sha, ingest_channel: "webhook",
            unique_value: "abc123",
            **base_attributes.merge(user_id: user.id, project_id: project.id)
          )
        }.not_to change(ProjectMembership, :count)
      end
    end
  end

  describe "concurrent upserts for the same dedupe key", use_transactional_tests: false do
    let(:organization) { create(:organization) }
    let(:project) { create(:project, organization: organization) }
    let(:connector) { create(:organization_connector, organization: organization, connector_type: "gitlab") }
    let(:repository) { create(:repository, organization_connector: connector, project: project) }

    let(:base_attributes) do
      {
        organization_id: organization.id,
        repository_id: repository.id,
        project_id: project.id,
        tool_name: "gitlab",
        event_type: "commit",
        occurred_at: Time.zone.parse("2025-03-01 12:00:00"),
        user_id: nil,
        metadata: {
          sha: "race-sha",
          message: "first"
        }
      }
    end

    after do
      ToolEvent.where(organization_id: organization.id).delete_all
      ConnectorEventDedup.where(organization_id: organization.id).delete_all
      organization.reload.destroy!
    end

    it "creates exactly one row when many threads upsert together" do
      thread_count = 12
      mutex = Mutex.new
      arrived = 0
      cv = ConditionVariable.new

      threads = Array.new(thread_count) do
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            mutex.synchronize do
              arrived += 1
              cv.broadcast
              cv.wait(mutex) until arrived == thread_count
            end

            described_class.call(unique_key: :sha, ingest_channel: "webhook", unique_value: "race-sha", **base_attributes)
          end
        end
      end

      threads.each(&:join)

      expect(
        ToolEvent.where(
          organization_id: organization.id,
          repository_id: repository.id,
          tool_name: "gitlab",
          event_type: "commit"
        ).where("metadata ->> 'sha' = ?", "race-sha").count
      ).to eq(1)
    end
  end
end
