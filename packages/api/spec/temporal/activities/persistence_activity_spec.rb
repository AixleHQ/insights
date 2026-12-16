require "rails_helper"

require_relative "../../../../../temporal/activities/persistence_activity"

RSpec.describe Activities::PersistenceActivity, type: :unit do
  subject(:activity) { described_class.new }

  let(:activity_context) { instance_double(Temporalio::Activity::Context, heartbeat: nil) }
  let(:repository_id) { SecureRandom.uuid }
  let(:tool_event_body) { [] }

  let(:params) do
    {
      "event" => {
        "organization_id" => SecureRandom.uuid,
        "project_id" => SecureRandom.uuid,
        "repository_id" => repository_id,
        "tool_name" => "claude_code",
        "ingest_channel" => "otlp",
        "event_type" => "api_request",
        "occurred_at" => Time.current.iso8601,
        "metadata" => { "git_remote" => "https://github.com/acme/widget" }
      },
      "raw_event_key" => "raw/key",
      "organization_id" => SecureRandom.uuid,
      "classification" => { "detections" => [] },
      "sanitization" => { "sanitized_payload" => "{}", "changes" => [] },
      "workflow_id" => "wf-1"
    }
  end

  before do
    allow(Temporalio::Activity::Context).to receive(:current).and_return(activity_context)
    stub_request(:post, "http://localhost:3000/api/internal/tool_events").to_return do |request|
      tool_event_body << JSON.parse(request.body)["tool_event"]
      { status: 201, body: { data: { id: SecureRandom.uuid, occurred_at: Time.current.iso8601 } }.to_json }
    end
    stub_request(:post, "http://localhost:3000/api/internal/audit_logs")
      .to_return(status: 201, body: { data: { id: SecureRandom.uuid } }.to_json)
  end

  # AIX-859: the Temporal path is the default OTLP write path on staging.
  it "sends repository_id to the internal tool_events endpoint" do
    activity.execute(params)

    expect(tool_event_body.first["repository_id"]).to eq(repository_id)
    expect(tool_event_body.first.dig("metadata", "git_remote")).to eq("https://github.com/acme/widget")
  end
end
