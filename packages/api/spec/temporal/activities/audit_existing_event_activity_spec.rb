require "rails_helper"

require_relative "../../../../../temporal/activities/audit_existing_event_activity"
require_relative "../../../../../temporal/activities/classification_activity"
require_relative "../../../../../temporal/activities/sanitization_activity"
require_relative "../../../../../temporal/activities/get_policy_activity"

# FLOW-fix: Aixle Flow events are written by the partner ingest; ExistingEventSanitizationWorkflow
# only records their classification (an audit log) and captured text.
RSpec.describe Activities::AuditExistingEventActivity, type: :unit do
  subject(:activity) { described_class.new }

  let(:activity_context) { instance_double(Temporalio::Activity::Context, heartbeat: nil) }
  let(:audit_bodies) { [] }
  let(:tool_event_id) { SecureRandom.uuid }

  before do
    allow(Temporalio::Activity::Context).to receive(:current).and_return(activity_context)
    stub_request(:post, "http://localhost:3000/api/internal/audit_logs").to_return do |request|
      audit_bodies << JSON.parse(request.body)["audit_log"]
      { status: 201, body: { data: { id: "al-1" } }.to_json }
    end
  end

  it "posts one audit log for the existing event and never creates an event" do
    tool_events = stub_request(:post, "http://localhost:3000/api/internal/tool_events")

    result = activity.execute(
      "tool_event_id" => tool_event_id, "organization_id" => "org-1", "raw_event_key" => "raw/key",
      "classification" => { "risk_level" => "high", "risk_score" => 8,
                            "detections" => [ { "category" => "secrets", "pattern" => "aws_key" } ] },
      "sanitization" => { "changes" => [ { "action" => "redact" } ], "change_count" => 1 },
      "workflow_id" => "aixle-flow-scan-#{tool_event_id}"
    )

    expect(result).to include("audit_log_id" => "al-1")
    expect(audit_bodies.first).to include(
      "tool_event_id" => tool_event_id, "organization_id" => "org-1", "risk_level" => "high",
      "classification_labels" => [ "secrets/aws_key" ], "sanitization_actions" => [ "redact" ],
      "temporal_workflow_id" => "aixle-flow-scan-#{tool_event_id}"
    )
    expect(tool_events).not_to have_been_requested
  end

  it "raises on a failed request so Temporal retries" do
    stub_request(:post, "http://localhost:3000/api/internal/audit_logs").to_return(status: 500, body: "{}")

    expect do
      activity.execute("tool_event_id" => tool_event_id, "organization_id" => "org-1",
                       "classification" => { "risk_level" => "none" }, "sanitization" => {})
    end.to raise_error(/Failed to create audit log/)
  end

  describe "a Flow scan payload through classification and sanitization" do
    let(:classification) { Activities::ClassificationActivity.new }
    let(:sanitization) { Activities::SanitizationActivity.new }
    let(:policy) { Activities::GetPolicyActivity::DEFAULT_POLICY.dup }

    it "flags a secret in a Flow prompt and keeps the sanitized prompt for capture" do
      payload = {
        "timeUnixNano" => "1",
        "attributes" => [ { "key" => "event.name", "value" => { "stringValue" => "user_prompt" } } ],
        "metadata" => { "event.name" => "user_prompt",
                        "prompt_text" => "deploy with AKIAIOSFODNN7EXAMPLE please", "prompt_length" => 40 }
      }.to_json

      result = classification.execute("raw_payload" => payload, "policy" => policy)
      sanitized = sanitization.execute("raw_payload" => payload, "policy" => policy, "classification" => result)

      expect(result["risk_level"]).not_to eq("none")
      text = JSON.parse(sanitized["sanitized_payload"].is_a?(String) ? sanitized["sanitized_payload"] : sanitized["sanitized_payload"].to_json)
      expect(text.dig("metadata", "prompt_text")).to be_present
      expect(text.dig("metadata", "prompt_text")).not_to include("AKIAIOSFODNN7EXAMPLE")
    end
  end
end
