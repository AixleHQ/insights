# frozen_string_literal: true

module Partner
  module V1
    # POST /partner/v1/aixle_flow/logs — one OTLP/HTTP JSON ResourceLogs chunk from
    # Aixle Flow (gzip or plain): Flow-made usage records and the agents' own records.
    # Contract: docs/integrations/aixle-flow-partner-contract.md
    class AixleFlowLogsController < BaseController
      MAX_LOG_RECORDS = 1_000
      MAX_ERROR_MESSAGE = 1_000
      MAX_REPORTED_REASONS = 5

      include AixleFlowPartnerIngest

      # Parsing and the chunk checks run before the quota, so a 413 / 422 never
      # consumes any of the organization's monthly quota.
      before_action :load_chunk!

      include IngestRateLimiter

      # The org per-minute limit is skipped on this path (plan decision 16): a full
      # 1,000-record chunk would exceed it whenever the org sent any other event in
      # the same minute. The monthly quota (counted per record) stays.
      skip_before_action :check_ingest_rate_limit!

      def create
        store_raw_chunk
        result = AixleFlow::LogsIngest.call(connector: @connector, resource_log: @resource_log)
        record_rejected_records(result)

        Rails.logger.info(
          "[AixleFlow] event=logs_ingested connector_id=#{@connector.id} " \
          "organization_id=#{@organization.id} accepted=#{result[:accepted]} " \
          "rejected=#{result[:rejected]} skipped=#{result[:skipped]}"
        )

        render json: chunk_response_body(result)
      rescue AixleFlow::LogsIngest::ChunkRejected => e
        reject_chunk!(e.message) # safe-error: fixed literal reasons from LogsIngest.check_resource!
      end

      private

      def rate_limit_increment_amount
        @record_count.to_i
      end

      def load_chunk!
        json, @resource_log = read_otlp_request("resourceLogs")
        @record_count = AixleFlow::LogsIngest.log_records(@resource_log).size
        raise PayloadTooLarge, "at most #{MAX_LOG_RECORDS} log records per request" if @record_count > MAX_LOG_RECORDS

        AixleFlow::LogsIngest.check_resource!(@resource_log)
        @chunk_json = json
      rescue PayloadTooLarge => e
        # Too many records is "too big", not "wrong": 413 makes Flow halve the chunk.
        reject_payload_too_large!(e.message == e.class.name ? nil : e.message) # safe-error: fixed literal reason above
      rescue InvalidPayload, AixleFlow::LogsIngest::ChunkRejected => e
        reject_chunk!(e.message) # safe-error: fixed literal reasons authored here and in LogsIngest
      end

      # Records refused one by one (partialSuccess) show on the connector panel like a
      # refused chunk, so a format mismatch with Flow is visible in the UI.
      def record_rejected_records(result)
        return if result[:rejected].zero?

        reason = result[:errors].first&.dig(:reason)
        @connector.record_rejection!("records_rejected: #{reason}".truncate(200))
      end

      # Parity with the OTel path: a store failure never fails the request. The agents'
      # own records carry conversation content, so the stored copy is scrubbed first
      # (AixleFlow::ContentFilter). Prompts and replies take their own, encrypted path to the
      # risk classification and optional capture (AixleFlow::ContentScan).
      def store_raw_chunk
        RawEventStore.ensure_bucket_exists!
        RawEventStore.store(
          AixleFlow::ContentFilter.scrub_logs_request(@chunk_json).to_json,
          organization_id: @organization.id,
          metadata: { content_type: "application/json", source: "aixle_flow" }
        )
      rescue StandardError => e
        Rails.logger.warn("[AixleFlow] Raw event storage failed (continuing): #{e.message}")
        Rails.error.report(e, context: { component: "aixle_flow", stage: "raw_storage",
                                         organization_id: @organization.id }, handled: true)
        nil
      end

      def chunk_response_body(result)
        return {} if result[:rejected].zero?

        reasons = result[:errors].first(MAX_REPORTED_REASONS)
                                 .map { |error| "record #{error[:index]}: #{error[:reason]}" }
        {
          partialSuccess: {
            rejectedLogRecords: result[:rejected].to_s,
            errorMessage: reasons.join("; ").truncate(MAX_ERROR_MESSAGE)
          }
        }
      end
    end
  end
end
