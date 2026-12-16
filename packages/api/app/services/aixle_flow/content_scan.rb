# frozen_string_literal: true

module AixleFlow
  # Risk classification and prompt capture for the agents' records relayed by Flow
  # (FLOW-fix), on events already written to tool_events.
  #
  # In the request: one encrypted RawEventStore object holds the scan payloads of the
  # chunk (RawRecordMapper#scan_payload: prompt / reply text in the /otel raw shape) and
  # AixleFlow::ContentScanJob is enqueued with its key. The job stores one object per event
  # and starts Temporal's ExistingEventSanitizationWorkflow for it, which classifies and
  # sanitizes the text, writes an audit log (the event's risk level) and, when
  # AIXLE_INSIGHTS_PROMPT_CAPTURE is on, the sanitized text to event_texts (owner-only,
  # own retention). The text never goes to tool_events.
  #
  # Never raises: a failure leaves the events unscanned and the chunk is unaffected.
  class ContentScan
    def self.call(**kwargs)
      new(**kwargs).call
    end

    # scans: { aixle_flow.record.id => { payload:, row: } }
    # tool_event_ids: { aixle_flow.record.id => tool_event id } of the rows just written
    def initialize(connector:, scans:, tool_event_ids:)
      @connector = connector
      @scans = scans || {}
      @tool_event_ids = tool_event_ids || {}
    end

    # Returns the number of events queued for a scan.
    def call
      entries = pending_entries
      return 0 if entries.empty?

      RawEventStore.ensure_bucket_exists!
      key = RawEventStore.store({ "scans" => entries }.to_json, organization_id: @connector.organization_id,
                                                                metadata: { content_type: "application/json",
                                                                            source: "aixle_flow_scan" })
      return 0 if key.blank?

      ContentScanJob.perform_async(@connector.id, key)
      Rails.logger.info("[AixleFlow] event=content_scan_queued connector_id=#{@connector.id} count=#{entries.size}")
      entries.size
    rescue StandardError => e
      Rails.logger.warn("[AixleFlow] event=content_scan_failed connector_id=#{@connector.id} stage=queue " \
                        "error=#{e.class.name}")
      Rails.error.report(e, handled: true, context: { component: "aixle_flow", stage: "content_scan_queue",
                                                      connector_id: @connector.id })
      0
    end

    private

    # Written events with text, minus those already scanned (an audit log exists).
    def pending_entries
      entries = @scans.filter_map do |record_id, scan|
        id = @tool_event_ids[record_id]
        next unless id

        { "tool_event_id" => id, "payload" => scan[:payload], "event" => event_fields(scan[:row]),
          "occurred_at" => iso(scan[:row][:occurred_at]) }
      end
      return entries if entries.empty?

      scanned = AuditLog.where(tool_event_id: entries.pluck("tool_event_id")).distinct.pluck(:tool_event_id).to_set
      entries.reject { |entry| scanned.include?(entry["tool_event_id"]) }
    end

    def event_fields(row)
      {
        "organization_id" => @connector.organization_id,
        "user_id" => row[:user_id],
        "project_id" => row[:project_id],
        "tool_name" => row[:tool_name],
        "event_type" => row[:event_type],
        "ingest_channel" => "partner"
      }
    end

    def iso(time)
      time.respond_to?(:iso8601) ? time.iso8601(6) : time.to_s
    end
  end
end
