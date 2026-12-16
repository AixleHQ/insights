# frozen_string_literal: true

require "rails_helper"

RSpec.describe "POST /api/internal/audit_logs", type: :request do
  let(:organization) { create(:organization) }
  let(:event) { create(:tool_event, organization: organization) }
  let(:api_key) { "test-internal-key" }

  before { ENV["INTERNAL_API_KEY"] = api_key }
  after { ENV.delete("INTERNAL_API_KEY") }

  def post_audit_log(workflow_id: "aixle-flow-scan-1", risk_level: "high")
    post "/api/internal/audit_logs",
         params: { audit_log: { tool_event_id: event.id, organization_id: organization.id, risk_level: risk_level,
                                raw_event_key: "raw/key",
                                temporal_workflow_id: workflow_id, classification_labels: [ "secrets/aws" ] } }.to_json,
         headers: { "Content-Type" => "application/json", "Authorization" => "Bearer #{api_key}" }
  end

  it "creates an audit log" do
    expect { post_audit_log }.to change(AuditLog, :count).by(1)
    expect(response).to have_http_status(:created)
  end

  # FLOW-fix: a retried Temporal activity (lost response) must not add a second audit log.
  it "returns the existing audit log for the same event and workflow" do
    post_audit_log
    first_id = JSON.parse(response.body).dig("data", "id")

    expect { post_audit_log }.not_to change(AuditLog, :count)
    expect(response).to have_http_status(:created)
    expect(JSON.parse(response.body).dig("data", "id")).to eq(first_id)
  end

  it "creates a new audit log for another workflow of the same event" do
    post_audit_log(workflow_id: "wf-1")

    expect { post_audit_log(workflow_id: "wf-2") }.to change(AuditLog, :count).by(1)
  end
end
