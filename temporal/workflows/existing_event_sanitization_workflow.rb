require "temporalio/workflow"
require_relative "../activities/fetch_raw_event_activity"
require_relative "../activities/get_policy_activity"
require_relative "../activities/classification_activity"
require_relative "../activities/sanitization_activity"
require_relative "../activities/audit_existing_event_activity"
require_relative "../activities/persist_prompt_activity"
require_relative "../activities/alert_activity"

module Workflows
  # IngestionSanitizationWorkflow for an event that already exists (Aixle Flow, FLOW-fix):
  # the partner ingest writes the event itself (deduplicated on aixle_flow.record.id) and
  # starts this workflow for the records that carried prompt or reply text. Same steps
  # minus creating the event: classify, sanitize, audit log (risk), prompt capture, alert.
  #
  # Input:
  # {
  #   "raw_event_key" => "…", "raw_event_bucket" => "raw-events",
  #   "tool_event_id" => "uuid", "occurred_at" => "ISO8601",
  #   "event" => { "organization_id", "user_id", "project_id", "tool_name", "event_type", "ingest_channel" }
  # }
  class ExistingEventSanitizationWorkflow < Temporalio::Workflow::Definition
    workflow_query_attr_reader :current_state

    def execute(params)
      @current_state = "starting"
      workflow_id = Temporalio::Workflow.info.workflow_id
      event = params["event"]

      @current_state = "fetching_raw_event"
      raw_event = run(Activities::FetchRawEventActivity,
                      { "bucket" => params["raw_event_bucket"], "key" => params["raw_event_key"] },
                      timeout: 30, attempts: 3)

      @current_state = "getting_policy"
      policy = run(Activities::GetPolicyActivity, { "organization_id" => event["organization_id"] },
                   timeout: 10, attempts: 5)

      @current_state = "classifying"
      classification = run(Activities::ClassificationActivity,
                           { "raw_payload" => raw_event["raw_payload"], "policy" => policy },
                           timeout: 60, attempts: 5, initial: 2.0)

      @current_state = "sanitizing"
      sanitization = run(Activities::SanitizationActivity,
                         { "raw_payload" => raw_event["raw_payload"], "policy" => policy,
                           "classification" => classification },
                         timeout: 60, attempts: 5, initial: 2.0)

      @current_state = "auditing"
      audit = run(Activities::AuditExistingEventActivity,
                  { "tool_event_id" => params["tool_event_id"], "organization_id" => event["organization_id"],
                    "raw_event_key" => params["raw_event_key"], "classification" => classification,
                    "sanitization" => sanitization, "workflow_id" => workflow_id },
                  timeout: 30, attempts: 5)

      @current_state = "persisting_prompt"
      begin
        run(Activities::PersistPromptActivity,
            { "tool_event_id" => params["tool_event_id"], "occurred_at" => params["occurred_at"],
              "sanitization" => sanitization, "policy" => policy },
            timeout: 15, attempts: 3)
      rescue StandardError
        # Prompt capture must never fail the classification already recorded.
      end

      @current_state = "alerting"
      alert = run(Activities::AlertActivity,
                  { "classification" => classification, "event" => event,
                    "tool_event_id" => params["tool_event_id"] },
                  timeout: 30, attempts: 3)

      @current_state = "completed"
      {
        "workflow_id" => workflow_id,
        "tool_event_id" => params["tool_event_id"],
        "audit_log_id" => audit["audit_log_id"],
        "risk_level" => classification["risk_level"],
        "sanitization_applied" => sanitization["change_count"].to_i > 0,
        "alert_sent" => alert["alert_sent"]
      }
    end

    private

    def run(activity, input, timeout:, attempts:, initial: 1.0)
      Temporalio::Workflow.execute_activity(
        activity, input,
        start_to_close_timeout: timeout,
        retry_policy: Temporalio::RetryPolicy.new(initial_interval: initial, backoff_coefficient: 2.0,
                                                  max_attempts: attempts)
      )
    end
  end
end
