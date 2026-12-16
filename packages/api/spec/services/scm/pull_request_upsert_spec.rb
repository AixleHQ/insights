# frozen_string_literal: true

require "rails_helper"

RSpec.describe Scm::PullRequestUpsert do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization: organization) }
  let(:connector) { create(:organization_connector, organization: organization, connector_type: "github") }
  let(:repo_a) { create(:repository, organization_connector: connector, project: project) }
  let(:repo_b) { create(:repository, organization_connector: connector, project: project) }

  def upsert(repository, number, occurred_at: Time.current, **extra)
    described_class.call(
      repository: repository, unique_key: "pr_number", number: number,
      ingest_channel: "webhook", user_resolution: "inferred",
      organization_id: organization.id, project_id: project.id, tool_name: "github",
      event_type: "review", occurred_at: occurred_at, metadata: { pr_number: number }, **extra
    )
  end

  it "keeps PR #7 of two repositories as two events" do
    a = upsert(repo_a, 7)
    b = upsert(repo_b, 7)

    expect(a.id).not_to eq(b.id)
    expect([ a.repository_id, b.repository_id ]).to contain_exactly(repo_a.id, repo_b.id)
  end

  it "returns the same event when the same repository re-syncs a PR" do
    first = upsert(repo_a, 7)
    second = upsert(repo_a, 7)

    expect(second.id).to eq(first.id)
    expect(ToolEvent.where(event_type: "review").count).to eq(1)
  end

  it "re-keys a legacy bare-number dedup row owned by the same repository" do
    legacy = create(:tool_event, :review, organization: organization, tool_name: "github", repository: repo_a,
                                          project: project, user: nil, metadata: { "pr_number" => 7 })
    ConnectorEventDedup.create!(organization_id: organization.id, tool_name: "github", event_type: "review",
                                unique_key: "pr_number", unique_value: "7", tool_event_id: legacy.id)

    event = upsert(repo_a, 7)

    expect(event.id).to eq(legacy.id)
    expect(ConnectorEventDedup.where(unique_key: "pr_number").pluck(:unique_value)).to eq([ "#{repo_a.id}:7" ])
  end

  it "leaves a legacy dedup row owned by another repository alone" do
    legacy = create(:tool_event, :review, organization: organization, tool_name: "github", repository: repo_a,
                                          project: project, user: nil, metadata: { "pr_number" => 7 })
    ConnectorEventDedup.create!(organization_id: organization.id, tool_name: "github", event_type: "review",
                                unique_key: "pr_number", unique_value: "7", tool_event_id: legacy.id)

    event = upsert(repo_b, 7)

    expect(event.id).not_to eq(legacy.id)
    expect(ToolEvent.where(event_type: "review").count).to eq(2)
  end

  it "re-dates a stored PR whose occurred_at differs, keeping one event under the same dedup key" do
    first = upsert(repo_a, 7, occurred_at: 1.day.ago)
    created = 8.days.ago.change(usec: 0)

    second = upsert(repo_a, 7, occurred_at: created)

    expect(ToolEvent.where(event_type: "review").count).to eq(1)
    expect(ToolEvent.exists?(id: first.id)).to be(false)
    expect(second.occurred_at).to be_within(1.second).of(created)
    expect(ConnectorEventDedup.find_by!(unique_value: "#{repo_a.id}:7").tool_event_id).to eq(second.id)
  end

  describe ".occurred_at" do
    it "buckets by created_at and falls back to updated_at" do
      expect(described_class.occurred_at(created_at: "2026-11-01T10:00:00Z", updated_at: "2026-11-09T10:00:00Z"))
        .to eq(Time.zone.parse("2026-11-01T10:00:00Z"))
      expect(described_class.occurred_at(created_at: nil, updated_at: "2026-11-09T10:00:00Z"))
        .to eq(Time.zone.parse("2026-11-09T10:00:00Z"))
    end
  end

  it "stamps the caller's ingest_channel on the event" do
    expect(upsert(repo_a, 7).ingest_channel).to eq("webhook")
  end

  it "requires an ingest_channel" do
    expect do
      described_class.call(repository: repo_a, unique_key: "pr_number", number: 7,
                           organization_id: organization.id, tool_name: "github", event_type: "review",
                           occurred_at: Time.current)
    end.to raise_error(ArgumentError, /ingest_channel/)
  end
end
