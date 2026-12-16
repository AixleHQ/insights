# frozen_string_literal: true

require "rails_helper"

RSpec.describe AixleFlow::ContentScanJob do
  let(:organization) { create(:organization) }
  let(:events) { create_list(:tool_event, 2, organization: organization, ingest_channel: "partner") }
  let(:bundle) do
    { "scans" => events.map do |e|
      { "tool_event_id" => e.id, "occurred_at" => e.occurred_at.iso8601(6),
        "event" => { "organization_id" => organization.id, "tool_name" => "claude_code" },
        "payload" => { "metadata" => { "prompt_text" => "hi #{e.id}" } } }
    end }
  end

  before do
    allow(RawEventStore).to receive(:fetch).with("raw/bundle").and_return(bundle)
    allow(RawEventStore).to receive(:store).and_return("raw/a", "raw/b", "raw/c")
    allow(RawEventStore).to receive(:delete)
    allow(Temporal::Client).to receive(:workers_polling?).and_return(true)
    allow(Temporal::Client).to receive(:accepting_workflows?).and_return(true)
    allow(Temporal::Client).to receive(:start_workflow)
    allow(described_class).to receive(:perform_in)
  end

  def perform
    described_class.new.perform("connector-1", "raw/bundle")
  end

  it "starts one workflow per event, keyed by the event, then deletes the bundle" do
    perform

    expect(Temporal::Client).to have_received(:start_workflow).with(
      "ExistingEventSanitizationWorkflow",
      workflow_id: "aixle-flow-scan-#{events.first.id}",
      args: hash_including("raw_event_key" => "raw/a", "tool_event_id" => events.first.id,
                           "occurred_at" => events.first.occurred_at.iso8601(6)),
      execution_timeout: 600,
      id_reuse_policy: Temporalio::WorkflowIDReusePolicy::ALLOW_DUPLICATE_FAILED_ONLY
    )
    expect(Temporal::Client).to have_received(:start_workflow).twice
    expect(RawEventStore).to have_received(:delete).with("raw/bundle")
  end

  it "skips an event that already has an audit log" do
    create(:audit_log, tool_event: events.first, organization: organization)

    perform

    expect(Temporal::Client).to have_received(:start_workflow).once
  end

  it "deletes the payload of a scan that is already running or done" do
    allow(Temporal::Client).to receive(:start_workflow)
      .and_raise(Temporalio::Error::WorkflowAlreadyStartedError.new(workflow_id: "x", workflow_type: "y", run_id: "z"))

    perform

    expect(RawEventStore).to have_received(:delete).with("raw/a")
    expect(RawEventStore).to have_received(:delete).with("raw/b")
    expect(RawEventStore).to have_received(:delete).with("raw/bundle")
  end

  it "raises on an infrastructure error after deleting the payload it stored, keeping the bundle for the retry" do
    allow(Temporal::Client).to receive(:start_workflow).and_raise(StandardError, "temporal unavailable")

    expect { perform }.to raise_error(StandardError, "temporal unavailable")
    expect(RawEventStore).to have_received(:delete).with("raw/a")
    expect(RawEventStore).not_to have_received(:delete).with("raw/bundle")
  end

  it "retries later when no Temporal worker polls" do
    allow(Temporal::Client).to receive(:workers_polling?).and_return(false)

    expect { perform }.to raise_error(described_class::TemporalUnavailable)
    expect(RawEventStore).not_to have_received(:store)
  end

  describe "when Temporal is saturated (TEMPORAL_MAX_INFLIGHT)" do
    before { freeze_time }

    it "starts nothing, keeps the bundle and runs again later without spending a retry" do
      allow(Temporal::Client).to receive(:accepting_workflows?).and_return(false)

      expect { perform }.not_to raise_error

      expect(Temporal::Client).not_to have_received(:start_workflow)
      expect(RawEventStore).not_to have_received(:delete).with("raw/bundle")
      expect(described_class).to have_received(:perform_in)
        .with(be_between(60, 89), "connector-1", "raw/bundle", Time.current.to_i)
    end

    it "stops mid-bundle when the gate closes" do
      allow(Temporal::Client).to receive(:accepting_workflows?).and_return(true, false)

      perform

      expect(Temporal::Client).to have_received(:start_workflow).once
      expect(described_class).to have_received(:perform_in).once
      expect(RawEventStore).not_to have_received(:delete).with("raw/bundle")
    end

    it "keeps the time of the first deferral across runs" do
      allow(Temporal::Client).to receive(:accepting_workflows?).and_return(false)
      first = 2.hours.ago.to_i

      described_class.new.perform("connector-1", "raw/bundle", first)

      expect(described_class).to have_received(:perform_in).with(anything, "connector-1", "raw/bundle", first)
    end

    it "drops the bundle after waiting too long, leaving the events unscanned" do
      allow(Temporal::Client).to receive(:accepting_workflows?).and_return(false)

      described_class.new.perform("connector-1", "raw/bundle", 7.hours.ago.to_i)

      expect(described_class).not_to have_received(:perform_in)
      expect(RawEventStore).to have_received(:delete).with("raw/bundle")
      expect(Temporal::Client).not_to have_received(:start_workflow)
    end
  end

  it "does nothing when the bundle is gone" do
    allow(RawEventStore).to receive(:fetch).with("raw/bundle").and_return(nil)

    perform

    expect(Temporal::Client).not_to have_received(:start_workflow)
  end
end
