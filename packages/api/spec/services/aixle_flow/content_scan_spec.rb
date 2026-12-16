# frozen_string_literal: true

require "rails_helper"

RSpec.describe AixleFlow::ContentScan do
  let(:organization) { create(:organization) }
  let(:connector) { create(:organization_connector, :aixle_flow, organization: organization) }
  let(:event) { create(:tool_event, organization: organization, ingest_channel: "partner", occurred_at: 1.minute.ago) }
  let(:row) do
    { unique_value: "rec-1", user_id: nil, project_id: SecureRandom.uuid, tool_name: "claude_code",
      event_type: "user_prompt", occurred_at: event.occurred_at }
  end
  let(:payload) { { "attributes" => [], "metadata" => { "prompt_text" => "hello" } } }
  let(:scans) { { "rec-1" => { payload: payload, row: row } } }
  let(:stored) { [] }

  before do
    allow(AixleFlow::ContentScanJob).to receive(:perform_async)
    allow(RawEventStore).to receive(:ensure_bucket_exists!)
    allow(RawEventStore).to receive(:store) { |json, **| stored << JSON.parse(json) && "raw/bundle-1" }
  end

  def scan(ids = { "rec-1" => event.id })
    described_class.call(connector: connector, scans: scans, tool_event_ids: ids)
  end

  it "stores one encrypted bundle for the chunk and enqueues the job, nothing else in the request" do
    expect(Temporal::Client).not_to receive(:start_workflow)

    expect(scan).to eq(1)

    expect(RawEventStore).to have_received(:store).once
    expect(stored.first["scans"]).to contain_exactly(
      hash_including("tool_event_id" => event.id, "payload" => payload,
                     "occurred_at" => event.occurred_at.iso8601(6),
                     "event" => hash_including("organization_id" => organization.id, "tool_name" => "claude_code",
                                               "project_id" => row[:project_id], "ingest_channel" => "partner"))
    )
    expect(AixleFlow::ContentScanJob).to have_received(:perform_async).with(connector.id, "raw/bundle-1")
  end

  it "skips events already scanned and records whose row was not written" do
    create(:audit_log, tool_event: event, organization: organization)

    expect(scan).to eq(0)
    expect(scan({})).to eq(0)
    expect(RawEventStore).not_to have_received(:store)
    expect(AixleFlow::ContentScanJob).not_to have_received(:perform_async)
  end

  it "never raises: a store failure is reported and the chunk goes on" do
    allow(RawEventStore).to receive(:store).and_raise(StandardError, "s3 down")
    allow(Rails.error).to receive(:report)

    expect(scan).to eq(0)
    expect(Rails.error).to have_received(:report).with(instance_of(StandardError), hash_including(handled: true))
  end
end
