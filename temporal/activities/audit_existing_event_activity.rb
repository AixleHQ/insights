require "temporalio/activity"
require "json"
require_relative "audit_log_request"

module Activities
  # Records the classification and sanitization of an event that already exists (an Aixle
  # Flow event written by the partner ingest): one audit log, which carries the event's
  # risk level (ToolEvent#canonical_risk_level, RiskAlertsQuery). The event itself is not
  # changed.
  class AuditExistingEventActivity < Temporalio::Activity::Definition
    include AuditLogRequest

    def execute(params)
      Temporalio::Activity::Context.current.heartbeat("Recording audit log for an existing event")

      audit_log = create_audit_log(
        ENV.fetch("RAILS_API_URL", "http://localhost:3000"),
        ENV.fetch("INTERNAL_API_KEY", nil),
        tool_event_id: params["tool_event_id"],
        organization_id: params["organization_id"],
        raw_event_key: params["raw_event_key"],
        classification: params["classification"],
        sanitization: params["sanitization"],
        workflow_id: params["workflow_id"]
      )

      { "audit_log_id" => audit_log["id"], "persisted_at" => Time.now.utc.iso8601 }
    end
  end
end
