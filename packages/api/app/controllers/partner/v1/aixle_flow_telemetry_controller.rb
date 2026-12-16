# frozen_string_literal: true

module Partner
  module V1
    # POST /partner/v1/aixle_flow/metrics and /partner/v1/aixle_flow/traces — the agents'
    # own OTLP metrics and traces, relayed by Aixle Flow. Answering OTLP success keeps Flow
    # from logging a refusal for every batch.
    #
    # - metrics: accepted, NOT stored, in parity with /otel/metrics (usage comes from logs
    #   and spans).
    # - traces (FLOW-358): a scrubbed raw copy is kept in RawEventStore, like a logs chunk
    #   (a store failure never fails the request), and Copilot CLI `chat` spans become usage
    #   rows (AixleFlow::TracesIngest). Spans refused one by one are reported in OTLP
    #   `partialSuccess` (rejectedSpans); more than MAX_SPANS answers 413 so Flow halves.
    #
    # Same auth, connection rate limit, size caps and resource checks as the logs endpoint.
    # The organization's monthly record quota is NOT consumed.
    # Contract: docs/integrations/aixle-flow-partner-contract.md
    class AixleFlowTelemetryController < BaseController
      MAX_SPANS = 1_000
      MAX_ERROR_MESSAGE = 1_000
      MAX_REPORTED_REASONS = 5

      include AixleFlowPartnerIngest

      def metrics
        accept_signal("resourceMetrics", "metrics_received")
      end

      def traces
        json, entry = read_otlp_request("resourceSpans")
        span_count = AixleFlow::TracesIngest.spans(entry).size
        raise PayloadTooLarge, "at most #{MAX_SPANS} spans per request" if span_count > MAX_SPANS

        AixleFlow::LogsIngest.check_resource!(entry)
        store_raw_traces(json)
        result = AixleFlow::TracesIngest.call(connector: @connector, resource_spans: entry)
        record_rejected_spans(result)

        render json: traces_response_body(result)
      rescue PayloadTooLarge => e
        reject_payload_too_large!(e.message == e.class.name ? nil : e.message) # safe-error: fixed literal reason above
      rescue InvalidPayload, AixleFlow::LogsIngest::ChunkRejected => e
        reject_chunk!(e.message) # safe-error: fixed literal reasons authored in AixleFlowPartnerIngest and LogsIngest
      end

      private

      def accept_signal(envelope_key, event)
        _json, entry = read_otlp_request(envelope_key)
        AixleFlow::LogsIngest.check_resource!(entry)

        Rails.logger.info(
          "[AixleFlow] event=#{event} connector_id=#{@connector.id} " \
          "organization_id=#{@organization.id} bytes=#{@received_bytes.to_i} — not persisted"
        )
        render json: {}
      rescue PayloadTooLarge
        reject_payload_too_large!
      rescue InvalidPayload, AixleFlow::LogsIngest::ChunkRejected => e
        reject_chunk!(e.message) # safe-error: fixed literal reasons authored in AixleFlowPartnerIngest and LogsIngest
      end

      def record_rejected_spans(result)
        return if result[:rejected].zero?

        reason = result[:errors].first&.dig(:reason)
        @connector.record_rejection!("records_rejected: #{reason}".truncate(200))
      end

      def traces_response_body(result)
        return {} if result[:rejected].zero?

        reasons = result[:errors].first(MAX_REPORTED_REASONS).map { |error| "span #{error[:index]}: #{error[:reason]}" }
        { partialSuccess: { rejectedSpans: result[:rejected].to_s, errorMessage: reasons.join("; ").truncate(MAX_ERROR_MESSAGE) } }
      end

      # Returns the stored key, or nil when the store failed (logged and reported).
      def store_raw_traces(json)
        RawEventStore.ensure_bucket_exists!
        RawEventStore.store(
          AixleFlow::ContentFilter.scrub_traces_request(json).to_json,
          organization_id: @organization.id,
          metadata: { content_type: "application/json", source: "aixle_flow_traces" }
        )
      rescue StandardError => e
        Rails.logger.warn("[AixleFlow] Raw traces storage failed (continuing): #{e.class.name}")
        Rails.error.report(e, context: { component: "aixle_flow", stage: "raw_traces_storage",
                                         organization_id: @organization.id }, handled: true)
        nil
      end
    end
  end
end
