# frozen_string_literal: true

module AixleFlow
  # Starts ExistingEventSanitizationWorkflow for the events of one Flow chunk whose records
  # carried prompt or reply text (AixleFlow::ContentScan, FLOW-fix). Off the request, so a
  # slow RawEventStore or Temporal never delays Flow's answer.
  #
  # The bundle (RawEventStore, encrypted) holds { "scans" => [{ tool_event_id, occurred_at,
  # event, payload }] }. Per event: store the payload, start the workflow (id per event,
  # ALLOW_DUPLICATE_FAILED_ONLY). A start that is refused (running or finished) deletes the
  # payload. An infrastructure error deletes the payload it just stored and raises, so
  # Sidekiq retries the bundle; events already started are skipped on the retry. The bundle
  # is deleted when done or when the retries are exhausted.
  #
  # Backpressure: before each start the job asks Temporal::Client.accepting_workflows?, the
  # gate /otel and /ingest use (TEMPORAL_MAX_INFLIGHT running workflows). When Temporal is
  # saturated the job stops starting, keeps the bundle and runs again after DEFER_SECONDS,
  # without spending a Sidekiq retry, so a burst from Flow neither floods Temporal nor
  # pushes native /otel onto its fallback path. After MAX_DEFER_SECONDS of waiting the
  # bundle is dropped: the events stay, unscanned.
  class ContentScanJob
    include Sidekiq::Job

    sidekiq_options queue: "ai", retry: 5

    WORKFLOW_PREFIX = "aixle-flow-scan-"
    EXECUTION_TIMEOUT = 600
    DEFER_SECONDS = 60
    MAX_DEFER_SECONDS = 6 * 3600

    class TemporalUnavailable < StandardError; end

    sidekiq_retries_exhausted do |job, error|
      _connector_id, bundle_key = job["args"]
      RawEventStore.delete(bundle_key)
      Rails.logger.warn("[AixleFlow] event=content_scan_gave_up bundle_key=#{bundle_key} error=#{error.class.name}")
      Rails.error.report(error, handled: true, context: { component: "aixle_flow", stage: "content_scan_exhausted" })
    rescue StandardError
      nil
    end

    # deferred_since: epoch seconds of the first deferral, nil until Temporal was saturated.
    def perform(connector_id, bundle_key, deferred_since = nil)
      bundle = RawEventStore.fetch(bundle_key)
      return if bundle.nil? # already done (bundle deleted)

      raise TemporalUnavailable, "no Temporal worker polling" unless Temporal::Client.workers_polling?

      entries = Array(bundle["scans"])
      started = 0
      entries.each do |entry|
        return defer(connector_id, bundle_key, deferred_since, started) unless Temporal::Client.accepting_workflows?

        started += 1 if start(entry)
      end
      RawEventStore.delete(bundle_key)
      Rails.logger.info("[AixleFlow] event=content_scan connector_id=#{connector_id} started=#{started} " \
                        "total=#{entries.size}")
    end

    private

    # Temporal is saturated: keep the bundle and run again later. Events started so far are
    # refused as duplicates on the next run (running) or skipped (audit log written).
    def defer(connector_id, bundle_key, deferred_since, started)
      since = deferred_since || Time.current.to_i
      if Time.current.to_i - since > MAX_DEFER_SECONDS
        RawEventStore.delete(bundle_key)
        Rails.logger.warn("[AixleFlow] event=content_scan_gave_up connector_id=#{connector_id} reason=temporal_saturated")
        return
      end

      self.class.perform_in(DEFER_SECONDS + rand(DEFER_SECONDS / 2), connector_id, bundle_key, since)
      Rails.logger.info("[AixleFlow] event=content_scan_deferred connector_id=#{connector_id} started=#{started}")
    end

    def start(entry)
      id = entry["tool_event_id"]
      return false if AuditLog.exists?(tool_event_id: id)

      key = RawEventStore.store(entry["payload"].to_json, organization_id: entry.dig("event", "organization_id"),
                                                          metadata: { content_type: "application/json",
                                                                      source: "aixle_flow" })
      begin
        Temporal::Client.start_workflow(
          Temporal::Client::EXISTING_EVENT_SANITIZATION_WORKFLOW,
          workflow_id: "#{WORKFLOW_PREFIX}#{id}",
          args: workflow_args(entry, key),
          execution_timeout: EXECUTION_TIMEOUT,
          # A finished scan is not repeated; a failed one may run again.
          id_reuse_policy: Temporalio::WorkflowIDReusePolicy::ALLOW_DUPLICATE_FAILED_ONLY
        )
        true
      rescue Temporalio::Error::WorkflowAlreadyStartedError
        RawEventStore.delete(key)
        false
      rescue StandardError
        RawEventStore.delete(key)
        raise
      end
    end

    def workflow_args(entry, key)
      {
        "raw_event_key" => key,
        "raw_event_bucket" => ENV.fetch("RAW_EVENTS_BUCKET", "raw-events"),
        "tool_event_id" => entry["tool_event_id"],
        "occurred_at" => entry["occurred_at"],
        "event" => entry["event"]
      }
    end
  end
end
